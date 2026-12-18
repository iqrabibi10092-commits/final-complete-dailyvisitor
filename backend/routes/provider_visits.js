const express = require("express");
const { sql, poolPromise } = require("../db");
const { getCachedClockSnapshot } = require("../utils/app_clock_service");
const { getLifecycleInfo, shouldSkipDeliveryForLifecycle, isVisitRecordedForDate } = require("./subscription_termination");
const { resolveAlternateAssignmentForDate } = require("../utils/alternate_assignment_helper");
const { getOneTimeScheduledDate, isOneTimeSubscription, isOneTimeExpired } = require("../utils/one_time_subscription_helper");
const { isExtraDateAccepted } = require("../utils/extra_dates_helper");
const { fetchActivePausesMapByRequestIds, getTemporaryPauseStatusForDate } = require("../utils/temporary_pause_service");
const {
    normalizeShiftKey,
    canonicalShiftTitle,
    fetchProviderOfferedShiftsMap,
    filterDayShiftsByProviderConfig
} = require("../utils/shift_validation");
const {
    ensureAttendanceSchema,
    processExpiredConfirmations,
    markProviderCompleted,
    formatAttendanceRow,
} = require("../utils/attendance_service");
const { ensureRatingsSchema, formatRatingRow } = require("../utils/ratings_service");

const router = express.Router();

// ============================================================
// Helper: Calculate Geographic Distance in Kilometers (Haversine formula)
// ============================================================
function calculateDistanceKm(lat1, lon1, lat2, lon2) {
    if (lat1 == null || lon1 == null || lat2 == null || lon2 == null) {
        return null;
    }
    const nLat1 = parseFloat(lat1);
    const nLon1 = parseFloat(lon1);
    const nLat2 = parseFloat(lat2);
    const nLon2 = parseFloat(lon2);
    if (isNaN(nLat1) || isNaN(nLon1) || isNaN(nLat2) || isNaN(nLon2)) {
        return null;
    }
    const toRad = (value) => (value * Math.PI) / 180;
    const earthRadiusKm = 6371;
    const dLat = toRad(nLat2 - nLat1);
    const dLon = toRad(nLon2 - nLon1);
    const a =
        Math.sin(dLat / 2) * Math.sin(dLat / 2) +
        Math.cos(toRad(nLat1)) * Math.cos(toRad(nLat2)) *
        Math.sin(dLon / 2) * Math.sin(dLon / 2);
    const c = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
    return parseFloat((earthRadiusKm * c).toFixed(1));
}

// ============================================================
// Helper: Calculate Exact Geographic Distance in Meters (Haversine formula)
// ============================================================
function calculateDistanceMeters(lat1, lon1, lat2, lon2) {
    if (lat1 == null || lon1 == null || lat2 == null || lon2 == null) {
        return null;
    }
    const nLat1 = parseFloat(lat1);
    const nLon1 = parseFloat(lon1);
    const nLat2 = parseFloat(lat2);
    const nLon2 = parseFloat(lon2);
    if (isNaN(nLat1) || isNaN(nLon1) || isNaN(nLat2) || isNaN(nLon2)) {
        return null;
    }
    const toRad = (value) => (value * Math.PI) / 180;
    const earthRadiusMeters = 6371000;
    const dLat = toRad(nLat2 - nLat1);
    const dLon = toRad(nLon2 - nLon1);
    const a =
        Math.sin(dLat / 2) * Math.sin(dLat / 2) +
        Math.cos(toRad(nLat1)) * Math.cos(toRad(nLat2)) *
        Math.sin(dLon / 2) * Math.sin(dLon / 2);
    const c = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
    return earthRadiusMeters * c;
}

// ============================================================
// Helper: Get Local Date String (YYYY-MM-DD) in Application Timezone (Asia/Karachi, UTC+5)
// ============================================================
function getAppTodayDateString() {
    return getCachedClockSnapshot().app_date;
}

// ============================================================
// Helper: Get Local Time String (HH:mm) in Application Timezone (Asia/Karachi, UTC+5)
// ============================================================
function getAppCurrentTimeString() {
    return getCachedClockSnapshot().app_time;
}

// ============================================================
// Helper: Get Day Name from YYYY-MM-DD
// ============================================================
function getDayName(dateStr) {
    const [year, month, day] = dateStr.split("-").map(Number);
    const dateObj = new Date(Date.UTC(year, month - 1, day));
    const days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
    return days[dateObj.getUTCDay()];
}

// ============================================================
// Helper: Evaluate Time Window (including midnight boundary crossing)
// ============================================================
function evaluateTimeWindow(targetDate, todayStr, currentTimeStr, fromTime, toTime) {
    if (targetDate > todayStr) {
        return { isPastWindow: false, isInWindow: false, isFutureWindow: true };
    }
    if (targetDate < todayStr) {
        return { isPastWindow: true, isInWindow: false, isFutureWindow: false };
    }

    const crossesMidnight = toTime < fromTime;

    if (!crossesMidnight) {
        if (currentTimeStr < fromTime) {
            return { isPastWindow: false, isInWindow: false, isFutureWindow: true };
        } else if (currentTimeStr <= toTime) {
            return { isPastWindow: false, isInWindow: true, isFutureWindow: false };
        } else {
            return { isPastWindow: true, isInWindow: false, isFutureWindow: false };
        }
    } else {
        // Shift crosses midnight into next morning
        if (currentTimeStr >= fromTime) {
            return { isPastWindow: false, isInWindow: true, isFutureWindow: false };
        } else if (currentTimeStr <= toTime) {
            return { isPastWindow: false, isInWindow: true, isFutureWindow: false };
        } else {
            return { isPastWindow: false, isInWindow: false, isFutureWindow: true };
        }
    }
}

// ============================================================
// Helper: Resolve Provider Identity (maps user_id or provider_id to both)
// ============================================================
async function resolveProviderIdentity(pool, rawId) {
    const id = parseInt(rawId, 10);
    if (isNaN(id) || id <= 0) return null;

    // Check Users table first
    const userRes = await pool.request()
        .input("id", sql.Int, id)
        .query("SELECT user_id, user_name, role FROM Users WHERE user_id = @id");

    if (userRes.recordset.length > 0) {
        const u = userRes.recordset[0];
        if (u.role === "PROVIDER") {
            const spRes = await pool.request()
                .input("user_id", sql.Int, u.user_id)
                .query("SELECT TOP 1 provider_id FROM ServiceProviders WHERE user_id = @user_id");
            return {
                user_id: u.user_id,
                provider_id: spRes.recordset.length > 0 ? spRes.recordset[0].provider_id : null,
                user_name: u.user_name
            };
        }
    }

    // Check ServiceProviders table (if id passed was ServiceProviders.provider_id)
    const spCheck = await pool.request()
        .input("id", sql.Int, id)
        .query(`
            SELECT TOP 1 sp.provider_id, sp.user_id, u.user_name, u.role
            FROM ServiceProviders sp
            INNER JOIN Users u ON sp.user_id = u.user_id
            WHERE sp.provider_id = @id
        `);

    if (spCheck.recordset.length > 0) {
        const sp = spCheck.recordset[0];
        return {
            user_id: sp.user_id,
            provider_id: sp.provider_id,
            user_name: sp.user_name
        };
    }

    return null;
}

