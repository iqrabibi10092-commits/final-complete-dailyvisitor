const express = require("express");
const { sql, poolPromise } = require("../db");

const router = express.Router();

function getAppTodayDateString() {
    return new Intl.DateTimeFormat("en-CA", {
        timeZone: "Asia/Karachi",
        year: "numeric",
        month: "2-digit",
        day: "2-digit"
    }).format(new Date());
}

function parseSelectedDaysSafe(rawSelectedDays) {
    if (!rawSelectedDays) return {};
    if (typeof rawSelectedDays === "object" && !Array.isArray(rawSelectedDays)) {
        return { ...rawSelectedDays };
    }
    if (Array.isArray(rawSelectedDays)) {
        return { days: rawSelectedDays };
    }
    const str = rawSelectedDays.toString().trim();
    if (!str) return {};
    if (str.startsWith("{") || str.startsWith("[")) {
        try {
            const parsed = JSON.parse(str);
            if (Array.isArray(parsed)) return { days: parsed };
            if (parsed && typeof parsed === "object") return parsed;
        } catch (_) {
            return {};
        }
    }
    const dayTitles = str.split(",").map(s => s.trim()).filter(Boolean);
    return {
        days: dayTitles.map(dayTitle => ({
            day_title: dayTitle,
            shifts: [{ title: "Morning" }]
        }))
    };
}

function getLifecycleInfo(rawSelectedDays, latestTermRow = null) {
    const parsed = parseSelectedDaysSafe(rawSelectedDays);
    const lc = (parsed && typeof parsed.subscription_lifecycle === "object" && parsed.subscription_lifecycle !== null)
        ? parsed.subscription_lifecycle
        : {};

    let state = "Active";
    if (latestTermRow && latestTermRow.status === "Approved") {
        state = "Ended";
    } else if (latestTermRow && latestTermRow.status === "Pending") {
        state = "Paused";
    } else if (lc.state === "Ended" || lc.state === "Paused" || lc.state === "Active") {
        state = lc.state;
    }

    const pausedFromDate = (latestTermRow && latestTermRow.paused_from_date)
        ? formatSqlDate(latestTermRow.paused_from_date)
        : (lc.paused_from_date || null);
    const endedFromDate = lc.ended_from_date || (state === "Ended" ? pausedFromDate : null);

    return {
        state,
        is_paused: state === "Paused",
        is_ended: state === "Ended",
        paused_from_date: pausedFromDate,
        ended_from_date: endedFromDate,
        resumed_at: lc.resumed_at || null,
        termination_id: (latestTermRow && latestTermRow.termination_id) || lc.termination_id || lc.last_termination_id || null,
        reason: (latestTermRow && latestTermRow.reason) || lc.reason || lc.last_termination_reason || null,
        status: (latestTermRow && latestTermRow.status) || lc.status || lc.last_termination_status || null,
        initiator_user_id: (latestTermRow && latestTermRow.initiator_user_id) || lc.initiator_user_id || null,
        initiator_role: (latestTermRow && latestTermRow.initiator_role) || lc.initiator_role || null,
        recipient_user_id: (latestTermRow && latestTermRow.recipient_user_id) || lc.recipient_user_id || null,
        recipient_role: (latestTermRow && latestTermRow.recipient_role) || lc.recipient_role || null
    };
}

function formatSqlDate(val) {
    if (!val) return null;
    if (typeof val === "string") return val.substring(0, 10);
    return new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Karachi" }).format(new Date(val));
}

function formatTerminationRecord(row) {
    if (!row) return null;
    return {
        termination_id: row.termination_id,
        request_id: row.request_id,
        initiator_user_id: row.initiator_user_id,
        initiator_role: row.initiator_role,
        initiator_name: row.initiator_name || null,
        recipient_user_id: row.recipient_user_id,
        recipient_role: row.recipient_role,
        recipient_name: row.recipient_name || null,
        reason: row.reason,
        comment: row.comment || null,
        status: row.status,
        paused_from_date: formatSqlDate(row.paused_from_date),
        created_at: row.created_at ? new Date(row.created_at).toISOString() : null,
        responded_at: row.responded_at ? new Date(row.responded_at).toISOString() : null,
        responded_by_user_id: row.responded_by_user_id || null
    };
}

