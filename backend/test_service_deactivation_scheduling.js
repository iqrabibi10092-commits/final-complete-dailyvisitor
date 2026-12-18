const assert = require("assert");
const express = require("express");
const { sql, poolPromise } = require("./db");
const providerRoutes = require("./routes/provider");
const providerVisitsRoutes = require("./routes/provider_visits");
const residentMyServicesRoutes = require("./routes/resident_my_services");
const notificationRoutes = require("./routes/notifications");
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

    const app = express();
    app.use(express.json());
    app.use("/api/provider", providerRoutes);
    app.use("/api/provider-visits", providerVisitsRoutes);
    app.use("/api/resident", residentMyServicesRoutes);
    app.use("/api/notifications", notificationRoutes);

    const server = await new Promise((resolve) => {
        const s = app.listen(0, "127.0.0.1", () => resolve(s));
    });
    const baseUrl = `http://127.0.0.1:${server.address().port}`;

    const createdProviderIds = [];
    const createdReqIds = [];

    try {
        // Pick two residents, two providers, and two subservices from the DB
        const residentsRes = await pool.request().query(`
            SELECT TOP 2 user_id
            FROM Users
            WHERE UPPER(role) = 'RESIDENT'
            ORDER BY user_id ASC
        `);
        assert(residentsRes.recordset.length >= 2, "Need at least 2 residents in DB");
        const res1Id = residentsRes.recordset[0].user_id;
        const res2Id = residentsRes.recordset[1].user_id;

        const providersRes = await pool.request().query(`
            SELECT TOP 2 user_id
            FROM Users
            WHERE UPPER(role) = 'PROVIDER'
            ORDER BY user_id ASC
        `);
        assert(providersRes.recordset.length >= 2, "Need at least 2 providers in DB");
        const prov1UserId = providersRes.recordset[0].user_id;
        const prov2UserId = providersRes.recordset[1].user_id;

        const subsRes = await pool.request()
            .input("p1", sql.Int, prov1UserId)
            .input("p2", sql.Int, prov2UserId)
            .query(`
                SELECT TOP 2 Id, name, service_name
                FROM SubService s
                WHERE NOT EXISTS (
                    SELECT 1 FROM ServiceProviders sp
                    WHERE sp.subservice_id = s.Id AND sp.user_id IN (@p1, @p2)
                )
                ORDER BY s.Id ASC
            `);
        assert(subsRes.recordset.length >= 2, "Need at least 2 unused subservices in DB for test providers");
        const subAId = subsRes.recordset[0].Id;
        const subBId = subsRes.recordset[1].Id;

        await getAppClockSnapshot(pool);
        const todayYmd = getAppTodayDateString();
        const yesterdayYmd = addDaysYmd(todayYmd, -1);
        const todayDayName = getDayNameFromYmd(todayYmd);
        const yesterdayDayName = getDayNameFromYmd(yesterdayYmd);

        // Create Offering A (prov1, subA), Offering B (prov1, subB), Offering C (prov2, subA)
        const insSp = async (userId, subId) => {
            const r = await pool.request()
                .input("uid", sql.Int, userId)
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

        const spAId = await insSp(prov1UserId, subAId);
        const spBId = await insSp(prov1UserId, subBId);
        const spCId = await insSp(prov2UserId, subAId);

        const buildSelectedDays = (withYesterdayCompleted) => {
            const obj = {
                request_kind: "Regular",
                days: [
                    { day_title: todayDayName, shifts: [{ title: "Morning" }], quantity: "2" },
                    { day_title: yesterdayDayName, shifts: [{ title: "Morning" }], quantity: "2" }
                ]
            };
            if (withYesterdayCompleted) {
                obj.visit_statuses = {
                    [yesterdayYmd]: {
                        status: "Completed",
                        completed_at: `${yesterdayYmd}T08:00:00.000Z`,
                        actual_provider_id: prov1UserId
                    }
                };
            }
            return JSON.stringify(obj);
        };

        const insReq = async (resId, provId, subId, status, selectedDaysJson) => {
            const r = await pool.request()
                .input("res_id", sql.Int, resId)
                .input("prov_id", sql.Int, provId)
                .input("sub_id", sql.Int, subId)
                .input("start_date", sql.Date, yesterdayYmd)
                .input("selected_days", sql.NVarChar(sql.MAX), selectedDaysJson)
                .input("status", sql.NVarChar(20), status)
                .query(`
                    INSERT INTO ServiceRequests (
                        resident_id, provider_id, sub_service_id, start_date, selected_days,
                        from_time, to_time, status, created_at, service_price, price_unit
                    )
                    OUTPUT INSERTED.request_id
                    VALUES (
                        @res_id, @prov_id, @sub_id, @start_date, @selected_days,
                        '06:00', '10:00', @status, SYSUTCDATETIME(), 150, 'Litre'
                    )
                `);
            const reqId = r.recordset[0].request_id;
            createdReqIds.push(reqId);
            return reqId;
        };

        // Accepted subscription on Offering A (with yesterday Completed history)
        const reqA_Accepted = await insReq(res1Id, spAId, subAId, "Accepted", buildSelectedDays(true));
        // Pending request on Offering A
        const reqA_Pending = await insReq(res2Id, spAId, subAId, "Pending", buildSelectedDays(false));
        // Accepted subscription on Offering B (same provider, different service)
        const reqB_Accepted = await insReq(res1Id, spBId, subBId, "Accepted", buildSelectedDays(false));
        // Accepted subscription on Offering C (different provider)
        const reqC_Accepted = await insReq(res2Id, spCId, subAId, "Accepted", buildSelectedDays(false));

        // 1. Verify Before Deactivation: Today's & Weekly schedules contain both A and B
        const todayBeforeRes = await fetch(`${baseUrl}/api/provider-visits/today/${prov1UserId}?date=${todayYmd}`);
        assert.strictEqual(todayBeforeRes.status, 200);
        const todayBeforeJson = await todayBeforeRes.json();
        const todayBeforeIds = (todayBeforeJson.visits || []).map((v) => v.request_id);
        assert(todayBeforeIds.includes(reqA_Accepted), "Offering A should appear in Today's Schedule before deactivation");
        assert(todayBeforeIds.includes(reqB_Accepted), "Offering B should appear in Today's Schedule before deactivation");

        const weeklyBeforeRes = await fetch(`${baseUrl}/api/provider-visits/weekly/${prov1UserId}`);
        assert.strictEqual(weeklyBeforeRes.status, 200);
        const weeklyBeforeJson = await weeklyBeforeRes.json();
        const weeklyBeforeReqIds = [];
        for (const c of weeklyBeforeJson.customers || []) {
            for (const s of c.services || []) weeklyBeforeReqIds.push(s.request_id);
        }
        assert(weeklyBeforeReqIds.includes(reqA_Accepted), "Offering A should appear in Weekly Schedule before deactivation");
        assert(weeklyBeforeReqIds.includes(reqB_Accepted), "Offering B should appear in Weekly Schedule before deactivation");

        // 1b. Verify Before Deactivation on Resident side: both A and B are in accepted
        const resBeforeRes = await fetch(`${baseUrl}/api/resident/services/${res1Id}`);
        assert.strictEqual(resBeforeRes.status, 200);
        const resBeforeJson = await resBeforeRes.json();
        const resBeforeAcceptedIds = (resBeforeJson.accepted || []).map((s) => s.request_id);
        assert(resBeforeAcceptedIds.includes(reqA_Accepted), "Offering A should appear in Resident accepted services before deactivation");
        assert(resBeforeAcceptedIds.includes(reqB_Accepted), "Offering B should appear in Resident accepted services before deactivation");

        // 2. Deactivate Offering A
        const deactRes = await fetch(`${baseUrl}/api/provider/service/${spAId}/deactivate`, {
            method: "PATCH",
            headers: { "Content-Type": "application/json", "x-user-id": String(prov1UserId) },
            body: JSON.stringify({ user_id: prov1UserId })
        });
        assert.strictEqual(deactRes.status, 200);
        const deactJson = await deactRes.json();
        assert.strictEqual(deactJson.success, true);
        assert.strictEqual(deactJson.is_active, false);
        assert.strictEqual(deactJson.terminated_subscriptions, 2);
        assert.strictEqual(deactJson.notified_residents, 2);

        // 3. Verify DB state: spA inactive, spB & spC active; reqA_Accepted Ended, reqA_Pending Rejected; reqB & reqC untouched
        const spCheck = await pool.request().query(`
            SELECT provider_id, is_active FROM ServiceProviders WHERE provider_id IN (${spAId}, ${spBId}, ${spCId})
        `);
        const spMap = new Map(spCheck.recordset.map((r) => [r.provider_id, Boolean(r.is_active)]));
        assert.strictEqual(spMap.get(spAId), false, "Offering A must be inactive");
        assert.strictEqual(spMap.get(spBId), true, "Offering B must remain active");
        assert.strictEqual(spMap.get(spCId), true, "Offering C must remain active");

        const srCheck = await pool.request().query(`
            SELECT request_id, status, selected_days FROM ServiceRequests WHERE request_id IN (${reqA_Accepted}, ${reqA_Pending}, ${reqB_Accepted}, ${reqC_Accepted})
        `);
        const srMap = new Map(srCheck.recordset.map((r) => [r.request_id, r]));
        const lcA = JSON.parse(srMap.get(reqA_Accepted).selected_days).subscription_lifecycle;
        assert.strictEqual(lcA.state, "Ended", "Offering A Accepted subscription must be Ended");
        assert.strictEqual(lcA.terminated_by_deactivation, true);
        assert.strictEqual(srMap.get(reqA_Pending).status.toUpperCase(), "REJECTED", "Offering A Pending request must be Rejected");
        assert.strictEqual(srMap.get(reqB_Accepted).status.toUpperCase(), "ACCEPTED", "Offering B subscription must remain Accepted");
        assert.strictEqual(JSON.parse(srMap.get(reqB_Accepted).selected_days).subscription_lifecycle, undefined, "Offering B must not have Ended lifecycle");
        assert.strictEqual(srMap.get(reqC_Accepted).status.toUpperCase(), "ACCEPTED", "Offering C subscription must remain Accepted");

        // 4. Verify Today's Schedule excludes Offering A, keeps Offering B
        const todayAfterRes = await fetch(`${baseUrl}/api/provider-visits/today/${prov1UserId}?date=${todayYmd}`);
        assert.strictEqual(todayAfterRes.status, 200);
        const todayAfterJson = await todayAfterRes.json();
        const todayAfterIds = (todayAfterJson.visits || []).map((v) => v.request_id);
        assert(!todayAfterIds.includes(reqA_Accepted), "Offering A must disappear from Today's Schedule");
        assert(todayAfterIds.includes(reqB_Accepted), "Offering B must stay in Today's Schedule");

        // 5. Verify Weekly Schedule excludes Offering A, keeps Offering B
        const weeklyAfterRes = await fetch(`${baseUrl}/api/provider-visits/weekly/${prov1UserId}`);
        assert.strictEqual(weeklyAfterRes.status, 200);
        const weeklyAfterJson = await weeklyAfterRes.json();
        const weeklyAfterReqIds = [];
        for (const c of weeklyAfterJson.customers || []) {
            for (const s of c.services || []) weeklyAfterReqIds.push(s.request_id);
        }
        assert(!weeklyAfterReqIds.includes(reqA_Accepted), "Offering A must disappear from Weekly Schedule");
        assert(weeklyAfterReqIds.includes(reqB_Accepted), "Offering B must stay in Weekly Schedule");

        // 5b. Verify Resident side excludes Offering A from accepted (cards/schedules), moves to ended, preserves history
        const resAfterRes = await fetch(`${baseUrl}/api/resident/services/${res1Id}`);
        assert.strictEqual(resAfterRes.status, 200);
        const resAfterJson = await resAfterRes.json();
        const resAfterAcceptedIds = (resAfterJson.accepted || []).map((s) => s.request_id);
        assert(!resAfterAcceptedIds.includes(reqA_Accepted), "Offering A must be excluded from Resident accepted services");
        assert(resAfterAcceptedIds.includes(reqB_Accepted), "Offering B must remain in Resident accepted services");

        const endedA = (resAfterJson.ended || []).find((s) => s.request_id === reqA_Accepted);
        assert(endedA, "Offering A must be classified as Ended in Resident services");
        assert.strictEqual(endedA.status, "Ended");
        assert.strictEqual(endedA.is_ended, true);
        assert.strictEqual(endedA.provider_is_active, false);
        assert(
            Array.isArray(endedA.visits) && endedA.visits.some((v) => v.service_date === yesterdayYmd && v.status === "Completed"),
            "Completed historical delivery on Offering A must be preserved for Resident"
        );

        // 6. Verify Historical Completed Delivery is preserved
        const historyRes = await fetch(`${baseUrl}/api/provider-visits/provider/${prov1UserId}?date=${yesterdayYmd}`);
        assert.strictEqual(historyRes.status, 200);
        const historyJson = await historyRes.json();
        const historyVisit = (historyJson.visits || []).find((v) => v.request_id === reqA_Accepted);
        assert(historyVisit, "Yesterday's completed delivery for Offering A must still be preserved in visit history");
        assert.strictEqual(historyVisit.is_completed, true);

        // 7. Verify Resident 1 received exact TerminationApproved notification for discontinued service
        const notifRes = await pool.request()
            .input("uid", sql.Int, res1Id)
            .input("req_id", sql.Int, reqA_Accepted)
            .query(`
                SELECT notification_type, message
                FROM Notifications
                WHERE user_id = @uid AND request_id = @req_id AND notification_type = 'TerminationApproved'
            `);
        assert.strictEqual(notifRes.recordset.length, 1, "Resident 1 must receive exactly 1 discontinuation notification");
        assert.strictEqual(
            notifRes.recordset[0].message,
            "Your provider has discontinued this service. Future deliveries for this service have been stopped."
        );

        // 8. Verify Repeated Deactivation does not send duplicate notifications
        const deactRes2 = await fetch(`${baseUrl}/api/provider/service/${spAId}/deactivate`, {
            method: "PATCH",
            headers: { "Content-Type": "application/json", "x-user-id": String(prov1UserId) },
            body: JSON.stringify({ user_id: prov1UserId })
        });
        assert.strictEqual(deactRes2.status, 200);
        const deactJson2 = await deactRes2.json();
        assert.strictEqual(deactJson2.notified_residents, 0, "Repeated deactivation must not notify residents again");

        const notifRes2 = await pool.request()
            .input("uid", sql.Int, res1Id)
            .input("req_id", sql.Int, reqA_Accepted)
            .query(`
                SELECT COUNT(*) AS cnt
                FROM Notifications
                WHERE user_id = @uid AND request_id = @req_id AND notification_type = 'TerminationApproved'
            `);
        assert.strictEqual(notifRes2.recordset[0].cnt, 1, "Notification count must remain 1 after repeated deactivation");

        // 9. Verify Reactivating Offering A does NOT restart terminated subscriptions or schedules
        const reactRes = await fetch(`${baseUrl}/api/provider/service/${spAId}/reactivate`, {
            method: "PATCH",
            headers: { "Content-Type": "application/json", "x-user-id": String(prov1UserId) },
            body: JSON.stringify({ user_id: prov1UserId })
        });
        assert.strictEqual(reactRes.status, 200);
        const todayReactRes = await fetch(`${baseUrl}/api/provider-visits/today/${prov1UserId}?date=${todayYmd}`);
        const todayReactJson = await todayReactRes.json();
        const todayReactIds = (todayReactJson.visits || []).map((v) => v.request_id);
        assert(!todayReactIds.includes(reqA_Accepted), "Reactivating Offering A must NOT restart previously terminated subscription in Today's Schedule");

        const weeklyReactRes = await fetch(`${baseUrl}/api/provider-visits/weekly/${prov1UserId}`);
        const weeklyReactJson = await weeklyReactRes.json();
        const weeklyReactReqIds = [];
        for (const c of weeklyReactJson.customers || []) {
            for (const s of c.services || []) weeklyReactReqIds.push(s.request_id);
        }
        assert(!weeklyReactReqIds.includes(reqA_Accepted), "Reactivating Offering A must NOT restart previously terminated subscription in Weekly Schedule");

        // 9b. Verify Resident side STILL excludes reqA_Accepted after reactivation
        const resReactRes = await fetch(`${baseUrl}/api/resident/services/${res1Id}`);
        assert.strictEqual(resReactRes.status, 200);
        const resReactJson = await resReactRes.json();
        const resReactAcceptedIds = (resReactJson.accepted || []).map((s) => s.request_id);
        assert(!resReactAcceptedIds.includes(reqA_Accepted), "Reactivating Offering A must NOT restart Resident subscription");

        console.log("ALL 12 SERVICE DEACTIVATION SCHEDULING (PROVIDER + RESIDENT) TESTS PASSED!");
    } finally {
        if (createdReqIds.length > 0) {
            const reqList = createdReqIds.join(",");
            await pool.request().query(`DELETE FROM Notifications WHERE request_id IN (${reqList})`);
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