// ============================================================
// Core Logic: Fetch and Prioritize Visits for Provider and Date
// ============================================================
async function getPrioritizedVisits(pool, providerUserId, targetDate, providerIdOpt = null) {
    const todayStr = getAppTodayDateString();
    const currentTimeStr = getAppCurrentTimeString();
    const targetDayName = getDayName(targetDate);

    let resolvedUserId = providerUserId;
    let resolvedProviderId = providerIdOpt;
    if (!resolvedProviderId) {
        const ident = await resolveProviderIdentity(pool, providerUserId);
        if (ident) {
            resolvedUserId = ident.user_id;
            resolvedProviderId = ident.provider_id;
        }
    }

    let providerCoords = null;
    let providerName = "";

    // 1. Fetch authenticated provider's profile and own location
    const provInfo = await pool.request()
        .input("user_id", sql.Int, resolvedUserId)
        .query(`
            SELECT TOP 1 u.user_name, a.latitude, a.longitude
            FROM Users u
            LEFT JOIN Addresses a ON u.user_id = a.user_id
            WHERE u.user_id = @user_id
            ORDER BY a.address_id DESC
        `);

    if (provInfo.recordset.length > 0) {
        providerName = provInfo.recordset[0].user_name || "";
        if (provInfo.recordset[0].latitude != null && provInfo.recordset[0].longitude != null) {
            providerCoords = {
                latitude: parseFloat(provInfo.recordset[0].latitude),
                longitude: parseFloat(provInfo.recordset[0].longitude)
            };
        }
    }

    // 2. Query active accepted service requests for this provider
    const result = await pool.request()
        .input("resolved_user_id", sql.Int, resolvedUserId)
        .input("resolved_provider_id", sql.Int, resolvedProviderId)
        .query(`
            SELECT
                sr.request_id,
                sr.resident_id,
                sr.provider_id,
                sr.sub_service_id,
                CONVERT(varchar(10), sr.start_date, 120) AS start_date,
                sr.selected_days,
                CONVERT(varchar(5), sr.from_time, 108) AS from_time,
                CONVERT(varchar(5), sr.to_time, 108) AS to_time,
                sr.status,
                sr.created_at,
                sr.service_price,
                sr.price_unit,

                s.name AS subservice_name,
                s.service_name AS parent_service_name,
                s.unit AS subservice_unit,

                u_res.user_name AS resident_name,
                u_res.contact_no AS resident_contact,
                u_res.user_email AS resident_email,
                u_res.user_image AS resident_image,

                addr_res.latitude AS resident_lat,
                addr_res.longitude AS resident_lon,
                addr_res.title AS resident_house_name,
                addr_res.area AS resident_area,
                addr_res.city AS resident_city,

                sp.provider_id AS resolved_sp_provider_id,
                sp.user_id AS provider_user_id,
                sp.service_radius_km,
                sp.is_active AS sp_is_active,
                u_prov.user_name AS provider_name,

                addr_prov.latitude AS provider_lat,
                addr_prov.longitude AS provider_lon

            FROM ServiceRequests sr

            OUTER APPLY (
                SELECT TOP 1
                    sp.provider_id,
                    sp.user_id,
                    sp.service_radius_km,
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

            INNER JOIN SubService s
                ON sr.sub_service_id = s.Id

            INNER JOIN Users u_res
                ON sr.resident_id = u_res.user_id

            INNER JOIN Users u_prov
                ON COALESCE(sp.user_id, sr.provider_id) = u_prov.user_id

            OUTER APPLY (
                SELECT TOP 1 *
                FROM Addresses
                WHERE user_id = sr.resident_id
                ORDER BY address_id DESC
            ) addr_res

            OUTER APPLY (
                SELECT TOP 1 *
                FROM Addresses
                WHERE user_id = sp.user_id
                ORDER BY address_id DESC
            ) addr_prov

            WHERE
                (
                    sp.user_id = @resolved_user_id
                    OR sr.provider_id = @resolved_user_id
                    OR (@resolved_provider_id IS NOT NULL AND sr.provider_id = @resolved_provider_id)
                    OR sr.selected_days LIKE '%"actual_provider_id":' + CAST(@resolved_user_id AS varchar) + '%'
                    OR (@resolved_provider_id IS NOT NULL AND sr.selected_days LIKE '%"actual_provider_id":' + CAST(@resolved_provider_id AS varchar) + '%')
                    OR sr.selected_days LIKE '%"alternative_user_id":' + CAST(@resolved_user_id AS varchar) + '%'
                    OR (@resolved_provider_id IS NOT NULL AND sr.selected_days LIKE '%"alternative_user_id":' + CAST(@resolved_provider_id AS varchar) + '%')
                    OR sr.selected_days LIKE '%"proposed_provider_id":' + CAST(@resolved_user_id AS varchar) + '%'
                    OR (@resolved_provider_id IS NOT NULL AND sr.selected_days LIKE '%"proposed_provider_id":' + CAST(@resolved_provider_id AS varchar) + '%')
                )
                AND sr.status IN ('Accepted', 'In Progress')
        `);

    const rawRows = result.recordset;
    const seenRequestIds = new Set();
    const rows = [];
    for (const r of rawRows) {
        if (!seenRequestIds.has(r.request_id)) {
            seenRequestIds.add(r.request_id);
            rows.push(r);
        }
    }

    const offeredShiftsMap = await fetchProviderOfferedShiftsMap(
        pool,
        rows.map((r) => r.resolved_sp_provider_id).filter(Boolean)
    );

    await ensureAttendanceSchema(pool);
    await processExpiredConfirmations(pool);

    const attendanceByReqId = new Map();
    if (rows.length > 0) {
        const reqIds = rows.map((r) => r.request_id).filter(Boolean);
        if (reqIds.length > 0) {
            await ensureRatingsSchema(pool);
            const attRes = await pool.request()
                .input("ddate", sql.Date, targetDate)
                .input("prov_uid", sql.Int, providerUserId)
                .query(`
                    SELECT
                        da.*,
                        DATEDIFF(second, SYSUTCDATETIME(), da.confirmation_deadline) AS seconds_remaining,
                        dr.rating_id AS my_rating_id,
                        dr.stars AS my_rating_stars,
                        dr.comment AS my_rating_comment,
                        dr.created_at AS my_rating_created_at,
                        dr.updated_at AS my_rating_updated_at
                    FROM DeliveryAttendances da
                    LEFT JOIN DeliveryRatings dr
                        ON da.attendance_id = dr.attendance_id
                       AND dr.rater_user_id = @prov_uid
                    WHERE da.delivery_date = @ddate
                      AND da.request_id IN (${reqIds.join(",")})
                `);
            for (const a of attRes.recordset) {
                const formattedAtt = formatAttendanceRow(a);
                formattedAtt.my_rating = a.my_rating_id
                    ? formatRatingRow({
                        rating_id: a.my_rating_id,
                        attendance_id: a.attendance_id,
                        request_id: a.request_id,
                        rater_user_id: providerUserId,
                        ratee_user_id: a.resident_id,
                        rater_role: "PROVIDER",
                        service_name: a.service_name,
                        delivery_date: a.delivery_date,
                        stars: a.my_rating_stars,
                        comment: a.my_rating_comment,
                        created_at: a.my_rating_created_at,
                        updated_at: a.my_rating_updated_at,
                    })
                    : null;
                attendanceByReqId.set(a.request_id, formattedAtt);
            }
        }
    }

    const activePausesMap = await fetchActivePausesMapByRequestIds(
        pool,
        rows.map((r) => r.request_id)
    );

    const visits = [];
    const seenVisitKeys = new Set();

    for (const row of rows) {
        if (!providerName && row.provider_name) {
            providerName = row.provider_name;
        }

        // Service start date filter
        if (row.start_date && row.start_date > targetDate) {
            continue;
        }

        let parsed = null;
        try {
            if (row.selected_days && (row.selected_days.startsWith("{") || row.selected_days.startsWith("["))) {
                parsed = JSON.parse(row.selected_days);
            }
        } catch (e) {
            parsed = null;
        }

        let isScheduledForDate = false;
        let time = row.from_time || "06:00";
        let toTime = row.to_time || "10:00";
        let shiftTitle = "Morning";
        let quantity = "1 " + (row.subservice_unit || row.price_unit || "Unit");
        let visitStatus = "Pending";
        let unableReason = null;
        let isAlternativeProvider = false;
        let isOriginalProvider = true;
        let v = null;

        if (parsed) {
            const cancelled = parsed.cancelled_dates || [];
            if (Array.isArray(cancelled) && cancelled.includes(targetDate)) {
                continue;
            }

            // Check visit status for targetDate
            const visitStatuses = parsed.visit_statuses || {};
            v = visitStatuses[targetDate] || null;

            if (shouldSkipDeliveryForLifecycle(parsed, targetDate, v, activePausesMap.get(row.request_id))) {
                continue;
            }
            if ((row.sp_is_active === false || row.sp_is_active === 0) && !isVisitRecordedForDate(v)) {
                continue;
            }
            if (isOneTimeSubscription(parsed)) {
                const oneTimeDate = getOneTimeScheduledDate(parsed, row.start_date);
                if (oneTimeDate && targetDate !== oneTimeDate && !isVisitRecordedForDate(v)) {
                    continue;
                }
            }

            if (v) {
                const actualProv = v.actual_provider_id || v.alternative_user_id || v.proposed_provider_id;
                const isAssignedAlternative = (actualProv === resolvedUserId || (resolvedProviderId && actualProv === resolvedProviderId));
                const isOriginal = (row.provider_user_id === resolvedUserId || (resolvedProviderId && row.provider_id === resolvedProviderId) || row.provider_id === resolvedUserId);

                if (isAssignedAlternative) {
                    if (v.status === "Alternative Proposed" || v.status === "Alternative Rejected") {
                        continue;
                    }
                    isAlternativeProvider = true;
                    isOriginalProvider = false;
                    visitStatus = (v.status === "Alternative Accepted" || v.status === "Alternative Assigned") ? "Accepted" : v.status;
                    unableReason = v.reason || null;
                } else if (isOriginal) {
                    if (v.status === "Alternative Accepted" || v.status === "Alternative Assigned" || v.accepted_at != null || (actualProv !== resolvedUserId && (resolvedProviderId == null || actualProv !== resolvedProviderId) && v.status !== "Alternative Proposed" && v.status !== "Alternative Rejected")) {
                        continue;
                    }
                    if (v.status === "Alternative Proposed" || v.status === "Alternative Rejected") {
                        continue;
                    }
                }

                if (v.status && v.status !== "Alternative Accepted" && v.status !== "Alternative Assigned" && v.status !== "Alternative Proposed") {
                    visitStatus = v.status;
                    unableReason = v.reason || null;
                }
            }

            if (visitStatus === "Cancelled") {
                continue;
            }

            const scheduleOccurrences = [];

            if (parsed.request_kind === "Extra") {
                const selectedDates = parsed.selected_dates || [];
                for (const d of selectedDates) {
                    const dateVal = typeof d === "string" ? d : d.date;
                    if (dateVal === targetDate && (isExtraDateAccepted(d, row.status) || isVisitRecordedForDate(v))) {
                        let extraQty = quantity;
                        if (typeof d === "object" && d.quantity) {
                            extraQty = `${d.quantity} ${row.subservice_unit || row.price_unit || ""}`.trim();
                        }
                        scheduleOccurrences.push({
                            time: row.from_time || "06:00",
                            toTime: row.to_time || "10:00",
                            shiftTitle: "Morning",
                            quantity: extraQty
                        });
                        break;
                    }
                }
            } else {
                // Regular recurring subscription
                const days = Array.isArray(parsed) ? parsed : (parsed.days || []);
                for (const day of days) {
                    if (day.day_title && day.day_title.trim().toLowerCase() === targetDayName.toLowerCase()) {
                        let dayQty = quantity;
                        if (day.quantity) {
                            dayQty = `${day.quantity} ${row.subservice_unit || row.price_unit || ""}`.trim();
                        }

                        const spProvId = row.resolved_sp_provider_id;
                        const providerDayMap = spProvId ? offeredShiftsMap.get(spProvId) : null;
                        const providerHasConfig = Boolean(providerDayMap && providerDayMap.size > 0);
                        const offeredForDay = providerHasConfig
                            ? (providerDayMap.get(targetDayName.toLowerCase()) || [])
                            : [];

                        const filteredShifts = filterDayShiftsByProviderConfig(
                            day.shifts,
                            offeredForDay,
                            providerHasConfig,
                            row.from_time,
                            row.to_time
                        );

                        for (const shiftObj of filteredShifts) {
                            scheduleOccurrences.push({
                                time: shiftObj.from_time || row.from_time || "06:00",
                                toTime: shiftObj.to_time || row.to_time || "10:00",
                                shiftTitle: canonicalShiftTitle(shiftObj.title),
                                quantity: dayQty
                            });
                        }
                        break;
                    }
                }
            }

            if (scheduleOccurrences.length === 0 && isAlternativeProvider) {
                scheduleOccurrences.push({
                    time: row.from_time || "06:00",
                    toTime: row.to_time || "10:00",
                    shiftTitle: (v && v.shift_title) ? v.shift_title : "Alternative Service",
                    quantity: quantity
                });
            }

            if (scheduleOccurrences.length === 0) {
                continue;
            }

            // Push an occurrence for each validated shift (deduplicated per request/date/normalized shift)
            for (const occ of scheduleOccurrences) {
                const occTime = occ.time;
                const occToTime = occ.toTime;
                const occShift = canonicalShiftTitle(occ.shiftTitle);
                const occQuantity = occ.quantity;

                // Deduplication guard
                const visitKey = `${row.request_id}_${targetDate}_${normalizeShiftKey(occShift) || occTime}`;
                if (seenVisitKeys.has(visitKey)) {
                    continue;
                }
                seenVisitKeys.add(visitKey);

                // Calculate Haversine geographic distance in kilometers
                const distanceKm = calculateDistanceKm(
                    providerCoords ? providerCoords.latitude : row.provider_lat,
                    providerCoords ? providerCoords.longitude : row.provider_lon,
                    row.resident_lat,
                    row.resident_lon
                );

                const houseTitle = row.resident_house_name ||
                    (row.resident_area ? `${row.resident_name}'s House (${row.resident_area})` : `${row.resident_name}'s House`);

                // Time window and overdue evaluation
                const timeWindow = evaluateTimeWindow(targetDate, todayStr, currentTimeStr, occTime, occToTime);

                let isInProgress = visitStatus === "In Progress";
                let isArrived = visitStatus === "Arrived";
                let isCompleted = visitStatus === "Completed";
                let isUnable = visitStatus === "Unable";
                let isOverdue = false;
                let isDueNow = false;
                let isUpcoming = false;

                if (!isInProgress && !isArrived && !isCompleted && !isUnable) {
                    if (timeWindow.isPastWindow) {
                        isOverdue = true;
                    } else if (timeWindow.isInWindow) {
                        isDueNow = true;
                        isUpcoming = true;
                    } else {
                        isUpcoming = true;
                    }
                }

                const effectiveDisplayStatus = isArrived ? "Arrived" : (isOverdue ? "Overdue" : visitStatus);

                const hasValidResidentCoords = row.resident_lat != null && row.resident_lon != null &&
                    !isNaN(parseFloat(row.resident_lat)) && !isNaN(parseFloat(row.resident_lon));

                const residentAddressParts = [row.resident_house_name, row.resident_area, row.resident_city].filter(Boolean);
                const destinationAddress = residentAddressParts.length > 0
                    ? residentAddressParts.join(", ")
                    : (hasValidResidentCoords ? "Delivery coordinates saved" : "Delivery address not configured by resident");

                let distanceDisplayStr = "Location unconfigured";
                if (distanceKm != null) {
                    distanceDisplayStr = `${distanceKm} km away`;
                } else if (hasValidResidentCoords) {
                    distanceDisplayStr = "Coordinates available";
                } else {
                    distanceDisplayStr = "Delivery address not configured by resident";
                }

                const altInfo = resolveAlternateAssignmentForDate(
                    parsed,
                    targetDate,
                    row.resident_id,
                    row.provider_user_id
                );
                const displayClientName = (altInfo.has_alternate_recipient && altInfo.alternate_recipient_name)
                    ? altInfo.alternate_recipient_name
                    : row.resident_name;
                const displayDestinationAddress = (altInfo.has_alternate_recipient && altInfo.alternate_delivery_address)
                    ? altInfo.alternate_delivery_address
                    : destinationAddress;

                visits.push({
                    visit_id: row.request_id,
                    request_id: row.request_id,
                    resident_id: row.resident_id,
                    client_name: displayClientName,
                    visitor_name: displayClientName,
                    resident_name: row.resident_name,
                    is_alternative_shared: Boolean(altInfo.has_alternate_recipient || altInfo.is_resident_shared_away),
                    shared_recipient_user_id: altInfo.alternate_recipient_user_id || altInfo.alternate_provider_user_id || null,
                    shared_recipient_name: altInfo.alternate_recipient_name || altInfo.alternate_provider_name || null,
                    resident_image: row.resident_image || null,
                    provider_image: row.provider_image || null,
                    attendance_id: attendanceByReqId.get(row.request_id)?.attendance_id || null,
                    my_rating: attendanceByReqId.get(row.request_id)?.my_rating || null,
                    attendance_status: attendanceByReqId.get(row.request_id)?.attendance_status || (isCompleted ? "Awaiting Resident" : "Scheduled"),
                    provider_confirmed: attendanceByReqId.get(row.request_id)?.provider_confirmed ?? isCompleted,
                    resident_confirmed: attendanceByReqId.get(row.request_id)?.resident_confirmed ?? null,
                    confirmation_deadline: attendanceByReqId.get(row.request_id)?.confirmation_deadline || null,
                    seconds_remaining: attendanceByReqId.get(row.request_id)?.seconds_remaining ?? null,
                    dispute_reason: attendanceByReqId.get(row.request_id)?.dispute_reason || null,
                    house_name: houseTitle,
                    area: row.resident_area || null,
                    city: row.resident_city || null,
                    resident_area: row.resident_area || null,
                    resident_city: row.resident_city || null,
                    service: row.subservice_name,
                    service_name: row.parent_service_name,
                    quantity: occQuantity,
                    service_date: targetDate,
                    date: targetDate,
                    time: occTime,
                    start_time: occTime,
                    to_time: occToTime,
                    end_time: occToTime,
                    shift: occShift,
                    status: effectiveDisplayStatus,
                    visit_status: visitStatus,
                    reason: unableReason,
                    is_in_progress: isInProgress,
                    is_arrived: isArrived,
                    is_due_now: isDueNow,
                    is_upcoming: isUpcoming,
                    is_overdue: isOverdue,
                    is_completed: isCompleted,
                    is_unable: isUnable,
                    is_alternative_provider: isAlternativeProvider,
                    is_original_provider: isOriginalProvider,
                    is_location_configured: hasValidResidentCoords,
                    destination_coordinates: hasValidResidentCoords ? {
                        latitude: parseFloat(row.resident_lat),
                        longitude: parseFloat(row.resident_lon)
                    } : null,
                    visitor_coordinates: hasValidResidentCoords ? {
                        latitude: parseFloat(row.resident_lat),
                        longitude: parseFloat(row.resident_lon)
                    } : null,
                    destination_address: displayDestinationAddress,
                    distance_km: distanceKm,
                    distance_display: distanceDisplayStr,
                    resident_message: (v && v.resident_message) ? v.resident_message : null
                });
            }
            continue;
        } else if (typeof row.selected_days === "string" && row.selected_days.includes(targetDayName)) {
            isScheduledForDate = true;
        }

        if (!isScheduledForDate) {
            continue;
        }

        // Exclude cancelled visits
        if (visitStatus === "Cancelled") {
            continue;
        }

        // Deduplication guard
        const visitKey = `${row.request_id}_${targetDate}_${time}`;
        if (seenVisitKeys.has(visitKey)) {
            continue;
        }
        seenVisitKeys.add(visitKey);

        // Calculate Haversine geographic distance in kilometers
        const distanceKm = calculateDistanceKm(
            providerCoords ? providerCoords.latitude : row.provider_lat,
            providerCoords ? providerCoords.longitude : row.provider_lon,
            row.resident_lat,
            row.resident_lon
        );

        const houseTitle = row.resident_house_name ||
            (row.resident_area ? `${row.resident_name}'s House (${row.resident_area})` : `${row.resident_name}'s House`);

        // Time window and overdue evaluation
        const timeWindow = evaluateTimeWindow(targetDate, todayStr, currentTimeStr, time, toTime);

        let isInProgress = visitStatus === "In Progress";
        let isArrived = visitStatus === "Arrived";
        let isCompleted = visitStatus === "Completed";
        let isUnable = visitStatus === "Unable";
        let isOverdue = false;
        let isDueNow = false;
        let isUpcoming = false;

        if (!isInProgress && !isArrived && !isCompleted && !isUnable) {
            if (timeWindow.isPastWindow) {
                isOverdue = true;
            } else if (timeWindow.isInWindow) {
                isDueNow = true;
                isUpcoming = true;
            } else {
                isUpcoming = true;
            }
        }

        const effectiveDisplayStatus = isArrived ? "Arrived" : (isOverdue ? "Overdue" : visitStatus);

        const hasValidResidentCoords = row.resident_lat != null && row.resident_lon != null &&
            !isNaN(parseFloat(row.resident_lat)) && !isNaN(parseFloat(row.resident_lon));

        const residentAddressParts = [row.resident_house_name, row.resident_area, row.resident_city].filter(Boolean);
        const destinationAddress = residentAddressParts.length > 0
            ? residentAddressParts.join(", ")
            : (hasValidResidentCoords ? "Delivery coordinates saved" : "Delivery address not configured by resident");

        let distanceDisplayStr = "Location unconfigured";
        if (distanceKm != null) {
            distanceDisplayStr = `${distanceKm} km away`;
        } else if (hasValidResidentCoords) {
            distanceDisplayStr = "Coordinates available";
        } else {
            distanceDisplayStr = "Delivery address not configured by resident";
        }

        visits.push({
            visit_id: row.request_id,
            request_id: row.request_id,
            resident_id: row.resident_id,
            client_name: row.resident_name,
            visitor_name: row.resident_name,
            resident_name: row.resident_name,
            resident_image: row.resident_image || null,
            provider_image: row.provider_image || null,
            attendance_id: attendanceByReqId.get(row.request_id)?.attendance_id || null,
            my_rating: attendanceByReqId.get(row.request_id)?.my_rating || null,
            attendance_status: attendanceByReqId.get(row.request_id)?.attendance_status || (isCompleted ? "Awaiting Resident" : "Scheduled"),
            provider_confirmed: attendanceByReqId.get(row.request_id)?.provider_confirmed ?? isCompleted,
            resident_confirmed: attendanceByReqId.get(row.request_id)?.resident_confirmed ?? null,
            confirmation_deadline: attendanceByReqId.get(row.request_id)?.confirmation_deadline || null,
            seconds_remaining: attendanceByReqId.get(row.request_id)?.seconds_remaining ?? null,
            dispute_reason: attendanceByReqId.get(row.request_id)?.dispute_reason || null,
            house_name: houseTitle,
            area: row.resident_area || null,
            city: row.resident_city || null,
            resident_area: row.resident_area || null,
            resident_city: row.resident_city || null,
            service: row.subservice_name,
            service_name: row.parent_service_name,
            quantity: quantity,
            service_date: targetDate,
            date: targetDate,
            time: time,
            start_time: time,
            to_time: toTime,
            end_time: toTime,
            shift: shiftTitle,
            status: effectiveDisplayStatus,
            visit_status: visitStatus,
            reason: unableReason,
            is_in_progress: isInProgress,
            is_arrived: isArrived,
            is_due_now: isDueNow,
            is_upcoming: isUpcoming,
            is_overdue: isOverdue,
            is_completed: isCompleted,
            is_unable: isUnable,
            is_alternative_provider: isAlternativeProvider,
            is_original_provider: isOriginalProvider,
            is_location_configured: hasValidResidentCoords,
            destination_coordinates: hasValidResidentCoords ? {
                latitude: parseFloat(row.resident_lat),
                longitude: parseFloat(row.resident_lon)
            } : null,
            visitor_coordinates: hasValidResidentCoords ? {
                latitude: parseFloat(row.resident_lat),
                longitude: parseFloat(row.resident_lon)
            } : null,
            destination_address: destinationAddress,
            distance_km: distanceKm,
            distance_display: distanceDisplayStr,
            resident_message: (v && v.resident_message) ? v.resident_message : null
        });
    }

    // ============================================================
    // Prioritization Algorithm:
    // 1. Group 0: In Progress / Arrived (currently ongoing visit)
    // 2. Group 1: Due Now (active time window right now)
    // 3. Group 2: Upcoming (scheduled for later today, ordered by start time ASC)
    // 4. Group 3: Overdue (scheduled window passed without completion)
    // 5. Group 4: Completed (delivered today)
    // 6. Group 5: Unable / Cancelled
    //
    // Within groups:
    // - Primary: Scheduled start time ascending (earlier first).
    // - Secondary: Distance ascending (nearer first). Missing distance ranked last.
    // - Tertiary: Stable request_id tie-breaker.
    // ============================================================
    visits.sort((a, b) => {
        const getGroupScore = (v) => {
            if (v.is_arrived || v.is_in_progress) return 0;
            if (v.is_due_now) return 1;
            if (v.is_upcoming) return 2;
            if (v.is_overdue) return 3;
            if (v.is_completed) return 4;
            return 5;
        };

        const scoreA = getGroupScore(a);
        const scoreB = getGroupScore(b);

        if (scoreA !== scoreB) {
            return scoreA - scoreB;
        }

        const timeCompare = (a.time || "").localeCompare(b.time || "");
        if (timeCompare !== 0) {
            return timeCompare;
        }

        const distA = a.distance_km != null ? a.distance_km : 999999;
        const distB = b.distance_km != null ? b.distance_km : 999999;
        if (distA !== distB) {
            return distA - distB;
        }

        return a.request_id - b.request_id;
    });

    // Assign 1-based priority rank and clear priority reason
    visits.forEach((v, idx) => {
        v.priority_rank = idx + 1;
        const distText = v.distance_km != null ? ` (${v.distance_km} km away)` : "";
        if (v.is_arrived) {
            v.priority_reason = "Provider has arrived at delivery location";
        } else if (v.is_in_progress) {
            v.priority_reason = "Visit currently in progress";
        } else if (v.is_due_now) {
            v.priority_reason = `Active window: ${v.time} - ${v.to_time}${distText}`;
        } else if (v.is_upcoming) {
            v.priority_reason = `Scheduled at ${v.time}${distText}`;
        } else if (v.is_overdue) {
            v.priority_reason = `Overdue (window ended at ${v.to_time})${distText}`;
        } else if (v.is_completed) {
            v.priority_reason = "Service completed";
        } else if (v.is_unable) {
            v.priority_reason = `Marked unable: ${v.reason || "Provider unavailable"}`;
        } else {
            v.priority_reason = `Status: ${v.status}${distText}`;
        }
    });

    // Group visits by subscription delivery shift (Morning, Afternoon, Evening)
    const morningVisits = [];
    const afternoonVisits = [];
    const eveningVisits = [];

    for (const v of visits) {
        const shiftNorm = normalizeShiftKey(v.shift);
        if (shiftNorm === "afternoon") {
            afternoonVisits.push(v);
        } else if (shiftNorm === "evening") {
            eveningVisits.push(v);
        } else {
            // Default to Morning if "Morning" / "Morning Shift" or unspecified
            morningVisits.push(v);
        }
    }

    const shifts = {
        morning: {
            title: "Morning",
            count: morningVisits.length,
            visits: morningVisits
        },
        afternoon: {
            title: "Afternoon",
            count: afternoonVisits.length,
            visits: afternoonVisits
        },
        evening: {
            title: "Evening",
            count: eveningVisits.length,
            visits: eveningVisits
        }
    };

    return {
        provider_coords: providerCoords,
        provider_name: providerName,
        weekday: targetDayName,
        shifts,
        visits
    };
}