function isVisitRecordedForDate(v) {
    if (!v || typeof v !== "object") return false;
    const s = (v.status || "").toString().trim();
    return Boolean(
        s &&
        s !== "Pending" &&
        s !== "Alternative Proposed" &&
        s !== "Alternative Rejected"
    );
}

function shouldSkipDeliveryForLifecycle(rawSelectedDays, targetDate, visitEntryForDate, activePauseRows = null) {
    // Check temporary pause on visit_statuses first (never hides finalized/completed deliveries)
    if (visitEntryForDate && visitEntryForDate.status === "Paused") {
        return true;
    }

    const parsed = parseSelectedDaysSafe(rawSelectedDays);
    if (Array.isArray(activePauseRows) && targetDate) {
        const covered = activePauseRows.some((p) => {
            if (!p || p.status !== "Active") return false;
            const fromD = formatSqlDate(p.from_date);
            const toD = formatSqlDate(p.to_date);
            return Boolean(fromD && toD && targetDate >= fromD && targetDate <= toD);
        });
        if (covered && !isVisitRecordedForDate(visitEntryForDate)) {
            return true;
        }
    }

    const tp = parsed && parsed.temporary_pause;
    if (tp && tp.status === "Active" && tp.from_date && tp.to_date && targetDate) {
        if (targetDate >= tp.from_date && targetDate <= tp.to_date && !isVisitRecordedForDate(visitEntryForDate)) {
            return true;
        }
    }

    const lc = getLifecycleInfo(parsed);
    if (!lc.is_paused && !lc.is_ended) {
        return false;
    }
    // Preserve already completed, arrived, in-progress, unable, cancelled, or assigned historical deliveries
    if (isVisitRecordedForDate(visitEntryForDate)) {
        return false;
    }
    const cutoffDate = lc.is_ended
        ? (lc.ended_from_date || lc.paused_from_date || getAppTodayDateString())
        : (lc.paused_from_date || getAppTodayDateString());
    if (!targetDate) return true;
    return targetDate >= cutoffDate;
}

