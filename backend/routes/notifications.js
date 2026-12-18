const express = require("express");
const { sql, poolPromise } = require("../db");
const { calculateDistanceMeters } = require("../utils/proximity_helper");
const { processExpiredConfirmations, ensureAttendanceSchema } = require("../utils/attendance_service");
const { ensureRatingsSchema } = require("../utils/ratings_service");
const {
    normalizeExtraDates,
    computeExtraGroupSummary,
    buildExtraSummaryLines,
} = require("../utils/extra_dates_helper");

const router = express.Router();

// ============================================================
// HELPER: Map Notification Type to Frontend Type Key
// ============================================================
// Matches the string keys expected by resident_notifications.dart
// and provider_notifications.dart
function mapNotificationType(rawType) {
    if (!rawType) return "general";
    const type = rawType.trim();
    switch (type) {
        case "RequestPending":
            return "request";
        case "RequestAccepted":
            return "accepted";
        case "RequestRejected":
            return "rejected";
        case "FriendRequest":
            return "friend_request";
        case "FriendAccepted":
            return "friend_accepted";
        case "AlternativeAssigned":
            return "alternative_assigned";
        case "AlternativeProposed":
            return "alternative_proposed";
        case "AlternativeAccepted":
            return "alternative_accepted";
        case "AlternativeRejected":
            return "alternative_rejected";
        case "AlternativeCancelled":
            return "alternative_cancelled";
        case "AlternativeExpired":
            return "alternative_expired";
        case "ExtraCancelled":
            return "extra_cancelled";
        case "DeliveryStarted":
        case "ServiceStarted":
            return "delivery_started";
        case "ProviderNear":
        case "ServiceNear":
            return "provider_near";
        case "ProviderLeft":
        case "ServiceLeft":
            return "provider_left";
        case "ProviderArrived":
        case "ServiceArrived":
            return "provider_arrived";
        case "ServiceCompleted":
            return "service_completed";
        case "ServiceUnable":
            return "service_unable";
        case "ServicePaused":
            return "service_paused";
        case "ServiceResumed":
            return "service_resumed";
        case "ResidentInstruction":
        case "ResidentMessage":
        case "ResidentMessageSent":
            return "resident_instruction";
        case "TerminationRequested":
            return "termination_requested";
        case "TerminationApproved":
            return "termination_approved";
        case "TerminationRejected":
            return "termination_rejected";
        case "AttendanceConfirmed":
            return "attendance_confirmed";
        case "AttendanceDisputed":
            return "attendance_disputed";
        case "AttendanceAutoConfirmed":
            return "attendance_auto_confirmed";
        default:
            return type.toLowerCase();
    }
}