// ============================================================
// Core Logic: Fetch History and Categorized Visits for Provider
// ============================================================
async function getProviderVisitHistory(pool, providerUserId, category = "all", filterDate = null, providerIdOpt = null) {
    const todayStr = getAppTodayDateString();
    const currentTimeStr = getAppCurrentTimeString();

    let resolvedUserId = providerUserId;
    let resolvedProviderId = providerIdOpt;
    if (!resolvedProviderId) {
        const ident = await resolveProviderIdentity(pool, providerUserId);
        if (ident) {
            resolvedUserId = ident.user_id;
            resolvedProviderId = ident.provider_id;
        }
    }

    let providerCoords = null;
    let providerName = "";

    const provInfo = await pool.request()
        .input("user_id", sql.Int, resolvedUserId)
        .query(`
            SELECT TOP 1 u.user_name, a.latitude, a.longitude
            FROM Users u
            LEFT JOIN Addresses a ON u.user_id = a.user_id
            WHERE u.user_id = @user_id
            ORDER BY a.address_id DESC
        `);

    if (provInfo.recordset.length > 0) {
        providerName = provInfo.recordset[0].user_name || "";
        if (provInfo.recordset[0].latitude != null && provInfo.recordset[0].longitude != null) {
            providerCoords = {
                latitude: parseFloat(provInfo.recordset[0].latitude),
                longitude: parseFloat(provInfo.recordset[0].longitude)
            };
        }
    }

    const result = await pool.request()
        .input("resolved_user_id", sql.Int, resolvedUserId)
        .input("resolved_provider_id", sql.Int, resolvedProviderId)
        .query(`
            SELECT
                sr.request_id,
                sr.resident_id,
                sr.provider_id,
                sr.sub_service_id,
                CONVERT(varchar(10), sr.start_date, 120) AS start_date,
                sr.selected_days,
                CONVERT(varchar(5), sr.from_time, 108) AS from_time,
                CONVERT(varchar(5), sr.to_time, 108) AS to_time,
                sr.status,
                sr.created_at,
                sr.service_price,
                sr.price_unit,

                s.name AS subservice_name,
                s.service_name AS parent_service_name,
                s.unit AS subservice_unit,

                u_res.user_name AS resident_name,
                u_res.contact_no AS resident_contact,
                u_res.user_email AS resident_email,
                u_res.user_image AS resident_image,

                addr_res.latitude AS resident_lat,
                addr_res.longitude AS resident_lon,
                addr_res.title AS resident_house_name,
                addr_res.area AS resident_area,
                addr_res.city AS resident_city,

                sp.provider_id AS resolved_sp_provider_id,
                sp.user_id AS provider_user_id,
                sp.service_radius_km,
                sp.is_active AS sp_is_active,
                u_prov.user_name AS provider_name,
                u_prov.user_image AS provider_image,

                addr_prov.latitude AS provider_lat,
                addr_prov.longitude AS provider_lon

            FROM ServiceRequests sr
            OUTER APPLY (
                SELECT TOP 1
                    sp.provider_id,
                    sp.user_id,
                    sp.service_radius_km,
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
            INNER JOIN SubService s ON sr.sub_service_id = s.Id
            INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
            INNER JOIN Users u_prov ON COALESCE(sp.user_id, sr.provider_id) = u_prov.user_id
            OUTER APPLY (
                SELECT TOP 1 * FROM Addresses WHERE user_id = sr.resident_id ORDER BY address_id DESC
            ) addr_res
            OUTER APPLY (
                SELECT TOP 1 * FROM Addresses WHERE user_id = sp.user_id ORDER BY address_id DESC
            ) addr_prov
            WHERE
                (
                    sp.user_id = @resolved_user_id
                    OR sr.provider_id = @resolved_user_id
                    OR (@resolved_provider_id IS NOT NULL AND sr.provider_id = @resolved_provider_id)
                    OR sr.selected_days LIKE '%"actual_provider_id":' + CAST(@resolved_user_id AS varchar) + '%'
                    OR (@resolved_provider_id IS NOT NULL AND sr.selected_days LIKE '%"actual_provider_id":' + CAST(@resolved_provider_id AS varchar) + '%')
                    OR sr.selected_days LIKE '%"alternative_user_id":' + CAST(@resolved_user_id AS varchar) + '%'
                    OR (@resolved_provider_id IS NOT NULL AND sr.selected_days LIKE '%"alternative_user_id":' + CAST(@resolved_provider_id AS varchar) + '%')
                    OR sr.selected_days LIKE '%"proposed_provider_id":' + CAST(@resolved_user_id AS varchar) + '%'
                    OR (@resolved_provider_id IS NOT NULL AND sr.selected_days LIKE '%"proposed_provider_id":' + CAST(@resolved_provider_id AS varchar) + '%')
                )
                AND sr.status IN ('Accepted', 'In Progress', 'Completed', 'Cancelled')
        `);

    const rawRows = result.recordset;
    const seenRequestIds = new Set();
    const rows = [];
    for (const r of rawRows) {
        if (!seenRequestIds.has(r.request_id)) {
            seenRequestIds.add(r.request_id);
            rows.push(r);
        }
    }

    const offeredShiftsMap = await fetchProviderOfferedShiftsMap(
        pool,
        rows.map((r) => r.resolved_sp_provider_id).filter(Boolean)
    );

    await ensureAttendanceSchema(pool);
    await processExpiredConfirmations(pool);

    const attendanceByReqId = new Map();
    if (rows.length > 0) {
        const reqIds = rows.map((r) => r.request_id).filter(Boolean);
        if (reqIds.length > 0) {
            await ensureRatingsSchema(pool);
            const attRes = await pool.request()
                .input("ddate", sql.Date, targetDate)
                .input("prov_uid", sql.Int, providerUserId)
                .query(`
                    SELECT
                        da.*,
                        DATEDIFF(second, SYSUTCDATETIME(), da.confirmation_deadline) AS seconds_remaining,
                        dr.rating_id AS my_rating_id,
                        dr.stars AS my_rating_stars,
                        dr.comment AS my_rating_comment,
                        dr.created_at AS my_rating_created_at,
                        dr.updated_at AS my_rating_updated_at
                    FROM DeliveryAttendances da
                    LEFT JOIN DeliveryRatings dr
                        ON da.attendance_id = dr.attendance_id
                       AND dr.rater_user_id = @prov_uid
                    WHERE da.delivery_date = @ddate
                      AND da.request_id IN (${reqIds.join(",")})
                `);
            for (const a of attRes.recordset) {
                const formattedAtt = formatAttendanceRow(a);
                formattedAtt.my_rating = a.my_rating_id
                    ? formatRatingRow({
                        rating_id: a.my_rating_id,
                        attendance_id: a.attendance_id,
                        request_id: a.request_id,
                        rater_user_id: providerUserId,
                        ratee_user_id: a.resident_id,
                        rater_role: "PROVIDER",
                        service_name: a.service_name,
                        delivery_date: a.delivery_date,
                        stars: a.my_rating_stars,
                        comment: a.my_rating_comment,
                        created_at: a.my_rating_created_at,
                        updated_at: a.my_rating_updated_at,
                    })
                    : null;
                attendanceByReqId.set(a.request_id, formattedAtt);
            }
        }
    }

    const activePausesMap = await fetchActivePausesMapByRequestIds(
        pool,
        rows.map((r) => r.request_id)
    );

    const visits = [];
    const seenVisitKeys = new Set();

    function processVisitForDate(row, dateStr, defaultTime, defaultToTime, shiftTitle, quantity) {
        let parsed = null;
        try {
            if (row.selected_days && (row.selected_days.startsWith("{") || row.selected_days.startsWith("["))) {
                parsed = JSON.parse(row.selected_days);
            }
        } catch (e) { }

        let visitStatus = row.status === "Cancelled" ? "Cancelled" : "Pending";
        let unableReason = null;
        let isAlternativeProvider = false;
        let isOriginalProvider = true;
        let v = null;

        if (parsed) {
            const cancelled = parsed.cancelled_dates || [];
            if (Array.isArray(cancelled) && cancelled.includes(dateStr)) {
                visitStatus = "Cancelled";
            }

            const visitStatuses = parsed.visit_statuses || {};
            v = visitStatuses[dateStr] || null;
            if (shouldSkipDeliveryForLifecycle(parsed, dateStr, v, activePausesMap.get(row.request_id))) {
                return null;
            }
            if ((row.sp_is_active === false || row.sp_is_active === 0) && !isVisitRecordedForDate(v)) {
                return null;
            }
            if (isOneTimeSubscription(parsed)) {
                const oneTimeDate = getOneTimeScheduledDate(parsed, row.start_date);
                if (oneTimeDate && dateStr !== oneTimeDate && !isVisitRecordedForDate(v)) {
                    return null;
                }
            }
            if (v) {
                const actualProv = v.actual_provider_id || v.alternative_user_id || v.proposed_provider_id;
                const isAssignedAlternative = (actualProv === resolvedUserId || (resolvedProviderId && actualProv === resolvedProviderId));
                const isOriginal = (row.provider_user_id === resolvedUserId || (resolvedProviderId && row.provider_id === resolvedProviderId) || row.provider_id === resolvedUserId);

                if (isAssignedAlternative) {
                    if (v.status === "Alternative Proposed" || v.status === "Alternative Rejected") {
                        return null; // Awaiting proposal acceptance or rejected
                    }
                    isAlternativeProvider = true;
                    isOriginalProvider = false;
                    visitStatus = (v.status === "Alternative Accepted" || v.status === "Alternative Assigned") ? "Accepted" : v.status;
                    unableReason = v.reason || null;
                } else if (isOriginal) {
                    if (v.status === "Alternative Accepted" || v.status === "Alternative Assigned" || v.accepted_at != null || (actualProv !== resolvedUserId && (resolvedProviderId == null || actualProv !== resolvedProviderId) && v.status !== "Alternative Proposed" && v.status !== "Alternative Rejected")) {
                        return null; // Reassigned to another provider
                    }
                    if (v.status === "Alternative Proposed" || v.status === "Alternative Rejected") {
                        return null;
                    }
                }

                if (v.status && v.status !== "Alternative Accepted" && v.status !== "Alternative Assigned" && v.status !== "Alternative Proposed") {
                    visitStatus = v.status;
                    unableReason = v.reason || null;
                }
            }
        }

        const distanceKm = calculateDistanceKm(
            providerCoords ? providerCoords.latitude : row.provider_lat,
            providerCoords ? providerCoords.longitude : row.provider_lon,
            row.resident_lat,
            row.resident_lon
        );

        const houseTitle = row.resident_house_name ||
            (row.resident_area ? `${row.resident_name}'s House (${row.resident_area})` : `${row.resident_name}'s House`);

        const timeWindow = evaluateTimeWindow(dateStr, todayStr, currentTimeStr, defaultTime, defaultToTime);

        let isInProgress = visitStatus === "In Progress";
        let isArrived = visitStatus === "Arrived";
        let isCompleted = visitStatus === "Completed";
        let isUnable = visitStatus === "Unable";
        let isCancelled = visitStatus === "Cancelled" || row.status === "Cancelled";
        let isOverdue = false;
        let isDueNow = false;
        let isUpcoming = false;

        if (!isInProgress && !isArrived && !isCompleted && !isUnable && !isCancelled) {
            if (timeWindow.isPastWindow) {
                isOverdue = true;
            } else if (timeWindow.isInWindow) {
                isDueNow = true;
                isUpcoming = true;
            } else {
                isUpcoming = true;
            }
        }

        let effectiveStatus = visitStatus;
        if (isCancelled) {
            effectiveStatus = "Cancelled";
        } else if (isArrived) {
            effectiveStatus = "Arrived";
        } else if (isOverdue) {
            effectiveStatus = "Overdue";
        }

        const hasValidResidentCoords = row.resident_lat != null && row.resident_lon != null &&
            !isNaN(parseFloat(row.resident_lat)) && !isNaN(parseFloat(row.resident_lon));

        const residentAddressParts = [row.resident_house_name, row.resident_area, row.resident_city].filter(Boolean);
        const destinationAddress = residentAddressParts.length > 0
            ? residentAddressParts.join(", ")
            : (hasValidResidentCoords ? "Delivery coordinates saved" : "Delivery address not configured by resident");

        let distanceDisplayStr = "Location unconfigured";
        if (distanceKm != null) {
            distanceDisplayStr = `${distanceKm} km away`;
        } else if (hasValidResidentCoords) {
            distanceDisplayStr = "Coordinates available";
        } else {
            distanceDisplayStr = "Delivery address not configured by resident";
        }

        return {
            visit_id: row.request_id,
            request_id: row.request_id,
            resident_id: row.resident_id,
            client_name: row.resident_name,
            visitor_name: row.resident_name,
            resident_name: row.resident_name,
            resident_image: row.resident_image || null,
            provider_image: row.provider_image || null,
            attendance_id: attendanceByReqId.get(row.request_id)?.attendance_id || null,
            my_rating: attendanceByReqId.get(row.request_id)?.my_rating || null,
            attendance_status: attendanceByReqId.get(row.request_id)?.attendance_status || (isCompleted ? "Awaiting Resident" : "Scheduled"),
            house_name: houseTitle,
            area: row.resident_area || null,
            city: row.resident_city || null,
            resident_area: row.resident_area || null,
            resident_city: row.resident_city || null,
            service: row.subservice_name,
            service_name: row.parent_service_name,
            quantity: quantity,
            service_date: dateStr,
            date: dateStr,
            time: defaultTime,
            start_time: defaultTime,
            to_time: defaultToTime,
            end_time: defaultToTime,
            shift: shiftTitle,
            status: effectiveStatus,
            visit_status: visitStatus,
            reason: unableReason,
            is_in_progress: isInProgress,
            is_arrived: isArrived,
            is_due_now: isDueNow,
            is_upcoming: isUpcoming,
            is_overdue: isOverdue,
            is_completed: isCompleted,
            is_unable: isUnable,
            is_cancelled: isCancelled,
            is_alternative_provider: isAlternativeProvider,
            is_original_provider: isOriginalProvider,
            is_location_configured: hasValidResidentCoords,
            destination_coordinates: hasValidResidentCoords ? {
                latitude: parseFloat(row.resident_lat),
                longitude: parseFloat(row.resident_lon)
            } : null,
            visitor_coordinates: hasValidResidentCoords ? {
                latitude: parseFloat(row.resident_lat),
                longitude: parseFloat(row.resident_lon)
            } : null,
            destination_address: destinationAddress,
            distance_km: distanceKm,
            distance_display: distanceDisplayStr,
            resident_message: (v && v.resident_message) ? v.resident_message : null
        };
    }

    for (const row of rows) {
        let parsed = null;
        try {
            if (row.selected_days && (row.selected_days.startsWith("{") || row.selected_days.startsWith("["))) {
                parsed = JSON.parse(row.selected_days);
            }
        } catch (e) { }

        if (parsed && parsed.request_kind === "Extra") {
            const selectedDates = parsed.selected_dates || [];
            const visitStatusesMap = (parsed.visit_statuses && typeof parsed.visit_statuses === "object") ? parsed.visit_statuses : {};
            for (const d of selectedDates) {
                const dateVal = typeof d === "string" ? d : d.date;
                if (!dateVal) continue;
                if (filterDate && dateVal !== filterDate) continue;
                if (!isExtraDateAccepted(d, row.status) && !isVisitRecordedForDate(visitStatusesMap[dateVal])) continue;

                let qty = "1 " + (row.subservice_unit || row.price_unit || "Unit");
                if (typeof d === "object" && d.quantity) {
                    qty = `${d.quantity} ${row.subservice_unit || row.price_unit || ""}`.trim();
                }

                const v = processVisitForDate(
                    row,
                    dateVal,
                    row.from_time || "06:00",
                    row.to_time || "10:00",
                    "Morning",
                    qty
                );
                if (v) {
                    const key = `${v.request_id}_${v.date}_${v.time}`;
                    if (!seenVisitKeys.has(key)) {
                        seenVisitKeys.add(key);
                        visits.push(v);
                    }
                }
            }
        } else if (parsed && (Array.isArray(parsed) || Array.isArray(parsed.days))) {
            const daysList = Array.isArray(parsed) ? parsed : parsed.days;
            // Regular subscription: generate dates within a window [-30 days .. +14 days]
            const daysMap = {};
            for (const day of daysList) {
                if (day.day_title) {
                    daysMap[day.day_title.trim().toLowerCase()] = day;
                }
            }

            const datesToCheck = [];
            if (filterDate) {
                datesToCheck.push(filterDate);
            } else {
                const baseDate = new Date();
                for (let offset = -30; offset <= 14; offset++) {
                    const dt = new Date(baseDate);
                    dt.setDate(dt.getDate() + offset);
                    datesToCheck.push(new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Karachi" }).format(dt));
                }
            }

            for (const dateVal of datesToCheck) {
                if (row.start_date && dateVal < row.start_date) continue;

                const dayName = getDayName(dateVal).toLowerCase();
                const dayConfig = daysMap[dayName];
                if (!dayConfig) continue;

                let qty = `${dayConfig.quantity || 1} ${row.subservice_unit || row.price_unit || ""}`.trim();

                const spProvId = row.resolved_sp_provider_id;
                const providerDayMap = spProvId ? offeredShiftsMap.get(spProvId) : null;
                const providerHasConfig = Boolean(providerDayMap && providerDayMap.size > 0);
                const offeredForDay = providerHasConfig ? (providerDayMap.get(dayName) || []) : [];

                const filteredShifts = filterDayShiftsByProviderConfig(
                    dayConfig.shifts,
                    offeredForDay,
                    providerHasConfig,
                    row.from_time,
                    row.to_time
                );

                for (const shiftObj of filteredShifts) {
                    const time = shiftObj.from_time || row.from_time || "06:00";
                    const toTime = shiftObj.to_time || row.to_time || "10:00";
                    const shiftTitle = canonicalShiftTitle(shiftObj.title);
                    const v = processVisitForDate(row, dateVal, time, toTime, shiftTitle, qty);
                    if (v) {
                        const key = `${v.request_id}_${v.date}_${normalizeShiftKey(v.shift) || v.time}`;
                        if (!seenVisitKeys.has(key)) {
                            seenVisitKeys.add(key);
                            visits.push(v);
                        }
                    }
                }
            }
        } else if (typeof row.selected_days === "string") {
            const rawDays = row.selected_days.split(",").map(s => s.trim().toLowerCase());
            const datesToCheck = [];
            if (filterDate) {
                datesToCheck.push(filterDate);
            } else {
                const baseDate = new Date();
                for (let offset = -30; offset <= 14; offset++) {
                    const dt = new Date(baseDate);
                    dt.setDate(dt.getDate() + offset);
                    datesToCheck.push(new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Karachi" }).format(dt));
                }
            }

            for (const dateVal of datesToCheck) {
                if (row.start_date && dateVal < row.start_date) continue;
                const dayName = getDayName(dateVal).toLowerCase();
                if (rawDays.includes(dayName)) {
                    const v = processVisitForDate(
                        row,
                        dateVal,
                        row.from_time || "06:00",
                        row.to_time || "10:00",
                        "Morning",
                        "1 " + (row.subservice_unit || row.price_unit || "Unit")
                    );
                    if (v) {
                        const key = `${v.request_id}_${v.date}_${v.time}`;
                        if (!seenVisitKeys.has(key)) {
                            seenVisitKeys.add(key);
                            visits.push(v);
                        }
                    }
                }
            }
        }
    }

    // Category filter:
    const normCategory = (category || "all").toLowerCase().replace(/-/g, "_").replace(/\s+/g, "_");

    const filteredVisits = visits.filter(v => {
        if (normCategory === "all") return true;
        if (normCategory === "upcoming") return v.is_upcoming || v.status === "Pending" || v.status === "Accepted";
        if (normCategory === "in_progress") return v.is_in_progress || v.status === "In Progress";
        if (normCategory === "completed") return v.is_completed || v.status === "Completed";
        if (normCategory === "cancelled") return v.is_cancelled || v.status === "Cancelled";
        if (normCategory === "unable" || normCategory === "missed") return v.is_unable || v.status === "Unable" || v.status === "Overdue";
        return true;
    });

    // Sort visits: future dates ascending, past dates descending
    filteredVisits.sort((a, b) => {
        if (a.date !== b.date) {
            return b.date.localeCompare(a.date);
        }
        return (a.time || "").localeCompare(b.time || "");
    });

    return {
        provider_coords: providerCoords,
        provider_name: providerName,
        visits: filteredVisits
    };
}

function formatWeeklyServiceDisplay(rawParentService, rawSubservice) {
    const isGeneric = (val) => {
        const lower = val.toLowerCase();
        return !lower || lower === "service" || lower === "general service" || lower === "general";
    };
    const parent = (rawParentService || "").toString().trim();
    const sub = (rawSubservice || "").toString().trim();
    const parentValid = !isGeneric(parent);
    const subValid = !isGeneric(sub);

    if (subValid) {
        if (!parentValid) return sub;
        const pLower = parent.toLowerCase();
        const sLower = sub.toLowerCase();
        if (pLower === sLower || pLower === "milkman" || pLower.includes(sLower) || sLower.includes(pLower)) {
            return sub;
        }
        return `${parent} – ${sub}`;
    }
    if (parentValid) return parent;
    return "Service";
}

// ============================================================
// Helper: Get Provider Weekly Overview (Grouped by Customer)
// ============================================================
async function getProviderWeeklyOverview(pool, resolvedUserId, resolvedProviderId) {
    const request = pool.request();
    request.input("resolved_user_id", sql.Int, resolvedUserId);
    request.input("resolved_provider_id", sql.Int, resolvedProviderId || null);

    const result = await request.query(`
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
            sr.service_price,
            sr.price_unit,

            s.name AS subservice_name,
            s.service_name AS service_name,
            s.unit AS subservice_unit,

            u_res.user_name AS client_name,
            u_res.contact_no AS client_contact,
            u_res.user_image AS resident_image,

            addr_res.title AS resident_house_name,
            addr_res.area AS resident_area,
            addr_res.city AS resident_city,

            sp.provider_id AS resolved_sp_provider_id,
            sp.is_active AS sp_is_active,
            u_prov.user_name AS provider_name,
            u_prov.user_image AS provider_image

        FROM ServiceRequests sr
        OUTER APPLY (
            SELECT TOP 1
                sp.provider_id,
                sp.user_id,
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
        INNER JOIN SubService s
            ON sr.sub_service_id = s.Id
        INNER JOIN Users u_res
            ON sr.resident_id = u_res.user_id
        INNER JOIN Users u_prov
            ON COALESCE(sp.user_id, sr.provider_id) = u_prov.user_id
        OUTER APPLY (
            SELECT TOP 1 *
            FROM Addresses
            WHERE user_id = sr.resident_id
            ORDER BY address_id DESC
        ) addr_res
        WHERE (
            sp.user_id = @resolved_user_id
            OR sr.provider_id = @resolved_user_id
            OR (@resolved_provider_id IS NOT NULL AND sr.provider_id = @resolved_provider_id)
        )
        AND sr.status IN ('Accepted', 'In Progress')
        ORDER BY u_res.user_name ASC, sr.created_at ASC
    `);

    const rawWeeklyRows = result.recordset;
    const seenWeeklyReqIds = new Set();
    const rows = [];
    for (const r of rawWeeklyRows) {
        if (!seenWeeklyReqIds.has(r.request_id)) {
            seenWeeklyReqIds.add(r.request_id);
            rows.push(r);
        }
    }
    const offeredShiftsMap = await fetchProviderOfferedShiftsMap(
        pool,
        rows.map((r) => r.resolved_sp_provider_id).filter(Boolean)
    );
    let providerName = "";

    // Map: resident_id -> customer object
    const customerMap = new Map();
    // Map: request_id -> parent service entry (for attaching extra requests)
    const parentServiceMap = new Map();
    const blockedParentIds = new Set();
    const pendingExtraRows = [];

    for (const row of rows) {
        if (!providerName && row.provider_name) {
            providerName = row.provider_name;
        }

        const lc = getLifecycleInfo(row.selected_days);
        let parsedForOneTime = null;
        try {
            if (row.selected_days && (row.selected_days.startsWith("{") || row.selected_days.startsWith("["))) {
                parsedForOneTime = JSON.parse(row.selected_days);
            }
        } catch (_) {
            parsedForOneTime = null;
        }
        const oneTimeExpired = isOneTimeExpired(parsedForOneTime, row.start_date, getAppTodayDateString());
        if (lc.is_paused || lc.is_ended || oneTimeExpired || row.sp_is_active === false || row.sp_is_active === 0) {
            blockedParentIds.add(row.request_id);
            continue;
        }

        const resId = row.resident_id;
        if (!customerMap.has(resId)) {
            customerMap.set(resId, {
                resident_id: resId,
                customer_name: row.client_name || `Resident #${resId}`,
                resident_image: row.resident_image || null,
                user_image: row.resident_image || null,
                contact: row.client_contact || "",
                house_name: row.resident_house_name || "",
                area: row.resident_area || "",
                city: row.resident_city || "",
                services: [],
                extra_items: []
            });
        }
        const customer = customerMap.get(resId);

        let parsed = null;
        try {
            if (row.selected_days && (row.selected_days.startsWith("{") || row.selected_days.startsWith("["))) {
                parsed = JSON.parse(row.selected_days);
            }
        } catch (e) {
            parsed = null;
        }

        const isExtra = parsed && parsed.request_kind === "Extra";

        if (isExtra) {
            pendingExtraRows.push({ row, parsed, customer });
            continue;
        }

        // Regular Service
        const deliveryDays = [];
        const shiftTitles = [];
        const seenWeeklyShiftKeys = new Set();
        let quantity = "1 " + (row.subservice_unit || row.price_unit || "Unit");

        const spProvId = row.resolved_sp_provider_id;
        const providerDayMap = spProvId ? offeredShiftsMap.get(spProvId) : null;
        const providerHasConfig = Boolean(providerDayMap && providerDayMap.size > 0);

        if (parsed && (Array.isArray(parsed) || Array.isArray(parsed.days))) {
            const daysList = Array.isArray(parsed) ? parsed : parsed.days;
            for (const d of daysList) {
                if (d.day_title && !deliveryDays.includes(d.day_title)) {
                    deliveryDays.push(d.day_title);
                }
                if (d.quantity) {
                    quantity = `${d.quantity} ${row.subservice_unit || row.price_unit || ""}`.trim();
                }
                const dayLower = (d.day_title || "").toString().trim().toLowerCase();
                const offeredForDay = providerHasConfig && dayLower ? (providerDayMap.get(dayLower) || []) : [];
                const filtered = filterDayShiftsByProviderConfig(
                    d.shifts,
                    offeredForDay,
                    providerHasConfig,
                    row.from_time,
                    row.to_time
                );
                for (const s of filtered) {
                    const cleanTitle = canonicalShiftTitle(s.title);
                    const sKey = normalizeShiftKey(cleanTitle);
                    if (sKey && !seenWeeklyShiftKeys.has(sKey)) {
                        seenWeeklyShiftKeys.add(sKey);
                        shiftTitles.push(cleanTitle);
                    }
                }
            }
        } else if (typeof row.selected_days === "string" && row.selected_days.trim()) {
            const rawDays = row.selected_days.split(",").map(s => s.trim()).filter(Boolean);
            for (const d of rawDays) {
                if (!deliveryDays.includes(d)) {
                    deliveryDays.push(d);
                }
            }
        }
        const shiftTitle = shiftTitles.length > 0 ? shiftTitles.join(", ") : "Morning";

        // Fallback for daily service or unspecified days
        if (deliveryDays.length === 0) {
            if (parsed && parsed.repeat_type && parsed.repeat_type.toLowerCase() === "daily") {
                deliveryDays.push("Every day");
            } else {
                deliveryDays.push("Scheduled Days");
            }
        }

        const displayService = formatWeeklyServiceDisplay(row.service_name, row.subservice_name);
        const serviceEntry = {
            request_id: row.request_id,
            service_name: row.service_name || row.subservice_name || "Service",
            subservice_name: row.subservice_name || row.service_name || "Service",
            display_service: displayService,
            delivery_days: deliveryDays,
            shift: shiftTitle,
            quantity: quantity,
            time_window: `${row.from_time || "06:00"} - ${row.to_time || "10:00"}`
        };

        customer.services.push(serviceEntry);
        parentServiceMap.set(row.request_id, serviceEntry);
    }

    // Process Extra items
    for (const { row, parsed, customer } of pendingExtraRows) {
        const parentId = parsed ? parsed.parent_request_id : null;
        if (parentId && blockedParentIds.has(parentId)) {
            continue;
        }
        const parentService = parentId ? parentServiceMap.get(parentId) : null;

        const extraDays = [];
        let extraQty = "1 " + (row.subservice_unit || row.price_unit || "Unit");
        let hasSelectedDatesArray = false;

        if (parsed && Array.isArray(parsed.selected_dates) && parsed.selected_dates.length > 0) {
            hasSelectedDatesArray = true;
            for (const d of parsed.selected_dates) {
                if (!isExtraDateAccepted(d, row.status)) continue;
                const dateVal = typeof d === "string" ? d : d.date;
                if (dateVal) {
                    const dayName = getDayName(dateVal);
                    if (!extraDays.includes(dayName)) {
                        extraDays.push(dayName);
                    }
                }
                if (typeof d === "object" && d.quantity) {
                    extraQty = `${d.quantity} ${row.subservice_unit || row.price_unit || ""}`.trim();
                }
            }
        }

        if (hasSelectedDatesArray && extraDays.length === 0) {
            continue;
        }

        // If Extra item inherits parent subscription's days
        if (extraDays.length === 0 && parentService) {
            extraDays.push(...parentService.delivery_days);
        } else if (extraDays.length === 0) {
            extraDays.push("Scheduled Days");
        }

        const itemName = row.subservice_name || (parsed ? parsed.extra_details : null) || row.service_name || "Extra Service";

        customer.extra_items.push({
            request_id: row.request_id,
            parent_request_id: parentId,
            item_name: itemName,
            delivery_days: extraDays,
            shift: parentService ? parentService.shift : "Morning",
            quantity: extraQty,
            details: parsed ? parsed.extra_details || "" : ""
        });
    }

    const customers = Array.from(customerMap.values());

    return {
        provider_name: providerName,
        total_customers: customers.length,
        customers: customers
    };
}

// ============================================================
// 1. GET /api/provider/visits/today (and /today/:user_id)
// ============================================================
// Returns today's scheduled visits prioritized by visit time and distance.
const getTodayVisitsHandler = async (req, res) => {
    try {
        const rawUserId =
            req.headers["x-user-id"] ||
            req.headers["user-id"] ||
            req.query.provider_id ||
            req.query.user_id ||
            req.query.provider_user_id ||
            req.params.user_id;

        const pool = await poolPromise;
        const identity = await resolveProviderIdentity(pool, rawUserId);

        if (!identity) {
            return res.status(404).json({
                success: false,
                message: "Provider account not found."
            });
        }

        const targetDate = req.query.date || getAppTodayDateString();

        const { provider_coords, provider_name, visits, shifts, weekday } = await getPrioritizedVisits(
            pool,
            identity.user_id,
            targetDate,
            identity.provider_id
        );

        const activeVisitsCount = visits.filter(
            (v) => !v.is_completed && v.status !== "Cancelled"
        ).length;

        return res.status(200).json({
            success: true,
            service_date: targetDate,
            weekday: weekday || getDayName(targetDate),
            total_count: visits.length,
            active_visits_count: activeVisitsCount,
            shifts: shifts,
            provider: {
                user_id: identity.user_id,
                provider_id: identity.provider_id,
                name: provider_name || identity.user_name,
                coordinates: provider_coords
            },
            visits_count: visits.length,
            visits: visits
        });

    } catch (error) {
        console.error("Get today's visits error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error while fetching today's visits."
        });
    }
};

router.get("/today", getTodayVisitsHandler);
router.get("/today/:user_id", getTodayVisitsHandler);

// ============================================================
// 1b. GET /api/provider/visits/weekly (and /weekly/:user_id)
// ============================================================
// Returns weekly overview of all subscribed customers and their delivery days.
const getWeeklyOverviewHandler = async (req, res) => {
    try {
        const rawUserId =
            req.headers["x-user-id"] ||
            req.headers["user-id"] ||
            req.query.provider_id ||
            req.query.user_id ||
            req.query.provider_user_id ||
            req.params.user_id;

        const pool = await poolPromise;
        const identity = await resolveProviderIdentity(pool, rawUserId);
        if (!identity) {
            return res.status(404).json({ success: false, message: "Provider account not found." });
        }

        const weekly = await getProviderWeeklyOverview(pool, identity.user_id, identity.provider_id);
        return res.status(200).json({
            success: true,
            view: "weekly",
            provider_id: identity.user_id,
            provider_name: weekly.provider_name || identity.user_name,
            total_customers: weekly.total_customers,
            customers: weekly.customers
        });
    } catch (error) {
        console.error("Get weekly overview error:", error);
        return res.status(500).json({ success: false, message: "Server error while fetching weekly overview." });
    }
};

router.get("/weekly", getWeeklyOverviewHandler);
router.get("/weekly/:user_id", getWeeklyOverviewHandler);

// ============================================================
// 2. GET /provider/:provider_id (called by provider_visits.dart)
// ============================================================
// Supports ?date=YYYY-MM-DD or ?category=all|upcoming|in_progress|completed|cancelled|unable
router.get("/provider/:provider_id", async (req, res) => {
    try {
        const pool = await poolPromise;
        const identity = await resolveProviderIdentity(pool, req.params.provider_id);
        if (!identity) {
            return res.status(404).json({
                success: false,
                message: "Provider account not found."
            });
        }

        const targetDate = req.query.date;
        const category = req.query.category;

        // If view=weekly is requested, return weekly delivery overview
        if (req.query.view === "weekly") {
            const weekly = await getProviderWeeklyOverview(pool, identity.user_id, identity.provider_id);
            return res.status(200).json({
                success: true,
                view: "weekly",
                provider_id: identity.user_id,
                provider_name: weekly.provider_name || identity.user_name,
                total_customers: weekly.total_customers,
                customers: weekly.customers
            });
        }

        // If category is provided, or if no date is given, fetch full history view
        if (category || !targetDate) {
            const history = await getProviderVisitHistory(pool, identity.user_id, category || "all", targetDate || null, identity.provider_id);
            return res.status(200).json({
                success: true,
                category: category || "all",
                service_date: targetDate || getAppTodayDateString(),
                provider: {
                    user_id: identity.user_id,
                    provider_id: identity.provider_id,
                    name: history.provider_name || identity.user_name,
                    coordinates: history.provider_coords
                },
                visits_count: history.visits.length,
                visits: history.visits
            });
        }

        // Single target date request without category (backward compatibility)
        const { provider_coords, provider_name, visits, shifts, weekday } = await getPrioritizedVisits(pool, identity.user_id, targetDate, identity.provider_id);

        return res.status(200).json({
            success: true,
            service_date: targetDate,
            weekday: weekday || getDayName(targetDate),
            total_count: visits.length,
            shifts: shifts,
            provider: {
                user_id: identity.user_id,
                provider_id: identity.provider_id,
                name: provider_name || identity.user_name,
                coordinates: provider_coords
            },
            visits_count: visits.length,
            visits: visits
        });

    } catch (error) {
        console.error("Get visits by provider error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error while fetching visits."
        });
    }
});