// ============================================================
// 1. POST /api/subscriptions/:requestId/terminate-request
// Initiate termination request (Resident OR Provider), pause subscription immediately,
// prevent duplicate pending requests, and notify the opposite party.
// ============================================================
router.post("/:requestId/terminate-request", async (req, res) => {
    const requestId = parseInt(req.params.requestId, 10);
    const rawUserId = req.headers["x-user-id"] || req.body.user_id || req.body.resident_id || req.body.provider_user_id;
    const currentUserId = parseInt(rawUserId, 10);
    const cleanReason = (req.body.reason || "").toString().trim();
    const rawComment = req.body.comment != null ? req.body.comment.toString().trim() : "";
    const cleanComment = rawComment.length > 0 ? rawComment : null;

    if (!requestId || isNaN(requestId)) {
        return res.status(400).json({ success: false, message: "Valid subscription request_id is required." });
    }
    if (!currentUserId || isNaN(currentUserId)) {
        return res.status(401).json({ success: false, message: "Valid authenticated user ID is required." });
    }
    if (cleanReason.length < 3) {
        return res.status(400).json({ success: false, message: "Please provide a clear termination reason (at least 3 characters)." });
    }
    if (cleanReason.length > 500) {
        return res.status(400).json({ success: false, message: "Termination reason cannot exceed 500 characters." });
    }
    if (cleanComment && cleanComment.length > 1000) {
        return res.status(400).json({ success: false, message: "Termination comment cannot exceed 1000 characters." });
    }

    const pool = await poolPromise;
    const transaction = new sql.Transaction(pool);

    try {
        await transaction.begin();

        const userCheck = await new sql.Request(transaction)
            .input("user_id", sql.Int, currentUserId)
            .query("SELECT user_id, user_name, role FROM Users WHERE user_id = @user_id");

        if (userCheck.recordset.length === 0) {
            await transaction.rollback();
            return res.status(404).json({ success: false, message: "Authenticated user not found." });
        }

        const initiatorUser = userCheck.recordset[0];
        const initiatorRole = (initiatorUser.role || "").trim().toUpperCase();

        const srQuery = await new sql.Request(transaction)
            .input("request_id", sql.Int, requestId)
            .query(`
                SELECT
                    sr.request_id,
                    sr.resident_id,
                    sr.provider_id,
                    sr.sub_service_id,
                    sr.selected_days,
                    sr.status,
                    s.name AS subservice_name,
                    s.service_name AS parent_service_name,
                    sp.user_id AS provider_user_id,
                    u_res.user_name AS resident_name,
                    u_prov.user_name AS provider_name
                FROM ServiceRequests sr WITH (UPDLOCK, HOLDLOCK)
                INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
                INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
                WHERE sr.request_id = @request_id
            `);

        if (srQuery.recordset.length === 0) {
            await transaction.rollback();
            return res.status(404).json({ success: false, message: "Subscription not found." });
        }

        const sr = srQuery.recordset[0];
        const parsed = parseSelectedDaysSafe(sr.selected_days);

        if ((parsed.request_kind || "").toString().toLowerCase() === "extra") {
            await transaction.rollback();
            return res.status(400).json({
                success: false,
                message: "Extra service requests cannot be unsubscribed; cancel individual dates instead."
            });
        }

        const dbStatus = (sr.status || "").trim().toUpperCase();
        if (dbStatus !== "ACCEPTED" && dbStatus !== "ACTIVE") {
            await transaction.rollback();
            return res.status(400).json({
                success: false,
                message: "Only active subscriptions can be requested for termination."
            });
        }

        // Verify ownership and identify opposite recipient
        let recipientUserId = null;
        let recipientRole = null;

        if (initiatorRole === "RESIDENT" && sr.resident_id === currentUserId) {
            recipientUserId = sr.provider_user_id;
            recipientRole = "PROVIDER";
        } else if (initiatorRole === "PROVIDER" && (sr.provider_user_id === currentUserId || sr.provider_id === currentUserId)) {
            recipientUserId = sr.resident_id;
            recipientRole = "RESIDENT";
        } else {
            await transaction.rollback();
            return res.status(403).json({
                success: false,
                message: "Unauthorized: You can only request termination for your own subscription."
            });
        }

        const currentLifecycle = getLifecycleInfo(parsed);
        if (currentLifecycle.is_ended) {
            await transaction.rollback();
            return res.status(400).json({
                success: false,
                message: "This subscription has already ended."
            });
        }

        // Prevent duplicate pending request on this subscription
        const existingPending = await new sql.Request(transaction)
            .input("request_id", sql.Int, requestId)
            .query(`
                SELECT TOP 1 termination_id, status, initiator_role, reason, created_at
                FROM SubscriptionTerminationRequests WITH (UPDLOCK, HOLDLOCK)
                WHERE request_id = @request_id AND status = 'Pending'
            `);

        if (existingPending.recordset.length > 0 || currentLifecycle.is_paused) {
            await transaction.rollback();
            return res.status(409).json({
                success: false,
                message: "An unsubscribe request is already pending for this subscription."
            });
        }

        const pausedFromDate = getAppTodayDateString();
        const insertRes = await new sql.Request(transaction)
            .input("request_id", sql.Int, requestId)
            .input("initiator_user_id", sql.Int, currentUserId)
            .input("initiator_role", sql.NVarChar(20), initiatorRole)
            .input("recipient_user_id", sql.Int, recipientUserId)
            .input("recipient_role", sql.NVarChar(20), recipientRole)
            .input("reason", sql.NVarChar(500), cleanReason)
            .input("comment", sql.NVarChar(1000), cleanComment)
            .input("paused_from_date", sql.Date, pausedFromDate)
            .query(`
                INSERT INTO SubscriptionTerminationRequests (
                    request_id, initiator_user_id, initiator_role,
                    recipient_user_id, recipient_role, reason, comment,
                    status, paused_from_date, created_at
                )
                OUTPUT INSERTED.*
                VALUES (
                    @request_id, @initiator_user_id, @initiator_role,
                    @recipient_user_id, @recipient_role, @reason, @comment,
                    'Pending', @paused_from_date, SYSDATETIME()
                )
            `);

        const termRow = insertRes.recordset[0];
        const nowIso = new Date().toISOString();

        // Pause ONLY this individual subscription while preserving schedule, days, qty, shifts, and history
        parsed.subscription_lifecycle = {
            state: "Paused",
            termination_id: termRow.termination_id,
            paused_from_date: pausedFromDate,
            initiator_user_id: currentUserId,
            initiator_role: initiatorRole,
            initiator_name: initiatorUser.user_name || (initiatorRole === "RESIDENT" ? "Resident" : "Provider"),
            recipient_user_id: recipientUserId,
            recipient_role: recipientRole,
            reason: cleanReason,
            status: "Pending",
            requested_at: nowIso
        };

        await new sql.Request(transaction)
            .input("request_id", sql.Int, requestId)
            .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
            .query("UPDATE ServiceRequests SET selected_days = @selected_days WHERE request_id = @request_id");

        const serviceDisplayName = sr.subservice_name || sr.parent_service_name || "Service";
        const initiatorLabel = initiatorRole === "RESIDENT" ? "Resident" : "Service Provider";
        const notifTitle = `Unsubscribe Request: ${serviceDisplayName}`;
        const notifMsg = `${initiatorUser.user_name} (${initiatorLabel}) requested to end ${serviceDisplayName}. Reason: ${cleanReason}`.substring(0, 495);

        await new sql.Request(transaction)
            .input("user_id", sql.Int, recipientUserId)
            .input("request_id", sql.Int, requestId)
            .input("notification_type", sql.NVarChar(30), "TerminationRequested")
            .input("title", sql.NVarChar(100), notifTitle.substring(0, 100))
            .input("message", sql.NVarChar(500), notifMsg)
            .input("service_date", sql.Date, pausedFromDate)
            .input("sender_user_id", sql.Int, currentUserId)
            .input("related_notif_id", sql.Int, termRow.termination_id)
            .query(`
                INSERT INTO Notifications (
                    user_id, request_id, notification_type, title, message,
                    is_read, created_at, service_date, sender_user_id, related_notification_id
                )
                VALUES (
                    @user_id, @request_id, @notification_type, @title, @message,
                    0, SYSDATETIME(), @service_date, @sender_user_id, @related_notif_id
                )
            `);

        await transaction.commit();

        return res.status(201).json({
            success: true,
            message: "Unsubscribe request submitted. Future deliveries for this subscription are now paused pending approval.",
            subscription_state: "Paused",
            termination_request: formatTerminationRecord({
                ...termRow,
                initiator_name: initiatorUser.user_name,
                recipient_name: recipientRole === "PROVIDER" ? sr.provider_name : sr.resident_name
            })
        });
    } catch (error) {
        try { await transaction.rollback(); } catch (_) {}
        console.error("Create termination request error:", error);
        if (error.number === 2601 || error.number === 2627) {
            return res.status(409).json({
                success: false,
                message: "An unsubscribe request is already pending for this subscription."
            });
        }
        return res.status(500).json({
            success: false,
            message: "Server error submitting unsubscribe request.",
            error: error.message
        });
    }
});