// ============================================================
// API 1: GET USER NOTIFICATIONS
// ============================================================
// URL: GET /api/notifications/:userId
// Calling Screens:
//   - resident_notifications.dart (ResidentNotifications)
//   - provider_notifications.dart (ProviderNotifications)
// Purpose: Retrieves all notifications for the specified user (Resident or Provider)
// ordered by created_at DESC. Enriches notifications with service request status
// and schedule details when applicable.
router.get("/:userId", async (req, res) => {
    const rawUserId = req.params.userId;
    const userId = parseInt(rawUserId, 10);

    // Validate userId parameter
    if (!rawUserId || isNaN(userId) || userId <= 0) {
        return res.status(400).json({
            success: false,
            message: "A valid numeric userId is required."
        });
    }

    try {
        const pool = await poolPromise;
        await ensureAttendanceSchema(pool);
        await processExpiredConfirmations(pool);

        // Verify the user exists in the Users table
        const userCheck = await pool.request()
            .input("user_id", sql.Int, userId)
            .query(`
                SELECT user_id, role
                FROM Users
                WHERE user_id = @user_id
            `);

        if (userCheck.recordset.length === 0) {
            return res.status(404).json({
                success: false,
                message: "User not found."
            });
        }

        const userRole = (userCheck.recordset[0].role || "").trim().toUpperCase();
        const requestedRole = (req.query.role || "").trim().toUpperCase();
        if (requestedRole && userRole && requestedRole !== userRole) {
            return res.status(403).json({
                success: false,
                message: "User role mismatch for notifications."
            });
        }

        // Query all notifications belonging to this user, joined with ServiceRequests and sender Users
        const result = await pool.request()
            .input("user_id", sql.Int, userId)
            .query(`
                SELECT
                    n.notification_id,
                    n.user_id,
                    n.request_id,
                    n.friend_request_id,
                    n.notification_type,
                    n.title,
                    n.message,
                    n.is_read,
                    n.created_at,
                    CONVERT(varchar(10), n.service_date, 120) AS service_date,
                    n.sender_user_id,
                    n.related_notification_id,
                    rna.status AS arrangement_status,
                    strq.termination_id AS term_id,
                    strq.status AS term_status,
                    strq.reason AS term_reason,
                    strq.initiator_user_id AS term_initiator_user_id,
                    strq.initiator_role AS term_initiator_role,
                    strq.recipient_user_id AS term_recipient_user_id,
                    strq.recipient_role AS term_recipient_role,
                    CONVERT(varchar(10), strq.paused_from_date, 120) AS term_paused_from_date,
                    strq.created_at AS term_created_at,
                    strq.responded_at AS term_responded_at,
                    sr.status AS request_status,
                    sr.resident_id AS request_resident_id,
                    sr.selected_days AS request_selected_days,
                    s.name AS service_name,
                    da.attendance_id AS da_attendance_id,
                    da.attendance_status AS da_attendance_status,
                    da.confirmation_deadline AS da_confirmation_deadline,
                    da.billable_quantity AS da_billable_quantity,
                    da.unit_price AS da_unit_price,
                    da.price_unit AS da_price_unit,
                    da.resident_confirmed AS da_resident_confirmed,
                    da.resident_confirmed_at AS da_resident_confirmed_at,
                    da.provider_confirmed AS da_provider_confirmed,
                    da.provider_confirmed_at AS da_provider_confirmed_at,
                    da.auto_confirmed_at AS da_auto_confirmed_at,
                    da.dispute_reason AS da_dispute_reason,
                    DATEDIFF(second, SYSUTCDATETIME(), da.confirmation_deadline) AS da_seconds_remaining,
                    u_sender.user_name AS sender_user_name,
                    u_sender.user_image AS sender_user_image,
                    u_prov.user_image AS provider_user_image,
                    u_res.user_name AS resident_user_name,
                    u_res.user_image AS resident_user_image,
                    addr_res.title AS resident_house_name,
                    addr_res.area AS resident_area,
                    addr_res.city AS resident_city,
                    addr_res.latitude AS resident_lat,
                    addr_res.longitude AS resident_lon,
                    prov_live.latitude AS prov_live_lat,
                    prov_live.longitude AS prov_live_lon,
                    prov_live.updated_at AS prov_live_updated_at,
                    prov_hist.latitude AS prov_hist_lat,
                    prov_hist.longitude AS prov_hist_lon,
                    prov_hist.created_at AS prov_hist_updated_at
                FROM Notifications n
                LEFT JOIN ServiceRequests sr ON n.request_id = sr.request_id
                LEFT JOIN SubService s ON sr.sub_service_id = s.Id
                LEFT JOIN Users u_sender ON n.sender_user_id = u_sender.user_id
                LEFT JOIN ServiceProviders sp ON sr.provider_id = sp.provider_id
                LEFT JOIN Users u_prov ON sp.user_id = u_prov.user_id
                LEFT JOIN Users u_res ON sr.resident_id = u_res.user_id
                LEFT JOIN DeliveryAttendances da
                    ON n.request_id = da.request_id
                   AND n.service_date = da.delivery_date
                LEFT JOIN ResidentNeighbourArrangements rna ON n.related_notification_id = rna.arrangement_id
                LEFT JOIN SubscriptionTerminationRequests strq
                    ON n.related_notification_id = strq.termination_id
                    AND n.notification_type IN ('TerminationRequested', 'TerminationApproved', 'TerminationRejected')
                OUTER APPLY (
                    SELECT TOP 1 *
                    FROM Addresses
                    WHERE user_id = COALESCE(sr.resident_id, n.user_id)
                      AND latitude IS NOT NULL
                      AND longitude IS NOT NULL
                    ORDER BY address_id DESC
                ) addr_res
                OUTER APPLY (
                    SELECT TOP 1 latitude, longitude, updated_at
                    FROM ProviderLiveLocation
                    WHERE provider_user_id = COALESCE(n.sender_user_id, sp.user_id)
                      AND latitude IS NOT NULL
                      AND longitude IS NOT NULL
                ) prov_live
                OUTER APPLY (
                    SELECT TOP 1 latitude, longitude, created_at
                    FROM CurrentLocation
                    WHERE provider_user_id = COALESCE(n.sender_user_id, sp.user_id)
                      AND latitude IS NOT NULL
                      AND longitude IS NOT NULL
                    ORDER BY id DESC
                ) prov_hist
                WHERE n.user_id = @user_id
                ORDER BY n.created_at DESC
            `);

        await ensureRatingsSchema(pool);
        const senderIds = [
            ...new Set(
                result.recordset
                    .map((r) => Number(r.sender_user_id || r.request_resident_id))
                    .filter((id) => !Number.isNaN(id) && id > 0)
            ),
        ];
        const senderRatingsMap = new Map();
        if (senderIds.length > 0) {
            const ratingReq = pool.request();
            const placeholders = senderIds.map((id, idx) => {
                ratingReq.input(`suid_${idx}`, sql.Int, id);
                return `@suid_${idx}`;
            });
            const senderRatingsRes = await ratingReq.query(`
                SELECT
                    ratee_user_id,
                    COUNT(*) AS total_ratings,
                    ROUND(AVG(CAST(stars AS DECIMAL(4,2))), 1) AS average_rating
                FROM DeliveryRatings
                WHERE ratee_user_id IN (${placeholders.join(",")})
                GROUP BY ratee_user_id
            `);
            for (const rr of senderRatingsRes.recordset) {
                senderRatingsMap.set(Number(rr.ratee_user_id), {
                    average_rating: rr.average_rating != null ? Number(rr.average_rating) : 0.0,
                    total_ratings: Number(rr.total_ratings || 0),
                });
            }
        }

        // Format each notification to match Flutter contract
        const formattedNotifications = result.recordset.map((row) => {
            let requestKind = "Regular";
            let selectedDates = [];
            let extraDetails = "";
            let scheduledDays = [];
            let quantity = "";
            let shift = "";

            // Parse selected_days JSON from ServiceRequests if available
            if (row.request_selected_days && (row.request_selected_days.startsWith("{") || row.request_selected_days.startsWith("["))) {
                try {
                    const parsed = JSON.parse(row.request_selected_days);
                    if (parsed.request_kind) {
                        requestKind = parsed.request_kind;
                    }
                    if (Array.isArray(parsed.selected_dates)) {
                        selectedDates = parsed.selected_dates;
                    }
                    if (parsed.extra_details) {
                        extraDetails = parsed.extra_details;
                    }
                    if (Array.isArray(parsed.days) && parsed.days.length > 0) {
                        scheduledDays = parsed.days.map(d => (typeof d === 'string' ? d : (d.day_title || d.day || d.name || ''))).filter(Boolean);
                        const firstDay = parsed.days[0];
                        if (firstDay && typeof firstDay === 'object') {
                            if (firstDay.quantity) quantity = firstDay.quantity.toString();
                            if (Array.isArray(firstDay.shifts) && firstDay.shifts.length > 0) {
                                const sh = firstDay.shifts[0];
                                shift = (typeof sh === 'object' && sh.title) ? sh.title : sh.toString();
                            }
                        }
                    }
                } catch (e) {
                    // Ignore JSON parsing errors and use defaults
                }
            }

            // Also parse bracket metadata from row.message if present: [Days: ... | Qty: ... | Addr: ... | Notes: ...]
            let parsedDaysStr = scheduledDays.join(", ");
            let parsedQty = quantity;
            let parsedAddr = [row.resident_house_name, row.resident_area, row.resident_city].filter(Boolean).join(", ");
            let parsedNotes = extraDetails;

            if (row.message) {
                const daysMatch = row.message.match(/Days:\s*([^|\]]+)/i);
                if (daysMatch) parsedDaysStr = daysMatch[1].trim();

                const qtyMatch = row.message.match(/Qty:\s*([^|\]]+)/i);
                if (qtyMatch) parsedQty = qtyMatch[1].trim();

                const addrMatch = row.message.match(/Addr:\s*([^|\]]+)/i);
                if (addrMatch) parsedAddr = addrMatch[1].trim();

                const notesMatch = row.message.match(/Notes:\s*([^|\]]+)/i);
                if (notesMatch) parsedNotes = notesMatch[1].trim();
            }

            const mappedType = mapNotificationType(row.notification_type);
            const hasResCoords = (userRole === "RESIDENT" || row.request_id != null) &&
                row.resident_lat != null && row.resident_lon != null;
            const residentCoordinates = hasResCoords
                ? {
                    latitude: parseFloat(row.resident_lat),
                    longitude: parseFloat(row.resident_lon)
                }
                : null;

            let providerCoordinates = null;
            if (userRole === "RESIDENT" && (mappedType === "provider_near" || mappedType === "provider_arrived")) {
                const liveLat = row.prov_live_lat != null ? parseFloat(row.prov_live_lat) : null;
                const liveLon = row.prov_live_lon != null ? parseFloat(row.prov_live_lon) : null;
                const liveTs = row.prov_live_updated_at ? new Date(row.prov_live_updated_at).getTime() : 0;

                const histLat = row.prov_hist_lat != null ? parseFloat(row.prov_hist_lat) : null;
                const histLon = row.prov_hist_lon != null ? parseFloat(row.prov_hist_lon) : null;
                const histTs = row.prov_hist_updated_at ? new Date(row.prov_hist_updated_at).getTime() : 0;

                if (liveLat != null && liveLon != null && (histLat == null || liveTs >= histTs)) {
                    providerCoordinates = {
                        latitude: liveLat,
                        longitude: liveLon,
                        updated_at: row.prov_live_updated_at ? new Date(row.prov_live_updated_at).toISOString() : null
                    };
                } else if (histLat != null && histLon != null) {
                    providerCoordinates = {
                        latitude: histLat,
                        longitude: histLon,
                        updated_at: row.prov_hist_updated_at ? new Date(row.prov_hist_updated_at).toISOString() : null
                    };
                }
            }

            let distanceMeters = null;
            if (residentCoordinates && providerCoordinates) {
                distanceMeters = calculateDistanceMeters(
                    providerCoordinates.latitude,
                    providerCoordinates.longitude,
                    residentCoordinates.latitude,
                    residentCoordinates.longitude
                );
            } else if (row.message && (mappedType === "provider_near" || mappedType === "provider_left")) {
                const distMatch = row.message.match(/(\d+)\s*(?:m|meters)\b/i);
                if (distMatch) {
                    distanceMeters = parseInt(distMatch[1], 10);
                }
            }

            const isExtraReq = requestKind === "Extra";
            const normalizedSelectedDates = isExtraReq
                ? normalizeExtraDates(selectedDates, row.request_status || "Pending")
                : selectedDates;
            const extraSummary = isExtraReq
                ? computeExtraGroupSummary(normalizedSelectedDates)
                : null;
            const effectiveRequestStatus = (isExtraReq && row.notification_type === "RequestPending" && extraSummary && extraSummary.pending_count > 0)
                ? "Pending"
                : (row.request_status || null);

            return {
                notification_id: row.notification_id,
                user_id: row.user_id,
                request_id: row.friend_request_id || row.request_id,
                friend_request_id: row.friend_request_id || null,
                notification_type: row.notification_type,
                type: mappedType,
                title: row.title || "",
                message: row.message || "",
                is_read: Boolean(row.is_read),
                resident_coordinates: residentCoordinates,
                provider_coordinates: providerCoordinates,
                distance_meters: distanceMeters,
                created_at: row.created_at
                    ? new Date(row.created_at).toLocaleString("en-US", {
                        timeZone: "UTC",
                        month: "short",
                        day: "numeric",
                        year: "numeric",
                        hour: "numeric",
                        minute: "2-digit",
                        hour12: true
                    })
                    : "",
                proposal_date: row.service_date ? (typeof row.service_date === 'string' ? row.service_date.substring(0, 10) : new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Karachi' }).format(new Date(row.service_date))) : null,
                service_date: row.service_date ? (typeof row.service_date === 'string' ? row.service_date.substring(0, 10) : new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Karachi' }).format(new Date(row.service_date))) : null,
                sender_user_id: row.sender_user_id || (row.notification_type === "RequestPending" ? row.request_resident_id : null) || null,
                sender_name: row.sender_user_name || (row.notification_type === "RequestPending" ? row.resident_user_name : null) || null,
                sender_image: row.sender_user_image || (row.notification_type === "RequestPending" ? row.resident_user_image : null) || null,
                sender_average_rating: (senderRatingsMap.get(Number(row.sender_user_id || row.request_resident_id)) || {}).average_rating ?? 0.0,
                sender_total_ratings: (senderRatingsMap.get(Number(row.sender_user_id || row.request_resident_id)) || {}).total_ratings ?? 0,
                provider_image: row.provider_user_image || null,
                resident_image: row.resident_user_image || null,
                proposed_provider_id: row.sender_user_id || null,
                proposed_provider_name: row.sender_user_name || null,
                proposed_provider_image: row.sender_user_image || null,
                service_name: row.service_name || null,
                quantity: parsedQty || null,
                delivery_days: parsedDaysStr || null,
                delivery_address: parsedAddr || null,
                notes: parsedNotes || null,
                shift: shift || null,
                request_status: effectiveRequestStatus,
                request_kind: requestKind,
                selected_dates: normalizedSelectedDates,
                extra_group_status: extraSummary ? extraSummary.group_status : null,
                extra_counts: extraSummary
                    ? {
                        total: extraSummary.total_count,
                        pending: extraSummary.pending_count,
                        accepted: extraSummary.accepted_count,
                        rejected: extraSummary.rejected_count,
                    }
                    : null,
                extra_summary_lines: isExtraReq ? buildExtraSummaryLines(normalizedSelectedDates) : [],
                extra_details: extraDetails,
                related_notification_id: row.related_notification_id || null,
                arrangement_status: row.arrangement_status || null,
                termination_id: row.term_id || null,
                termination_status: row.term_status || null,
                termination_reason: row.term_reason || null,
                termination_initiator_id: row.term_initiator_user_id || null,
                termination_initiator_role: row.term_initiator_role || null,
                termination_recipient_id: row.term_recipient_user_id || null,
                termination_recipient_role: row.term_recipient_role || null,
                is_termination_recipient: Boolean(row.term_recipient_user_id && row.term_recipient_user_id === userId),
                attendance_id: row.da_attendance_id || null,
                attendance_status: row.da_attendance_status || null,
                confirmation_deadline: row.da_confirmation_deadline ? new Date(row.da_confirmation_deadline).toISOString() : null,
                seconds_remaining: (row.da_attendance_status === "Awaiting Resident" && row.da_seconds_remaining != null)
                    ? Math.max(0, parseInt(row.da_seconds_remaining, 10) || 0)
                    : null,
                billable_quantity: row.da_billable_quantity != null ? parseFloat(row.da_billable_quantity) : null,
                unit_price: row.da_unit_price != null ? parseFloat(row.da_unit_price) : null,
                price_unit: row.da_price_unit || null,
                provider_confirmed: row.da_provider_confirmed == null ? null : Boolean(row.da_provider_confirmed),
                provider_confirmed_at: row.da_provider_confirmed_at ? new Date(row.da_provider_confirmed_at).toISOString() : null,
                resident_confirmed: row.da_resident_confirmed == null ? null : Boolean(row.da_resident_confirmed),
                resident_confirmed_at: row.da_resident_confirmed_at ? new Date(row.da_resident_confirmed_at).toISOString() : null,
                auto_confirmed_at: row.da_auto_confirmed_at ? new Date(row.da_auto_confirmed_at).toISOString() : null,
                dispute_reason: row.da_dispute_reason || null,
                termination_request_date: row.term_created_at
                    ? new Date(row.term_created_at).toLocaleString("en-US", {
                        timeZone: "UTC",
                        month: "short",
                        day: "numeric",
                        year: "numeric",
                        hour: "numeric",
                        minute: "2-digit",
                        hour12: true
                    })
                    : null,
                termination_responded_at: row.term_responded_at
                    ? new Date(row.term_responded_at).toISOString()
                    : null
            };
        });

        const unreadCount = formattedNotifications.filter(n => !n.is_read).length;

        return res.status(200).json({
            success: true,
            message: "Notifications retrieved successfully.",
            role: userRole,
            count: formattedNotifications.length,
            unread_count: unreadCount,
            notifications: formattedNotifications
        });

    } catch (error) {
        console.error("Error retrieving notifications:", error.message);
        return res.status(500).json({
            success: false,
            message: "Server error while retrieving notifications.",
            error: error.message
        });
    }
});