// ============================================================
// 3. POST /requests/:requestId/dates/:date/status
// ============================================================
// Updates status of a specific scheduled visit (e.g. In Progress, Completed, Unable)
// and sends notification to the resident.
router.post("/requests/:requestId/dates/:date/status", async (req, res) => {
    try {
        const requestId = parseInt(req.params.requestId, 10);
        const dateStr = req.params.date;
        const { provider_user_id, status, reason, latitude, longitude } = req.body;

        if (!requestId || isNaN(requestId) || !dateStr || !status) {
            return res.status(400).json({
                success: false,
                message: "Request ID, date, and status are required."
            });
        }

        const allowedStatuses = ["In Progress", "Arrived", "Received", "Completed", "Unable", "Pending"];
        if (!allowedStatuses.includes(status)) {
            return res.status(400).json({
                success: false,
                message: `Status must be one of: ${allowedStatuses.join(", ")}`
            });
        }

        const pool = await poolPromise;

        if (status === "Completed") {
            const effProvId = parseInt(provider_user_id || req.headers['x-user-id'] || req.user?.user_id, 10);
            if (!effProvId || isNaN(effProvId) || effProvId <= 0) {
                return res.status(400).json({
                    success: false,
                    message: "A valid provider_user_id is required."
                });
            }
            const compRes = await markProviderCompleted(pool, {
                requestId,
                deliveryDate: dateStr,
                providerUserId: effProvId,
                reason: reason || null,
                deadlineSeconds: req.body.deadline_seconds
            });
            return res.status(compRes.statusCode).json({
                success: compRes.ok,
                message: compRes.message,
                status: compRes.ok ? "Completed" : status,
                attendance_status: compRes.attendance?.attendance_status || "Awaiting Resident",
                attendance: compRes.attendance || null,
                idempotent: Boolean(compRes.idempotent)
            });
        }

        // Fetch request details
        const reqResult = await pool.request()
            .input("request_id", sql.Int, requestId)
            .query(`
                SELECT
                    sr.request_id,
                    sr.resident_id,
                    sr.provider_id,
                    sr.selected_days,
                    s.name AS service_name,
                    sp.user_id AS provider_user_id,
                    u_prov.user_name AS provider_name
                FROM ServiceRequests sr
                INNER JOIN ServiceProviders sp ON sr.provider_id = sp.provider_id
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
                WHERE sr.request_id = @request_id
            `);

        if (reqResult.recordset.length === 0) {
            return res.status(404).json({
                success: false,
                message: "Service request not found."
            });
        }

        const serviceRequest = reqResult.recordset[0];

        // Parse selected_days JSON
        let scheduleData = {};
        try {
            if (serviceRequest.selected_days && (serviceRequest.selected_days.startsWith("{") || serviceRequest.selected_days.startsWith("["))) {
                scheduleData = JSON.parse(serviceRequest.selected_days);
            }
        } catch (e) {
            scheduleData = {};
        }

        if (!scheduleData.visit_statuses) {
            scheduleData.visit_statuses = {};
        }

        const visitLifecycle = getLifecycleInfo(scheduleData);
        const existingVisitEntry = scheduleData.visit_statuses[dateStr];
        if ((visitLifecycle.is_paused || visitLifecycle.is_ended) && !isVisitRecordedForDate(existingVisitEntry)) {
            return res.status(400).json({
                success: false,
                message: visitLifecycle.is_ended
                    ? "Cannot update delivery: this subscription has ended."
                    : "Cannot update delivery: this subscription is paused pending unsubscribe approval."
            });
        }

        const reqPauseMap = await fetchActivePausesMapByRequestIds(pool, [serviceRequest.request_id]);
        const tempPauseOnDate = getTemporaryPauseStatusForDate(
            scheduleData,
            dateStr,
            reqPauseMap.get(serviceRequest.request_id)
        );
        if (tempPauseOnDate && !isVisitRecordedForDate(existingVisitEntry)) {
            return res.status(400).json({
                success: false,
                message: `Cannot update delivery: service is temporarily paused on ${dateStr}.`
            });
        }

        // Validate provider ownership
        const provUserId = parseInt(provider_user_id || req.headers['x-user-id'] || req.user?.user_id, 10);
        if (status === "In Progress" || provUserId) {
            if (!provUserId || isNaN(provUserId) || provUserId <= 0) {
                return res.status(400).json({
                    success: false,
                    message: "A valid provider_user_id is required."
                });
            }
            const isAssigned = (serviceRequest.provider_user_id === provUserId);
            let isAltAssigned = false;
            const existingVisit = scheduleData.visit_statuses[dateStr];
            if (existingVisit && (existingVisit.actual_provider_id === provUserId || existingVisit.proposed_provider_id === provUserId || existingVisit.alternative_provider_id === provUserId)) {
                isAltAssigned = true;
            }
            if (!isAssigned && !isAltAssigned) {
                return res.status(403).json({
                    success: false,
                    message: "Unauthorized: you are not assigned to this service visit."
                });
            }
        }

        // Validate state transitions
        const currentVisit = scheduleData.visit_statuses[dateStr] || {};
        const currentStatus = currentVisit.status || "Pending";

        if (status === "Completed") {
            const effectiveProvId = provUserId || serviceRequest.provider_user_id;
            const markRes = await markProviderCompleted(pool, {
                requestId,
                deliveryDate: dateStr,
                providerUserId: effectiveProvId,
                reason: reason || null,
            });
            if (!markRes.ok) {
                return res.status(markRes.statusCode || 400).json({
                    success: false,
                    message: markRes.message || "Failed to mark visit as Completed.",
                });
            }
            return res.status(200).json({
                success: true,
                message: markRes.message || "Visit marked as Completed successfully.",
                status: "Completed",
                attendance: markRes.attendance || null,
            });
        }

        if (status === "In Progress") {
            // Duplicate start visit check (idempotent 200 without creating duplicate notifications)
            if (currentStatus === "In Progress") {
                return res.status(200).json({
                    success: true,
                    status: "In Progress",
                    message: "Visit is already in progress."
                });
            }

            // Ineligible visit statuses
            if (currentStatus === "Completed" || currentStatus === "Arrived" || currentStatus === "Unable" || currentStatus === "Cancelled") {
                return res.status(400).json({
                    success: false,
                    message: `Cannot start visit: visit is already ${currentStatus.toLowerCase()}.`
                });
            }

            const todayStr = getAppTodayDateString();
            if (dateStr > todayStr) {
                return res.status(400).json({
                    success: false,
                    message: `Cannot start visit: this visit is scheduled for a future date (${dateStr}).`
                });
            }
        } else if (currentStatus === "Completed" && status !== "Completed") {
            return res.status(400).json({
                success: false,
                message: "Visit is already completed and cannot be transitioned back."
            });
        }

        scheduleData.visit_statuses[dateStr] = {
            ...scheduleData.visit_statuses[dateStr],
            status: status,
            reason: reason || null,
            actual_provider_id: provUserId || serviceRequest.provider_user_id,
            updated_at: new Date().toISOString()
        };

        if (status === "In Progress") {
            scheduleData.visit_statuses[dateStr].started_at = scheduleData.visit_statuses[dateStr].started_at || new Date().toISOString();
        } else if (status === "Arrived") {
            scheduleData.visit_statuses[dateStr].arrived_at = scheduleData.visit_statuses[dateStr].arrived_at || new Date().toISOString();
        } else if (status === "Received") {
            scheduleData.visit_statuses[dateStr].received_at = scheduleData.visit_statuses[dateStr].received_at || new Date().toISOString();
            scheduleData.visit_statuses[dateStr].received_by_user_id = provUserId || serviceRequest.provider_user_id;
        } else if (status === "Completed") {
            scheduleData.visit_statuses[dateStr].completed_at = scheduleData.visit_statuses[dateStr].completed_at || new Date().toISOString();
        }

        const updatedSelectedDays = JSON.stringify(scheduleData);

        // Update ServiceRequests record
        await pool.request()
            .input("request_id", sql.Int, requestId)
            .input("selected_days", sql.NVarChar(sql.MAX), updatedSelectedDays)
            .query(`
                UPDATE ServiceRequests
                SET selected_days = @selected_days
                WHERE request_id = @request_id
            `);

        // Insert Notification for Resident (with duplicate prevention)
        let notifTitle = "Visit Update";
        let notifMsg = `Your visit for ${serviceRequest.service_name} on ${dateStr} has been updated to ${status}.`;
        let notifType = "ServiceStarted";

        if (status === "In Progress") {
            notifTitle = "Delivery on the Way";
            notifMsg = `Your ${serviceRequest.service_name} delivery is being prepared. The Provider is on the way and is expected to arrive soon.`;
            notifType = "ServiceStarted";
        } else if (status === "Arrived") {
            notifTitle = "Provider Arrived";
            notifMsg = `Your Provider has arrived for your ${serviceRequest.service_name} delivery.`;
            notifType = "ServiceArrived";
        } else if (status === "Received") {
            notifTitle = "Delivery Received by Alternate Provider";
            notifMsg = "Your Alternate Provider has received your service delivery.";
            notifType = "ServiceArrived";
        } else if (status === "Completed") {
            notifTitle = "Delivery Completed";
            notifMsg = `Today's ${serviceRequest.service_name} delivery is complete.`;
            notifType = "ServiceCompleted";
        } else if (status === "Unable") {
            notifTitle = "Unable to Visit";
            notifMsg = `${serviceRequest.provider_name} is unable to deliver ${serviceRequest.service_name} on ${dateStr}.${reason ? ' Reason: ' + reason : ''}`;
            notifType = "ServiceUnable";
        }

        const altInfo = resolveAlternateAssignmentForDate(
            scheduleData,
            dateStr,
            serviceRequest.resident_id,
            serviceRequest.provider_user_id
        );
        let notifRecipientId = serviceRequest.resident_id;
        if (status === "Received") {
            notifRecipientId = serviceRequest.resident_id;
        } else if (altInfo.has_alternate_recipient && altInfo.alternate_recipient_user_id) {
            notifRecipientId = altInfo.alternate_recipient_user_id;
        } else if (altInfo.is_resident_shared_away) {
            notifRecipientId = (altInfo.alternate_provider_user_id && altInfo.alternate_provider_user_id !== provUserId)
                ? altInfo.alternate_provider_user_id
                : null;
        }

        if (notifRecipientId) {
            const dupNotifCheck = await pool.request()
                .input("user_id", sql.Int, notifRecipientId)
                .input("request_id", sql.Int, requestId)
                .input("service_date", sql.Date, dateStr)
                .input("notification_type", sql.NVarChar(50), notifType)
                .query(`
                    SELECT TOP 1 notification_id
                    FROM Notifications
                    WHERE user_id = @user_id
                      AND request_id = @request_id
                      AND service_date = @service_date
                      AND notification_type = @notification_type
                `);

            if (dupNotifCheck.recordset.length === 0) {
                await pool.request()
                    .input("user_id", sql.Int, notifRecipientId)
                    .input("request_id", sql.Int, requestId)
                    .input("notification_type", sql.NVarChar(50), notifType)
                    .input("title", sql.NVarChar(200), notifTitle)
                    .input("message", sql.NVarChar(sql.MAX), notifMsg)
                    .input("service_date", sql.Date, dateStr)
                    .input("sender_user_id", sql.Int, provider_user_id || serviceRequest.provider_user_id)
                    .query(`
                        INSERT INTO Notifications (user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id)
                        VALUES (@user_id, @request_id, @notification_type, @title, @message, 0, SYSDATETIME(), @service_date, @sender_user_id)
                    `);
            }
        }

        return res.status(200).json({
            success: true,
            message: `Visit marked as ${status} successfully.`,
            status: status
        });

    } catch (error) {
        console.error("Update visit status error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error while updating visit status."
        });
    }
});