// ============================================================
// 2. POST /api/subscriptions/termination-requests/:terminationId/respond
// Intended recipient approves or rejects the termination request.
// Approve -> Ended (permanent stop for future deliveries, history preserved).
// Reject  -> Resumed/Active (original schedule & settings intact, zero duplicates).
// Both parties receive notification of result.
// ============================================================
router.post("/termination-requests/:terminationId/respond", async (req, res) => {
    const terminationId = parseInt(req.params.terminationId, 10);
    const rawUserId = req.headers["x-user-id"] || req.body.user_id;
    const currentUserId = parseInt(rawUserId, 10);
    const rawAction = (req.body.action || "").toString().trim().toLowerCase();

    const isApprove = rawAction === "approve" || rawAction === "approved" || rawAction === "accept";
    const isReject = rawAction === "reject" || rawAction === "rejected" || rawAction === "decline";

    if (!terminationId || isNaN(terminationId)) {
        return res.status(400).json({ success: false, message: "Valid termination_id is required." });
    }
    if (!currentUserId || isNaN(currentUserId)) {
        return res.status(401).json({ success: false, message: "Valid authenticated user ID is required." });
    }
    if (!isApprove && !isReject) {
        return res.status(400).json({ success: false, message: "Action must be 'approve' or 'reject'." });
    }

    const pool = await poolPromise;
    const transaction = new sql.Transaction(pool);

    try {
        await transaction.begin();

        const termRes = await new sql.Request(transaction)
            .input("termination_id", sql.Int, terminationId)
            .query(`
                SELECT
                    tr.*,
                    sr.selected_days,
                    sr.resident_id,
                    sr.provider_id,
                    s.name AS subservice_name,
                    s.service_name AS parent_service_name,
                    u_init.user_name AS initiator_name,
                    u_rec.user_name AS recipient_name
                FROM SubscriptionTerminationRequests tr WITH (UPDLOCK, HOLDLOCK)
                INNER JOIN ServiceRequests sr WITH (UPDLOCK, HOLDLOCK) ON tr.request_id = sr.request_id
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN Users u_init ON tr.initiator_user_id = u_init.user_id
                INNER JOIN Users u_rec ON tr.recipient_user_id = u_rec.user_id
                WHERE tr.termination_id = @termination_id
            `);

        if (termRes.recordset.length === 0) {
            await transaction.rollback();
            return res.status(404).json({ success: false, message: "Termination request not found." });
        }

        const termRow = termRes.recordset[0];

        if (termRow.recipient_user_id !== currentUserId) {
            await transaction.rollback();
            return res.status(403).json({
                success: false,
                message: "Unauthorized: Only the intended recipient can approve or reject this termination request."
            });
        }

        if (termRow.status !== "Pending") {
            await transaction.rollback();
            return res.status(409).json({
                success: false,
                message: `This termination request has already been ${termRow.status.toLowerCase()}.`
            });
        }

        const newTermStatus = isApprove ? "Approved" : "Rejected";
        const newSubscriptionState = isApprove ? "Ended" : "Active";
        const todayStr = getAppTodayDateString();
        const nowIso = new Date().toISOString();

        await new sql.Request(transaction)
            .input("termination_id", sql.Int, terminationId)
            .input("status", sql.NVarChar(20), newTermStatus)
            .input("responded_by", sql.Int, currentUserId)
            .query(`
                UPDATE SubscriptionTerminationRequests
                SET status = @status,
                    responded_at = SYSDATETIME(),
                    responded_by_user_id = @responded_by
                WHERE termination_id = @termination_id
            `);

        const parsed = parseSelectedDaysSafe(termRow.selected_days);
        const existingLc = (parsed && typeof parsed.subscription_lifecycle === "object" && parsed.subscription_lifecycle !== null)
            ? parsed.subscription_lifecycle
            : {};

        if (isApprove) {
            parsed.subscription_lifecycle = {
                ...existingLc,
                state: "Ended",
                termination_id: terminationId,
                paused_from_date: formatSqlDate(termRow.paused_from_date) || existingLc.paused_from_date || todayStr,
                ended_from_date: todayStr,
                reason: termRow.reason,
                initiator_user_id: termRow.initiator_user_id,
                initiator_role: termRow.initiator_role,
                initiator_name: termRow.initiator_name,
                recipient_user_id: termRow.recipient_user_id,
                recipient_role: termRow.recipient_role,
                recipient_name: termRow.recipient_name,
                status: "Approved",
                responded_at: nowIso,
                responded_by_user_id: currentUserId
            };
        } else {
            // Rejected: restore Active state cleanly without modifying or duplicating days/shifts/qty/history
            parsed.subscription_lifecycle = {
                state: "Active",
                resumed_at: nowIso,
                last_termination_id: terminationId,
                last_termination_status: "Rejected",
                last_termination_reason: termRow.reason,
                initiator_user_id: termRow.initiator_user_id,
                initiator_role: termRow.initiator_role,
                initiator_name: termRow.initiator_name,
                recipient_user_id: termRow.recipient_user_id,
                recipient_role: termRow.recipient_role,
                recipient_name: termRow.recipient_name,
                responded_at: nowIso,
                responded_by_user_id: currentUserId
            };
        }

        await new sql.Request(transaction)
            .input("request_id", sql.Int, termRow.request_id)
            .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
            .query("UPDATE ServiceRequests SET selected_days = @selected_days WHERE request_id = @request_id");

        // Mark original request notification as read
        await new sql.Request(transaction)
            .input("termination_id", sql.Int, terminationId)
            .input("recipient_id", sql.Int, termRow.recipient_user_id)
            .query(`
                UPDATE Notifications
                SET is_read = 1
                WHERE related_notification_id = @termination_id
                  AND notification_type = 'TerminationRequested'
                  AND user_id = @recipient_id
            `);

        const serviceDisplayName = termRow.subservice_name || termRow.parent_service_name || "Service";
        const responderName = termRow.recipient_name || (termRow.recipient_role === "PROVIDER" ? "Provider" : "Resident");
        const notifType = isApprove ? "TerminationApproved" : "TerminationRejected";

        const initiatorNotifTitle = isApprove
            ? `Unsubscribe Approved: ${serviceDisplayName}`
            : `Unsubscribe Rejected: ${serviceDisplayName}`;
        const initiatorNotifMsg = isApprove
            ? `${responderName} approved your unsubscribe request for ${serviceDisplayName}. The subscription has now ended.`
            : `${responderName} rejected your unsubscribe request for ${serviceDisplayName}. Your subscription schedule has resumed.`;

        const recipientNotifTitle = isApprove
            ? `Subscription Ended: ${serviceDisplayName}`
            : `Subscription Resumed: ${serviceDisplayName}`;
        const recipientNotifMsg = isApprove
            ? `You approved the termination request for ${serviceDisplayName}. The subscription is now ended.`
            : `You rejected the termination request for ${serviceDisplayName}. Regular delivery schedule has resumed.`;

        // Notify Initiator
        await new sql.Request(transaction)
            .input("user_id", sql.Int, termRow.initiator_user_id)
            .input("request_id", sql.Int, termRow.request_id)
            .input("notification_type", sql.NVarChar(30), notifType)
            .input("title", sql.NVarChar(100), initiatorNotifTitle.substring(0, 100))
            .input("message", sql.NVarChar(500), initiatorNotifMsg.substring(0, 495))
            .input("service_date", sql.Date, todayStr)
            .input("sender_user_id", sql.Int, currentUserId)
            .input("related_notif_id", sql.Int, terminationId)
            .query(`
                INSERT INTO Notifications (
                    user_id, request_id, notification_type, title, message,
                    is_read, created_at, service_date, sender_user_id, related_notification_id
                )
                VALUES (
                    @user_id, @request_id, @notification_type, @title, @message,
                    0, SYSDATETIME(), @service_date, @sender_user_id, @related_notif_id
                )
            `);

        // Notify Recipient as confirmation too (so both parties have the result record)
        await new sql.Request(transaction)
            .input("user_id", sql.Int, termRow.recipient_user_id)
            .input("request_id", sql.Int, termRow.request_id)
            .input("notification_type", sql.NVarChar(30), notifType)
            .input("title", sql.NVarChar(100), recipientNotifTitle.substring(0, 100))
            .input("message", sql.NVarChar(500), recipientNotifMsg.substring(0, 495))
            .input("service_date", sql.Date, todayStr)
            .input("sender_user_id", sql.Int, currentUserId)
            .input("related_notif_id", sql.Int, terminationId)
            .query(`
                INSERT INTO Notifications (
                    user_id, request_id, notification_type, title, message,
                    is_read, created_at, service_date, sender_user_id, related_notification_id
                )
                VALUES (
                    @user_id, @request_id, @notification_type, @title, @message,
                    0, SYSDATETIME(), @service_date, @sender_user_id, @related_notif_id
                )
            `);

        await transaction.commit();

        return res.status(200).json({
            success: true,
            message: isApprove
                ? `Unsubscribe approved. ${serviceDisplayName} has ended.`
                : `Unsubscribe rejected. ${serviceDisplayName} has resumed with its original schedule.`,
            status: newTermStatus,
            subscription_state: newSubscriptionState,
            termination_request: formatTerminationRecord({
                ...termRow,
                status: newTermStatus,
                responded_at: new Date(),
                responded_by_user_id: currentUserId
            })
        });
    } catch (error) {
        try { await transaction.rollback(); } catch (_) {}
        console.error("Respond termination request error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error responding to termination request.",
            error: error.message
        });
    }
});

