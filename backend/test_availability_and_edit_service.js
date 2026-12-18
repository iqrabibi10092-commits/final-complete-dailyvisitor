const assert = require("assert");
const express = require("express");
const { sql, poolPromise } = require("./db");
const searchRoutes = require("./routes/resident_provider_search");
const requestRoutes = require("./routes/resident_service_request");
const myServicesRoutes = require("./routes/resident_my_services");
const { computeOneHourWindow, isWindowContainedInShift } = require("./utils/shift_validation");

async function runTests() {
    // Unit checks for full-containment helper across Morning, Afternoon, Evening
    assert.strictEqual(isWindowContainedInShift("06:00", "07:00", "06:00", "10:00"), true);
    assert.strictEqual(isWindowContainedInShift("07:00", "08:00", "06:00", "10:00"), true);
    assert.strictEqual(isWindowContainedInShift("08:00", "09:00", "06:00", "10:00"), true);
    assert.strictEqual(isWindowContainedInShift("09:00", "10:00", "06:00", "10:00"), true);
    assert.strictEqual(isWindowContainedInShift("09:30", "10:30", "06:00", "10:00"), false);
    assert.strictEqual(isWindowContainedInShift("05:30", "06:30", "06:00", "10:00"), false);
    assert.strictEqual(isWindowContainedInShift("10:00", "11:00", "06:00", "10:00"), false);
    assert.strictEqual(isWindowContainedInShift("12:00", "13:00", "12:00", "16:00"), true);
    assert.strictEqual(isWindowContainedInShift("15:30", "16:30", "12:00", "16:00"), false);
    assert.strictEqual(isWindowContainedInShift("18:00", "19:00", "18:00", "22:00"), true);
    assert.strictEqual(isWindowContainedInShift("21:30", "22:30", "18:00", "22:00"), false);

    const w = computeOneHourWindow("06:00");
    assert.deepStrictEqual({ s: w.start_time, e: w.end_time }, { s: "06:00", e: "07:00" });

    const pool = await poolPromise;
    const app = express();
    app.use(express.json());
    app.use("/api/resident", searchRoutes);
    app.use("/api/resident", requestRoutes);
    app.use("/api/resident", myServicesRoutes);

    const server = await new Promise((resolve) => {
        const s = app.listen(0, "127.0.0.1", () => resolve(s));
    });
    const baseUrl = `http://127.0.0.1:${server.address().port}`;

    let createdReqId = null;
    try {
        const resQ = await pool.request().query(
            "SELECT TOP 1 user_id FROM Users WHERE UPPER(role) = 'RESIDENT' ORDER BY user_id ASC"
        );
        const spQ = await pool.request().query(`
            SELECT TOP 1 sp.provider_id, sp.user_id, sp.subservice_id
            FROM ServiceProviders sp
            INNER JOIN ServiceProviderDetail spd ON sp.provider_id = spd.provider_id
            INNER JOIN ProviderShift ps ON spd.shift_id = ps.shift_id AND ps.provider_id = sp.user_id
            WHERE sp.is_active = 1
              AND LOWER(ps.title) = 'morning'
              AND CONVERT(varchar(5), ps.from_time, 108) = '06:00'
              AND CONVERT(varchar(5), ps.to_time, 108) = '10:00'
        `);
        const residentId = resQ.recordset[0].user_id;

        if (spQ.recordset.length > 0) {
            const { provider_id, subservice_id } = spQ.recordset[0];
            // Find which day this provider offers Morning
            const dayQ = await pool.request()
                .input("pid", sql.Int, provider_id)
                .query(`
                    SELECT TOP 1 spd.day_title
                    FROM ServiceProviderDetail spd
                    INNER JOIN ProviderShift ps ON spd.shift_id = ps.shift_id
                    WHERE spd.provider_id = @pid AND LOWER(ps.title) = 'morning'
                `);
            const offeredDay = dayQ.recordset[0]?.day_title || "Monday";

            async function searchAt(startTime) {
                const resp = await fetch(`${baseUrl}/api/resident/providers/search`, {
                    method: "POST",
                    headers: { "Content-Type": "application/json" },
                    body: JSON.stringify({
                        resident_id: residentId,
                        subservice_id,
                        availability_start_time: startTime,
                        schedule: [{ day_title: offeredDay, shifts: ["Morning"], quantity: "1" }],
                    }),
                });
                const json = await resp.json();
                assert.strictEqual(resp.status, 200);
                return (json.providers || []).some((p) => Number(p.provider_id) === Number(provider_id));
            }

            assert.strictEqual(await searchAt("06:00"), true, "06:00-07:00 must match 06:00-10:00");
            assert.strictEqual(await searchAt("09:00"), true, "09:00-10:00 must match 06:00-10:00");
            assert.strictEqual(await searchAt("09:30"), false, "09:30-10:30 partial overlap must NOT match 06:00-10:00");
            assert.strictEqual(await searchAt("05:30"), false, "05:30-06:30 partial overlap must NOT match 06:00-10:00");
            assert.strictEqual(await searchAt("10:00"), false, "10:00-11:00 must NOT match 06:00-10:00");
        }

        // Create and Edit a ServiceRequest in-place
        const anySp = await pool.request().query(
            "SELECT TOP 1 provider_id, user_id, subservice_id FROM ServiceProviders WHERE is_active = 1"
        );
        const sp = anySp.recordset[0];
        const ins = await pool.request()
            .input("res_id", sql.Int, residentId)
            .input("prov_id", sql.Int, sp.provider_id)
            .input("sub_id", sql.Int, sp.subservice_id)
            .query(`
                INSERT INTO ServiceRequests (
                    resident_id, provider_id, sub_service_id, start_date, selected_days,
                    from_time, to_time, status, created_at, service_price, price_unit
                )
                OUTPUT INSERTED.request_id
                VALUES (
                    @res_id, @prov_id, @sub_id, '2026-12-10',
                    '{"request_kind":"Regular","days":[{"day_title":"Monday","shifts":[{"title":"Morning","from_time":"06:00","to_time":"10:00"}],"quantity":"1"}],"availability_start_time":"06:00","availability_end_time":"07:00"}',
                    '06:00', '07:00', 'Accepted', SYSUTCDATETIME(), 150, 'Litre'
                )
            `);
        createdReqId = ins.recordset[0].request_id;

        // Edit in-place via PUT /api/resident/requests/:requestId (Monday, Wednesday, Friday, Saturday + 08:00)
        const editResp = await fetch(`${baseUrl}/api/resident/requests/${createdReqId}`, {
            method: "PUT",
            headers: { "Content-Type": "application/json", "x-user-id": String(residentId) },
            body: JSON.stringify({
                resident_id: residentId,
                availability_start_time: "08:00",
                notes: "Updated schedule",
                schedule: [
                    { day_title: "Monday", shifts: ["Morning"], quantity: "2" },
                    { day_title: "Wednesday", shifts: ["Morning"], quantity: "1" },
                    { day_title: "Friday", shifts: ["Morning"], quantity: "1" },
                    { day_title: "Saturday", shifts: ["Morning"], quantity: "1" },
                ],
            }),
        });
        const editJson = await editResp.json();
        assert.strictEqual(editResp.status, 200, editJson.message);
        assert.strictEqual(editJson.service.selected_days.availability_start_time, "08:00");
        assert.strictEqual(editJson.service.selected_days.availability_end_time, "09:00");

        const dbCheck = await pool.request()
            .input("rid", sql.Int, createdReqId)
            .query("SELECT CONVERT(varchar(5), from_time, 108) AS ft, CONVERT(varchar(5), to_time, 108) AS tt, selected_days FROM ServiceRequests WHERE request_id = @rid");
        assert.strictEqual(dbCheck.recordset[0].ft, "08:00");
        assert.strictEqual(dbCheck.recordset[0].tt, "09:00");
        const parsedSd = JSON.parse(dbCheck.recordset[0].selected_days);
        assert.strictEqual(parsedSd.days.length, 4);

        console.log("ALL EDIT SERVICE & 1-HOUR AVAILABILITY BACKEND TESTS PASSED!");
    } finally {
        if (createdReqId) {
            await pool.request().input("rid", sql.Int, createdReqId).query("DELETE FROM Notifications WHERE request_id = @rid");
            await pool.request().input("rid", sql.Int, createdReqId).query("DELETE FROM ServiceRequests WHERE request_id = @rid");
        }
        server.close();
    }
}

runTests()
    .then(() => process.exit(0))
    .catch((err) => {
        console.error("TEST FAILED:", err);
        process.exit(1);
    });