// ============================================================
// 3b. POST /requests/:requestId/dates/:date/arrive
// ============================================================
// Marks provider arrival at delivery location and notifies the resident.
// Note: Per workflow specifications, GPS distance validation is performed at Start Visit;
// arrival does not re-check distance, but validates ownership, visit status, and prevents duplicates.
router.post("/requests/:requestId/dates/:date/arrive", async (req, res) => {
    try {
        const requestId = parseInt(req.params.requestId, 10);
        const dateStr = req.params.date;
        const { provider_user_id } = req.body;

        if (!requestId || isNaN(requestId) || !dateStr) {
            return res.status(400).json({ success: false, message: "Valid request ID and date are required." });
        }

        const provUserId = parseInt(provider_user_id || req.headers['x-user-id'] || req.user?.user_id, 10);
        if (!provUserId || isNaN(provUserId) || provUserId <= 0) {
            return res.status(400).json({ success: false, message: "A valid provider_user_id is required." });
        }

        const pool = await poolPromise;
        const reqResult = await pool.request()
            .input("request_id", sql.Int, requestId)
            .query(`
                SELECT
                    sr.request_id,
                    sr.resident_id,
                    sr.provider_id,
                    sr.selected_days,
                    s.name AS service_name,
                    sp.user_id AS provider_user_id,
                    u_prov.user_name AS provider_name
                FROM ServiceRequests sr
                INNER JOIN ServiceProviders sp ON sr.provider_id = sp.provider_id
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
                WHERE sr.request_id = @request_id
            `);

        if (reqResult.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Service request not found." });
        }

        const serviceRequest = reqResult.recordset[0];

        let scheduleData = {};
        try {
            if (serviceRequest.selected_days && (serviceRequest.selected_days.startsWith("{") || serviceRequest.selected_days.startsWith("["))) {
                scheduleData = JSON.parse(serviceRequest.selected_days);
            }
        } catch (e) {
            scheduleData = {};
        }
        if (!scheduleData.visit_statuses) scheduleData.visit_statuses = {};

        // Check provider ownership
        const isAssigned = (serviceRequest.provider_user_id === provUserId);
        let isAltAssigned = false;
        if (scheduleData.visit_statuses[dateStr]) {
            const v = scheduleData.visit_statuses[dateStr];
            if (v.actual_provider_id === provUserId || v.proposed_provider_id === provUserId || v.alternative_provider_id === provUserId) {
                isAltAssigned = true;
            }
        }
        if (!isAssigned && !isAltAssigned) {
            return res.status(403).json({
                success: false,
                message: "Unauthorized: you are not assigned to this service visit."
            });
        }

        // Check current visit status
        const currentVisit = scheduleData.visit_statuses[dateStr] || {};
        const currentStatus = currentVisit.status || "Pending";

        if (currentStatus === "Arrived") {
            return res.status(200).json({
                success: true,
                status: "Arrived",
                message: "Provider already marked arrived."
            });
        }

        if (currentStatus !== "In Progress") {
            return res.status(400).json({
                success: false,
                message: `Visit must be 'In Progress' before verifying arrival (current status: ${currentStatus}).`
            });
        }

        // Transition status to Arrived
        scheduleData.visit_statuses[dateStr] = {
            ...scheduleData.visit_statuses[dateStr],
            status: "Arrived",
            arrived_at: new Date().toISOString(),
            actual_provider_id: provUserId,
            updated_at: new Date().toISOString()
        };

        await pool.request()
            .input("request_id", sql.Int, requestId)
            .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(scheduleData))
            .query(`
                UPDATE ServiceRequests
                SET selected_days = @selected_days
                WHERE request_id = @request_id
            `);

        // Notify effective recipient (Alternate Friend/Provider if shared, else original Resident)
        const altArriveInfo = resolveAlternateAssignmentForDate(
            scheduleData,
            dateStr,
            serviceRequest.resident_id,
            serviceRequest.provider_user_id
        );
        let arriveNotifRecipientId = serviceRequest.resident_id;
        if (altArriveInfo.has_alternate_recipient && altArriveInfo.alternate_recipient_user_id) {
            arriveNotifRecipientId = altArriveInfo.alternate_recipient_user_id;
        } else if (altArriveInfo.is_resident_shared_away) {
            arriveNotifRecipientId = (altArriveInfo.alternate_provider_user_id && altArriveInfo.alternate_provider_user_id !== provUserId)
                ? altArriveInfo.alternate_provider_user_id
                : null;
        }

        if (arriveNotifRecipientId) {
            const dupArrivalNotif = await pool.request()
                .input("user_id", sql.Int, arriveNotifRecipientId)
                .input("request_id", sql.Int, requestId)
                .input("service_date", sql.Date, dateStr)
                .input("notification_type", sql.NVarChar(50), "ServiceArrived")
                .query(`
                    SELECT TOP 1 notification_id
                    FROM Notifications
                    WHERE user_id = @user_id
                      AND request_id = @request_id
                      AND service_date = @service_date
                      AND notification_type = @notification_type
                `);

            if (dupArrivalNotif.recordset.length === 0) {
                await pool.request()
                    .input("user_id", sql.Int, arriveNotifRecipientId)
                    .input("request_id", sql.Int, requestId)
                    .input("notification_type", sql.NVarChar(50), "ServiceArrived")
                    .input("title", sql.NVarChar(200), "Provider Arrived")
                    .input("message", sql.NVarChar(sql.MAX), `Your Provider has arrived for your ${serviceRequest.service_name} delivery.`)
                    .input("service_date", sql.Date, dateStr)
                    .input("sender_user_id", sql.Int, provUserId)
                    .query(`
                        INSERT INTO Notifications (user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id)
                        VALUES (@user_id, @request_id, @notification_type, @title, @message, 0, SYSDATETIME(), @service_date, @sender_user_id)
                    `);
            }
        }

        return res.status(200).json({
            success: true,
            message: "Arrival marked successfully.",
            status: "Arrived"
        });

    } catch (error) {
        console.error("Arrival verification error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error while verifying arrival."
        });
    }
});

