const express = require("express");
const { sql, poolPromise } = require("../db");
const {
    normalizeExtraDates,
    computeExtraGroupSummary,
    getDayNameFromYmd,
    formatReadableExtraDate,
} = require("../utils/extra_dates_helper");

const router = express.Router();

async function processExtraDateDecision({ pool, requestId, providerUserId, requestRecord, targetDate, decision }) {
    const cleanTargetDate = String(targetDate || "").trim().slice(0, 10);
    const transaction = new sql.Transaction(pool);
    try {
        await transaction.begin();

        const srRes = await new sql.Request(transaction)
            .input("req_id", sql.Int, requestId)
            .query(`
                SELECT request_id, resident_id, status, selected_days
                FROM ServiceRequests WITH (UPDLOCK, HOLDLOCK)
                WHERE request_id = @req_id
            `);

        if (srRes.recordset.length === 0) {
            await transaction.rollback();
            return { statusCode: 404, body: { success: false, message: "Service request not found." } };
        }

        const sr = srRes.recordset[0];
        let parsed = {};
        try {
            if (sr.selected_days && sr.selected_days.startsWith("{")) {
                parsed = JSON.parse(sr.selected_days);
            }
        } catch (_) {
            parsed = {};
        }

        const normalizedDates = normalizeExtraDates(parsed.selected_dates, sr.status || "Pending");
        const targetIdx = normalizedDates.findIndex((d) => d.date === cleanTargetDate);
        if (targetIdx === -1) {
            await transaction.rollback();
            return {
                statusCode: 404,
                body: { success: false, message: `Requested date ${cleanTargetDate} was not found in this extra service request.` }
            };
        }

        const currentDateStatus = normalizedDates[targetIdx].status;
        if (currentDateStatus !== "Pending") {
            await transaction.rollback();
            return {
                statusCode: 400,
                body: {
                    success: false,
                    message: `Requested date ${cleanTargetDate} has already been ${currentDateStatus.toLowerCase()}.`
                }
            };
        }

        const nowIso = new Date().toISOString();
        normalizedDates[targetIdx] = {
            ...normalizedDates[targetIdx],
            status: decision,
            responded_at: nowIso,
            responded_by_user_id: providerUserId,
        };
        parsed.selected_dates = normalizedDates;

        const summary = computeExtraGroupSummary(normalizedDates);

        await new sql.Request(transaction)
            .input("req_id", sql.Int, requestId)
            .input("sd", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
            .input("status", sql.NVarChar(20), summary.parent_sql_status)
            .query(`
                UPDATE ServiceRequests
                SET selected_days = @sd,
                    status = @status
                WHERE request_id = @req_id
            `);

        const dayName = normalizedDates[targetIdx].day_name || getDayNameFromYmd(cleanTargetDate);
        const readableDate = formatReadableExtraDate(cleanTargetDate);
        const subName = requestRecord.subservice_name || "service";
        const isAccepted = decision === "Accepted";

        const notifType = isAccepted ? "RequestAccepted" : "RequestRejected";
        const notifTitle = isAccepted ? "Extra Service Accepted" : "Extra Service Rejected";
        const notifMsg = isAccepted
            ? `Your extra ${subName} request for ${dayName}, ${readableDate} has been accepted and added to your schedule.`
            : `Your extra ${subName} request for ${dayName}, ${readableDate} has been rejected.`;

        await new sql.Request(transaction)
            .input("user_id", sql.Int, sr.resident_id)
            .input("request_id", sql.Int, requestId)
            .input("service_date", sql.Date, cleanTargetDate)
            .input("notification_type", sql.NVarChar(30), notifType)
            .input("title", sql.NVarChar(100), notifTitle)
            .input("message", sql.NVarChar(500), notifMsg)
            .input("sender_user_id", sql.Int, providerUserId)
            .query(`
                IF NOT EXISTS (
                    SELECT 1 FROM Notifications
                    WHERE user_id = @user_id
                      AND request_id = @request_id
                      AND service_date = @service_date
                      AND notification_type = @notification_type
                )
                BEGIN
                    INSERT INTO Notifications (
                        user_id, request_id, notification_type, title, message,
                        is_read, created_at, service_date, sender_user_id
                    )
                    VALUES (
                        @user_id, @request_id, @notification_type, @title, @message,
                        0, CURRENT_TIMESTAMP, @service_date, @sender_user_id
                    )
                END
            `);

        await transaction.commit();

        return {
            statusCode: 200,
            body: {
                success: true,
                message: isAccepted
                    ? `Extra service for ${dayName}, ${readableDate} accepted.`
                    : `Extra service for ${dayName}, ${readableDate} rejected.`,
                request_id: requestId,
                date: cleanTargetDate,
                date_status: decision,
                status: summary.parent_sql_status,
                group_status: summary.group_status,
                counts: summary,
                selected_dates: normalizedDates,
            }
        };
    } catch (err) {
        try { await transaction.rollback(); } catch (_) {}
        throw err;
    }
}

// ============================================================
// Helper: Check Request & Provider Ownership
// ============================================================
// Verifies that:
// 1. The service request exists.
// 2. The provider making the decision is the assigned provider.
// 3. The service request is currently in 'Pending' status.
async function verifyRequestAndOwnership(pool, requestId, providerUserId) {
    const result = await pool.request()
        .input("request_id", sql.Int, requestId)
        .query(`
            SELECT
                sr.request_id,
                sr.resident_id,
                sr.provider_id,
                sr.sub_service_id,
                sr.status,
                sr.selected_days,
                s.name AS subservice_name,
                sp.user_id AS provider_user_id,
                u_prov.user_name AS provider_name
            FROM ServiceRequests sr
            INNER JOIN ServiceProviders sp ON sr.provider_id = sp.provider_id
            INNER JOIN SubService s ON sr.sub_service_id = s.Id
            INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
            WHERE sr.request_id = @request_id
        `);

    if (result.recordset.length === 0) {
        return { error: { status: 404, message: "Service request not found." } };
    }

    const requestRecord = result.recordset[0];

    // Ownership check: must match the assigned provider's user account
    if (providerUserId && parseInt(providerUserId, 10) !== requestRecord.provider_user_id) {
        return { error: { status: 403, message: "You are not authorized to decide on this service request." } };
    }

    // Status check: must currently be Pending (or an Extra request with remaining Pending dates)
    let hasPendingExtraDates = false;
    try {
        if (requestRecord.selected_days && requestRecord.selected_days.startsWith("{")) {
            const parsed = JSON.parse(requestRecord.selected_days);
            if (parsed.request_kind === "Extra" && Array.isArray(parsed.selected_dates)) {
                const normDates = normalizeExtraDates(parsed.selected_dates, requestRecord.status || "Pending");
                hasPendingExtraDates = normDates.some((d) => d.status === "Pending");
            }
        }
    } catch (_) {
        hasPendingExtraDates = false;
    }

    const currentStatus = (requestRecord.status || "").trim().toLowerCase();
    if (currentStatus !== "pending" && !hasPendingExtraDates) {
        return {
            error: {
                status: 400,
                message: `This service request has already been ${currentStatus}. Repeated decisions are not allowed.`
            }
        };
    }

    return { requestRecord };
}

// ============================================================
// PROVIDER DECISION: ACCEPT SERVICE REQUEST
// ============================================================
// URL: POST /api/resident/requests/:requestId/accept
// Calling Screen: provider_notifications.dart (acceptRequest)
// Purpose: Allows the assigned provider to accept a pending service request.
// Updates status to 'Accepted', commits atomically via transaction,
// and sends a 'RequestAccepted' notification to the Resident.
const acceptProviderServiceRequestHandler = async (req, res) => {
    const requestId = parseInt(req.params.requestId, 10);
    const rawProviderUserId = req.body.provider_user_id || req.body.user_id || req.body.provider_id;
    const providerUserId = rawProviderUserId ? parseInt(rawProviderUserId, 10) : null;

    if (!requestId || isNaN(requestId)) {
        return res.status(400).json({
            success: false,
            message: "A valid requestId is required in the URL."
        });
    }

    if (!providerUserId || isNaN(providerUserId)) {
        return res.status(400).json({
            success: false,
            message: "provider_user_id is required in the request body."
        });
    }

    const pool = await poolPromise;

    // Verify request and ownership
    const { error, requestRecord } = await verifyRequestAndOwnership(pool, requestId, providerUserId);
    if (error) {
        return res.status(error.status).json({ success: false, message: error.message });
    }

    // Determine request kind (regular vs extra)
    let isExtra = false;
    let parsedSelectedDates = [];
    try {
        if (requestRecord.selected_days && requestRecord.selected_days.startsWith("{")) {
            const parsed = JSON.parse(requestRecord.selected_days);
            isExtra = parsed.request_kind === "Extra";
            if (Array.isArray(parsed.selected_dates)) {
                parsedSelectedDates = parsed.selected_dates;
            }
        }
    } catch (e) {
        isExtra = false;
    }

    const requestedDate = req.body.date || req.body.service_date || null;
    if (isExtra && (requestedDate || parsedSelectedDates.length === 1)) {
        const targetDate = requestedDate || (typeof parsedSelectedDates[0] === "string"
            ? parsedSelectedDates[0]
            : parsedSelectedDates[0]?.date);
        if (targetDate) {
            try {
                const outcome = await processExtraDateDecision({
                    pool,
                    requestId,
                    providerUserId,
                    requestRecord,
                    targetDate,
                    decision: "Accepted",
                });
                return res.status(outcome.statusCode).json(outcome.body);
            } catch (err) {
                console.error("Accept extra service date error:", err);
                return res.status(500).json({ success: false, message: "Server error while accepting extra service date." });
            }
        }
    }

    // Execute atomic update and notification in transaction
    const transaction = new sql.Transaction(pool);
    try {
        await transaction.begin();

        // Step 1: Update ServiceRequests status to Accepted ONLY if currently Pending
        const updateRequest = new sql.Request(transaction);
        const updateResult = await updateRequest
            .input("request_id", sql.Int, requestId)
            .query(`
                UPDATE ServiceRequests
                SET status = 'Accepted'
                WHERE request_id = @request_id
                  AND LOWER(status) = 'pending'
            `);

        // Check rowsAffected: if 0, another request already changed the status
        if (!updateResult.rowsAffected || updateResult.rowsAffected[0] === 0) {
            await transaction.rollback();
            return res.status(400).json({
                success: false,
                message: "This service request has already been processed or is no longer pending."
            });
        }

        // Step 2: Create 'RequestAccepted' notification for the Resident (idempotent)
        const notificationTitle = "Service request accepted";
        const notificationMessage = isExtra
            ? `Your extra ${requestRecord.subservice_name} request has been accepted.`
            : `Your ${requestRecord.subservice_name} service is subscribed successfully.`;

        const insertNotification = new sql.Request(transaction);
        await insertNotification
            .input("user_id", sql.Int, requestRecord.resident_id)
            .input("request_id", sql.Int, requestId)
            .input("notification_type", sql.NVarChar(30), "RequestAccepted")
            .input("title", sql.NVarChar(100), notificationTitle)
            .input("message", sql.NVarChar(500), notificationMessage)
            .input("sender_user_id", sql.Int, providerUserId)
            .query(`
                INSERT INTO Notifications
                (
                    user_id,
                    request_id,
                    notification_type,
                    title,
                    message,
                    is_read,
                    created_at,
                    sender_user_id
                )
                SELECT
                    @user_id,
                    @request_id,
                    @notification_type,
                    @title,
                    @message,
                    0,
                    CURRENT_TIMESTAMP,
                    @sender_user_id
                WHERE NOT EXISTS (
                    SELECT 1 FROM Notifications
                    WHERE request_id = @request_id
                      AND notification_type = @notification_type
                )
            `);

        await transaction.commit();


        return res.status(200).json({
            success: true,
            message: "Service request accepted.",
            request_id: requestId,
            status: "Accepted"
        });

    } catch (err) {
        try {
            await transaction.rollback();
        } catch (rbErr) {
            // Ignore rollback errors if already aborted
        }

        console.error("Error accepting service request:", err.message);
        return res.status(500).json({
            success: false,
            message: "Server error while accepting service request.",
            error: err.message
        });
    }
};

// ============================================================
// PROVIDER DECISION: REJECT SERVICE REQUEST
// ============================================================
// URL: POST /api/resident/requests/:requestId/reject
// Calling Screen: provider_notifications.dart (rejectRequest)
// Purpose: Allows the assigned provider to decline a pending service request.
// Updates status to 'Rejected', commits atomically via transaction,
// and sends a 'RequestRejected' notification to the Resident.
const rejectProviderServiceRequestHandler = async (req, res) => {
    const requestId = parseInt(req.params.requestId, 10);
    const rawProviderUserId = req.body.provider_user_id || req.body.user_id || req.body.provider_id;
    const providerUserId = rawProviderUserId ? parseInt(rawProviderUserId, 10) : null;

    if (!requestId || isNaN(requestId)) {
        return res.status(400).json({
            success: false,
            message: "A valid requestId is required in the URL."
        });
    }

    if (!providerUserId || isNaN(providerUserId)) {
        return res.status(400).json({
            success: false,
            message: "provider_user_id is required in the request body."
        });
    }

    const pool = await poolPromise;

    // Verify request and ownership
    const { error, requestRecord } = await verifyRequestAndOwnership(pool, requestId, providerUserId);
    if (error) {
        return res.status(error.status).json({ success: false, message: error.message });
    }

    let isExtra = false;
    let parsedSelectedDates = [];
    try {
        if (requestRecord.selected_days && requestRecord.selected_days.startsWith("{")) {
            const parsed = JSON.parse(requestRecord.selected_days);
            isExtra = parsed.request_kind === "Extra";
            if (Array.isArray(parsed.selected_dates)) {
                parsedSelectedDates = parsed.selected_dates;
            }
        }
    } catch (_) {
        isExtra = false;
    }

    const requestedDate = req.body.date || req.body.service_date || null;
    if (isExtra && (requestedDate || parsedSelectedDates.length === 1)) {
        const targetDate = requestedDate || (typeof parsedSelectedDates[0] === "string"
            ? parsedSelectedDates[0]
            : parsedSelectedDates[0]?.date);
        if (targetDate) {
            try {
                const outcome = await processExtraDateDecision({
                    pool,
                    requestId,
                    providerUserId,
                    requestRecord,
                    targetDate,
                    decision: "Rejected",
                });
                return res.status(outcome.statusCode).json(outcome.body);
            } catch (err) {
                console.error("Reject extra service date error:", err);
                return res.status(500).json({ success: false, message: "Server error while rejecting extra service date." });
            }
        }
    }

    // Execute atomic update and notification in transaction
    const transaction = new sql.Transaction(pool);
    try {
        await transaction.begin();

        // Step 1: Update ServiceRequests status to Rejected ONLY if currently Pending
        const updateRequest = new sql.Request(transaction);
        const updateResult = await updateRequest
            .input("request_id", sql.Int, requestId)
            .query(`
                UPDATE ServiceRequests
                SET status = 'Rejected'
                WHERE request_id = @request_id
                  AND LOWER(status) = 'pending'
            `);

        // Check rowsAffected: if 0, another request already changed the status
        if (!updateResult.rowsAffected || updateResult.rowsAffected[0] === 0) {
            await transaction.rollback();
            return res.status(400).json({
                success: false,
                message: "This service request has already been processed or is no longer pending."
            });
        }

        // Step 2: Create 'RequestRejected' notification for the Resident (idempotent)
        const notificationTitle = "Service request declined";
        const notificationMessage = `Your request for ${requestRecord.subservice_name} was declined by the provider.`;

        const insertNotification = new sql.Request(transaction);
        await insertNotification
            .input("user_id", sql.Int, requestRecord.resident_id)
            .input("request_id", sql.Int, requestId)
            .input("notification_type", sql.NVarChar(30), "RequestRejected")
            .input("title", sql.NVarChar(100), notificationTitle)
            .input("message", sql.NVarChar(500), notificationMessage)
            .input("sender_user_id", sql.Int, providerUserId)
            .query(`
                INSERT INTO Notifications
                (
                    user_id,
                    request_id,
                    notification_type,
                    title,
                    message,
                    is_read,
                    created_at,
                    sender_user_id
                )
                SELECT
                    @user_id,
                    @request_id,
                    @notification_type,
                    @title,
                    @message,
                    0,
                    CURRENT_TIMESTAMP,
                    @sender_user_id
                WHERE NOT EXISTS (
                    SELECT 1 FROM Notifications
                    WHERE request_id = @request_id
                      AND notification_type = @notification_type
                )
            `);

        await transaction.commit();

        return res.status(200).json({
            success: true,
            message: "Service request declined.",
            request_id: requestId,
            status: "Rejected"
        });

    } catch (err) {
        try {
            await transaction.rollback();
        } catch (rbErr) {
            // Ignore rollback errors
        }

        console.error("Error declining service request:", err.message);
        return res.status(500).json({
            success: false,
            message: "Server error while declining service request.",
            error: err.message
        });
    }
};

// Register routes
router.post("/requests/:requestId/accept", acceptProviderServiceRequestHandler);
router.post("/requests/:requestId/reject", rejectProviderServiceRequestHandler);

router.acceptProviderServiceRequestHandler = acceptProviderServiceRequestHandler;
router.rejectProviderServiceRequestHandler = rejectProviderServiceRequestHandler;

module.exports = router;


