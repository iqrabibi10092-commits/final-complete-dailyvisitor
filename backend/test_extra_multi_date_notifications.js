const assert = require("assert");
const express = require("express");
const { sql, poolPromise } = require("./db");
const residentServiceRequestRoutes = require("./routes/resident_service_request");
const providerRequestDecisionRoutes = require("./routes/provider_request_decision");
const notificationRoutes = require("./routes/notifications");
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
    app.use("/api/resident", residentServiceRequestRoutes);
    app.use("/api/resident", providerRequestDecisionRoutes);
    app.use("/api/resident", residentMyServicesRoutes);
    app.use("/api/notifications", notificationRoutes);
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

        const subQ = await pool.request()
            .input("p1", sql.Int, provUserId)
            .query(`
                SELECT TOP 1 Id, name, service_name
                FROM SubService s
                WHERE NOT EXISTS (
                    SELECT 1 FROM ServiceProviders sp WHERE sp.subservice_id = s.Id AND sp.user_id = @p1
                )
                ORDER BY s.Id ASC
            `);
        assert(subQ.recordset.length >= 1, "Need an unused subservice for test provider");
        const subId = subQ.recordset[0].Id;

        const spRes = await pool.request()
            .input("uid", sql.Int, provUserId)
            .input("sid", sql.Int, subId)
            .query(`
                INSERT INTO ServiceProviders (subservice_id, service_radius_km, unit_price, user_id, is_active)
                OUTPUT INSERTED.provider_id
                VALUES (@sid, 5, 160, @uid, 1)
            `);
        const spId = spRes.recordset[0].provider_id;
        createdProviderIds.push(spId);

        const todayYmd = getAppTodayDateString();
        const date1Ymd = addDaysYmd(todayYmd, 1); // e.g. tomorrow
        const date2Ymd = addDaysYmd(todayYmd, 4); // 4 days later
        const date1Day = getDayNameFromYmd(date1Ymd);
        const date2Day = getDayNameFromYmd(date2Ymd);

        // Create parent regular weekly subscription (Saturday & Sunday equivalent)
        const parentRes = await pool.request()
            .input("res_id", sql.Int, resId)
            .input("prov_id", sql.Int, spId)
            .input("sub_id", sql.Int, subId)
            .input("start_date", sql.Date, todayYmd)
            .input("sd", sql.NVarChar(sql.MAX), JSON.stringify({
                request_kind: "Regular",
                service_type: "Regular",
                repeat_type: "Weekly",
                days: [{ day_title: "Saturday", shifts: [{ title: "Morning" }], quantity: "1" }]
            }))
            .query(`
                INSERT INTO ServiceRequests (
                    resident_id, provider_id, sub_service_id, start_date, selected_days,
                    from_time, to_time, status, created_at, service_price, price_unit
                )
                OUTPUT INSERTED.request_id
                VALUES (
                    @res_id, @prov_id, @sub_id, @start_date, @sd,
                    '06:00', '10:00', 'Accepted', SYSUTCDATETIME(), 160, 'Litre'
                )
            `);
        const parentReqId = parentRes.recordset[0].request_id;
        createdReqIds.push(parentReqId);

        // Scenario A: Submit 2 extra dates together
        const createExtraRes = await fetch(`${baseUrl}/api/resident/requests`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(resId) },
            body: JSON.stringify({
                resident_id: resId,
                provider_id: spId,
                provider_user_id: provUserId,
                subservice_id: subId,
                service_type: "One-Time",
                repeat_type: "Weekly",
                request_kind: "Extra",
                parent_request_id: parentReqId,
                extra_details: "Extra Milk for guests",
                selected_dates: [
                    { date: date1Ymd, quantity: 2 },
                    { date: date2Ymd, quantity: 3 }
                ],
                schedule: [{ day_title: date1Day, shifts: ["Morning"], quantity: "2" }],
                price: 160
            })
        });
        const createExtraJson = await createExtraRes.json();
        assert(createExtraRes.status === 200 || createExtraRes.status === 201, `Extra multi-date request creation must succeed (got ${createExtraRes.status}: ${JSON.stringify(createExtraJson)})`);
        const extraReqId = createExtraJson.request_id;
        assert(extraReqId, "extraReqId must be returned");
        createdReqIds.push(extraReqId);

        // Verify Provider receives ONE grouped notification containing both dates as Pending
        const provNotifRes1 = await fetch(`${baseUrl}/api/notifications/${provUserId}?role=PROVIDER`);
        assert.strictEqual(provNotifRes1.status, 200);
        const provNotifs1 = (await provNotifRes1.json()).notifications || [];
        const groupedNotifs = provNotifs1.filter((n) => n.request_id === extraReqId && n.notification_type === "RequestPending");
        assert.strictEqual(groupedNotifs.length, 1, "Provider must receive exactly 1 grouped notification");
        const gn1 = groupedNotifs[0];
        assert.strictEqual(gn1.extra_group_status, "Pending");
        assert.strictEqual(gn1.selected_dates.length, 2);
        assert.strictEqual(gn1.selected_dates[0].status, "Pending");
        assert.strictEqual(gn1.selected_dates[1].status, "Pending");

        // Scenario D: Accept date1 while date2 remains Pending -> Partially Processed
        const accDate1Res = await fetch(`${baseUrl}/api/resident/requests/${extraReqId}/accept`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(provUserId) },
            body: JSON.stringify({ provider_user_id: provUserId, date: date1Ymd })
        });
        assert.strictEqual(accDate1Res.status, 200);
        const accDate1Json = await accDate1Res.json();
        assert.strictEqual(accDate1Json.date_status, "Accepted");
        assert.strictEqual(accDate1Json.group_status, "Partially Processed");

        // Verify grouped notification is now Partially Processed (and still actionable for date2)
        const provNotifRes2 = await fetch(`${baseUrl}/api/notifications/${provUserId}?role=PROVIDER`);
        const gn2 = ((await provNotifRes2.json()).notifications || []).find((n) => n.request_id === extraReqId && n.notification_type === "RequestPending");
        assert.strictEqual(gn2.extra_group_status, "Partially Processed");
        assert.strictEqual(gn2.request_status, "Pending", "Must remain actionable while date2 is Pending");
        assert.strictEqual(gn2.selected_dates.find((d) => d.date === date1Ymd).status, "Accepted");
        assert.strictEqual(gn2.selected_dates.find((d) => d.date === date2Ymd).status, "Pending");

        // Scenario F: Tap Accept on date1 repeatedly -> must return 400 and NOT create duplicate notification
        const dupAccDate1Res = await fetch(`${baseUrl}/api/resident/requests/${extraReqId}/accept`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(provUserId) },
            body: JSON.stringify({ provider_user_id: provUserId, date: date1Ymd })
        });
        assert.strictEqual(dupAccDate1Res.status, 400, "Duplicate acceptance of already-accepted date must be blocked");

        // Scenario E: Reject date2 -> Fully Processed
        const rejDate2Res = await fetch(`${baseUrl}/api/resident/requests/${extraReqId}/reject`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(provUserId) },
            body: JSON.stringify({ provider_user_id: provUserId, date: date2Ymd })
        });
        assert.strictEqual(rejDate2Res.status, 200);
        const rejDate2Json = await rejDate2Res.json();
        assert.strictEqual(rejDate2Json.date_status, "Rejected");
        assert.strictEqual(rejDate2Json.group_status, "Fully Processed");

        const provNotifRes3 = await fetch(`${baseUrl}/api/notifications/${provUserId}?role=PROVIDER`);
        const gn3 = ((await provNotifRes3.json()).notifications || []).find((n) => n.request_id === extraReqId && n.notification_type === "RequestPending");
        assert.strictEqual(gn3.extra_group_status, "Fully Processed");
        assert.strictEqual(gn3.selected_dates.find((d) => d.date === date1Ymd).status, "Accepted");
        assert.strictEqual(gn3.selected_dates.find((d) => d.date === date2Ymd).status, "Rejected");

        // Scenario B: Schedule integration
        // - date1Ymd appears in Provider Today's Schedule (when queried for date1Ymd)
        // - date2Ymd does NOT appear in Provider Today's Schedule (when queried for date2Ymd)
        const provDate1Visits = ((await (await fetch(`${baseUrl}/api/provider-visits/today/${provUserId}?date=${date1Ymd}`)).json()).visits || []);
        assert(provDate1Visits.some((v) => v.request_id === extraReqId), "Accepted date1 must appear in Provider Today's Schedule");

        const provDate2Visits = ((await (await fetch(`${baseUrl}/api/provider-visits/today/${provUserId}?date=${date2Ymd}`)).json()).visits || []);
        assert(!provDate2Visits.some((v) => v.request_id === extraReqId), "Rejected date2 must NOT appear in Provider Today's Schedule");

        // - Provider Weekly Schedule only includes date1's weekday, not date2's weekday (unless same day)
        const provWeeklyJson = await (await fetch(`${baseUrl}/api/provider-visits/weekly/${provUserId}`)).json();
        const extraItems = [];
        for (const c of provWeeklyJson.customers || []) {
            for (const ex of c.extra_items || []) extraItems.push(ex);
        }
        const weeklyExtra = extraItems.find((e) => e.request_id === extraReqId);
        assert(weeklyExtra, "Accepted extra date must appear in Provider Weekly Schedule");
        assert(weeklyExtra.delivery_days.includes(date1Day));
        if (date1Day !== date2Day) {
            assert(!weeklyExtra.delivery_days.includes(date2Day), "Rejected date2 weekday must NOT appear in Provider Weekly Schedule");
        }

        // - Resident Services API only includes date1 in extra_requests.selected_dates
        const resSvcJson = await (await fetch(`${baseUrl}/api/resident/services/${resId}`)).json();
        const parentSvc = (resSvcJson.accepted || []).find((s) => s.request_id === parentReqId);
        assert(parentSvc, "Parent regular subscription must remain Accepted");
        assert.deepStrictEqual(parentSvc.delivery_days, ["Saturday"], "Regular weekly days must remain unchanged");
        const childExtra = (parentSvc.extra_requests || []).find((e) => e.request_id === extraReqId);
        assert(childExtra, "Accepted extra request must attach to parent");
        assert.strictEqual(childExtra.selected_dates.length, 1, "Only accepted date1 must be in scheduled selected_dates");
        assert.strictEqual(childExtra.selected_dates[0].date, date1Ymd);

        // - Monthly Attendance Calendar schedules date1 and NOT date2
        const calDate1Json = await (await fetch(`${baseUrl}/api/attendance/calendar?role=resident&user_id=${resId}&month=${date1Ymd.slice(0, 7)}`)).json();
        assert(((calDate1Json.dates && calDate1Json.dates[date1Ymd]) || []).some((e) => e.request_id === extraReqId), "Calendar must include accepted date1");
        const calDate2Json = await (await fetch(`${baseUrl}/api/attendance/calendar?role=resident&user_id=${resId}&month=${date2Ymd.slice(0, 7)}`)).json();
        assert(!((calDate2Json.dates && calDate2Json.dates[date2Ymd]) || []).some((e) => e.request_id === extraReqId), "Calendar must NOT include rejected date2");

        // Scenario C: Resident receives separate Accepted notification for date1 and Rejected notification for date2
        const resNotifJson = await (await fetch(`${baseUrl}/api/notifications/${resId}?role=RESIDENT`)).json();
        const resNotifs = (resNotifJson.notifications || []).filter((n) => n.request_id === extraReqId);
        const accNotif = resNotifs.find((n) => n.notification_type === "RequestAccepted" && n.service_date === date1Ymd);
        const rejNotif = resNotifs.find((n) => n.notification_type === "RequestRejected" && n.service_date === date2Ymd);
        assert(accNotif, "Resident must receive RequestAccepted notification for date1");
        assert(rejNotif, "Resident must receive RequestRejected notification for date2");

        console.log("ALL MULTI-DATE EXTRA SERVICE TESTS PASSED!");
    } finally {
        if (createdReqIds.length > 0) {
            const reqList = createdReqIds.join(",");
            await pool.request().query(`DELETE FROM Notifications WHERE request_id IN (${reqList})`);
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