// ============================================================
// 3c. POST /requests/:requestId/dates/:date/messages
// ============================================================
// Allows Resident (or Provider) to send arrival reply/gate instructions.
router.post("/requests/:requestId/dates/:date/messages", async (req, res) => {
    try {
        const requestId = parseInt(req.params.requestId, 10);
        const dateStr = req.params.date;
        const { sender_id, message, message_text } = req.body;
        const text = (message || message_text || "").trim();

        if (!requestId || isNaN(requestId) || !dateStr || !sender_id || !text) {
            return res.status(400).json({
                success: false,
                message: "Request ID, date, sender_id, and non-empty message are required."
            });
        }

        const senderUserId = parseInt(sender_id, 10);
        const pool = await poolPromise;

        const reqResult = await pool.request()
            .input("request_id", sql.Int, requestId)
            .query(`
                SELECT
                    sr.request_id,
                    sr.resident_id,
                    sr.provider_id,
                    sr.selected_days,
                    s.name AS service_name,
                    sp.user_id AS provider_user_id,
                    u_prov.user_name AS provider_name,
                    u_res.user_name AS resident_name
                FROM ServiceRequests sr
                INNER JOIN ServiceProviders sp ON sr.provider_id = sp.provider_id
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
                INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
                WHERE sr.request_id = @request_id
            `);

        if (reqResult.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Service request not found." });
        }

        const serviceRequest = reqResult.recordset[0];
        let scheduleData = {};
        try {
            if (serviceRequest.selected_days && (serviceRequest.selected_days.startsWith("{") || serviceRequest.selected_days.startsWith("["))) {
                scheduleData = JSON.parse(serviceRequest.selected_days);
            }
        } catch (e) {
            scheduleData = {};
        }
        if (!scheduleData.visit_statuses) scheduleData.visit_statuses = {};

        const altMsgInfo = resolveAlternateAssignmentForDate(
            scheduleData,
            dateStr,
            serviceRequest.resident_id,
            serviceRequest.provider_user_id
        );
        const isResident = (senderUserId === serviceRequest.resident_id ||
            (altMsgInfo.alternate_recipient_user_id && senderUserId === altMsgInfo.alternate_recipient_user_id));
        const isProvider = (senderUserId === serviceRequest.provider_user_id ||
            scheduleData.visit_statuses[dateStr]?.actual_provider_id === senderUserId ||
            (altMsgInfo.alternate_provider_user_id && senderUserId === altMsgInfo.alternate_provider_user_id));

        if (!isResident && !isProvider) {
            return res.status(403).json({
                success: false,
                message: "Unauthorized: you do not have permission to send messages for this visit."
            });
        }

        let receiverId;
        if (isResident && !isProvider) {
            receiverId = scheduleData.visit_statuses[dateStr]?.actual_provider_id ||
                altMsgInfo.alternate_provider_user_id ||
                serviceRequest.provider_user_id;
        } else if (altMsgInfo.has_alternate_recipient && altMsgInfo.alternate_recipient_user_id) {
            receiverId = altMsgInfo.alternate_recipient_user_id;
        } else if (altMsgInfo.is_resident_shared_away && altMsgInfo.alternate_provider_user_id && altMsgInfo.alternate_provider_user_id !== senderUserId) {
            receiverId = altMsgInfo.alternate_provider_user_id;
        } else {
            receiverId = serviceRequest.resident_id;
        }

        // Save in VisitMessages table
        const msgInsert = await pool.request()
            .input("request_id", sql.Int, requestId)
            .input("service_date", sql.Date, dateStr)
            .input("sender_id", sql.Int, senderUserId)
            .input("receiver_id", sql.Int, receiverId)
            .input("message_text", sql.NVarChar(sql.MAX), text)
            .query(`
                INSERT INTO VisitMessages (request_id, service_date, sender_id, receiver_id, message_text, created_at)
                OUTPUT INSERTED.message_id, INSERTED.created_at
                VALUES (@request_id, @service_date, @sender_id, @receiver_id, @message_text, SYSDATETIME())
            `);

        // If sent by Resident/Alternate Receiver, persist resident_message and notify Provider
        if (isResident && !isProvider) {
            scheduleData.visit_statuses[dateStr] = {
                ...scheduleData.visit_statuses[dateStr],
                resident_message: text,
                resident_message_at: new Date().toISOString()
            };

            await pool.request()
                .input("request_id", sql.Int, requestId)
                .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(scheduleData))
                .query(`
                    UPDATE ServiceRequests
                    SET selected_days = @selected_days
                    WHERE request_id = @request_id
                `);

            // Insert notification for Provider
            await pool.request()
                .input("user_id", sql.Int, receiverId)
                .input("request_id", sql.Int, requestId)
                .input("notification_type", sql.NVarChar(50), "ResidentMessage")
                .input("title", sql.NVarChar(200), `Delivery Instructions from ${serviceRequest.resident_name}`)
                .input("message", sql.NVarChar(sql.MAX), text)
                .input("service_date", sql.Date, dateStr)
                .input("sender_user_id", sql.Int, senderUserId)
                .query(`
                    INSERT INTO Notifications (user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id)
                    VALUES (@user_id, @request_id, @notification_type, @title, @message, 0, SYSDATETIME(), @service_date, @sender_user_id)
                `);
        } else if (isProvider && receiverId && !(altMsgInfo.is_resident_shared_away && receiverId === serviceRequest.resident_id)) {
            // Notify Alternate Receiver / Resident when Provider sends a message
            await pool.request()
                .input("user_id", sql.Int, receiverId)
                .input("request_id", sql.Int, requestId)
                .input("notification_type", sql.NVarChar(50), "ResidentMessage")
                .input("title", sql.NVarChar(200), `Delivery Message from ${serviceRequest.provider_name}`)
                .input("message", sql.NVarChar(sql.MAX), text)
                .input("service_date", sql.Date, dateStr)
                .input("sender_user_id", sql.Int, senderUserId)
                .query(`
                    INSERT INTO Notifications (user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id)
                    VALUES (@user_id, @request_id, @notification_type, @title, @message, 0, SYSDATETIME(), @service_date, @sender_user_id)
                `);
        }

        const inserted = msgInsert.recordset[0];
        return res.status(200).json({
            success: true,
            message: "Message sent successfully.",
            data: {
                message_id: inserted.message_id,
                message: text,
                created_at: inserted.created_at
            }
        });

    } catch (error) {
        console.error("Send visit message error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error while sending visit message."
        });
    }
});