// ============================================================
// API 2: MARK NOTIFICATION AS READ
// ============================================================
// URL: POST /api/notifications/:notificationId/read
// Calling Screens:
//   - resident_notifications.dart (markRead)
//   - provider_notifications.dart (markRead)
// Purpose: Updates is_read = 1 for the specified notification.
// Validates notification existence and ownership if user_id is provided.
router.post("/:notificationId/read", async (req, res) => {
    const rawNotificationId = req.params.notificationId;
    const notificationId = parseInt(rawNotificationId, 10);
    const rawUserId = req.body.user_id;
    const userId = rawUserId ? parseInt(rawUserId, 10) : null;

    // Validate notificationId
    if (!rawNotificationId || isNaN(notificationId) || notificationId <= 0) {
        return res.status(400).json({
            success: false,
            message: "A valid numeric notificationId is required in URL."
        });
    }

    try {
        const pool = await poolPromise;

        // Check if notification exists
        const notifCheck = await pool.request()
            .input("notification_id", sql.Int, notificationId)
            .query(`
                SELECT notification_id, user_id, is_read
                FROM Notifications
                WHERE notification_id = @notification_id
            `);

        if (notifCheck.recordset.length === 0) {
            return res.status(404).json({
                success: false,
                message: "Notification not found."
            });
        }

        const notifRecord = notifCheck.recordset[0];

        // If user_id is supplied in body, verify ownership
        if (userId && !isNaN(userId) && notifRecord.user_id !== userId) {
            return res.status(403).json({
                success: false,
                message: "You are not authorized to update this notification."
            });
        }

        // Update only this specific notification
        await pool.request()
            .input("notification_id", sql.Int, notificationId)
            .query(`
                UPDATE Notifications
                SET is_read = 1
                WHERE notification_id = @notification_id
            `);

        const unreadRes = await pool.request()
            .input("user_id", sql.Int, notifRecord.user_id)
            .query("SELECT COUNT(*) AS unread_count FROM Notifications WHERE user_id = @user_id AND (is_read = 0 OR is_read IS NULL)");
        const unreadCount = unreadRes.recordset[0]?.unread_count || 0;

        return res.status(200).json({
            success: true,
            message: "Notification marked as read successfully.",
            notification_id: notificationId,
            unread_count: unreadCount
        });

    } catch (error) {
        console.error("Error marking notification as read:", error.message);
        return res.status(500).json({
            success: false,
            message: "Server error while updating notification.",
            error: error.message
        });
    }
});