// ============================================================
// 3. GET /api/subscriptions/:requestId/termination-status
// Returns lifecycle state + latest and historical termination requests for a subscription.
// ============================================================
router.get("/:requestId/termination-status", async (req, res) => {
    const requestId = parseInt(req.params.requestId, 10);
    const rawUserId = req.headers["x-user-id"] || req.query.user_id;
    const currentUserId = rawUserId ? parseInt(rawUserId, 10) : null;

    if (!requestId || isNaN(requestId)) {
        return res.status(400).json({ success: false, message: "Valid requestId is required." });
    }

    try {
        const pool = await poolPromise;
        const srRes = await pool.request()
            .input("request_id", sql.Int, requestId)
            .query(`
                SELECT sr.request_id, sr.resident_id, sr.provider_id, sr.selected_days, sr.status, sp.user_id AS provider_user_id
                FROM ServiceRequests sr
                LEFT JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
                WHERE sr.request_id = @request_id
            `);

        if (srRes.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Subscription not found." });
        }

        const sr = srRes.recordset[0];
        if (currentUserId && !isNaN(currentUserId)) {
            const authorized = (sr.resident_id === currentUserId || sr.provider_user_id === currentUserId || sr.provider_id === currentUserId);
            if (!authorized) {
                return res.status(403).json({ success: false, message: "Unauthorized access to this subscription." });
            }
        }

        const histRes = await pool.request()
            .input("request_id", sql.Int, requestId)
            .query(`
                SELECT tr.*, u_init.user_name AS initiator_name, u_rec.user_name AS recipient_name
                FROM SubscriptionTerminationRequests tr
                INNER JOIN Users u_init ON tr.initiator_user_id = u_init.user_id
                INNER JOIN Users u_rec ON tr.recipient_user_id = u_rec.user_id
                WHERE tr.request_id = @request_id
                ORDER BY tr.created_at DESC, tr.termination_id DESC
            `);

        const history = histRes.recordset.map(formatTerminationRecord);
        const latestRow = histRes.recordset.length > 0 ? histRes.recordset[0] : null;
        const lifecycle = getLifecycleInfo(sr.selected_days, latestRow);

        return res.status(200).json({
            success: true,
            request_id: requestId,
            subscription_state: lifecycle.state,
            latest_request: history.length > 0 ? history[0] : null,
            history
        });
    } catch (error) {
        console.error("Get termination status error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error fetching termination status.",
            error: error.message
        });
    }
});

