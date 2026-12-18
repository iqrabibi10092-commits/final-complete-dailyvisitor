const express = require("express");
const { sql, poolPromise } = require("../db");
const { getCachedClockSnapshot } = require("../utils/app_clock_service");
const { isOneTimeSubscription, formatYmdSafe } = require("../utils/one_time_subscription_helper");
const { normalizeExtraDates, buildExtraGroupedNotificationMessage } = require("../utils/extra_dates_helper");
const {
    normalizeShiftKey,
    canonicalShiftTitle,
    defaultTimesForShift,
    fetchProviderOfferedShiftsMap,
    computeOneHourWindow,
    isWindowContainedInShift
} = require("../utils/shift_validation");

const router = express.Router();

/**
 * Validates and formats a requested weekday/shift schedule against the
 * provider offering's ServiceProviderDetail configuration (or fallback ProviderShift
 * only when ServiceProviderDetail has no rows for that offering).
 */
async function validateAndFormatSchedule({
    pool,
    providerOfferingId,
    providerUserId,
    schedule,
    enforceStrictProviderConfig = true
}) {
    const offeredMap = await fetchProviderOfferedShiftsMap(pool, [providerOfferingId]);
    const providerDayMap = offeredMap.get(providerOfferingId);
    const providerHasConfig = Boolean(providerDayMap && providerDayMap.size > 0);

    let fallbackProviderShifts = [];
    if (!providerHasConfig) {
        const shiftsResult = await pool.request()
            .input("provider_user_id", sql.Int, providerUserId)
            .query(`
                SELECT
                    shift_id,
                    title,
                    CONVERT(varchar(5), from_time, 108) AS from_time,
                    CONVERT(varchar(5), to_time, 108) AS to_time
                FROM ProviderShift
                WHERE provider_id = @provider_user_id
            `);
        fallbackProviderShifts = shiftsResult.recordset;
    }

    let overallFromTime = null;
    let overallToTime = null;
    const formattedDays = [];

    if (!Array.isArray(schedule) || schedule.length === 0) {
        return {
            formattedDays,
            overallFromTime: "06:00",
            overallToTime: "10:00"
        };
    }

    for (const item of schedule) {
        const dayTitle = (item && item.day_title ? item.day_title.toString().trim() : "") || "Monday";
        const dayLower = dayTitle.toLowerCase();
        const rawShifts = Array.isArray(item && item.shifts) ? item.shifts : [];
        const quantity = item && item.quantity != null ? item.quantity.toString() : "";

        const offeredForDay = providerHasConfig ? (providerDayMap.get(dayLower) || []) : [];

        if (enforceStrictProviderConfig && providerHasConfig) {
            if (offeredForDay.length === 0) {
                return {
                    error: `Selected provider is not available on ${dayTitle}.`
                };
            }
            if (rawShifts.length === 0) {
                return {
                    error: `Please select a valid shift for ${dayTitle}. Available shift(s): ${offeredForDay.map((o) => o.title).join(", ")}.`
                };
            }
        }

        const structuredShifts = [];
        const seenShiftKeys = new Set();

        for (const shiftEntry of rawShifts) {
            const rawTitle = typeof shiftEntry === "object" && shiftEntry !== null
                ? shiftEntry.title
                : shiftEntry;
            const reqTitle = canonicalShiftTitle(rawTitle);
            const reqKey = normalizeShiftKey(reqTitle);
            if (!reqKey || seenShiftKeys.has(reqKey)) continue;
            seenShiftKeys.add(reqKey);

            if (providerHasConfig) {
                const matched = offeredForDay.find((o) => o.shift_key === reqKey);
                if (!matched) {
                    if (enforceStrictProviderConfig) {
                        return {
                            error: `Selected provider does not offer ${reqTitle} shift on ${dayTitle}. Available shift(s): ${offeredForDay.map((o) => o.title).join(", ")}.`
                        };
                    }
                    continue;
                }
                structuredShifts.push({
                    title: matched.title,
                    from_time: matched.from_time,
                    to_time: matched.to_time
                });
            } else {
                const matched = fallbackProviderShifts.find(
                    (ps) => normalizeShiftKey(ps.title) === reqKey
                );
                const defaults = defaultTimesForShift(reqTitle);
                structuredShifts.push({
                    title: matched ? canonicalShiftTitle(matched.title) : reqTitle,
                    from_time: matched ? matched.from_time : ((typeof shiftEntry === "object" && shiftEntry && shiftEntry.from_time) || defaults.from_time),
                    to_time: matched ? matched.to_time : ((typeof shiftEntry === "object" && shiftEntry && shiftEntry.to_time) || defaults.to_time)
                });
            }
        }

        if (enforceStrictProviderConfig && providerHasConfig && structuredShifts.length === 0) {
            return {
                error: `Please select at least one offered shift for ${dayTitle}: ${offeredForDay.map((o) => o.title).join(", ")}.`
            };
        }

        for (const s of structuredShifts) {
            if (s.from_time && (!overallFromTime || s.from_time < overallFromTime)) {
                overallFromTime = s.from_time;
            }
            if (s.to_time && (!overallToTime || s.to_time > overallToTime)) {
                overallToTime = s.to_time;
            }
        }

        formattedDays.push({
            day_title: dayTitle,
            shifts: structuredShifts,
            quantity: quantity
        });
    }

    return {
        formattedDays,
        overallFromTime: overallFromTime || "06:00",
        overallToTime: overallToTime || "10:00"
    };
}

