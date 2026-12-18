const assert = require("assert");
const express = require("express");
const { sql, poolPromise } = require("./db");
const residentMyServicesRoutes = require("./routes/resident_my_services");
const providerVisitsRoutes = require("./routes/provider_visits");
const { router: attendanceRoutes } = require("./routes/attendance");
const { getAppTodayDateString } = require("./utils/temporary_pause_service");
const { getAppClockSnapshot } = require("./utils/app_clock_service");

function getDayNameFromYmd(ymd) {
    const dt = new Date(`${ymd}T12:00:00Z`);
    const days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
    return days[dt.getUTCDay()];
}

function addDaysYmd(ymd, offset) {
    const dt = new Date(`${ymd}T12:00:00Z`);
    dt.setUTCDate(dt.getUTCDate() + offset);
    return dt.toISOString().slice(0, 10);
}

async function runTests() {
    const pool = await poolPromise;
    await getAppClockSnapshot(pool);

    const app = express();
    app.use(express.json());
    app.use("/api/resident", residentMyServicesRoutes);
    app.use("/api/provider-visits", providerVisitsRoutes);
    app.use("/api/attendance", attendanceRoutes);

    const server = await new Promise((resolve) => {
        const s = app.listen(0, "127.0.0.1", () => resolve(s));
    });
    const baseUrl = `http://127.0.0.1:${server.address().port}`;

    const createdProviderIds = [];
    const createdReqIds = [];

    try {
        const resQ = await pool.request().query(`
            SELECT TOP 1 user_id FROM Users WHERE UPPER(role) = 'RESIDENT' ORDER BY user_id ASC
        `);
        const provQ = await pool.request().query(`
            SELECT TOP 1 user_id FROM Users WHERE UPPER(role) = 'PROVIDER' ORDER BY user_id ASC
        `);
        const resId = resQ.recordset[0].user_id;
        const provUserId = provQ.recordset[0].user_id;

        const subsQ = await pool.request()
            .input("p1", sql.Int, provUserId)
            .query(`
                SELECT TOP 3 Id
                FROM SubService s
                WHERE NOT EXISTS (
                    SELECT 1 FROM ServiceProviders sp WHERE sp.subservice_id = s.Id AND sp.user_id = @p1
                )
                ORDER BY s.Id ASC
            `);
        assert(subsQ.recordset.length >= 3, "Need 3 unused subservices for test provider");
        const [subOneTimeTodayId, subOneTimePastId, subWeeklyId] = subsQ.recordset.map((r) => r.Id);

        const insSp = async (subId) => {
            const r = await pool.request()
                .input("uid", sql.Int, provUserId)
                .input("sid", sql.Int, subId)
                .query(`
                    INSERT INTO ServiceProviders (subservice_id, service_radius_km, unit_price, user_id, is_active)
                    OUTPUT INSERTED.provider_id
                    VALUES (@sid, 5, 150, @uid, 1)
                `);
            const pid = r.recordset[0].provider_id;
            createdProviderIds.push(pid);
            return pid;
        };

        const spTodayId = await insSp(subOneTimeTodayId);
        const spPastId = await insSp(subOneTimePastId);
        const spWeeklyId = await insSp(subWeeklyId);

        const todayYmd = getAppTodayDateString();
        const yesterdayYmd = addDaysYmd(todayYmd, -1);
        const nextWeekSameDayYmd = addDaysYmd(todayYmd, 7);
        const tomorrowYmd = addDaysYmd(todayYmd, 1);
        const todayDayName = getDayNameFromYmd(todayYmd);
        const yesterdayDayName = getDayNameFromYmd(yesterdayYmd);

        const insReq = async (spId, subId, startDate, sdObj) => {
            const r = await pool.request()
                .input("res_id", sql.Int, resId)
                .input("prov_id", sql.Int, spId)
                .input("sub_id", sql.Int, subId)
                .input("start_date", sql.Date, startDate)
                .input("sd", sql.NVarChar(sql.MAX), JSON.stringify(sdObj))
                .query(`
                    INSERT INTO ServiceRequests (
                        resident_id, provider_id, sub_service_id, start_date, selected_days,
                        from_time, to_time, status, created_at, service_price, price_unit
                    )
                    OUTPUT INSERTED.request_id
                    VALUES (
                        @res_id, @prov_id, @sub_id, @start_date, @sd,
                        '06:00', '10:00', 'Accepted', SYSUTCDATETIME(), 150, 'Litre'
                    )
                `);
            const reqId = r.recordset[0].request_id;
            createdReqIds.push(reqId);
            return reqId;
        };

        // 1. One-Time service scheduled for TODAY (without explicit end_date in JSON to test legacy/fallback too)
        const reqOneTimeToday = await insReq(spTodayId, subOneTimeTodayId, todayYmd, {
            request_kind: "Regular",
            service_type: "One-Time",
            repeat_type: "One-Time",
            days: [{ day_title: todayDayName, shifts: [{ title: "Morning" }], quantity: "1" }],
            visit_statuses: {}
        });

        // 2. One-Time service scheduled for YESTERDAY (already expired as of todayYmd) with yesterday Completed history
        const reqOneTimeExpired = await insReq(spPastId, subOneTimePastId, yesterdayYmd, {
            request_kind: "Regular",
            service_type: "One-Time",
            repeat_type: "One-Time",
            days: [{ day_title: yesterdayDayName, shifts: [{ title: "Morning" }], quantity: "2" }],
            visit_statuses: {
                [yesterdayYmd]: {
                    status: "Completed",
                    completed_at: `${yesterdayYmd}T08:00:00.000Z`,
                    actual_provider_id: provUserId
                }
            }
        });

        // 3. Weekly recurring service (must continue working on todayYmd & nextWeekSameDayYmd)
        const reqWeekly = await insReq(spWeeklyId, subWeeklyId, yesterdayYmd, {
            request_kind: "Regular",
            service_type: "Regular",
            repeat_type: "Weekly",
            days: [{ day_title: todayDayName, shifts: [{ title: "Morning" }], quantity: "1" }],
            visit_statuses: {}
        });

        // Verify Resident My Services API:
        // - reqOneTimeToday is in accepted (active today)
        // - reqOneTimeExpired is in expired (NOT in accepted) and preserves yesterday's Completed visit
        // - reqWeekly is in accepted
        const resSvcRes = await fetch(`${baseUrl}/api/resident/services/${resId}`);
        assert.strictEqual(resSvcRes.status, 200);
        const resSvcJson = await resSvcRes.json();
        const acceptedIds = (resSvcJson.accepted || []).map((s) => s.request_id);
        const expiredIds = (resSvcJson.expired || []).map((s) => s.request_id);

        assert(acceptedIds.includes(reqOneTimeToday), "Today's One-Time service must be active on its scheduled date");
        assert(!acceptedIds.includes(reqOneTimeExpired), "Expired One-Time service must NOT be in accepted/active services");
        assert(expiredIds.includes(reqOneTimeExpired), "Expired One-Time service must be classified as Expired");
        assert(acceptedIds.includes(reqWeekly), "Weekly recurring service must remain accepted");

        const expiredObj = (resSvcJson.expired || []).find((s) => s.request_id === reqOneTimeExpired);
        assert(
            expiredObj && Array.isArray(expiredObj.visits) && expiredObj.visits.some((v) => v.service_date === yesterdayYmd && v.status === "Completed"),
            "Completed historical delivery on expired One-Time service must be preserved"
        );

        // Verify Provider Today's Schedule on todayYmd:
        // - Contains reqOneTimeToday and reqWeekly
        // - Does NOT contain reqOneTimeExpired
        const provTodayRes = await fetch(`${baseUrl}/api/provider-visits/today/${provUserId}?date=${todayYmd}`);
        assert.strictEqual(provTodayRes.status, 200);
        const provTodayIds = ((await provTodayRes.json()).visits || []).map((v) => v.request_id);
        assert(provTodayIds.includes(reqOneTimeToday), "Provider Today's Schedule must include today's One-Time delivery");
        assert(!provTodayIds.includes(reqOneTimeExpired), "Provider Today's Schedule must NOT include expired One-Time delivery");
        assert(provTodayIds.includes(reqWeekly), "Provider Today's Schedule must include Weekly delivery");

        // Verify Provider Today's Schedule on nextWeekSameDayYmd (7 days later, same weekday!):
        // - Must NOT contain reqOneTimeToday (One-Time must not repeat next week!)
        // - Must still contain reqWeekly
        const provNextWeekRes = await fetch(`${baseUrl}/api/provider-visits/today/${provUserId}?date=${nextWeekSameDayYmd}`);
        assert.strictEqual(provNextWeekRes.status, 200);
        const provNextWeekIds = ((await provNextWeekRes.json()).visits || []).map((v) => v.request_id);
        assert(!provNextWeekIds.includes(reqOneTimeToday), "One-Time service must NOT repeat next week on the same weekday");
        assert(provNextWeekIds.includes(reqWeekly), "Weekly service MUST repeat next week on the same weekday");

        // Verify Provider Weekly Schedule:
        // - Must NOT include reqOneTimeExpired
        // - Must include reqOneTimeToday (not yet expired) and reqWeekly
        const provWeeklyRes = await fetch(`${baseUrl}/api/provider-visits/weekly/${provUserId}`);
        assert.strictEqual(provWeeklyRes.status, 200);
        const provWeeklyJson = await provWeeklyRes.json();
        const weeklyReqIds = [];
        for (const c of provWeeklyJson.customers || []) {
            for (const s of c.services || []) weeklyReqIds.push(s.request_id);
        }
        assert(!weeklyReqIds.includes(reqOneTimeExpired), "Expired One-Time service must NOT appear in Provider Weekly Schedule");
        assert(weeklyReqIds.includes(reqWeekly), "Weekly recurring service must appear in Provider Weekly Schedule");

        // Verify Provider Visit History preserves yesterday's completed One-Time delivery
        const historyRes = await fetch(`${baseUrl}/api/provider-visits/provider/${provUserId}?date=${yesterdayYmd}`);
        assert.strictEqual(historyRes.status, 200);
        const historyVisits = (await historyRes.json()).visits || [];
        const histOneTime = historyVisits.find((v) => v.request_id === reqOneTimeExpired);
        assert(histOneTime && histOneTime.is_completed === true, "Historical completed One-Time delivery must be preserved in visit history");

        // Verify Monthly Attendance Calendar does NOT generate future Scheduled entries on nextWeekSameDayYmd for reqOneTimeToday
        const nextWeekMonth = nextWeekSameDayYmd.slice(0, 7);
        const calRes = await fetch(`${baseUrl}/api/attendance/calendar?role=resident&user_id=${resId}&month=${nextWeekMonth}`);
        assert.strictEqual(calRes.status, 200);
        const calJson = await calRes.json();
        const nextWeekEntries = (calJson.dates && calJson.dates[nextWeekSameDayYmd]) || [];
        assert(
            !nextWeekEntries.some((e) => e.request_id === reqOneTimeToday),
            "Calendar must NOT generate future Scheduled entry on next week for One-Time service"
        );
        assert(
            nextWeekEntries.some((e) => e.request_id === reqWeekly),
            "Calendar MUST generate Scheduled entry on next week for Weekly service"
        );

        // Verify tomorrowYmd does not show reqOneTimeToday
        const provTomorrowRes = await fetch(`${baseUrl}/api/provider-visits/today/${provUserId}?date=${tomorrowYmd}`);
        assert.strictEqual(provTomorrowRes.status, 200);
        const provTomorrowIds = ((await provTomorrowRes.json()).visits || []).map((v) => v.request_id);
        assert(!provTomorrowIds.includes(reqOneTimeToday), "One-Time service must NOT appear on tomorrow's schedule");

        console.log("ALL ONE-TIME SUBSCRIPTION EXPIRY TESTS PASSED!");
    } finally {
        if (createdReqIds.length > 0) {
            const reqList = createdReqIds.join(",");
            await pool.request().query(`DELETE FROM DeliveryAttendances WHERE request_id IN (${reqList})`);
            await pool.request().query(`DELETE FROM ServiceRequests WHERE request_id IN (${reqList})`);
        }
        if (createdProviderIds.length > 0) {
            const spList = createdProviderIds.join(",");
            await pool.request().query(`DELETE FROM ServiceProviders WHERE provider_id IN (${spList})`);
        }
        await new Promise((resolve) => server.close(resolve));
        await pool.close();
    }
}

runTests().catch((err) => {
    console.error("TEST FAILED:", err);
    process.exit(1);
});