// ============================================================
// Helper: Build Monthly Delivery History from Actual Visit Records
// Single source of truth used identically by Resident & Provider.
// Rules:
// - Completed -> actual backend status 'Completed'
// - Unable    -> actual backend status 'Unable'
// - Pending   -> actual backend status 'Pending'
// - Never auto-counts scheduled or past unrecorded dates as Completed.
// - Deduplicates by date key (YYYY-MM-DD) strictly within selected request & month.
// ============================================================
function buildMonthlyDeliveryHistory(srRow, requestedMonth) {
    const todayStr = getAppTodayDateString();
    const defaultMonth = todayStr.substring(0, 7);
    const targetMonth = (requestedMonth && /^\d{4}-\d{2}$/.test(requestedMonth.trim()))
        ? requestedMonth.trim()
        : defaultMonth;

    const parsed = parseSelectedDaysSafe(srRow.selected_days);
    const visitStatuses = (parsed && typeof parsed.visit_statuses === "object" && parsed.visit_statuses !== null)
        ? parsed.visit_statuses
        : {};

    const availableMonthsSet = new Set([defaultMonth, targetMonth]);
    const startMonth = formatSqlDate(srRow.start_date)?.substring(0, 7);
    if (startMonth && /^\d{4}-\d{2}$/.test(startMonth)) {
        availableMonthsSet.add(startMonth);
    }

    const seenDates = new Set();
    const records = [];
    let totalCompleted = 0;
    let totalUnable = 0;
    let totalPending = 0;

    for (const [rawDateKey, rawVisit] of Object.entries(visitStatuses)) {
        if (!rawDateKey || !rawVisit || typeof rawVisit !== "object") continue;
        const dateStr = rawDateKey.toString().trim().substring(0, 10);
        if (!/^\d{4}-\d{2}-\d{2}$/.test(dateStr)) continue;

        availableMonthsSet.add(dateStr.substring(0, 7));

        if (!dateStr.startsWith(`${targetMonth}-`)) continue;
        if (seenDates.has(dateStr)) continue;
        seenDates.add(dateStr);

        const rawStatus = (rawVisit.status || "").toString().trim();
        if (!rawStatus) continue;

        const lowerStatus = rawStatus.toLowerCase();
        let canonicalStatus = rawStatus;
        if (lowerStatus === "completed") {
            canonicalStatus = "Completed";
            totalCompleted += 1;
        } else if (lowerStatus === "unable") {
            canonicalStatus = "Unable";
            totalUnable += 1;
        } else if (lowerStatus === "pending") {
            canonicalStatus = "Pending";
            totalPending += 1;
        }

        records.push({
            date: dateStr,
            status: canonicalStatus,
            reason: rawVisit.reason || null,
            started_at: rawVisit.started_at || null,
            arrived_at: rawVisit.arrived_at || null,
            completed_at: rawVisit.completed_at || null
        });
    }

    records.sort((a, b) => b.date.localeCompare(a.date));
    const availableMonths = Array.from(availableMonthsSet).sort((a, b) => b.localeCompare(a));

    return {
        month: targetMonth,
        available_months: availableMonths,
        summary: {
            month: targetMonth,
            total_completed: totalCompleted,
            total_unable: totalUnable,
            total_pending: totalPending,
            total_records: records.length
        },
        records
    };
}