// ============================================================
// 3d. GET /requests/:requestId/dates/:date/messages
// ============================================================
// Retrieves messages sent for a specific visit date.
router.get("/requests/:requestId/dates/:date/messages", async (req, res) => {
    try {
        const requestId = parseInt(req.params.requestId, 10);
        const dateStr = req.params.date;
        const rawUserId = req.headers["x-user-id"] || req.headers["user-id"] || req.query.user_id;
        const userId = parseInt(rawUserId, 10);

        if (!requestId || isNaN(requestId) || !dateStr) {
            return res.status(400).json({ success: false, message: "Valid request ID and date are required." });
        }

        const pool = await poolPromise;
        if (userId && !isNaN(userId)) {
            const authCheck = await pool.request()
                .input("request_id", sql.Int, requestId)
                .query(`
                    SELECT sr.resident_id, sp.user_id AS provider_user_id, sr.selected_days
                    FROM ServiceRequests sr
                    INNER JOIN ServiceProviders sp ON sr.provider_id = sp.provider_id
                    WHERE sr.request_id = @request_id
                `);
            if (authCheck.recordset.length > 0) {
                const r = authCheck.recordset[0];
                let actualProvId = null;
                let altGetInfo = { alternate_recipient_user_id: null, alternate_provider_user_id: null };
                try {
                    const parsed = JSON.parse(r.selected_days);
                    actualProvId = parsed.visit_statuses?.[dateStr]?.actual_provider_id;
                    altGetInfo = resolveAlternateAssignmentForDate(parsed, dateStr, r.resident_id, r.provider_user_id);
                } catch (e) { }

                if (
                    userId !== r.resident_id &&
                    userId !== r.provider_user_id &&
                    userId !== actualProvId &&
                    userId !== altGetInfo.alternate_recipient_user_id &&
                    userId !== altGetInfo.alternate_provider_user_id
                ) {
                    return res.status(403).json({
                        success: false,
                        message: "Unauthorized to access messages for this visit."
                    });
                }
            }
        }

        const result = await pool.request()
            .input("request_id", sql.Int, requestId)
            .input("service_date", sql.Date, dateStr)
            .query(`
                SELECT
                    m.message_id,
                    m.request_id,
                    CONVERT(varchar(10), m.service_date, 120) AS service_date,
                    m.sender_id,
                    m.receiver_id,
                    m.message_text,
                    m.created_at,
                    u.user_name AS sender_name,
                    u.user_image AS sender_image
                FROM VisitMessages m
                INNER JOIN Users u ON m.sender_id = u.user_id
                WHERE m.request_id = @request_id
                  AND m.service_date = @service_date
                ORDER BY m.created_at ASC
            `);

        return res.status(200).json({
            success: true,
            messages: result.recordset
        });

    } catch (error) {
        console.error("Get visit messages error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error while fetching visit messages."
        });
    }
});

