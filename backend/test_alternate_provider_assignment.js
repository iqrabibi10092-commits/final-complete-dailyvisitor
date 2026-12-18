const assert = require("assert");
const express = require("express");
const { sql, poolPromise } = require("./db");
const friendsRoutes = require("./routes/friends");
const providerVisitsRoutes = require("./routes/provider_visits");
const residentMyServicesRoutes = require("./routes/resident_my_services");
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
    app.use("/api/friends", friendsRoutes);
    app.use("/api/provider-visits", providerVisitsRoutes);
    app.use("/api/resident", residentMyServicesRoutes);
    app.use("/api/attendance", attendanceRoutes);

    const server = await new Promise((resolve) => {
        const s = app.listen(0, "127.0.0.1", () => resolve(s));
    });
    const baseUrl = `http://127.0.0.1:${server.address().port}`;

    const createdProviderIds = [];
    const createdReqIds = [];
    const createdFriendReqIds = [];

    try {
        const residentsRes = await pool.request().query(`
            SELECT TOP 2 user_id, user_name
            FROM Users
            WHERE UPPER(role) = 'RESIDENT'
            ORDER BY user_id ASC
        `);
        assert(residentsRes.recordset.length >= 2, "Need at least 2 residents in DB");
        const resAId = residentsRes.recordset[0].user_id;
        const resBId = residentsRes.recordset[1].user_id;

        const providersRes = await pool.request().query(`
            SELECT TOP 2 user_id, user_name
            FROM Users
            WHERE UPPER(role) = 'PROVIDER'
            ORDER BY user_id ASC
        `);
        assert(providersRes.recordset.length >= 2, "Need at least 2 providers in DB");
        const provPUserId = providersRes.recordset[0].user_id;
        const provBUserId = providersRes.recordset[1].user_id;
        const provBName = providersRes.recordset[1].user_name;

        const subsRes = await pool.request()
            .input("p1", sql.Int, provPUserId)
            .query(`
                SELECT TOP 2 Id
                FROM SubService s
                WHERE NOT EXISTS (
                    SELECT 1 FROM ServiceProviders sp
                    WHERE sp.subservice_id = s.Id AND sp.user_id = @p1
                )
                ORDER BY s.Id ASC
            `);
        assert(subsRes.recordset.length >= 2, "Need at least 2 unused subservices for test provider");
        const subMilkId = subsRes.recordset[0].Id;
        const subOtherId = subsRes.recordset[1].Id;

        const todayYmd = getAppTodayDateString();
        const tomorrowYmd = addDaysYmd(todayYmd, 1);
        const todayDayName = getDayNameFromYmd(todayYmd);
        const tomorrowDayName = getDayNameFromYmd(tomorrowYmd);
        const monthStr = todayYmd.slice(0, 7);

        const spMilkRes = await pool.request()
            .input("uid", sql.Int, provPUserId)
            .input("sid", sql.Int, subMilkId)
            .query(`
                INSERT INTO ServiceProviders (subservice_id, service_radius_km, unit_price, user_id, is_active)
                OUTPUT INSERTED.provider_id
                VALUES (@sid, 5, 180, @uid, 1)
            `);
        const spMilkId = spMilkRes.recordset[0].provider_id;
        createdProviderIds.push(spMilkId);

        const spOtherRes = await pool.request()
            .input("uid", sql.Int, provPUserId)
            .input("sid", sql.Int, subOtherId)
            .query(`
                INSERT INTO ServiceProviders (subservice_id, service_radius_km, unit_price, user_id, is_active)
                OUTPUT INSERTED.provider_id
                VALUES (@sid, 5, 100, @uid, 1)
            `);
        const spOtherId = spOtherRes.recordset[0].provider_id;
        createdProviderIds.push(spOtherId);

        const sdJson = JSON.stringify({
            request_kind: "Regular",
            days: [
                { day_title: todayDayName, shifts: [{ title: "Morning" }], quantity: "2" },
                { day_title: tomorrowDayName, shifts: [{ title: "Morning" }], quantity: "2" }
            ]
        });

        const insReq = async (spId, subId) => {
            const r = await pool.request()
                .input("res_id", sql.Int, resAId)
                .input("prov_id", sql.Int, spId)
                .input("sub_id", sql.Int, subId)
                .input("start_date", sql.Date, todayYmd)
                .input("sd", sql.NVarChar(sql.MAX), sdJson)
                .query(`
                    INSERT INTO ServiceRequests (
                        resident_id, provider_id, sub_service_id, start_date, selected_days,
                        from_time, to_time, status, created_at, service_price, price_unit
                    )
                    OUTPUT INSERTED.request_id
                    VALUES (
                        @res_id, @prov_id, @sub_id, @start_date, @sd,
                        '06:00', '10:00', 'Accepted', SYSUTCDATETIME(), 180, 'Litre'
                    )
                `);
            const reqId = r.recordset[0].request_id;
            createdReqIds.push(reqId);
            return reqId;
        };

        const reqMilkId = await insReq(spMilkId, subMilkId);
        const reqOtherId = await insReq(spOtherId, subOtherId);

        const ensureFriend = async (u1, u2) => {
            const existing = await pool.request()
                .input("u1", sql.Int, u1)
                .input("u2", sql.Int, u2)
                .query(`
                    SELECT TOP 1 friend_request_id FROM ResidentFriendRequests
                    WHERE ((requester_user_id = @u1 AND recipient_user_id = @u2)
                        OR (requester_user_id = @u2 AND recipient_user_id = @u1))
                      AND status = 'Accepted'
                `);
            if (existing.recordset.length === 0) {
                const ins = await pool.request()
                    .input("u1", sql.Int, u1)
                    .input("u2", sql.Int, u2)
                    .query(`
                        INSERT INTO ResidentFriendRequests (requester_user_id, recipient_user_id, status, created_at)
                        OUTPUT INSERTED.friend_request_id
                        VALUES (@u1, @u2, 'Accepted', SYSDATETIME())
                    `);
                createdFriendReqIds.push(ins.recordset[0].friend_request_id);
            }
        };
        await ensureFriend(resAId, provBUserId);
        await ensureFriend(resAId, resBId);

        // ============================================================
        // CASE 1: Resident A shares today's Milk delivery with Alternate Provider B
        // ============================================================
        const shareRes = await fetch(`${baseUrl}/api/friends/share-service`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(resAId) },
            body: JSON.stringify({
                user_id: resAId,
                service_request_id: reqMilkId,
                friend_user_id: provBUserId,
                service_date: todayYmd,
                shift_title: "Morning"
            })
        });
        assert(shareRes.status === 200 || shareRes.status === 201, "Share service with Alternate Provider B must succeed");
        const shareJson = await shareRes.json();
        const arrangementId = shareJson.arrangement_id;
        assert(arrangementId, "arrangement_id must be returned");

        // 1b. Immediately after sharing (before accept), Original Resident A still has reqMilkId in accepted with Shared – Awaiting Acceptance
        // AND GET /api/friends/shared-services returns it with status "Shared / Assigned"
        const sharedResPending = await fetch(`${baseUrl}/api/friends/shared-services?user_id=${resAId}&role=RESIDENT`, {
            headers: { "x-user-id": String(resAId) }
        });
        assert.strictEqual(sharedResPending.status, 200);
        const sharedJsonPending = await sharedResPending.json();
        const sharedRecPending = (sharedJsonPending.shared_services || []).find((r) => r.request_id === reqMilkId && r.service_date === todayYmd);
        assert(sharedRecPending, "Shared service must appear in GET /api/friends/shared-services for Original Resident A");
        assert.strictEqual(sharedRecPending.status, "Shared / Assigned");

        // Authorization check: another resident (resBId) must NOT see Resident A's shared service
        const unauthSharedRes = await fetch(`${baseUrl}/api/friends/shared-services?user_id=${resBId}&role=RESIDENT`, {
            headers: { "x-user-id": String(resBId) }
        });
        assert.strictEqual(unauthSharedRes.status, 200);
        const unauthSharedJson = await unauthSharedRes.json();
        assert(!(unauthSharedJson.shared_services || []).some((r) => r.request_id === reqMilkId), "Other resident must not see Resident A's shared service");

        const resSharedPendingRes = await fetch(`${baseUrl}/api/resident/services/${resAId}`);
        assert.strictEqual(resSharedPendingRes.status, 200);
        const resSharedPendingJson = await resSharedPendingRes.json();
        const milkPending = (resSharedPendingJson.accepted || []).find((s) => s.request_id === reqMilkId);
        assert(milkPending, "Original Resident A's service must remain in accepted after sharing");
        assert.strictEqual(
            milkPending.alternate_delivery_statuses?.[todayYmd]?.label,
            "Shared – Awaiting Acceptance"
        );

        // Alternate Provider B accepts
        const acceptRes = await fetch(`${baseUrl}/api/friends/respond-service`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(provBUserId) },
            body: JSON.stringify({
                user_id: provBUserId,
                arrangement_id: arrangementId,
                action: "accept"
            })
        });
        assert.strictEqual(acceptRes.status, 200, "Alternate Provider B accept must succeed");

        // 2. Original Resident A's service remains Accepted, and alternate_delivery_statuses[todayYmd] shows Accepted by Alternate Provider
        const resServicesRes = await fetch(`${baseUrl}/api/resident/services/${resAId}`);
        assert.strictEqual(resServicesRes.status, 200);
        const resServicesJson = await resServicesRes.json();
        const milkService = (resServicesJson.accepted || []).find((s) => s.request_id === reqMilkId);
        assert(milkService, "Original Resident A's subscription must remain Accepted");
        assert.strictEqual(
            milkService.alternate_delivery_statuses?.[todayYmd]?.label,
            "Accepted by Alternate Provider",
            "Resident dashboard API must show Accepted by Alternate Provider"
        );
        assert.strictEqual(
            milkService.alternate_delivery_statuses?.[tomorrowYmd],
            undefined,
            "Other delivery dates (tomorrowYmd) must remain unaffected"
        );
        const otherService = (resServicesJson.accepted || []).find((s) => s.request_id === reqOtherId);
        assert(otherService, "Other service must remain active and unaffected");
        assert.strictEqual((otherService.shared_away_dates || []).length, 0);

        // 3. Alternate Provider B sees it in Today's Schedule; Original Provider P does NOT
        const provBTodayRes = await fetch(`${baseUrl}/api/provider-visits/today/${provBUserId}?date=${todayYmd}`);
        assert.strictEqual(provBTodayRes.status, 200);
        const provBTodayJson = await provBTodayRes.json();
        assert(
            (provBTodayJson.visits || []).some((v) => v.request_id === reqMilkId),
            "Alternate Provider B must see assigned delivery in Today's Schedule"
        );

        const provPTodayRes = await fetch(`${baseUrl}/api/provider-visits/today/${provPUserId}?date=${todayYmd}`);
        assert.strictEqual(provPTodayRes.status, 200);
        const provPTodayJson = await provPTodayRes.json();
        assert(
            !(provPTodayJson.visits || []).some((v) => v.request_id === reqMilkId),
            "Original Provider P must NOT see the delivery assigned to Alternate Provider B on todayYmd"
        );
        assert(
            (provPTodayJson.visits || []).some((v) => v.request_id === reqOtherId),
            "Original Provider P must still see unrelated service on todayYmd"
        );

        // 4. Alternate Provider B starts, arrives, and sends message -> Original Resident A must NOT get operational notifications
        const startRes = await fetch(`${baseUrl}/api/provider-visits/requests/${reqMilkId}/dates/${todayYmd}/status`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(provBUserId) },
            body: JSON.stringify({ provider_user_id: provBUserId, status: "In Progress" })
        });
        assert.strictEqual(startRes.status, 200, "Alternate Provider B must be able to start delivery");

        const arriveRes = await fetch(`${baseUrl}/api/provider-visits/requests/${reqMilkId}/dates/${todayYmd}/arrive`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(provBUserId) },
            body: JSON.stringify({ provider_user_id: provBUserId })
        });
        assert.strictEqual(arriveRes.status, 200, "Alternate Provider B must be able to mark Arrived");

        // 4b. Alternate Provider B marks delivery Received -> Resident dashboard shows Received by Alternate Provider & receives 1 notification
        const receivedRes = await fetch(`${baseUrl}/api/friends/arrangement/${arrangementId}/received`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(provBUserId) },
            body: JSON.stringify({ user_id: provBUserId })
        });
        assert.strictEqual(receivedRes.status, 200, "Alternate Provider B must be able to mark delivery Received");

        // Duplicate call must not create duplicate notification
        const receivedResDup = await fetch(`${baseUrl}/api/friends/arrangement/${arrangementId}/received`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(provBUserId) },
            body: JSON.stringify({ user_id: provBUserId })
        });
        assert.strictEqual(receivedResDup.status, 200);

        const recNotifs = await pool.request()
            .input("uid", sql.Int, resAId)
            .input("req_id", sql.Int, reqMilkId)
            .input("sdate", sql.Date, todayYmd)
            .query(`
                SELECT message FROM Notifications
                WHERE user_id = @uid AND request_id = @req_id AND service_date = @sdate
                  AND message = 'Your Alternate Provider has received your service delivery.'
            `);
        assert.strictEqual(recNotifs.recordset.length, 1, "Original Resident A must receive exactly 1 Received notification");

        const resReceivedRes = await fetch(`${baseUrl}/api/resident/services/${resAId}`);
        const resReceivedJson = await resReceivedRes.json();
        const milkReceived = (resReceivedJson.accepted || []).find((s) => s.request_id === reqMilkId);
        assert.strictEqual(
            milkReceived.alternate_delivery_statuses?.[todayYmd]?.label,
            "Received by Alternate Provider"
        );

        // 5. Alternate Provider B completes the delivery via /provider-visits/.../status (Dashboard/My Visits path)
        const completeRes = await fetch(`${baseUrl}/api/provider-visits/requests/${reqMilkId}/dates/${todayYmd}/status`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(provBUserId) },
            body: JSON.stringify({
                provider_user_id: provBUserId,
                status: "Completed"
            })
        });
        assert.strictEqual(completeRes.status, 200, "Alternate Provider B must be able to complete delivery");

        // 5a. Resident dashboard API immediately shows Completed for todayYmd
        // AND GET /api/friends/shared-services updates status to "Delivered"
        const sharedResDelivered = await fetch(`${baseUrl}/api/friends/shared-services?user_id=${resAId}&role=RESIDENT`, {
            headers: { "x-user-id": String(resAId) }
        });
        assert.strictEqual(sharedResDelivered.status, 200);
        const sharedJsonDelivered = await sharedResDelivered.json();
        const sharedRecDelivered = (sharedJsonDelivered.shared_services || []).find((r) => r.request_id === reqMilkId && r.service_date === todayYmd);
        assert(sharedRecDelivered, "Delivered shared service must remain visible in historical shared_services");
        assert.strictEqual(sharedRecDelivered.status, "Delivered");
        assert.strictEqual(sharedRecDelivered.alternative_provider_name, provBName);

        const resCompletedRes = await fetch(`${baseUrl}/api/resident/services/${resAId}`);
        const resCompletedJson = await resCompletedRes.json();
        const milkCompleted = (resCompletedJson.accepted || []).find((s) => s.request_id === reqMilkId);
        assert.strictEqual(
            milkCompleted.alternate_delivery_statuses?.[todayYmd]?.label,
            "Completed"
        );

        // 5b. Verify Dashboard API refresh shows active_visits_count === 0 and visit marked Completed
        const provBAfterRes = await fetch(`${baseUrl}/api/provider-visits/today/${provBUserId}?date=${todayYmd}`);
        assert.strictEqual(provBAfterRes.status, 200);
        const provBAfterJson = await provBAfterRes.json();
        assert.strictEqual(provBAfterJson.active_visits_count, 0, "Alternate Provider B active_visits_count must drop to 0 after completion");
        const completedVisitB = (provBAfterJson.visits || []).find((v) => v.request_id === reqMilkId);
        assert(completedVisitB, "Completed visit must still be present in history/visits payload");
        assert.strictEqual(completedVisitB.is_completed, true, "Visit must be marked is_completed=true");
        assert.strictEqual(completedVisitB.status, "Completed", "Visit status must be Completed");

        const origNotifs = await pool.request()
            .input("uid", sql.Int, resAId)
            .input("req_id", sql.Int, reqMilkId)
            .input("sdate", sql.Date, todayYmd)
            .query(`
                SELECT notification_type
                FROM Notifications
                WHERE user_id = @uid
                  AND request_id = @req_id
                  AND service_date = @sdate
                  AND notification_type IN ('ServiceStarted', 'ResidentMessage')
            `);
        assert.strictEqual(
            origNotifs.recordset.length,
            0,
            "Original Resident A must NOT receive operational transit/message notifications for shared-away date"
        );

        // 6. Original Resident A's Calendar shows completed delivery & identifies Alternate Provider B
        const calRes = await fetch(`${baseUrl}/api/attendance/calendar?role=resident&user_id=${resAId}&month=${monthStr}`);
        assert.strictEqual(calRes.status, 200);
        const calJson = await calRes.json();
        const calEntriesToday = (calJson.dates && calJson.dates[todayYmd]) || [];
        const milkCalEntry = calEntriesToday.find((e) => e.request_id === reqMilkId);
        assert(milkCalEntry, "Completed delivery must appear on Original Resident A's calendar for todayYmd");
        assert.strictEqual(milkCalEntry.is_alternative_handled, true, "Calendar must flag delivery as handled by Alternate");
        assert.strictEqual(milkCalEntry.handled_by_user_id, provBUserId, "Calendar must identify Alternate Provider B user_id");
        assert.strictEqual(milkCalEntry.handled_by_name, provBName, "Calendar must identify Alternate Provider B name");

        // ============================================================
        // CASE 2: Resident A shares tomorrow's delivery with Friend/Resident B -> messages & notifications go to B, not A
        // ============================================================
        const shareFriendRes = await fetch(`${baseUrl}/api/friends/share-service`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(resAId) },
            body: JSON.stringify({
                user_id: resAId,
                service_request_id: reqMilkId,
                friend_user_id: resBId,
                service_date: tomorrowYmd,
                selected_days: [tomorrowDayName],
                shift_title: "Morning",
                delivery_address: "Friend B House 42"
            })
        });
        assert(shareFriendRes.status === 200 || shareFriendRes.status === 201, "Share service with Friend B must succeed");
        const shareFriendJson = await shareFriendRes.json();

        const acceptFriendRes = await fetch(`${baseUrl}/api/friends/respond-service`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(resBId) },
            body: JSON.stringify({
                user_id: resBId,
                arrangement_id: shareFriendJson.arrangement_id,
                action: "accept"
            })
        });
        assert.strictEqual(acceptFriendRes.status, 200);

        // Provider P sends a message for tomorrowYmd -> receiver must be Friend B, NOT Original Resident A
        const msgRes = await fetch(`${baseUrl}/api/provider-visits/requests/${reqMilkId}/dates/${tomorrowYmd}/messages`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(provPUserId) },
            body: JSON.stringify({ sender_id: provPUserId, message: "Arriving at your gate in 5 mins" })
        });
        assert.strictEqual(msgRes.status, 200, "Provider message for shared delivery must succeed");

        const vmRow = await pool.request()
            .input("req_id", sql.Int, reqMilkId)
            .input("sdate", sql.Date, tomorrowYmd)
            .query(`
                SELECT receiver_id FROM VisitMessages
                WHERE request_id = @req_id AND service_date = @sdate
            `);
        assert.strictEqual(vmRow.recordset[0].receiver_id, resBId, "Message must be routed to Alternate B, not Original Resident A");

        const bNotifs = await pool.request()
            .input("uid", sql.Int, resBId)
            .input("req_id", sql.Int, reqMilkId)
            .input("sdate", sql.Date, tomorrowYmd)
            .query(`
                SELECT notification_type FROM Notifications
                WHERE user_id = @uid AND request_id = @req_id AND service_date = @sdate AND notification_type = 'ResidentMessage'
            `);
        assert.strictEqual(bNotifs.recordset.length, 1, "Alternate B must receive the message notification");

        const aTomorrowNotifs = await pool.request()
            .input("uid", sql.Int, resAId)
            .input("req_id", sql.Int, reqMilkId)
            .input("sdate", sql.Date, tomorrowYmd)
            .query(`
                SELECT notification_type FROM Notifications
                WHERE user_id = @uid AND request_id = @req_id AND service_date = @sdate AND notification_type = 'ResidentMessage'
            `);
        assert.strictEqual(aTomorrowNotifs.recordset.length, 0, "Original Resident A must NOT receive operational message notification");

        console.log("ALL ALTERNATE PROVIDER ASSIGNMENT & ROUTING TESTS PASSED!");
    } finally {
        if (createdReqIds.length > 0) {
            const reqList = createdReqIds.join(",");
            await pool.request().query(`DELETE FROM VisitMessages WHERE request_id IN (${reqList})`);
            await pool.request().query(`DELETE FROM Notifications WHERE request_id IN (${reqList})`);
            await pool.request().query(`DELETE FROM DeliveryAttendances WHERE request_id IN (${reqList})`);
            await pool.request().query(`DELETE FROM ResidentNeighbourArrangements WHERE service_request_id IN (${reqList})`);
            await pool.request().query(`DELETE FROM ServiceRequests WHERE request_id IN (${reqList})`);
        }
        if (createdProviderIds.length > 0) {
            const spList = createdProviderIds.join(",");
            await pool.request().query(`DELETE FROM ServiceProviders WHERE provider_id IN (${spList})`);
        }
        if (createdFriendReqIds.length > 0) {
            const frList = createdFriendReqIds.join(",");
            await pool.request().query(`DELETE FROM ResidentFriendRequests WHERE friend_request_id IN (${frList})`);
        }
        await new Promise((resolve) => server.close(resolve));
        await pool.close();
    }
}

runTests().catch((err) => {
    console.error("TEST FAILED:", err);
    process.exit(1);
});