// ============================================================
// API 4: CREATE RESIDENT SERVICE REQUEST
// ============================================================
// URL: POST /api/resident/requests
// Calling Screens:
//   1. resident_search_providers.dart (Regular subscription request)
//   2. resident_extra_service.dart (Extra one-time service request)
// Purpose: Validates and saves a new service request in ServiceRequests,
// connects Resident, Provider, and SubService, preserves schedule in selected_days,
// and notifies the Provider in Notifications with 'RequestPending'.
// Database Tables:
//   - Reads: Users, SubService, ServiceProviders, ProviderShift, ServiceRequests
//   - Inserts: ServiceRequests, Notifications (via Database Transaction)
const createResidentServiceRequestHandler = async (req, res) => {
    // Connect to database pool
    const pool = await poolPromise;
    const transaction = new sql.Transaction(pool);

    try {
        // Step 1: Extract request fields submitted by Flutter frontend
        const {
            resident_id,
            provider_id,
            provider_user_id,
            subservice_id,
            sub_service_id,
            service_type,
            repeat_type,
            schedule,
            price,
            request_kind,
            parent_request_id,
            selected_dates,
            extra_details,
            start_date,
            availability_start_time
        } = req.body;

        let requestedWindow = null;
        if (availability_start_time !== undefined && availability_start_time !== null && availability_start_time.toString().trim() !== "") {
            requestedWindow = computeOneHourWindow(availability_start_time);
            if (!requestedWindow) {
                return res.status(400).json({
                    success: false,
                    message: "Invalid availability_start_time format. Use HH:mm or h:mm AM/PM."
                });
            }
        }

        // Step 2: Validate essential IDs & resolve Extra Service parent subscription
        const isExtra = (request_kind === "Extra") || !!parent_request_id;
        const resId = parseInt(resident_id, 10);
        let provId = parseInt(provider_id, 10);
        let subId = parseInt(subservice_id || sub_service_id, 10);
        const parentReqId = parent_request_id ? parseInt(parent_request_id, 10) : null;

        if (!resId || isNaN(resId)) {
            return res.status(400).json({
                success: false,
                message: "Valid resident_id is required."
            });
        }

        // If this is an Extra Service request, validate parent subscription ownership and resolve missing IDs
        if (isExtra && parentReqId) {
            const parentResult = await pool.request()
                .input("parent_req_id", sql.Int, parentReqId)
                .query(`
                    SELECT
                        sr.request_id,
                        sr.resident_id,
                        sr.provider_id,
                        sr.sub_service_id,
                        sr.service_price,
                        sr.price_unit,
                        sr.status,
                        sp.provider_id AS sp_provider_id,
                        sp.user_id AS sp_user_id
                    FROM ServiceRequests sr
                    LEFT JOIN ServiceProviders sp
                        ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
                    WHERE sr.request_id = @parent_req_id
                `);

            if (parentResult.recordset.length === 0) {
                return res.status(404).json({
                    success: false,
                    message: "Parent service subscription not found."
                });
            }

            const parentSr = parentResult.recordset[0];
            if (parentSr.resident_id !== resId) {
                return res.status(403).json({
                    success: false,
                    message: "Unauthorized: You do not own the parent subscription."
                });
            }

            // Derive provider and subservice from the verified parent subscription if omitted
            if (!provId || isNaN(provId)) {
                provId = parentSr.sp_provider_id || parentSr.provider_id;
            }
            if (!subId || isNaN(subId)) {
                subId = parentSr.sub_service_id;
            }
        }

        if (!provId || isNaN(provId)) {
            return res.status(400).json({
                success: false,
                message: "Valid provider_id is required."
            });
        }
        if (!subId || isNaN(subId)) {
            return res.status(400).json({
                success: false,
                message: "Valid subservice_id is required."
            });
        }

        // Step 3: Verify the Resident exists and has role 'RESIDENT'
        const residentResult = await pool.request()
            .input("resident_id", sql.Int, resId)
            .query(`
                SELECT user_id, user_name, role
                FROM Users
                WHERE user_id = @resident_id
            `);

        if (residentResult.recordset.length === 0) {
            return res.status(404).json({
                success: false,
                message: "Resident user not found."
            });
        }

        const residentUser = residentResult.recordset[0];
        if (residentUser.role.toUpperCase() !== "RESIDENT") {
            return res.status(403).json({
                success: false,
                message: "User is not authorized as a resident."
            });
        }

        // Step 4: Verify the SubService exists
        const subserviceResult = await pool.request()
            .input("subservice_id", sql.Int, subId)
            .query(`
                SELECT Id, name, service_name, unit
                FROM SubService
                WHERE Id = @subservice_id
            `);

        if (subserviceResult.recordset.length === 0) {
            return res.status(404).json({
                success: false,
                message: "Selected subservice does not exist."
            });
        }
        const subservice = subserviceResult.recordset[0];

        // Step 5: Verify Provider is registered for this exact subservice
        const providerResult = await pool.request()
            .input("provider_id", sql.Int, provId)
            .input("subservice_id", sql.Int, subId)
            .query(`
                SELECT TOP 1
                    sp.provider_id,
                    sp.user_id AS provider_user_id,
                    sp.unit_price,
                    sp.service_radius_km,
                    sp.is_active,
                    u.user_name AS provider_name,
                    u.role
                FROM ServiceProviders sp
                INNER JOIN Users u ON sp.user_id = u.user_id
                WHERE (sp.provider_id = @provider_id OR sp.user_id = @provider_id)
                  AND sp.subservice_id = @subservice_id
                  AND UPPER(LTRIM(RTRIM(u.role))) = 'PROVIDER'
                ORDER BY
                    CASE WHEN sp.provider_id = @provider_id THEN 0 ELSE 1 END,
                    sp.is_active DESC,
                    sp.provider_id DESC
            `);

        if (providerResult.recordset.length === 0) {
            return res.status(400).json({
                success: false,
                message: "Selected provider is not registered for this subservice."
            });
        }
        const providerData = providerResult.recordset[0];
        if (!providerData.is_active) {
            return res.status(400).json({
                success: false,
                message: "Selected provider offering is currently inactive and not accepting new service requests."
            });
        }
        provId = providerData.provider_id;
        const targetProviderUserId = providerData.provider_user_id;

        // Step 6: Prevent accidental duplicate pending requests
        if (!isExtra) {
            // Duplicate check for Regular requests
            const duplicateCheck = await pool.request()
                .input("resident_id", sql.Int, resId)
                .input("provider_id", sql.Int, provId)
                .input("subservice_id", sql.Int, subId)
                .query(`
                    SELECT TOP 1 request_id
                    FROM ServiceRequests
                    WHERE resident_id = @resident_id
                      AND provider_id = @provider_id
                      AND sub_service_id = @subservice_id
                      AND status = 'Pending'
                `);

            if (duplicateCheck.recordset.length > 0) {
                return res.status(409).json({
                    success: false,
                    message: "You already have a pending request for this service with this provider."
                });
            }
        } else {
            // Duplicate & lifecycle check for Extra requests: block if parent subscription is paused or ended
            const parentReqId = parent_request_id ? parseInt(parent_request_id, 10) : null;
            if (parentReqId && !isNaN(parentReqId)) {
                const parentSrRes = await pool.request()
                    .input("parent_req_id", sql.Int, parentReqId)
                    .query("SELECT selected_days, status FROM ServiceRequests WHERE request_id = @parent_req_id");
                if (parentSrRes.recordset.length > 0) {
                    const parentRow = parentSrRes.recordset[0];
                    try {
                        const parentParsed = JSON.parse(parentRow.selected_days || "{}");
                        const lcState = parentParsed && parentParsed.subscription_lifecycle && parentParsed.subscription_lifecycle.state;
                        if (lcState === "Paused" || lcState === "Ended") {
                            return res.status(400).json({
                                success: false,
                                message: lcState === "Ended"
                                    ? "Cannot request extra delivery: this subscription has ended."
                                    : "Cannot request extra delivery while this subscription is paused pending unsubscribe approval."
                            });
                        }
                    } catch (_) {}
                }
            }
            const incomingDates = Array.isArray(selected_dates)
                ? selected_dates.map(d => typeof d === "object" && d !== null ? (d.date || "") : d.toString()).filter(Boolean)
                : [];

            const extraCheckResult = await pool.request()
                .input("resident_id", sql.Int, resId)
                .input("provider_id", sql.Int, provId)
                .input("subservice_id", sql.Int, subId)
                .query(`
                    SELECT request_id, selected_days
                    FROM ServiceRequests
                    WHERE resident_id = @resident_id
                      AND provider_id = @provider_id
                      AND sub_service_id = @subservice_id
                      AND status = 'Pending'
                `);

            for (const row of extraCheckResult.recordset) {
                if (row.selected_days && row.selected_days.startsWith("{")) {
                    try {
                        const parsed = JSON.parse(row.selected_days);
                        if (parsed.request_kind === "Extra") {
                            const existingParentId = parsed.parent_request_id ? parseInt(parsed.parent_request_id, 10) : null;
                            const parentMatches = (parentReqId === null && existingParentId === null) ||
                                                  (parentReqId !== null && parentReqId === existingParentId);

                            if (parentMatches) {
                                const existingDates = Array.isArray(parsed.selected_dates)
                                    ? parsed.selected_dates.map(d => typeof d === "object" && d !== null ? (d.date || "") : d.toString()).filter(Boolean)
                                    : [];

                                const hasOverlappingDate = incomingDates.some(inDate => existingDates.includes(inDate));

                                if (hasOverlappingDate || (incomingDates.length === 0 && existingDates.length === 0)) {
                                    return res.status(409).json({
                                        success: false,
                                        message: "A pending extra request already exists for this service on the requested date(s)."
                                    });
                                }
                            }
                        }
                    } catch (parseErr) {
                        // ignore JSON parse error
                    }
                }
            }
        }

        // Step 7 & 8: Validate requested weekdays/shifts against ServiceProviderDetail
        // and build formatted schedule + overall from_time / to_time
        const validationResult = await validateAndFormatSchedule({
            pool,
            providerOfferingId: provId,
            providerUserId: targetProviderUserId,
            schedule,
            enforceStrictProviderConfig: !isExtra
        });

        if (validationResult.error) {
            return res.status(400).json({
                success: false,
                message: validationResult.error
            });
        }

        const { formattedDays, overallFromTime, overallToTime } = validationResult;

        // Enforce full 1-hour availability window containment inside provider's shift(s)
        if (requestedWindow && !isExtra && formattedDays.length > 0) {
            for (const dayObj of formattedDays) {
                const shifts = Array.isArray(dayObj.shifts) ? dayObj.shifts : [];
                const fitsAnyShift = shifts.some((s) =>
                    isWindowContainedInShift(
                        requestedWindow.start_minutes,
                        requestedWindow.end_minutes,
                        s.from_time,
                        s.to_time
                    )
                );
                if (!fitsAnyShift) {
                    return res.status(400).json({
                        success: false,
                        message: `Your 1-hour availability (${requestedWindow.start_time}–${requestedWindow.end_time}) must fall completely within the provider's offered shift on ${dayObj.day_title}.`
                    });
                }
            }
        }

        const effectiveFromTime = requestedWindow ? requestedWindow.start_time : overallFromTime;
        const effectiveToTime = requestedWindow ? requestedWindow.end_time : overallToTime;

        // Step 9: Build selected_days JSON matching existing project convention
        const requestStartDate = start_date || getCachedClockSnapshot().app_date;
        const isOneTimeReq = !isExtra && isOneTimeSubscription({
            request_kind: "Regular",
            service_type: service_type || "Regular",
            repeat_type: repeat_type || "Weekly",
        });
        const oneTimeYmd = isOneTimeReq ? formatYmdSafe(requestStartDate) : null;

        let normalizedExtraDates = [];
        let selectedDaysJson = "";
        if (isExtra) {
            normalizedExtraDates = normalizeExtraDates(selected_dates, "Pending");
            selectedDaysJson = JSON.stringify({
                request_kind: "Extra",
                service_type: service_type || "One-Time",
                repeat_type: repeat_type || "Weekly",
                days: formattedDays,
                availability_start_time: requestedWindow ? requestedWindow.start_time : null,
                availability_end_time: requestedWindow ? requestedWindow.end_time : null,
                extra_details: extra_details ? extra_details.toString().trim() : "",
                parent_request_id: parent_request_id ? parseInt(parent_request_id, 10) : null,
                selected_dates: normalizedExtraDates,
                cancelled_dates: [],
                visit_statuses: {}
            });
        } else {
            selectedDaysJson = JSON.stringify({
                request_kind: "Regular",
                service_type: service_type || "Regular",
                repeat_type: repeat_type || "Weekly",
                ...(oneTimeYmd ? {
                    one_time_date: oneTimeYmd,
                    end_date: oneTimeYmd,
                    expiry_date: oneTimeYmd,
                } : {}),
                days: formattedDays,
                availability_start_time: requestedWindow ? requestedWindow.start_time : null,
                availability_end_time: requestedWindow ? requestedWindow.end_time : null,
                extra_details: null,
                parent_request_id: null,
                selected_dates: [],
                cancelled_dates: [],
                visit_statuses: {}
            });
        }

        // Calculate numeric service price and price unit
        const parsedPrice = price != null ? parseFloat(price) : (providerData.unit_price || 0);
        const finalPrice = isNaN(parsedPrice) ? 0 : parsedPrice;
        const finalPriceUnit = subservice.unit || "unit";

        // Step 10: Start transaction to save ServiceRequests and Notifications safely
        await transaction.begin();

        // Insert into ServiceRequests
        const insertRequest = new sql.Request(transaction);
        const requestInsertResult = await insertRequest
            .input("resident_id", sql.Int, resId)
            .input("provider_id", sql.Int, provId)
            .input("sub_service_id", sql.Int, subId)
            .input("start_date", sql.Date, requestStartDate)
            .input("selected_days", sql.NVarChar(sql.MAX), selectedDaysJson)
            .input("from_time", sql.VarChar(5), effectiveFromTime)
            .input("to_time", sql.VarChar(5), effectiveToTime)
            .input("status", sql.NVarChar(20), "Pending")
            .input("service_price", sql.Decimal(10, 2), finalPrice)
            .input("price_unit", sql.VarChar(30), finalPriceUnit)
            .query(`
                INSERT INTO ServiceRequests
                (
                    resident_id,
                    provider_id,
                    sub_service_id,
                    start_date,
                    selected_days,
                    from_time,
                    to_time,
                    status,
                    created_at,
                    service_price,
                    price_unit
                )
                OUTPUT INSERTED.request_id
                VALUES
                (
                    @resident_id,
                    @provider_id,
                    @sub_service_id,
                    @start_date,
                    @selected_days,
                    CAST(@from_time AS time),
                    CAST(@to_time AS time),
                    @status,
                    CURRENT_TIMESTAMP,
                    @service_price,
                    @price_unit
                )
            `);

        const createdRequestId = requestInsertResult.recordset[0].request_id;

        // Step 11: Create Notification for Provider
        let residentDisplayName = "Resident";
        if (isExtra) {
            const resNameRes = await new sql.Request(transaction)
                .input("res_uid", sql.Int, resId)
                .query("SELECT TOP 1 user_name FROM Users WHERE user_id = @res_uid");
            if (resNameRes.recordset.length > 0 && resNameRes.recordset[0].user_name) {
                residentDisplayName = resNameRes.recordset[0].user_name;
            }
        }
        const notificationTitle = isExtra ? "New Extra Service Request" : "New service request";
        const notificationMessage = isExtra
            ? buildExtraGroupedNotificationMessage({
                residentName: residentDisplayName,
                subserviceName: subservice.name,
                normalizedDates: normalizedExtraDates,
            })
            : `A resident requested ${subservice.name}.`;

        const insertNotification = new sql.Request(transaction);
        await insertNotification
            .input("user_id", sql.Int, targetProviderUserId)
            .input("request_id", sql.Int, createdRequestId)
            .input("notification_type", sql.NVarChar(30), "RequestPending")
            .input("title", sql.NVarChar(100), notificationTitle)
            .input("message", sql.NVarChar(500), notificationMessage)
            .input("sender_user_id", sql.Int, resId)
            .query(`
                IF NOT EXISTS (
                    SELECT 1 FROM Notifications
                    WHERE request_id = @request_id
                      AND user_id = @user_id
                      AND notification_type = @notification_type
                )
                BEGIN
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
                    VALUES
                    (
                        @user_id,
                        @request_id,
                        @notification_type,
                        @title,
                        @message,
                        0,
                        CURRENT_TIMESTAMP,
                        @sender_user_id
                    )
                END
            `);

        // Commit transaction
        await transaction.commit();

        // Step 12: Return 201 Created response
        return res.status(201).json({
            success: true,
            message: isExtra ? "Extra service request sent to provider." : "Service request sent to provider.",
            request_id: createdRequestId,
            status: "Pending"
        });

    } catch (error) {
        // Rollback transaction if active
        try {
            await transaction.rollback();
        } catch (rbErr) {
            // Ignore rollback errors if transaction was not active
        }

        console.error("Error creating service request:", error.message);
        return res.status(500).json({
            success: false,
            message: "Server error while creating service request",
            error: error.message
        });
    }
};