// ============================================================
// API 3: GET UNREAD NOTIFICATIONS COUNT
// ============================================================
// URL: GET /api/notifications/:userId/unread-count
// Purpose: Returns the count of unread notifications for a user to display on the bell badge
router.get("/:userId/unread-count", async (req, res) => {
    const rawUserId = req.params.userId;
    const userId = parseInt(rawUserId, 10);
    if (!rawUserId || isNaN(userId) || userId <= 0) {
        return res.status(400).json({ success: false, unread_count: 0, message: "Valid numeric userId is required." });
    }
    try {
        const pool = await poolPromise;
        const userCheck = await pool.request()
            .input("user_id", sql.Int, userId)
            .query("SELECT user_id, role FROM Users WHERE user_id = @user_id");

        if (userCheck.recordset.length === 0) {
            return res.status(404).json({ success: false, unread_count: 0, message: "User not found." });
        }

        const userRole = (userCheck.recordset[0].role || "").trim().toUpperCase();
        const requestedRole = (req.query.role || "").trim().toUpperCase();
        if (requestedRole && userRole && requestedRole !== userRole) {
            return res.status(403).json({
                success: false,
                unread_count: 0,
                message: "User role mismatch for unread notifications."
            });
        }

        const result = await pool.request()
            .input("user_id", sql.Int, userId)
            .query("SELECT COUNT(*) AS unread_count FROM Notifications WHERE user_id = @user_id AND (is_read = 0 OR is_read IS NULL)");
        const unreadCount = result.recordset[0]?.unread_count || 0;
        return res.status(200).json({
            success: true,
            user_id: userId,
            role: userRole,
            unread_count: unreadCount
        });
    } catch (e) {
        return res.status(500).json({ success: false, unread_count: 0, error: e.message });
    }
});

module.exports = router;
