
const express = require("express");
const { sql, poolPromise } = require("../db");
const { getLifecycleInfo, formatTerminationRecord } = require("./subscription_termination");
const { getSharedAwayDatesForResident } = require("../utils/alternate_assignment_helper");
const { getOneTimeScheduledDate, isOneTimeSubscription } = require("../utils/one_time_subscription_helper");
const { isExtraDateAccepted, normalizeExtraDates } = require("../utils/extra_dates_helper");
const { fetchActivePausesMapByRequestIds, formatTemporaryPauseRow } = require("../utils/temporary_pause_service");
const {
    normalizeShiftKey,
    canonicalShiftTitle,
    fetchProviderOfferedShiftsMap,
    filterDayShiftsByProviderConfig
} = require("../utils/shift_validation");
const {
    ensureAttendanceSchema,
    processExpiredConfirmations,
    formatAttendanceRow,
    getAppTodayDateString,
} = require("../utils/attendance_service");

const router = express.Router();

// ============================================================
// Helper Function: Normalize Status Text
// ============================================================
// Ensures statuses like 'ACCEPTED', 'accepted', 'Pending', etc., are
// returned in title case ('Accepted', 'Pending', 'Rejected') for consistent UI rendering.
function normalizeStatus(status) {
    if (!status) return "Pending";
    const s = status.trim().toLowerCase();
    if (s === "accepted") return "Accepted";
    if (s === "rejected") return "Rejected";
    if (s === "pending") return "Pending";
    return status.charAt(0).toUpperCase() + status.slice(1).toLowerCase();
}

// ============================================================
// Helper Function: Get Day Name from YYYY-MM-DD
// ============================================================
function getDayName(dateStr) {
    if (!dateStr) return "";
    const cleanDate = dateStr.split("T")[0];
    const parts = cleanDate.split("-").map(Number);
    if (parts.length < 3 || isNaN(parts[0]) || isNaN(parts[1]) || isNaN(parts[2])) return "";
    const dateObj = new Date(Date.UTC(parts[0], parts[1] - 1, parts[2]));
    const days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
    return days[dateObj.getUTCDay()];
}

