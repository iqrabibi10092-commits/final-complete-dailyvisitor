const assert = require("assert");
const express = require("express");
const { sql, poolPromise } = require("./db");
const ratingsRoutes = require("./routes/ratings");
const { ensureAttendanceSchema, markProviderCompleted, confirmResidentDelivery } = require("./utils/attendance_service");
const { ensureRatingsSchema } = require("./utils/ratings_service");

async function runTests() {
    const pool = await poolPromise;
    await ensureAttendanceSchema(pool);
    await ensureRatingsSchema(pool);

    const app = express();
    app.use(express.json());
    app.use("/api/ratings", ratingsRoutes);

    const server = await new Promise((resolve) => {
        const s = app.listen(0, "127.0.0.1", () => resolve(s));
    });
    const baseUrl = `http://127.0.0.1:${server.address().port}`;

    let resUserId, provUserId, otherUserId, spId, subId;
    const createdReqIds = [];

    try {
        const uRes = await pool.request().query(
            "SELECT TOP 1 user_id FROM Users WHERE UPPER(role) = 'RESIDENT' ORDER BY user_id ASC"
        );
        const uOther = await pool.request().query(
            "SELECT TOP 1 user_id FROM Users WHERE UPPER(role) = 'RESIDENT' ORDER BY user_id DESC"
        );
        const spRes = await pool.request().query(
            "SELECT TOP 1 provider_id, user_id, subservice_id FROM ServiceProviders WHERE is_active = 1"
        );

        resUserId = uRes.recordset[0].user_id;
        otherUserId = uOther.recordset[0].user_id;
        spId = spRes.recordset[0].provider_id;
        provUserId = spRes.recordset[0].user_id;
        subId = spRes.recordset[0].subservice_id;

        if (otherUserId === resUserId) {
            otherUserId = provUserId;
        }

        // Create temporary active ServiceRequest
        const srIns = await pool.request()
            .input("res_id", sql.Int, resUserId)
            .input("prov_id", sql.Int, spId)
            .input("sub_id", sql.Int, subId)
            .query(`
                INSERT INTO ServiceRequests (
                    resident_id, provider_id, sub_service_id, start_date, selected_days,
                    from_time, to_time, status, created_at, service_price, price_unit
                )
                OUTPUT INSERTED.request_id
                VALUES (
                    @res_id, @prov_id, @sub_id, '2026-12-01',
                    '{"request_kind":"Regular","days":[{"day_title":"Monday","shifts":[{"title":"Morning"}],"quantity":"1"}]}',
                    '07:00', '09:00', 'Accepted', SYSUTCDATETIME(), 200, 'Litre'
                )
            `);
        const reqId = srIns.recordset[0].request_id;
        createdReqIds.push(reqId);

        // 1. Create Awaiting Resident (incomplete) attendance -> rating must be blocked
        const incompleteRes = await markProviderCompleted(pool, {
            requestId: reqId,
            deliveryDate: "2026-12-01",
            providerUserId: provUserId,
        });
        assert.strictEqual(incompleteRes.ok, true);
        const incompleteAttId = incompleteRes.attendance.attendance_id;

        const blockIncomplete = await fetch(`${baseUrl}/api/ratings`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(resUserId) },
            body: JSON.stringify({ attendance_id: incompleteAttId, stars: 5 }),
        });
        assert.strictEqual(blockIncomplete.status, 400, "Incomplete (Awaiting Resident) delivery must block rating");

        // 2. Create Disputed attendance -> rating must be blocked
        await markProviderCompleted(pool, {
            requestId: reqId,
            deliveryDate: "2026-12-02",
            providerUserId: provUserId,
        });
        const dispConfirm = await confirmResidentDelivery(pool, {
            requestId: reqId,
            deliveryDate: "2026-12-02",
            residentUserId: resUserId,
            delivered: false,
            reason: "Not delivered",
        });
        const disputedAttId = dispConfirm.attendance.attendance_id;

        const blockDisputed = await fetch(`${baseUrl}/api/ratings`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(provUserId) },
            body: JSON.stringify({ attendance_id: disputedAttId, stars: 2 }),
        });
        assert.strictEqual(blockDisputed.status, 400, "Disputed delivery must block rating");

        // 3. Confirm 2026-12-01 delivery -> both Resident and Provider can rate
        const confirmed = await confirmResidentDelivery(pool, {
            requestId: reqId,
            deliveryDate: "2026-12-01",
            residentUserId: resUserId,
            delivered: true,
        });
        assert.strictEqual(confirmed.ok, true);
        const attId = confirmed.attendance.attendance_id;

        // Resident submits 4 stars WITHOUT comment
        const resRateResp = await fetch(`${baseUrl}/api/ratings`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(resUserId) },
            body: JSON.stringify({ attendance_id: attId, stars: 4 }),
        });
        const resRateJson = await resRateResp.json();
        assert.strictEqual(resRateResp.status, 201);
        assert.strictEqual(resRateJson.rating.stars, 4);
        assert.strictEqual(resRateJson.rating.comment, null);
        const resRatingId = resRateJson.rating.rating_id;

        // Duplicate rating blocked (409)
        const dupResp = await fetch(`${baseUrl}/api/ratings`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(resUserId) },
            body: JSON.stringify({ attendance_id: attId, stars: 5 }),
        });
        assert.strictEqual(dupResp.status, 409, "Duplicate rating must return 409");

        // Provider submits 5 stars WITH comment
        const provRateResp = await fetch(`${baseUrl}/api/ratings`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": String(provUserId) },
            body: JSON.stringify({ attendance_id: attId, stars: 5, comment: "Polite and prompt" }),
        });
        const provRateJson = await provRateResp.json();
        assert.strictEqual(provRateResp.status, 201);
        assert.strictEqual(provRateJson.rating.stars, 5);
        const provRatingId = provRateJson.rating.rating_id;

        // Unauthorized user cannot submit or edit
        if (otherUserId !== resUserId && otherUserId !== provUserId) {
            const unauthSub = await fetch(`${baseUrl}/api/ratings`, {
                method: "POST",
                headers: { "Content-Type": "application/json", "x-user-id": String(otherUserId) },
                body: JSON.stringify({ attendance_id: attId, stars: 1 }),
            });
            assert.strictEqual(unauthSub.status, 403);
        }
        const unauthEdit = await fetch(`${baseUrl}/api/ratings/${resRatingId}`, {
            method: "PUT",
            headers: { "Content-Type": "application/json", "x-user-id": String(provUserId) },
            body: JSON.stringify({ stars: 1 }),
        });
        assert.strictEqual(unauthEdit.status, 403, "Provider cannot edit Resident rating");

        // Resident edits rating 4 -> 5 with comment
        const editResResp = await fetch(`${baseUrl}/api/ratings/${resRatingId}`, {
            method: "PUT",
            headers: { "Content-Type": "application/json", "x-user-id": String(resUserId) },
            body: JSON.stringify({ stars: 5, comment: "Fresh milk on time" }),
        });
        const editResJson = await editResResp.json();
        assert.strictEqual(editResResp.status, 200);
        assert.strictEqual(editResJson.rating.stars, 5);
        assert.strictEqual(editResJson.rating.comment, "Fresh milk on time");

        // Provider edits rating 5 -> 3
        const editProvResp = await fetch(`${baseUrl}/api/ratings/${provRatingId}`, {
            method: "PUT",
            headers: { "Content-Type": "application/json", "x-user-id": String(provUserId) },
            body: JSON.stringify({ stars: 3, comment: "Updated feedback" }),
        });
        assert.strictEqual(editProvResp.status, 200);

        // Insert Approved discontinuation feedback for Provider -> must appear separately and NOT affect star average
        await pool.request()
            .input("req_id", sql.Int, reqId)
            .input("init_id", sql.Int, resUserId)
            .input("rec_id", sql.Int, provUserId)
            .query(`
                INSERT INTO SubscriptionTerminationRequests (
                    request_id, initiator_user_id, initiator_role,
                    recipient_user_id, recipient_role, reason, comment,
                    status, paused_from_date, created_at, responded_at, responded_by_user_id
                )
                VALUES (
                    @req_id, @init_id, 'RESIDENT',
                    @rec_id, 'PROVIDER', 'Moving to another sector', 'Good service overall',
                    'Approved', '2026-12-03', SYSUTCDATETIME(), SYSUTCDATETIME(), @rec_id
                )
            `);

        const repResp = await fetch(`${baseUrl}/api/ratings/user/${provUserId}`);
        const repJson = await repResp.json();
        assert.strictEqual(repResp.status, 200);
        assert.ok(repJson.reputation.total_ratings >= 1);
        assert.ok(repJson.discontinuation_feedback.some((d) => d.request_id === reqId && d.comment === "Good service overall"));
        assert.ok(
            repJson.reviews.some((r) => r.rating_id === resRatingId && r.stars === 5),
            "Edited star rating must be reflected in reviews"
        );

        console.log("ALL TWO-WAY RATING BACKEND TESTS PASSED!");
    } finally {
        for (const rid of createdReqIds) {
            await pool.request().input("rid", sql.Int, rid).query("DELETE FROM DeliveryRatings WHERE request_id = @rid");
            await pool.request().input("rid", sql.Int, rid).query("DELETE FROM SubscriptionTerminationRequests WHERE request_id = @rid");
            await pool.request().input("rid", sql.Int, rid).query("DELETE FROM Notifications WHERE request_id = @rid");
            await pool.request().input("rid", sql.Int, rid).query("DELETE FROM Payments WHERE request_id = @rid");
            await pool.request().input("rid", sql.Int, rid).query("DELETE FROM DeliveryAttendances WHERE request_id = @rid");
            await pool.request().input("rid", sql.Int, rid).query("DELETE FROM ServiceRequests WHERE request_id = @rid");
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