// ============================================================
// 4. GET /api/subscriptions/:requestId/monthly-history?month=YYYY-MM
// Shared Monthly Delivery History endpoint for BOTH Resident & Provider.
// Retains full historical access even when subscription is Paused or Ended.
// ============================================================
router.get("/:requestId/monthly-history", async (req, res) => {
    const requestId = parseInt(req.params.requestId, 10);
    const rawUserId = req.headers["x-user-id"] || req.query.user_id;
    const currentUserId = rawUserId ? parseInt(rawUserId, 10) : null;
    const rawMonth = (req.query.month || "").toString().trim();

    if (!requestId || isNaN(requestId)) {
        return res.status(400).json({ success: false, message: "Valid requestId is required." });
    }
    if (rawMonth && !/^\d{4}-\d{2}$/.test(rawMonth)) {
        return res.status(400).json({ success: false, message: "Month must use YYYY-MM format." });
    }

    try {
        const pool = await poolPromise;
        const srRes = await pool.request()
            .input("request_id", sql.Int, requestId)
            .query(`
                SELECT
                    sr.request_id,
                    sr.resident_id,
                    sr.provider_id,
                    sr.start_date,
                    sr.selected_days,
                    sr.status,
                    sp.user_id AS provider_user_id,
                    term.termination_id,
                    term.status AS term_status,
                    term.reason AS term_reason,
                    term.initiator_user_id AS term_initiator_user_id,
                    term.initiator_role AS term_initiator_role,
                    term.recipient_user_id AS term_recipient_user_id,
                    term.recipient_role AS term_recipient_role,
                    term.paused_from_date AS term_paused_from_date
                FROM ServiceRequests sr
                LEFT JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
                OUTER APPLY (
                    SELECT TOP 1
                        termination_id, status, reason, initiator_user_id,
                        initiator_role, recipient_user_id, recipient_role, paused_from_date
                    FROM SubscriptionTerminationRequests
                    WHERE request_id = sr.request_id
                    ORDER BY created_at DESC, termination_id DESC
                ) term
                WHERE sr.request_id = @request_id
            `);

        if (srRes.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Subscription not found." });
        }

        const sr = srRes.recordset[0];
        if (currentUserId && !isNaN(currentUserId)) {
            const authorized = (sr.resident_id === currentUserId || sr.provider_user_id === currentUserId || sr.provider_id === currentUserId);
            if (!authorized) {
                return res.status(403).json({ success: false, message: "Unauthorized access to this subscription history." });
            }
        }

        const latestTermRow = sr.termination_id
            ? {
                termination_id: sr.termination_id,
                status: sr.term_status,
                reason: sr.term_reason,
                initiator_user_id: sr.term_initiator_user_id,
                initiator_role: sr.term_initiator_role,
                recipient_user_id: sr.term_recipient_user_id,
                recipient_role: sr.term_recipient_role,
                paused_from_date: sr.term_paused_from_date
            }
            : null;
        const lifecycle = getLifecycleInfo(sr.selected_days, latestTermRow);
        const historyData = buildMonthlyDeliveryHistory(sr, rawMonth || null);

        return res.status(200).json({
            success: true,
            request_id: requestId,
            subscription_state: lifecycle.state,
            month: historyData.month,
            available_months: historyData.available_months,
            summary: historyData.summary,
            records: historyData.records
        });
    } catch (error) {
        console.error("Get monthly history error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error fetching monthly delivery history.",
            error: error.message
        });
    }
});

module.exports = {
    router,
    parseSelectedDaysSafe,
    getLifecycleInfo,
    formatTerminationRecord,
    shouldSkipDeliveryForLifecycle,
    isVisitRecordedForDate,
    buildMonthlyDeliveryHistory
};