// ============================================================
// 4. GET /provider/:provider_id/alternative-requests
// ============================================================
// Returns future service requests for alternative provider proposals.
router.get("/provider/:provider_id/alternative-requests", async (req, res) => {
    try {
        const providerId = parseInt(req.params.provider_id, 10);
        const pool = await poolPromise;

        const result = await pool.request()
            .input("provider_id", sql.Int, providerId)
            .query(`
                SELECT
                    sr.request_id,
                    sr.selected_days,
                    s.name AS service,
                    u_res.user_name AS resident_name,
                    u_res.user_image AS resident_image
                FROM ServiceRequests sr
                INNER JOIN ServiceProviders sp ON sr.provider_id = sp.provider_id
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
                WHERE (sp.user_id = @provider_id OR sr.provider_id = @provider_id)
                  AND sr.status = 'Accepted'
            `);

        const requests = [];
        for (const row of result.recordset) {
            let parsed = null;
            try {
                if (row.selected_days) parsed = JSON.parse(row.selected_days);
            } catch (e) { }

            const dates = [];
            if (parsed && Array.isArray(parsed.days)) {
                // Generate next 14 days matching subscription
                for (let i = 1; i <= 14; i++) {
                    const d = new Date();
                    d.setDate(d.getDate() + i);
                    const dateStr = d.toISOString().slice(0, 10);
                    const dayName = getDayName(dateStr);
                    if (parsed.days.some(day => day.day_title?.toLowerCase() === dayName.toLowerCase())) {
                        dates.push({ service_date: dateStr, day_title: dayName });
                    }
                }
            } else if (parsed && parsed.request_kind === "Extra" && Array.isArray(parsed.selected_dates)) {
                for (const d of parsed.selected_dates) {
                    const dateVal = typeof d === "string" ? d : d.date;
                    if (dateVal) {
                        dates.push({ service_date: dateVal, day_title: getDayName(dateVal) });
                    }
                }
            }

            if (dates.length > 0) {
                requests.push({
                    request_id: row.request_id,
                    service: row.service,
                    resident_name: row.resident_name,
                    resident_image: row.resident_image || null,
                    dates: dates
                });
            }
        }

        return res.status(200).json({
            success: true,
            requests: requests
        });

    } catch (error) {
        console.error("Get alternative requests error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error while fetching alternative requests."
        });
    }
});

// ============================================================
// 5. GET /requests/:requestId/alternatives/providers
// ============================================================
// Finds available alternative providers for this subservice
router.get("/requests/:requestId/alternatives/providers", async (req, res) => {
    try {
        const requestId = parseInt(req.params.requestId, 10);
        const currentProviderUserId = parseInt(req.query.provider_user_id, 10);
        const pool = await poolPromise;

        const reqQuery = await pool.request()
            .input("request_id", sql.Int, requestId)
            .query("SELECT sub_service_id FROM ServiceRequests WHERE request_id = @request_id");

        if (reqQuery.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Request not found." });
        }

        const subServiceId = reqQuery.recordset[0].sub_service_id;

        const providersQuery = await pool.request()
            .input("sub_service_id", sql.Int, subServiceId)
            .input("current_user_id", sql.Int, currentProviderUserId)
            .query(`
                SELECT sp.provider_id, sp.user_id, u.user_name AS provider_name, u.user_image AS provider_image, u.user_image AS user_image
                FROM ServiceProviders sp
                INNER JOIN Users u ON sp.user_id = u.user_id
                WHERE sp.subservice_id = @sub_service_id
                  AND sp.user_id != @current_user_id
                  AND u.role = 'PROVIDER'
                  AND (sp.is_active = 1 OR sp.is_active IS NULL)
            `);

        return res.status(200).json({
            success: true,
            providers: providersQuery.recordset
        });
    } catch (error) {
        console.error("Get alternative providers error:", error);
        return res.status(500).json({ success: false, message: "Server error." });
    }
});

// ============================================================
// 6. POST /requests/:requestId/alternatives
// ============================================================
// Proposes an alternative provider for dates and notifies resident
router.post("/requests/:requestId/alternatives", async (req, res) => {
    try {
        const requestId = parseInt(req.params.requestId, 10);
        const { provider_user_id, provider_id, dates } = req.body;
        const pool = await poolPromise;

        const reqQuery = await pool.request()
            .input("request_id", sql.Int, requestId)
            .query(`
                SELECT sr.request_id, sr.resident_id, sr.sub_service_id, sr.selected_days,
                       s.name AS service_name, u_prov.user_name AS current_provider_name
                FROM ServiceRequests sr
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN ServiceProviders sp ON sr.provider_id = sp.provider_id
                INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
                WHERE sr.request_id = @request_id
            `);

        if (reqQuery.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Request not found." });
        }

        const sr = reqQuery.recordset[0];

        // Lookup alternative provider details
        const altProvQuery = await pool.request()
            .input("provider_id", sql.Int, provider_id)
            .query(`
                SELECT TOP 1 sp.provider_id, sp.user_id, u.user_name
                FROM ServiceProviders sp
                INNER JOIN Users u ON sp.user_id = u.user_id
                WHERE (sp.provider_id = @provider_id OR sp.user_id = @provider_id)
            `);

        if (altProvQuery.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Alternative provider not found." });
        }

        const altUser = altProvQuery.recordset[0];

        let parsed = {};
        try {
            parsed = JSON.parse(sr.selected_days || "{}");
        } catch (e) {
            parsed = {};
        }

        if (!parsed.visit_statuses) parsed.visit_statuses = {};

        const selectedDates = Array.isArray(dates) ? dates : [dates];
        for (const d of selectedDates) {
            parsed.visit_statuses[d] = {
                status: "Alternative Proposed",
                actual_provider_id: altUser.user_id,
                actual_sp_id: altUser.provider_id,
                proposed_provider_id: altUser.user_id,
                proposed_provider_name: altUser.user_name,
                assigned_by: provider_user_id,
                updated_at: new Date().toISOString()
            };

            // Insert notification for the Resident
            await pool.request()
                .input("user_id", sql.Int, sr.resident_id)
                .input("request_id", sql.Int, requestId)
                .input("notification_type", sql.NVarChar(50), "AlternativeProposed")
                .input("title", sql.NVarChar(200), `Alternative provider proposed for ${d}`)
                .input("message", sql.NVarChar(sql.MAX), `${altUser.user_name} is proposed as the alternative provider for ${sr.service_name} on ${d}.`)
                .input("service_date", sql.Date, d)
                .input("sender_user_id", sql.Int, altUser.user_id)
                .query(`
                    INSERT INTO Notifications (user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id)
                    VALUES (@user_id, @request_id, @notification_type, @title, @message, 0, SYSDATETIME(), @service_date, @sender_user_id)
                `);
        }

        await pool.request()
            .input("request_id", sql.Int, requestId)
            .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
            .query("UPDATE ServiceRequests SET selected_days = @selected_days WHERE request_id = @request_id");

        return res.status(200).json({
            success: true,
            message: "Alternative proposal sent to the resident."
        });
    } catch (error) {
        console.error("Assign alternative error:", error);
        return res.status(500).json({ success: false, message: "Server error." });
    }
});

// ============================================================
// 7. POST /requests/:requestId/dates/:date/alternative/respond
// ============================================================
// Endpoint called by resident_notifications.dart to accept or cancel an alternative proposal
router.post("/requests/:requestId/dates/:date/alternative/respond", async (req, res) => {
    try {
        const requestId = parseInt(req.params.requestId, 10);
        const dateStr = req.params.date;
        const { resident_id, action } = req.body;

        if (!requestId || isNaN(requestId) || !dateStr) {
            return res.status(400).json({ success: false, message: "Request ID and date are required." });
        }

        if (action !== "accept" && action !== "cancel" && action !== "reject") {
            return res.status(400).json({ success: false, message: "Action must be 'accept' or 'cancel'." });
        }

        const pool = await poolPromise;

        const reqQuery = await pool.request()
            .input("request_id", sql.Int, requestId)
            .query("SELECT request_id, resident_id, selected_days FROM ServiceRequests WHERE request_id = @request_id");

        if (reqQuery.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Service request not found." });
        }

        const sr = reqQuery.recordset[0];
        if (resident_id && sr.resident_id !== parseInt(resident_id, 10)) {
            return res.status(403).json({ success: false, message: "Unauthorized resident." });
        }

        let parsed = {};
        try {
            parsed = JSON.parse(sr.selected_days || "{}");
        } catch (e) {
            parsed = {};
        }

        if (!parsed.visit_statuses) parsed.visit_statuses = {};

        const existingStatus = parsed.visit_statuses[dateStr] || {};

        if (action === "accept") {
            parsed.visit_statuses[dateStr] = {
                ...existingStatus,
                status: "Alternative Accepted",
                accepted_at: new Date().toISOString()
            };
        } else {
            parsed.visit_statuses[dateStr] = {
                ...existingStatus,
                status: "Alternative Rejected",
                rejected_at: new Date().toISOString()
            };
        }

        // Update ServiceRequests
        await pool.request()
            .input("request_id", sql.Int, requestId)
            .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
            .query("UPDATE ServiceRequests SET selected_days = @selected_days WHERE request_id = @request_id");

        // Mark notification as read
        await pool.request()
            .input("request_id", sql.Int, requestId)
            .input("user_id", sql.Int, sr.resident_id)
            .input("service_date", sql.Date, dateStr)
            .query(`
                UPDATE Notifications
                SET is_read = 1
                WHERE request_id = @request_id
                  AND user_id = @user_id
                  AND (service_date = @service_date OR notification_type = 'AlternativeProposed')
            `);

        return res.status(200).json({
            success: true,
            message: action === "accept" ? "Alternative provider confirmed." : "Alternative proposal cancelled."
        });
    } catch (error) {
        console.error("Alternative respond error:", error);
        return res.status(500).json({ success: false, message: "Server error." });
    }
});

// ============================================================
// 8. POST /requests/:requestId/dates/:date/alternative/cancel
// ============================================================
router.post("/requests/:requestId/dates/:date/alternative/cancel", async (req, res) => {
    try {
        const requestId = parseInt(req.params.requestId, 10);
        const dateStr = req.params.date;
        const { provider_user_id, available, reason } = req.body;
        const pool = await poolPromise;

        const reqQuery = await pool.request()
            .input("request_id", sql.Int, requestId)
            .query("SELECT selected_days, provider_id FROM ServiceRequests WHERE request_id = @request_id");

        if (reqQuery.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Request not found." });
        }

        let parsed = {};
        try {
            parsed = JSON.parse(reqQuery.recordset[0].selected_days || "{}");
        } catch (e) { }

        if (!parsed.visit_statuses) parsed.visit_statuses = {};

        if (available) {
            // Take date back
            parsed.visit_statuses[dateStr] = {
                status: "Pending",
                actual_provider_id: provider_user_id,
                updated_at: new Date().toISOString()
            };
        } else {
            // Neither can deliver
            parsed.visit_statuses[dateStr] = {
                status: "Unable",
                reason: reason || "Neither provider available",
                updated_at: new Date().toISOString()
            };
        }

        await pool.request()
            .input("request_id", sql.Int, requestId)
            .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
            .query("UPDATE ServiceRequests SET selected_days = @selected_days WHERE request_id = @request_id");

        return res.status(200).json({
            success: true,
            message: available ? "Date reassigned to you." : "Resident notified of cancellation."
        });
    } catch (error) {
        console.error("Cancel alternative error:", error);
        return res.status(500).json({ success: false, message: "Server error." });
    }
});

module.exports = router;