// Register POST /requests
router.post("/requests", createResidentServiceRequestHandler);


// ============================================================
// API: UPDATE ACTIVE SERVICE DETAILS (PART A - STEP 2)
// ============================================================
// URL: PUT /api/resident/requests/:requestId
// Allows Resident to update permitted fields: quantity, service_price, schedule shifts/notes.
router.put("/requests/:requestId", async (req, res) => {
    try {
        const requestId = parseInt(req.params.requestId, 10);
        const rawUserId = req.headers["x-user-id"] || req.body.resident_id;
        const currentUserId = parseInt(rawUserId, 10);
        const { quantity, service_price, schedule, notes, start_date, repeat_type, availability_start_time } = req.body;

        let requestedWindow = null;
        if (availability_start_time !== undefined && availability_start_time !== null && availability_start_time.toString().trim() !== "") {
            requestedWindow = computeOneHourWindow(availability_start_time);
            if (!requestedWindow) {
                return res.status(400).json({
                    success: false,
                    message: "Invalid availability_start_time format. Use HH:mm or h:mm AM/PM."
                });
            }
        }

        if (!requestId || isNaN(requestId)) {
            return res.status(400).json({ success: false, message: "Valid requestId is required." });
        }
        if (!currentUserId || isNaN(currentUserId)) {
            return res.status(401).json({ success: false, message: "Valid authenticated user ID is required." });
        }

        const pool = await poolPromise;

        // Fetch request and verify resident ownership
        const srRes = await pool.request()
            .input("req_id", sql.Int, requestId)
            .query("SELECT * FROM ServiceRequests WHERE request_id = @req_id");

        if (srRes.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Service request not found." });
        }

        const sr = srRes.recordset[0];
        if (sr.resident_id !== currentUserId) {
            return res.status(403).json({ success: false, message: "Unauthorized: You do not own this service." });
        }

        const normalizedStatus = (sr.status || "").trim().toUpperCase();
        if (normalizedStatus === "CANCELLED" || normalizedStatus === "REJECTED") {
            return res.status(400).json({ success: false, message: "Cannot edit cancelled or rejected services." });
        }

        let parsed = {};
        try {
            parsed = JSON.parse(sr.selected_days || "{}");
        } catch (_) {
            parsed = {};
        }

        const lcState = parsed && parsed.subscription_lifecycle && parsed.subscription_lifecycle.state;
        if (lcState === "Paused" || lcState === "Ended") {
            return res.status(400).json({
                success: false,
                message: lcState === "Ended"
                    ? "Cannot edit a subscription that has ended."
                    : "Cannot edit a subscription while an unsubscribe request is pending."
            });
        }

        // Update quantity across schedule days if provided
        if (quantity != null && quantity !== "") {
            const numQty = parseFloat(quantity);
            if (!isNaN(numQty) && numQty > 0) {
                if (Array.isArray(parsed.days)) {
                    for (const d of parsed.days) {
                        d.quantity = numQty.toString();
                    }
                }
            }
        }

        // Update custom schedule if provided (validated against ServiceProviderDetail)
        if (Array.isArray(schedule) && schedule.length > 0) {
            const spLookup = await pool.request()
                .input("prov_id", sql.Int, sr.provider_id)
                .input("sub_id", sql.Int, sr.sub_service_id)
                .query(`
                    SELECT TOP 1 provider_id, user_id
                    FROM ServiceProviders
                    WHERE provider_id = @prov_id
                       OR (user_id = @prov_id AND subservice_id = @sub_id)
                       OR user_id = @prov_id
                    ORDER BY
                        CASE
                            WHEN provider_id = @prov_id THEN 0
                            WHEN user_id = @prov_id AND subservice_id = @sub_id THEN 1
                            ELSE 2
                        END,
                        is_active DESC,
                        provider_id DESC
                `);

            if (spLookup.recordset.length > 0) {
                const spInfo = spLookup.recordset[0];
                const editValidation = await validateAndFormatSchedule({
                    pool,
                    providerOfferingId: spInfo.provider_id,
                    providerUserId: spInfo.user_id,
                    schedule,
                    enforceStrictProviderConfig: (parsed.request_kind || "Regular") !== "Extra"
                });
                if (editValidation.error) {
                    return res.status(400).json({
                        success: false,
                        message: editValidation.error
                    });
                }
                parsed.days = editValidation.formattedDays;
            } else {
                parsed.days = schedule;
            }
        }

        if (repeat_type != null && repeat_type.toString().trim() !== "") {
            parsed.repeat_type = repeat_type.toString().trim();
        }

        if (requestedWindow) {
            const checkDays = Array.isArray(parsed.days) ? parsed.days : [];
            if ((parsed.request_kind || "Regular") !== "Extra" && checkDays.length > 0) {
                for (const dayObj of checkDays) {
                    const shifts = Array.isArray(dayObj.shifts) ? dayObj.shifts : [];
                    const fitsAnyShift = shifts.some((s) => {
                        const sTitle = typeof s === "object" && s !== null ? s.title : s;
                        const def = defaultTimesForShift(sTitle);
                        const fTime = (typeof s === "object" && s !== null && s.from_time) ? s.from_time : def.from_time;
                        const tTime = (typeof s === "object" && s !== null && s.to_time) ? s.to_time : def.to_time;
                        return isWindowContainedInShift(
                            requestedWindow.start_minutes,
                            requestedWindow.end_minutes,
                            fTime,
                            tTime
                        );
                    });
                    if (!fitsAnyShift) {
                        return res.status(400).json({
                            success: false,
                            message: `Your 1-hour availability (${requestedWindow.start_time}–${requestedWindow.end_time}) must fall completely within the provider's offered shift on ${dayObj.day_title}.`
                        });
                    }
                }
            }
            parsed.availability_start_time = requestedWindow.start_time;
            parsed.availability_end_time = requestedWindow.end_time;
        }

        if (notes != null) {
            parsed.extra_details = notes.toString();
        }
        if (isOneTimeSubscription(parsed)) {
            const updatedOneTimeDate = formatYmdSafe(start_date || sr.start_date || parsed.one_time_date || parsed.end_date);
            if (updatedOneTimeDate) {
                parsed.one_time_date = updatedOneTimeDate;
                parsed.end_date = updatedOneTimeDate;
                parsed.expiry_date = updatedOneTimeDate;
            }
        }

        // Requirement: Price cannot be edited by the resident. Always retain provider-defined sr.service_price.
        const newPrice = sr.service_price;

        const updateReq = pool.request()
            .input("req_id", sql.Int, requestId)
            .input("sd", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
            .input("price", sql.Decimal(10, 2), newPrice);

        let extraClauses = "";
        if (start_date) {
            updateReq.input("sdate", sql.Date, start_date);
            extraClauses += ", start_date = @sdate";
        }
        if (requestedWindow) {
            updateReq.input("ft", sql.VarChar(5), requestedWindow.start_time);
            updateReq.input("tt", sql.VarChar(5), requestedWindow.end_time);
            extraClauses += ", from_time = CAST(@ft AS time), to_time = CAST(@tt AS time)";
        }

        await updateReq.query(`
            UPDATE ServiceRequests
            SET selected_days = @sd,
                service_price = @price
                ${extraClauses}
            WHERE request_id = @req_id
        `);

        return res.status(200).json({
            success: true,
            message: "Service details updated successfully.",
            service: {
                request_id: requestId,
                service_price: newPrice,
                selected_days: parsed
            }
        });

    } catch (e) {
        console.error("Update service details error:", e);
        return res.status(500).json({ success: false, message: "Server error updating service.", error: e.message });
    }
});


// ============================================================
// API: CANCEL EXTRA SERVICE DATE
// ============================================================
// URL: POST /api/resident/requests/:requestId/extra-dates/:serviceDate/cancel
router.post("/requests/:requestId/extra-dates/:serviceDate/cancel", async (req, res) => {
    try {
        const requestId = parseInt(req.params.requestId, 10);
        const serviceDate = req.params.serviceDate;
        const residentId = parseInt(req.body.resident_id || req.headers["x-user-id"], 10);

        if (!requestId || isNaN(requestId)) {
            return res.status(400).json({ success: false, message: "Valid requestId is required." });
        }
        if (!serviceDate) {
            return res.status(400).json({ success: false, message: "Valid serviceDate is required." });
        }

        const pool = await poolPromise;
        const reqResult = await pool.request()
            .input("req_id", sql.Int, requestId)
            .query(`
                SELECT request_id, resident_id, provider_id, selected_days, status
                FROM ServiceRequests
                WHERE request_id = @req_id
            `);

        if (reqResult.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Service request not found." });
        }

        const sr = reqResult.recordset[0];
        if (residentId && sr.resident_id !== residentId) {
            return res.status(403).json({ success: false, message: "Unauthorized: You do not own this service request." });
        }

        let scheduleData = {};
        try {
            scheduleData = JSON.parse(sr.selected_days || "{}");
        } catch (_) {
            scheduleData = {};
        }

        if (!Array.isArray(scheduleData.cancelled_dates)) {
            scheduleData.cancelled_dates = [];
        }

        if (!scheduleData.cancelled_dates.includes(serviceDate)) {
            scheduleData.cancelled_dates.push(serviceDate);
        }

        if (!scheduleData.visit_statuses) {
            scheduleData.visit_statuses = {};
        }
        scheduleData.visit_statuses[serviceDate] = {
            ...(scheduleData.visit_statuses[serviceDate] || {}),
            status: "Cancelled",
            cancelled_at: new Date().toISOString(),
            cancelled_by: "Resident"
        };

        await pool.request()
            .input("req_id", sql.Int, requestId)
            .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(scheduleData))
            .query(`
                UPDATE ServiceRequests
                SET selected_days = @selected_days
                WHERE request_id = @req_id
            `);

        return res.status(200).json({
            success: true,
            message: "Extra service date cancelled successfully.",
            request_id: requestId,
            cancelled_date: serviceDate
        });
    } catch (e) {
        console.error("Cancel extra service date error:", e);
        return res.status(500).json({ success: false, message: "Server error cancelling extra service date.", error: e.message });
    }
});


module.exports = router;