// ============================================================
// API 2: GET RESIDENT MY SERVICES
// ============================================================
// URL: GET /api/resident/services/:resident_id
// URL: GET /api/resident/services (supports ?resident_id=...)
// Calling Screen: resident_services.dart (ResidentServices)
// Purpose: Returns all service requests for a resident, including main service
// categories, subservice item details, assigned provider details, schedules, pricing,
// and visit status tracking. Groups extra service requests under their parent subscription
// and separates pending, accepted, and rejected requests.
// Database Tables: ServiceRequests, SubService, ServiceProviders, Users (Read)
const getResidentServicesHandler = async (req, res) => {
    try {
        // Step 1: Connect to the existing SQL Server pool
        const pool = await poolPromise;
        await ensureAttendanceSchema(pool);
        await processExpiredConfirmations(pool);

        // Step 2: Get resident_id from route parameters or query parameters
        const rawResidentId = req.params.resident_id || req.query.resident_id;
        const residentId = rawResidentId ? parseInt(rawResidentId, 10) : null;

        // Step 3: Build parameterized SQL query using the existing mssql pool
        const request = pool.request();
        let querySql = `
            SELECT
                sr.request_id,
                sr.resident_id,
                sr.provider_id,
                sr.sub_service_id,
                sr.start_date,
                sr.selected_days,
                CONVERT(varchar(5), sr.from_time, 108) AS from_time,
                CONVERT(varchar(5), sr.to_time, 108) AS to_time,
                sr.status,
                sr.created_at,
                sr.service_price,
                sr.price_unit,

                -- SubService details
                s.name AS subservice_name,
                s.service_name AS service_name,
                s.unit AS subservice_unit,

                -- Provider details
                sp.provider_id AS resolved_sp_provider_id,
                sp.user_id AS provider_user_id,
                sp.unit_price AS provider_unit_price,
                sp.is_active AS sp_is_active,
                u_prov.user_name AS provider_name,
                u_prov.contact_no AS provider_contact,
                u_prov.user_image AS provider_image,

                -- Resident address details
                addr.area AS resident_area,
                addr.city AS resident_city,
                addr.province AS resident_province,
                addr.title AS resident_address_title,

                -- Latest Subscription Termination Request details
                term.termination_id AS term_id,
                term.initiator_user_id AS term_initiator_user_id,
                term.initiator_role AS term_initiator_role,
                term.initiator_name AS term_initiator_name,
                term.recipient_user_id AS term_recipient_user_id,
                term.recipient_role AS term_recipient_role,
                term.recipient_name AS term_recipient_name,
                term.reason AS term_reason,
                term.status AS term_status,
                term.paused_from_date AS term_paused_from_date,
                term.created_at AS term_created_at,
                term.responded_at AS term_responded_at,
                term.responded_by_user_id AS term_responded_by_user_id

            FROM ServiceRequests sr
            LEFT JOIN SubService s 
                ON sr.sub_service_id = s.Id
            OUTER APPLY (
                SELECT TOP 1
                    sp.provider_id,
                    sp.user_id,
                    sp.unit_price,
                    sp.is_active
                FROM ServiceProviders sp
                WHERE sp.provider_id = sr.provider_id
                   OR (sp.user_id = sr.provider_id AND sp.subservice_id = sr.sub_service_id)
                   OR sp.user_id = sr.provider_id
                ORDER BY
                    CASE
                        WHEN sp.provider_id = sr.provider_id THEN 0
                        WHEN sp.user_id = sr.provider_id AND sp.subservice_id = sr.sub_service_id THEN 1
                        ELSE 2
                    END,
                    sp.is_active DESC,
                    sp.provider_id DESC
            ) sp
            LEFT JOIN Users u_prov 
                ON COALESCE(sp.user_id, sr.provider_id) = u_prov.user_id
            OUTER APPLY (
                SELECT TOP 1 area, city, province, title
                FROM Addresses
                WHERE user_id = sr.resident_id
                ORDER BY address_id DESC
            ) addr
            OUTER APPLY (
                SELECT TOP 1
                    tr.termination_id,
                    tr.request_id,
                    tr.initiator_user_id,
                    tr.initiator_role,
                    u_init.user_name AS initiator_name,
                    tr.recipient_user_id,
                    tr.recipient_role,
                    u_rec.user_name AS recipient_name,
                    tr.reason,
                    tr.status,
                    tr.paused_from_date,
                    tr.created_at,
                    tr.responded_at,
                    tr.responded_by_user_id
                FROM SubscriptionTerminationRequests tr
                INNER JOIN Users u_init ON tr.initiator_user_id = u_init.user_id
                INNER JOIN Users u_rec ON tr.recipient_user_id = u_rec.user_id
                WHERE tr.request_id = sr.request_id
                ORDER BY tr.created_at DESC, tr.termination_id DESC
            ) term
        `;

        // If residentId was provided, filter by resident_id parameter
        if (residentId && !isNaN(residentId)) {
            request.input("resident_id", sql.Int, residentId);
            querySql += ` WHERE sr.resident_id = @resident_id `;
        }

        querySql += ` ORDER BY sr.created_at ASC `;

        const result = await request.query(querySql);
        const rawRows = result.recordset;

        // Deduplicate by request_id defensively
        const seenRequestIds = new Set();
        const rows = [];
        for (const r of rawRows) {
            if (!seenRequestIds.has(r.request_id)) {
                seenRequestIds.add(r.request_id);
                rows.push(r);
            }
        }

        // Batch-fetch ServiceProviderDetail + ProviderShift config for all provider offerings
        const spProviderIds = rows.map(r => r.resolved_sp_provider_id).filter(Boolean);
        const offeredShiftsMap = await fetchProviderOfferedShiftsMap(pool, spProviderIds);
        const activePausesMap = await fetchActivePausesMapByRequestIds(pool, rows.map(r => r.request_id));
        const todayYmd = getAppTodayDateString();

        // Maps and lists to organize parent services and extra requests
        const parentMap = new Map();
        const parentServices = [];
        const extraRequestsList = [];

        // Step 4: Parse each service request row
        for (const row of rows) {
            let parsedDays = null;
            let requestKind = "Regular";
            let serviceType = "Regular";
            let repeatType = "Weekly";
            let scheduleList = [];
            let extraDetails = "";
            let parentRequestId = null;
            let selectedDates = [];
            let cancelledDates = [];
            let visitStatuses = {};

            // Parse selected_days JSON if present
            try {
                if (row.selected_days && (row.selected_days.startsWith("{") || row.selected_days.startsWith("["))) {
                    parsedDays = JSON.parse(row.selected_days);
                }
            } catch (e) {
                parsedDays = null;
            }

            if (parsedDays && typeof parsedDays === "object") {
                requestKind = parsedDays.request_kind || "Regular";
                serviceType = parsedDays.service_type || "Regular";
                repeatType = parsedDays.repeat_type || "Weekly";
                extraDetails = parsedDays.extra_details || "";
                parentRequestId = parsedDays.parent_request_id || null;
                selectedDates = parsedDays.selected_dates || [];
                cancelledDates = parsedDays.cancelled_dates || [];
                visitStatuses = parsedDays.visit_statuses || {};

                if (Array.isArray(parsedDays.days)) {
                    scheduleList = parsedDays.days;
                } else if (Array.isArray(parsedDays)) {
                    scheduleList = parsedDays;
                }
            } else if (typeof row.selected_days === "string" && row.selected_days.trim() && !row.selected_days.startsWith("{") && !row.selected_days.startsWith("[")) {
                // If it's a comma-separated list like "Monday,Wednesday,Friday"
                const daysArray = row.selected_days.split(",").map(d => d.trim()).filter(Boolean);
                scheduleList = daysArray.map(dayTitle => ({
                    day_title: dayTitle,
                    shifts: [
                        {
                            title: "General",
                            from_time: row.from_time || "06:00",
                            to_time: row.to_time || "10:00"
                        }
                    ],
                    quantity: ""
                }));
            }

            // Convert visit_statuses into an array of visit status objects
            const visitsList = [];
            if (visitStatuses && typeof visitStatuses === "object") {
                for (const [dateStr, vInfo] of Object.entries(visitStatuses)) {
                    visitsList.push({
                        service_date: dateStr,
                        status: normalizeStatus(vInfo.status || "Pending"),
                        unable_reason: vInfo.reason || "",
                        alternative_provider_id: vInfo.alternative_provider_id || vInfo.alternative_user_id || "",
                        proposed_alternative_provider_name: vInfo.proposed_alternative_provider_name || vInfo.alternative_user_name || "",
                        alternative_provider_name: vInfo.alternative_user_name || vInfo.proposed_alternative_provider_name || "",
                        actual_provider_id: vInfo.actual_provider_id || vInfo.alternative_user_id || ""
                    });
                }
            }

            const normalizedStatus = normalizeStatus(row.status);
            const latestTermRow = row.term_id
                ? {
                    termination_id: row.term_id,
                    request_id: row.request_id,
                    initiator_user_id: row.term_initiator_user_id,
                    initiator_role: row.term_initiator_role,
                    initiator_name: row.term_initiator_name,
                    recipient_user_id: row.term_recipient_user_id,
                    recipient_role: row.term_recipient_role,
                    recipient_name: row.term_recipient_name,
                    reason: row.term_reason,
                    status: row.term_status,
                    paused_from_date: row.term_paused_from_date,
                    created_at: row.term_created_at,
                    responded_at: row.term_responded_at,
                    responded_by_user_id: row.term_responded_by_user_id
                }
                : null;
            const lifecycle = getLifecycleInfo(row.selected_days, latestTermRow);
            const providerIsInactive = row.sp_is_active === false || row.sp_is_active === 0;
            const isSubscriptionEnded = Boolean(lifecycle.is_ended || providerIsInactive);
            const oneTimeDate = getOneTimeScheduledDate(parsedDays, row.start_date);
            const rawExpiryDate = oneTimeDate || (
                parsedDays && (parsedDays.end_date || parsedDays.expiry_date)
                    ? (parsedDays.end_date || parsedDays.expiry_date).toString().substring(0, 10)
                    : null
            );
            const isExpiredSubscription = Boolean(
                rawExpiryDate && rawExpiryDate < getAppTodayDateString()
            ) || normalizedStatus === "Expired";
            const effectiveStatus = isSubscriptionEnded
                ? "Ended"
                : (lifecycle.is_paused
                    ? "Paused"
                    : (isExpiredSubscription ? "Expired" : normalizedStatus));

            // Filter each day's shifts against the provider offering's ServiceProviderDetail config
            const providerDayMap = row.resolved_sp_provider_id
                ? offeredShiftsMap.get(row.resolved_sp_provider_id)
                : null;
            const providerHasConfig = Boolean(providerDayMap && providerDayMap.size > 0);

            if (requestKind !== "Extra" && Array.isArray(scheduleList) && scheduleList.length > 0) {
                scheduleList = scheduleList.map((dayEntry) => {
                    if (typeof dayEntry === "object" && dayEntry !== null && dayEntry.day_title) {
                        const dayLower = dayEntry.day_title.toString().trim().toLowerCase();
                        const offeredForDay = providerHasConfig ? (providerDayMap.get(dayLower) || []) : [];
                        const filteredShifts = filterDayShiftsByProviderConfig(
                            dayEntry.shifts,
                            offeredForDay,
                            providerHasConfig,
                            row.from_time,
                            row.to_time
                        );
                        return {
                            ...dayEntry,
                            shifts: filteredShifts
                        };
                    }
                    return dayEntry;
                });
            }

            // Extract delivery days, shift titles across all days, and quantity for the service
            const deliveryDays = [];
            const shiftTitles = [];
            const seenShiftKeys = new Set();
            let quantityVal = "";

            if (scheduleList && Array.isArray(scheduleList) && scheduleList.length > 0) {
                for (const d of scheduleList) {
                    if (typeof d === "string") {
                        if (!deliveryDays.includes(d)) deliveryDays.push(d);
                    } else if (d && d.day_title && !deliveryDays.includes(d.day_title)) {
                        deliveryDays.push(d.day_title);
                    }
                    if (d && d.quantity && !quantityVal) {
                        quantityVal = `${d.quantity} ${row.subservice_unit || row.price_unit || ""}`.trim();
                    }
                    if (d && Array.isArray(d.shifts) && d.shifts.length > 0) {
                        for (const sh of d.shifts) {
                            const rawTitle = typeof sh === "object" && sh !== null ? sh.title : sh;
                            const cleanTitle = canonicalShiftTitle(rawTitle);
                            const key = normalizeShiftKey(cleanTitle);
                            if (key && !seenShiftKeys.has(key)) {
                                seenShiftKeys.add(key);
                                shiftTitles.push(cleanTitle);
                            }
                        }
                    }
                }
            } else if (typeof row.selected_days === "string" && row.selected_days.trim() && !row.selected_days.startsWith("{") && !row.selected_days.startsWith("[")) {
                const rawDays = row.selected_days.split(",").map(s => s.trim()).filter(Boolean);
                for (const d of rawDays) {
                    if (!deliveryDays.includes(d)) deliveryDays.push(d);
                }
            }

            const shiftTitle = shiftTitles.join(", ");

            if (deliveryDays.length === 0) {
                if (repeatType && repeatType.toLowerCase() === "daily") {
                    deliveryDays.push("Every day");
                } else {
                    deliveryDays.push("Scheduled Days");
                }
            }

            // Extract extra item days (only Accepted dates are scheduled; preserve full metadata in all_selected_dates)
            const normalizedExtraDates = requestKind === "Extra"
                ? normalizeExtraDates(selectedDates, normalizedStatus)
                : [];
            const acceptedExtraDates = requestKind === "Extra"
                ? selectedDates.filter((d) => isExtraDateAccepted(d, normalizedStatus))
                : selectedDates;
            const extraDays = [];
            let extraQty = "1 " + (row.subservice_unit || row.price_unit || "Unit");
            if (Array.isArray(acceptedExtraDates) && acceptedExtraDates.length > 0) {
                for (const d of acceptedExtraDates) {
                    const dateVal = typeof d === "string" ? d : (d && d.date ? d.date : null);
                    if (dateVal) {
                        const dayName = getDayName(dateVal);
                        if (dayName && !extraDays.includes(dayName)) {
                            extraDays.push(dayName);
                        }
                    }
                    if (typeof d === "object" && d && d.quantity) {
                        extraQty = `${d.quantity} ${row.subservice_unit || row.price_unit || ""}`.trim();
                    }
                }
            }

            // Separate child extra requests from parent regular services
            if (requestKind === "Extra" && parentRequestId) {
                const extraEffectiveStatus = (selectedDates.length > 0 && acceptedExtraDates.length === 0)
                    ? (normalizedExtraDates.some((d) => d.status === "Pending") ? "Pending" : "Rejected")
                    : normalizedStatus;
                extraRequestsList.push({
                    request_id: row.request_id,
                    parent_request_id: parentRequestId,
                    item_name: extraDetails || row.subservice_name || row.service_name || "Extra Item",
                    status: isSubscriptionEnded ? "Ended" : extraEffectiveStatus,
                    provider_is_active: !providerIsInactive,
                    parent_is_ended: isSubscriptionEnded,
                    extra_details: extraDetails,
                    delivery_days: extraDays,
                    quantity: extraQty,
                    selected_dates: acceptedExtraDates,
                    all_selected_dates: normalizedExtraDates,
                    cancelled_dates: cancelledDates,
                    visits: visitsList
                });
            } else {
                const serviceItem = {
                    request_id: row.request_id,
                    resident_id: row.resident_id,
                    provider_id: row.provider_id,
                    service_provider_id: row.provider_id,
                    provider_user_id: row.provider_user_id || row.provider_id,
                    provider_name: row.provider_name || "Provider",
                    provider_contact: row.provider_contact || "",
                    provider_image: row.provider_image || null,
                    user_image: row.provider_image || null,
                    subservice_id: row.sub_service_id,
                    sub_service_id: row.sub_service_id,
                    subservice_name: row.subservice_name || "",
                    service_name: row.service_name || "",
                    unit: row.subservice_unit || "",
                    request_kind: requestKind,
                    service_type: serviceType,
                    repeat_type: repeatType,
                    status: effectiveStatus,
                    raw_status: normalizedStatus,
                    subscription_state: isSubscriptionEnded ? "Ended" : lifecycle.state,
                    is_paused: lifecycle.is_paused && !isSubscriptionEnded,
                    is_ended: isSubscriptionEnded,
                    provider_is_active: !providerIsInactive,
                    is_temporarily_paused_today: (activePausesMap.get(row.request_id) || []).some((p) => formatTemporaryPauseRow(p, todayYmd).is_paused_today),
                    active_temporary_pause: (() => {
                        const list = (activePausesMap.get(row.request_id) || []).map((p) => formatTemporaryPauseRow(p, todayYmd));
                        return list.find((p) => p.is_paused_today) || list[0] || null;
                    })(),
                    temporary_pauses: (activePausesMap.get(row.request_id) || []).map((p) => formatTemporaryPauseRow(p, todayYmd)),
                    termination_request: formatTerminationRecord(latestTermRow),
                    start_date: row.start_date,
                    one_time_date: oneTimeDate,
                    expiry_date: rawExpiryDate,
                    is_one_time: isOneTimeSubscription(parsedDays),
                    is_expired: isExpiredSubscription,
                    from_time: row.from_time,
                    to_time: row.to_time,
                    availability_start_time: (parsedDays && typeof parsedDays === "object" && !Array.isArray(parsedDays)) ? (parsedDays.availability_start_time || null) : null,
                    availability_end_time: (parsedDays && typeof parsedDays === "object" && !Array.isArray(parsedDays)) ? (parsedDays.availability_end_time || null) : null,
                    service_price: row.service_price !== null ? row.service_price : (row.provider_unit_price || 0),
                    unit_price: row.service_price !== null ? row.service_price : (row.provider_unit_price || 0),
                    price_unit: row.price_unit || row.subservice_unit || "unit",
                    address: (() => {
                        const rawParts = [
                            row.resident_address_title,
                            row.resident_area,
                            row.resident_city,
                            row.resident_province
                        ];
                        const seen = new Set();
                        const clean = [];
                        for (const p of rawParts) {
                            const s = (p || "").toString().trim();
                            if (!s || s.toLowerCase() === "not available") continue;
                            if (!seen.has(s.toLowerCase())) {
                                seen.add(s.toLowerCase());
                                clean.push(s);
                            }
                        }
                        return clean.join(", ");
                    })(),
                    area: row.resident_area || "",
                    city: row.resident_city || "",
                    selected_days: row.selected_days,
                    delivery_days: deliveryDays,
                    shift: shiftTitle || (row.from_time ? `${row.from_time} - ${row.to_time}` : "Morning"),
                    quantity: quantityVal || (row.subservice_unit || row.price_unit ? `1 ${row.subservice_unit || row.price_unit}` : ""),
                    schedule: scheduleList,
                    visits: visitsList,
                    shared_away_dates: getSharedAwayDatesForResident(parsedDays, row.resident_id),
                    extra_requests: []
                };

                parentMap.set(row.request_id, serviceItem);
                parentServices.push(serviceItem);
            }
        }

        // Attach extra requests to their respective parent subscriptions
        for (const extra of extraRequestsList) {
            if (parentMap.has(extra.parent_request_id)) {
                const parent = parentMap.get(extra.parent_request_id);
                if (parent.is_ended || parent.status === "Ended" || parent.provider_is_active === false) {
                    extra.status = "Ended";
                }
                if (extra.delivery_days.length === 0 && parent.delivery_days && parent.delivery_days.length > 0) {
                    extra.delivery_days = [...parent.delivery_days];
                }
                parent.extra_requests.push(extra);
            } else {
                // If parent is not in this result, keep it as a standalone request
                parentServices.push({
                    request_id: extra.request_id,
                    request_kind: "Extra",
                    status: extra.status,
                    item_name: extra.item_name,
                    extra_details: extra.extra_details,
                    delivery_days: extra.delivery_days,
                    quantity: extra.quantity,
                    selected_dates: extra.selected_dates,
                    cancelled_dates: extra.cancelled_dates,
                    visits: extra.visits,
                    extra_requests: []
                });
            }
        }

        // Also include accepted Resident-to-Resident shared services in Resident B's Weekly Schedule
        if (residentId && !isNaN(residentId)) {
            const sharedRes = await pool.request()
                .input("recipient_id", sql.Int, residentId)
                .query(`
                    SELECT
                        rna.arrangement_id,
                        rna.requester_user_id,
                        rna.recipient_user_id,
                        rna.service_request_id,
                        CONVERT(varchar(10), rna.service_date, 120) AS shared_service_date,
                        rna.shift_title AS arrangement_shift,
                        rna.status AS arrangement_status,
                        rna.created_at AS arrangement_created_at,
                        sr.provider_id,
                        sr.sub_service_id,
                        sr.start_date,
                        sr.selected_days,
                        CONVERT(varchar(5), sr.from_time, 108) AS from_time,
                        CONVERT(varchar(5), sr.to_time, 108) AS to_time,
                        sr.service_price,
                        sr.price_unit,
                        s.name AS subservice_name,
                        s.service_name AS service_name,
                        s.unit AS subservice_unit,
                        sp.user_id AS provider_user_id,
                        sp.unit_price AS provider_unit_price,
                        sp.is_active AS sp_is_active,
                        u_prov.user_name AS provider_name,
                        u_prov.contact_no AS provider_contact,
                        u_prov.user_image AS provider_image,
                        u_req.user_name AS requester_name,
                        u_req.user_image AS requester_image,
                        addr_rec.title AS rec_house_name,
                        addr_rec.area AS rec_area,
                        addr_rec.city AS rec_city,
                        addr_rec.province AS rec_province
                    FROM ResidentNeighbourArrangements rna
                    INNER JOIN ServiceRequests sr ON rna.service_request_id = sr.request_id
                    INNER JOIN SubService s ON sr.sub_service_id = s.Id
                    INNER JOIN Users u_req ON rna.requester_user_id = u_req.user_id
                    OUTER APPLY (
                        SELECT TOP 1
                            sp.provider_id,
                            sp.user_id,
                            sp.unit_price,
                            sp.is_active
                        FROM ServiceProviders sp
                        WHERE sp.provider_id = sr.provider_id
                           OR (sp.user_id = sr.provider_id AND sp.subservice_id = sr.sub_service_id)
                           OR sp.user_id = sr.provider_id
                        ORDER BY
                            CASE
                                WHEN sp.provider_id = sr.provider_id THEN 0
                                WHEN sp.user_id = sr.provider_id AND sp.subservice_id = sr.sub_service_id THEN 1
                                ELSE 2
                            END,
                            sp.is_active DESC,
                            sp.provider_id DESC
                    ) sp
                    LEFT JOIN Users u_prov ON COALESCE(sp.user_id, sr.provider_id) = u_prov.user_id
                    OUTER APPLY (
                        SELECT TOP 1 title, area, city, province
                        FROM Addresses
                        WHERE user_id = rna.recipient_user_id
                        ORDER BY address_id DESC
                    ) addr_rec
                    WHERE rna.recipient_user_id = @recipient_id
                      AND rna.status = 'Accepted'
                      AND UPPER(u_req.role) = 'RESIDENT'
                    ORDER BY rna.arrangement_id DESC
                `);

            const seenArrangementIds = new Set();
            for (const sRow of sharedRes.recordset) {
                if (seenArrangementIds.has(sRow.arrangement_id)) continue;
                seenArrangementIds.add(sRow.arrangement_id);

                let parsedJson = {};
                try {
                    if (sRow.selected_days && (sRow.selected_days.startsWith("{") || sRow.selected_days.startsWith("["))) {
                        const tmp = JSON.parse(sRow.selected_days);
                        parsedJson = Array.isArray(tmp) ? { days: tmp } : (tmp || {});
                    }
                } catch (_) {
                    parsedJson = {};
                }

                const sourceLifecycle = getLifecycleInfo(sRow.selected_days);
                if (sourceLifecycle.is_paused || sourceLifecycle.is_ended || sRow.sp_is_active === false || sRow.sp_is_active === 0) {
                    continue;
                }

                const arrEntry = (parsedJson.shared_arrangements && parsedJson.shared_arrangements[String(sRow.arrangement_id)]) || {};
                let sharedDays = Array.isArray(arrEntry.selected_days)
                    ? arrEntry.selected_days.map(d => d.toString().trim()).filter(Boolean)
                    : [];

                if (sharedDays.length === 0 && sRow.shared_service_date) {
                    const fallbackDay = getDayName(sRow.shared_service_date);
                    if (fallbackDay) sharedDays = [fallbackDay];
                }
                if (sharedDays.length === 0) {
                    sharedDays = ["Scheduled Days"];
                }

                const effectiveShift = canonicalShiftTitle((arrEntry.shift_title || sRow.arrangement_shift || "Morning").toString().trim());
                const unitStr = (sRow.price_unit || sRow.subservice_unit || "unit").toString().trim();
                const rawQty = (arrEntry.quantity || "1").toString().trim();
                const quantityDisplay = rawQty.toLowerCase().includes(unitStr.toLowerCase())
                    ? rawQty
                    : `${rawQty} ${unitStr}`.trim();

                const recAddrParts = [
                    sRow.rec_house_name,
                    sRow.rec_area,
                    sRow.rec_city,
                    sRow.rec_province
                ].map(v => (v || "").toString().trim()).filter(v => v.length > 0 && v !== "Not available");
                const recipientAddress = arrEntry.delivery_address || recAddrParts.join(", ");

                const sharedSchedule = sharedDays.map(dayTitle => ({
                    day_title: dayTitle,
                    shifts: [
                        {
                            title: effectiveShift,
                            from_time: sRow.from_time || "06:00",
                            to_time: sRow.to_time || "10:00"
                        }
                    ],
                    quantity: rawQty
                }));

                parentServices.push({
                    request_id: sRow.service_request_id,
                    source_request_id: sRow.service_request_id,
                    arrangement_id: sRow.arrangement_id,
                    is_shared_service: true,
                    shared_by_user_id: sRow.requester_user_id,
                    shared_by_name: sRow.requester_name || "Friend",
                    shared_by_image: sRow.requester_image || null,
                    resident_id: sRow.recipient_user_id,
                    provider_id: sRow.provider_id,
                    service_provider_id: sRow.provider_id,
                    provider_user_id: sRow.provider_user_id || sRow.provider_id,
                    provider_name: sRow.provider_name || "Provider",
                    provider_contact: sRow.provider_contact || "",
                    provider_image: sRow.provider_image || null,
                    user_image: sRow.provider_image || null,
                    subservice_id: sRow.sub_service_id,
                    sub_service_id: sRow.sub_service_id,
                    subservice_name: sRow.subservice_name || "",
                    service_name: sRow.service_name || sRow.subservice_name || "",
                    unit: sRow.subservice_unit || "",
                    request_kind: "Shared",
                    service_type: "Shared",
                    repeat_type: "Weekly",
                    status: "Accepted",
                    start_date: sRow.shared_service_date || sRow.start_date,
                    from_time: sRow.from_time || "06:00",
                    to_time: sRow.to_time || "10:00",
                    service_price: sRow.service_price !== null ? sRow.service_price : (sRow.provider_unit_price || 0),
                    unit_price: sRow.service_price !== null ? sRow.service_price : (sRow.provider_unit_price || 0),
                    price_unit: unitStr,
                    address: recipientAddress,
                    area: sRow.rec_area || "",
                    city: sRow.rec_city || "",
                    selected_days: JSON.stringify({ days: sharedSchedule }),
                    delivery_days: sharedDays,
                    shift: effectiveShift,
                    quantity: quantityDisplay,
                    instructions: arrEntry.instructions || "",
                    schedule: sharedSchedule,
                    visits: [],
                    extra_requests: []
                });
            }
        }

        // Optional filter by shift parameter
        const shiftFilter = normalizeShiftKey(req.query.shift);
        let returnedServices = parentServices;
        if (shiftFilter && shiftFilter !== "all") {
            returnedServices = parentServices.filter(s => {
                if (!s.schedule || !Array.isArray(s.schedule)) return false;
                return s.schedule.some(day => {
                    if (!day.shifts || !Array.isArray(day.shifts)) return false;
                    return day.shifts.some(sh => {
                        const titleKey = normalizeShiftKey(sh.title || sh);
                        return titleKey === shiftFilter;
                    });
                });
            });
        }

        // Separate parent services by status
        const acceptedServices = returnedServices.filter(s => s.status === "Accepted");
        const pausedServices = returnedServices.filter(s => s.status === "Paused");
        const endedServices = returnedServices.filter(s => s.status === "Ended");
        const expiredServices = returnedServices.filter(s => s.status === "Expired");
        const pendingServices = returnedServices.filter(s => s.status === "Pending");
        const rejectedServices = returnedServices.filter(s => s.status === "Rejected");

        // Step 5: Send JSON response
        const todayStr = getAppTodayDateString();
        const reqIds = returnedServices.map(s => s.request_id).filter(Boolean);
        const todayAttMap = new Map();
        const rnaByRequestMap = new Map();
        if (reqIds.length > 0) {
            const attRes = await pool.request()
                .input("ddate", sql.Date, todayStr)
                .query(`
                    SELECT *, DATEDIFF(second, SYSUTCDATETIME(), confirmation_deadline) AS seconds_remaining
                    FROM DeliveryAttendances
                    WHERE delivery_date = @ddate
                      AND request_id IN (${reqIds.join(",")})
                `);
            for (const a of attRes.recordset) {
                todayAttMap.set(a.request_id, formatAttendanceRow(a));
            }

            const rnaRes = await pool.request()
                .query(`
                    SELECT
                        rna.arrangement_id,
                        rna.service_request_id,
                        rna.requester_user_id,
                        rna.recipient_user_id,
                        CONVERT(varchar(10), rna.service_date, 120) AS service_date,
                        rna.status,
                        u_rec.user_name AS recipient_name
                    FROM ResidentNeighbourArrangements rna
                    LEFT JOIN Users u_rec ON rna.recipient_user_id = u_rec.user_id
                    WHERE rna.service_request_id IN (${reqIds.join(",")})
                      AND rna.status IN ('Pending', 'Accepted')
                    ORDER BY rna.arrangement_id DESC
                `);
            for (const rna of rnaRes.recordset) {
                if (!rnaByRequestMap.has(rna.service_request_id)) {
                    rnaByRequestMap.set(rna.service_request_id, []);
                }
                rnaByRequestMap.get(rna.service_request_id).push(rna);
            }
        }
        for (const s of returnedServices) {
            const att = todayAttMap.get(s.request_id) || null;
            s.today_date = todayStr;
            s.today_attendance = att;
            s.today_attendance_status = att ? att.attendance_status : "Scheduled";

            if (!s.is_shared_service) {
                const altDeliveryStatuses = {};
                let parsedSel = {};
                try {
                    if (s.selected_days && (s.selected_days.startsWith("{") || s.selected_days.startsWith("["))) {
                        const tmp = JSON.parse(s.selected_days);
                        parsedSel = Array.isArray(tmp) ? {} : (tmp || {});
                    }
                } catch (_) {
                    parsedSel = {};
                }

                const visitStatusesObj = (parsedSel.visit_statuses && typeof parsedSel.visit_statuses === "object")
                    ? parsedSel.visit_statuses
                    : {};
                const sharedArrObj = (parsedSel.shared_arrangements && typeof parsedSel.shared_arrangements === "object")
                    ? parsedSel.shared_arrangements
                    : {};
                const rnaList = rnaByRequestMap.get(s.request_id) || [];

                const candidateDates = new Set(Object.keys(visitStatusesObj));
                for (const entry of Object.values(sharedArrObj)) {
                    if (entry && entry.service_date) candidateDates.add(String(entry.service_date).slice(0, 10));
                }
                for (const rna of rnaList) {
                    if (rna.service_date) candidateDates.add(String(rna.service_date).slice(0, 10));
                }

                for (const dStr of candidateDates) {
                    const vInfo = visitStatusesObj[dStr] || null;
                    const sharedEntry = Object.values(sharedArrObj).find(
                        (e) => e && e.service_date && String(e.service_date).slice(0, 10) === dStr &&
                            ((e.status || "").toLowerCase() === "pending" || (e.status || "").toLowerCase() === "accepted")
                    ) || null;
                    const rnaRow = rnaList.find((r) => r.service_date === dStr) || null;

                    const hasAlt = Boolean(
                        rnaRow ||
                        sharedEntry ||
                        (vInfo && (vInfo.alternative_user_id || vInfo.arrangement_id || vInfo.status === "Alternative Assigned" || vInfo.status === "Alternative Accepted"))
                    );
                    if (!hasAlt) continue;

                    const vStatusLower = (vInfo && vInfo.status ? vInfo.status : "").toString().trim().toLowerCase();
                    const isCompletedOnDate =
                        vStatusLower === "completed" ||
                        (dStr === todayStr && att && ["Awaiting Resident", "Confirmed", "Auto-confirmed"].includes(att.attendance_status));
                    const isReceivedOnDate =
                        vStatusLower === "received" ||
                        Boolean(vInfo && vInfo.received_at) ||
                        Boolean(sharedEntry && (sharedEntry.delivery_status || "").toLowerCase() === "received");
                    const isAcceptedOnDate =
                        (rnaRow && (rnaRow.status || "").toLowerCase() === "accepted") ||
                        (sharedEntry && (sharedEntry.status || "").toLowerCase() === "accepted") ||
                        vStatusLower === "alternative assigned" ||
                        vStatusLower === "alternative accepted";

                    let state = "Pending";
                    let label = "Shared – Awaiting Acceptance";
                    if (isCompletedOnDate) {
                        state = "Completed";
                        label = "Completed";
                    } else if (isReceivedOnDate) {
                        state = "Received";
                        label = "Received by Alternate Provider";
                    } else if (isAcceptedOnDate) {
                        state = "Accepted";
                        label = "Accepted by Alternate Provider";
                    }

                    altDeliveryStatuses[dStr] = {
                        state,
                        label,
                        arrangement_id: (rnaRow && rnaRow.arrangement_id) || (sharedEntry && sharedEntry.arrangement_id) || (vInfo && vInfo.arrangement_id) || null,
                        alternate_user_id: (rnaRow && rnaRow.recipient_user_id) || (sharedEntry && sharedEntry.recipient_user_id) || (vInfo && (vInfo.alternative_user_id || vInfo.actual_provider_id)) || null,
                        alternate_user_name: (rnaRow && rnaRow.recipient_name) || (sharedEntry && sharedEntry.recipient_name) || (vInfo && vInfo.alternative_user_name) || null,
                    };
                }

                s.alternate_delivery_statuses = altDeliveryStatuses;
            }
        }

        return res.status(200).json({
            success: true,
            message: "Resident services retrieved successfully",
            services: returnedServices,
            accepted: acceptedServices,
            paused: pausedServices,
            ended: endedServices,
            expired: expiredServices,
            pending: pendingServices,
            rejected: rejectedServices
        });

    } catch (error) {
        console.error("Error fetching resident services:", error.message);
        return res.status(500).json({
            success: false,
            message: "Server error while fetching resident services",
            error: error.message
        });
    }
};

// Register GET /services and GET /services/:resident_id
router.get("/services", getResidentServicesHandler);
router.get("/services/:resident_id", getResidentServicesHandler);

module.exports = router;
