const {
    canonicalShiftTitle,
    defaultTimesForShift,
    fetchProviderOfferedShiftsMap,
    filterDayShiftsByProviderConfig
} = require("./shift_validation");
const { shouldSkipDeliveryForLifecycle } = require("../routes/subscription_termination");
const { getCachedClockSnapshot } = require("./app_clock_service");
const { resolveAlternateAssignmentForDate } = require("./alternate_assignment_helper");
const { getOneTimeScheduledDate, isOneTimeSubscription } = require("./one_time_subscription_helper");

const NEAR_RADIUS_METERS = 500;
const EXIT_RADIUS_METERS = 530; // 30m hysteresis outside 500m radius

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
    return Math.round(earthRadiusMeters * c);
}

function getPakistanDateString(date = null) {
    const target = date || new Date(getCachedClockSnapshot().effective_app_utc_ms);
    return new Intl.DateTimeFormat("en-CA", {
        timeZone: "Asia/Karachi",
        year: "numeric",
        month: "2-digit",
        day: "2-digit"
    }).format(target);
}

function getPakistanTimeString(date = null) {
    const target = date || new Date(getCachedClockSnapshot().effective_app_utc_ms);
    return new Intl.DateTimeFormat("en-GB", {
        timeZone: "Asia/Karachi",
        hour: "2-digit",
        minute: "2-digit",
        hour12: false
    }).format(target);
}

function getDayNameFromDateString(dateStr) {
    const [year, month, day] = dateStr.split("-").map(Number);
    const dateObj = new Date(Date.UTC(year, month - 1, day));
    const days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
    return days[dateObj.getUTCDay()];
}

function normalizeTimeHHmm(val, fallback) {
    if (!val) return fallback;
    if (val instanceof Date && !isNaN(val.getTime())) {
        const hh = String(val.getUTCHours()).padStart(2, "0");
        const mm = String(val.getUTCMinutes()).padStart(2, "0");
        return `${hh}:${mm}`;
    }
    const s = val.toString().trim();
    const match = s.match(/(\d{1,2}):(\d{2})/);
    if (!match) return fallback;
    return `${match[1].padStart(2, "0")}:${match[2]}`;
}

function isCurrentTimeInWindow(currentTimeStr, fromTime, toTime) {
    if (!currentTimeStr || !fromTime || !toTime) return false;
    const fromHHmm = normalizeTimeHHmm(fromTime, "06:00");
    const toHHmm = normalizeTimeHHmm(toTime, "10:00");
    const crossesMidnight = toHHmm < fromHHmm;

    if (!crossesMidnight) {
        return currentTimeStr >= fromHHmm && currentTimeStr <= toHHmm;
    }
    return currentTimeStr >= fromHHmm || currentTimeStr <= toHHmm;
}

function parseScheduleData(rawSelectedDays) {
    if (!rawSelectedDays) return null;
    if (typeof rawSelectedDays === "object") {
        return rawSelectedDays;
    }
    const str = rawSelectedDays.toString().trim();
    if (!str) return null;
    if (str.startsWith("{") || str.startsWith("[")) {
        try {
            return JSON.parse(str);
        } catch (_) {
            return null;
        }
    }
    // Legacy comma-separated weekday list
    const days = str
        .split(",")
        .map((d) => d.trim())
        .filter(Boolean)
        .map((dayTitle) => ({
            day_title: dayTitle,
            shifts: [{ title: "Morning" }]
        }));
    return { days };
}

/**
 * Resolves the scheduled shift time windows for a subscription on `todayDateStr` / `todayDayName`.
 * Returns an array of { title, from_time, to_time } objects (empty array if not scheduled today
 * or if visit ownership / status / lifecycle excludes today).
 */
function resolveTodayShiftWindowsForSubscription({
    row,
    parsed,
    providerUserId,
    resolvedProviderIdSet,
    offeredShiftsMap,
    todayDateStr,
    todayDayName
}) {
    const startDate = row.start_date ? row.start_date.toString().substring(0, 10) : null;
    if (startDate && startDate > todayDateStr) {
        return { eligible: false, reason: "Before start_date", shifts: [] };
    }

    if (!parsed) {
        return { eligible: false, reason: "No schedule data", shifts: [] };
    }

    if (Array.isArray(parsed.cancelled_dates) && parsed.cancelled_dates.includes(todayDateStr)) {
        return { eligible: false, reason: "Cancelled date", shifts: [] };
    }

    const visitStatuses = parsed.visit_statuses || {};
    const v = visitStatuses[todayDateStr] || null;

    if (shouldSkipDeliveryForLifecycle(parsed, todayDateStr, v)) {
        return { eligible: false, reason: "Subscription paused or ended", shifts: [] };
    }

    if (isOneTimeSubscription(parsed)) {
        const oneTimeDate = getOneTimeScheduledDate(parsed, row.start_date);
        if (oneTimeDate && todayDateStr !== oneTimeDate) {
            return { eligible: false, reason: "One-time delivery date mismatch", shifts: [] };
        }
    }

    // Determine provider responsibility (handles Alternative Provider reassignment)
    const isOriginalProvider =
        row.provider_user_id === providerUserId ||
        row.sr_provider_id === providerUserId ||
        resolvedProviderIdSet.has(row.sr_provider_id);

    let isAlternativeProvider = false;
    if (v) {
        const actualProv = v.actual_provider_id || v.alternative_user_id || v.proposed_provider_id;
        const isAssignedAlt =
            actualProv === providerUserId ||
            (actualProv != null && resolvedProviderIdSet.has(actualProv));

        if (isAssignedAlt) {
            if (v.status === "Alternative Proposed" || v.status === "Alternative Rejected") {
                return { eligible: false, reason: "Alternative proposal not accepted", shifts: [] };
            }
            isAlternativeProvider = true;
        } else if (isOriginalProvider) {
            if (
                v.status === "Alternative Accepted" ||
                v.status === "Alternative Assigned" ||
                v.accepted_at != null ||
                (actualProv != null &&
                    actualProv !== providerUserId &&
                    !resolvedProviderIdSet.has(actualProv) &&
                    v.status !== "Alternative Proposed" &&
                    v.status !== "Alternative Rejected")
            ) {
                return { eligible: false, reason: "Reassigned to alternative provider", shifts: [] };
            }
        }

        const normalizedVStatus = (v.status || "").toString().trim().toLowerCase();
        if (
            normalizedVStatus === "completed" ||
            normalizedVStatus === "unable" ||
            normalizedVStatus === "cancelled"
        ) {
            return { eligible: false, reason: `Visit already ${v.status}`, shifts: [] };
        }
    }

    const rowFromTime = normalizeTimeHHmm(row.from_time, null);
    const rowToTime = normalizeTimeHHmm(row.to_time, null);
    const shifts = [];

    if (parsed.request_kind === "Extra") {
        const sDates = parsed.selected_dates || [];
        for (const d of sDates) {
            const val = typeof d === "string" ? d : d?.date;
            if (val === todayDateStr) {
                if (typeof d === "object" && Array.isArray(d.shifts) && d.shifts.length > 0) {
                    for (const sh of d.shifts) {
                        const title = canonicalShiftTitle(typeof sh === "object" ? sh.title : sh);
                        const defaults = defaultTimesForShift(title);
                        shifts.push({
                            title,
                            from_time: normalizeTimeHHmm(typeof sh === "object" ? sh.from_time : null, rowFromTime || defaults.from_time),
                            to_time: normalizeTimeHHmm(typeof sh === "object" ? sh.to_time : null, rowToTime || defaults.to_time)
                        });
                    }
                } else {
                    const shiftTitle = canonicalShiftTitle((typeof d === "object" && d.shift) || "Morning");
                    const defaults = defaultTimesForShift(shiftTitle);
                    shifts.push({
                        title: shiftTitle,
                        from_time: normalizeTimeHHmm(typeof d === "object" ? d.from_time : null, rowFromTime || defaults.from_time),
                        to_time: normalizeTimeHHmm(typeof d === "object" ? d.to_time : null, rowToTime || defaults.to_time)
                    });
                }
                break;
            }
        }
    } else {
        const days = Array.isArray(parsed) ? parsed : (parsed.days || []);
        for (const day of days) {
            if (day.day_title && day.day_title.trim().toLowerCase() === todayDayName.toLowerCase()) {
                const spProvId = row.resolved_sp_provider_id;
                const providerDayMap = spProvId ? offeredShiftsMap.get(spProvId) : null;
                const providerHasConfig = Boolean(providerDayMap && providerDayMap.size > 0);
                const offeredForDay = providerHasConfig
                    ? (providerDayMap.get(todayDayName.toLowerCase()) || [])
                    : [];

                const filtered = filterDayShiftsByProviderConfig(
                    day.shifts,
                    offeredForDay,
                    providerHasConfig,
                    rowFromTime,
                    rowToTime
                );

                for (const shiftObj of filtered) {
                    const title = canonicalShiftTitle(shiftObj.title);
                    const defaults = defaultTimesForShift(title);
                    shifts.push({
                        title,
                        from_time: normalizeTimeHHmm(shiftObj.from_time, rowFromTime || defaults.from_time),
                        to_time: normalizeTimeHHmm(shiftObj.to_time, rowToTime || defaults.to_time)
                    });
                }
                break;
            }
        }
    }

    if (shifts.length === 0 && isAlternativeProvider) {
        const altTitle = (v && v.shift_title) ? canonicalShiftTitle(v.shift_title) : "Morning";
        const defaults = defaultTimesForShift(altTitle);
        shifts.push({
            title: altTitle,
            from_time: rowFromTime || defaults.from_time,
            to_time: rowToTime || defaults.to_time
        });
    }

    if (shifts.length === 0) {
        return { eligible: false, reason: `Not scheduled for ${todayDayName}`, shifts: [] };
    }

    return { eligible: true, reason: null, shifts };
}

/**
 * Evaluates 500m proximity for a provider across all active subscriptions,
 * validating day, shift time window, completion/unable/cancellation/lifecycle/skip status,
 * and preventing duplicate Service Is Near notifications on the same delivery date.
 */
async function evaluateProximityAndNotify({
    pool,
    sql,
    providerUserId,
    lat,
    lon,
    trackGeofenceState = false,
    now = null
}) {
    const effectiveNow = now || new Date(getCachedClockSnapshot().effective_app_utc_ms);
    const todayPakistanDate = getPakistanDateString(effectiveNow);
    const currentTimeStr = getPakistanTimeString(effectiveNow);
    const todayDayName = getDayNameFromDateString(todayPakistanDate);

    // Fetch all ServiceProviders.provider_id values owned by this provider user
    const spOwnedRes = await pool.request()
        .input("provider_user_id", sql.Int, providerUserId)
        .query(`
            SELECT provider_id
            FROM ServiceProviders
            WHERE user_id = @provider_user_id
        `);
    const resolvedProviderIds = spOwnedRes.recordset
        .map((r) => parseInt(r.provider_id, 10))
        .filter((id) => Number.isInteger(id) && id > 0);
    const resolvedProviderIdSet = new Set(resolvedProviderIds);

    const providerIdFilter = resolvedProviderIds.length > 0
        ? `OR sr.provider_id IN (${resolvedProviderIds.join(",")})`
        : "";
    const altProviderIdFilter = resolvedProviderIds.length > 0
        ? resolvedProviderIds
            .map((id) => `OR sr.selected_days LIKE '%"actual_provider_id":${id}%' OR sr.selected_days LIKE '%"alternative_user_id":${id}%'`)
            .join("\n                      ")
        : "";

    const eligibleResidentsQuery = await pool.request()
        .input("provider_user_id", sql.Int, providerUserId)
        .query(`
            WITH LatestResidentAddresses AS (
                SELECT
                    user_id,
                    latitude,
                    longitude,
                    area,
                    city,
                    ROW_NUMBER() OVER (PARTITION BY user_id ORDER BY address_id DESC) AS rn
                FROM Addresses
                WHERE latitude IS NOT NULL AND longitude IS NOT NULL
            )
            SELECT DISTINCT
                sr.request_id,
                sr.resident_id,
                sr.provider_id AS sr_provider_id,
                sr.selected_days,
                CONVERT(varchar(10), sr.start_date, 120) AS start_date,
                CONVERT(varchar(5), sr.from_time, 108) AS from_time,
                CONVERT(varchar(5), sr.to_time, 108) AS to_time,
                sp.provider_id AS resolved_sp_provider_id,
                sp.user_id AS provider_user_id,
                u_res.user_name AS resident_name,
                u_prov.user_name AS provider_name,
                COALESCE(sub.service_name, u_prov.service_name, 'Service') AS service_name,
                sub.name AS subservice_name,
                la.latitude AS res_latitude,
                la.longitude AS res_longitude
            FROM ServiceRequests sr
            OUTER APPLY (
                SELECT TOP 1
                    sp.provider_id,
                    sp.user_id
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
            INNER JOIN Users u_prov ON COALESCE(sp.user_id, @provider_user_id) = u_prov.user_id
            INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
            LEFT JOIN SubService sub ON sr.sub_service_id = sub.Id
            INNER JOIN LatestResidentAddresses la ON sr.resident_id = la.user_id AND la.rn = 1
            WHERE UPPER(sr.status) IN ('ACCEPTED', 'IN PROGRESS')
              AND (
                  sp.user_id = @provider_user_id
                  OR sr.provider_id = @provider_user_id
                  ${providerIdFilter}
                  OR sr.selected_days LIKE '%"actual_provider_id":' + CAST(@provider_user_id AS varchar) + '%'
                  OR sr.selected_days LIKE '%"alternative_user_id":' + CAST(@provider_user_id AS varchar) + '%'
                  ${altProviderIdFilter}
              )
        `);

    const rows = eligibleResidentsQuery.recordset || [];
    const offeredShiftsMap = await fetchProviderOfferedShiftsMap(
        pool,
        rows.map((r) => r.resolved_sp_provider_id).filter(Boolean)
    );

    const proximityResults = [];
    const geofenceEvents = [];

    for (const resRow of rows) {
        const parsed = parseScheduleData(resRow.selected_days);
        const scheduleEval = resolveTodayShiftWindowsForSubscription({
            row: resRow,
            parsed,
            providerUserId,
            resolvedProviderIdSet,
            offeredShiftsMap,
            todayDateStr: todayPakistanDate,
            todayDayName
        });

        if (!scheduleEval.eligible) {
            proximityResults.push({
                resident_id: resRow.resident_id,
                resident_name: resRow.resident_name,
                request_id: resRow.request_id,
                distance_meters: null,
                notified: false,
                reason: scheduleEval.reason
            });
            continue;
        }

        // Check whether current Pakistan time falls inside at least one shift window for today
        const activeShift = scheduleEval.shifts.find((s) =>
            isCurrentTimeInWindow(currentTimeStr, s.from_time, s.to_time)
        );
        if (!activeShift) {
            proximityResults.push({
                resident_id: resRow.resident_id,
                resident_name: resRow.resident_name,
                request_id: resRow.request_id,
                distance_meters: null,
                notified: false,
                reason: `Outside scheduled shift window (${currentTimeStr})`
            });
            continue;
        }

        // Out of station check
        const oosCheck = await pool.request()
            .input("resident_id", sql.Int, resRow.resident_id)
            .input("target_date", sql.Date, todayPakistanDate)
            .query(`
                SELECT TOP 1 availability_id
                FROM ResidentOutOfStation
                WHERE resident_id = @resident_id
                  AND @target_date BETWEEN start_date AND end_date
                  AND UPPER(status) = 'ACTIVE'
            `);
        if (oosCheck.recordset.length > 0) {
            proximityResults.push({
                resident_id: resRow.resident_id,
                resident_name: resRow.resident_name,
                request_id: resRow.request_id,
                distance_meters: null,
                notified: false,
                reason: "Resident out of station"
            });
            continue;
        }

        // Garbage skip check
        const skipCheck = await pool.request()
            .input("resident_id", sql.Int, resRow.resident_id)
            .input("request_id", sql.Int, resRow.request_id)
            .input("target_date", sql.Date, todayPakistanDate)
            .query(`
                SELECT TOP 1 skip_request_id
                FROM ResidentGarbageSkipRequests
                WHERE resident_id = @resident_id
                  AND service_request_id = @request_id
                  AND service_date = @target_date
                  AND UPPER(status) = 'ACTIVE'
            `);
        if (skipCheck.recordset.length > 0) {
            proximityResults.push({
                resident_id: resRow.resident_id,
                resident_name: resRow.resident_name,
                request_id: resRow.request_id,
                distance_meters: null,
                notified: false,
                reason: "Delivery skipped by resident"
            });
            continue;
        }

        // Temporary service pause check (Resident or Provider out of station)
        const tempPauseCheck = await pool.request()
            .input("request_id", sql.Int, resRow.request_id)
            .input("target_date", sql.Date, todayPakistanDate)
            .query(`
                IF OBJECT_ID('dbo.TemporaryServicePauses', 'U') IS NOT NULL
                    SELECT TOP 1 pause_id
                    FROM dbo.TemporaryServicePauses
                    WHERE request_id = @request_id
                      AND status = N'Active'
                      AND @target_date BETWEEN from_date AND to_date
                ELSE
                    SELECT CAST(NULL AS INT) AS pause_id WHERE 1 = 0
            `);
        if (tempPauseCheck.recordset.length > 0) {
            proximityResults.push({
                resident_id: resRow.resident_id,
                resident_name: resRow.resident_name,
                request_id: resRow.request_id,
                distance_meters: null,
                notified: false,
                reason: "Service temporarily paused"
            });
            continue;
        }

        const altProxInfo = resolveAlternateAssignmentForDate(
            parsed,
            todayPakistanDate,
            resRow.resident_id,
            resRow.provider_user_id
        );
        let proxRecipientUserId = resRow.resident_id;
        if (altProxInfo.has_alternate_recipient && altProxInfo.alternate_recipient_user_id) {
            proxRecipientUserId = altProxInfo.alternate_recipient_user_id;
        } else if (altProxInfo.is_resident_shared_away && altProxInfo.alternate_provider_user_id === providerUserId) {
            proxRecipientUserId = null;
        }

        const distMeters = calculateDistanceMeters(
            lat,
            lon,
            resRow.res_latitude,
            resRow.res_longitude
        );
        if (distMeters == null) continue;

        let prevState = null;
        let wasInside = false;
        if (trackGeofenceState) {
            const stateQuery = await pool.request()
                .input("provider_user_id", sql.Int, providerUserId)
                .input("resident_id", sql.Int, resRow.resident_id)
                .input("request_id", sql.Int, resRow.request_id)
                .input("pakistan_date", sql.Date, todayPakistanDate)
                .query(`
                    SELECT is_inside, last_distance_meters, last_transition_time
                    FROM ProviderGeofenceState
                    WHERE provider_user_id = @provider_user_id
                      AND resident_user_id = @resident_id
                      AND request_id = @request_id
                      AND service_date = @pakistan_date
                `);
            prevState = stateQuery.recordset.length > 0 ? stateQuery.recordset[0] : null;
            wasInside = prevState ? (prevState.is_inside === 1 || prevState.is_inside === true) : false;
        }

        if (distMeters <= NEAR_RADIUS_METERS) {
            if (trackGeofenceState && (!prevState || !wasInside)) {
                await pool.request()
                    .input("provider_user_id", sql.Int, providerUserId)
                    .input("resident_id", sql.Int, resRow.resident_id)
                    .input("request_id", sql.Int, resRow.request_id)
                    .input("pakistan_date", sql.Date, todayPakistanDate)
                    .input("dist_meters", sql.Int, distMeters)
                    .query(`
                        MERGE ProviderGeofenceState AS target
                        USING (SELECT @provider_user_id AS provider_user_id, @resident_id AS resident_user_id, @request_id AS request_id, @pakistan_date AS service_date) AS source
                        ON (target.provider_user_id = source.provider_user_id AND target.resident_user_id = source.resident_user_id AND target.request_id = source.request_id AND target.service_date = source.service_date)
                        WHEN MATCHED THEN
                            UPDATE SET is_inside = 1, last_distance_meters = @dist_meters, last_transition_time = SYSDATETIME(), updated_at = SYSDATETIME()
                        WHEN NOT MATCHED THEN
                            INSERT (provider_user_id, resident_user_id, request_id, service_date, is_inside, last_distance_meters, last_transition_time, created_at, updated_at)
                            VALUES (@provider_user_id, @resident_id, @request_id, @pakistan_date, 1, @dist_meters, SYSDATETIME(), SYSDATETIME(), SYSDATETIME());
                    `);
            } else if (trackGeofenceState && prevState) {
                await pool.request()
                    .input("provider_user_id", sql.Int, providerUserId)
                    .input("resident_id", sql.Int, resRow.resident_id)
                    .input("request_id", sql.Int, resRow.request_id)
                    .input("pakistan_date", sql.Date, todayPakistanDate)
                    .input("dist_meters", sql.Int, distMeters)
                    .query(`
                        UPDATE ProviderGeofenceState
                        SET last_distance_meters = @dist_meters, updated_at = SYSDATETIME()
                        WHERE provider_user_id = @provider_user_id
                          AND resident_user_id = @resident_id
                          AND request_id = @request_id
                          AND service_date = @pakistan_date
                    `);
            }

            // Duplicate prevention: at most ONE Service Is Near notification per (resident, provider, request_id, service_date)
            if (proxRecipientUserId) {
                const dupNearNotif = await pool.request()
                    .input("user_id", sql.Int, proxRecipientUserId)
                    .input("sender_user_id", sql.Int, providerUserId)
                    .input("request_id", sql.Int, resRow.request_id)
                    .input("service_date", sql.Date, todayPakistanDate)
                    .query(`
                        SELECT TOP 1 notification_id
                        FROM Notifications
                        WHERE user_id = @user_id
                          AND sender_user_id = @sender_user_id
                          AND request_id = @request_id
                          AND service_date = @service_date
                          AND notification_type IN ('ProviderNear', 'ServiceNear')
                    `);

                if (dupNearNotif.recordset.length === 0) {
                    const notifTitle = "Service Is Near";
                    const notifMessage = `Your service provider is near your location. Currently ${distMeters} meters away.`;

                    await pool.request()
                        .input("user_id", sql.Int, proxRecipientUserId)
                        .input("request_id", sql.Int, resRow.request_id)
                        .input("notification_type", sql.NVarChar(30), "ProviderNear")
                        .input("title", sql.NVarChar(100), notifTitle)
                        .input("message", sql.NVarChar(500), notifMessage)
                        .input("is_read", sql.Bit, 0)
                        .input("service_date", sql.Date, todayPakistanDate)
                        .input("sender_user_id", sql.Int, providerUserId)
                        .query(`
                            INSERT INTO Notifications (
                                user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
                            ) VALUES (
                                @user_id, @request_id, @notification_type, @title, @message, @is_read, SYSDATETIME(), @service_date, @sender_user_id
                            )
                        `);

                    proximityResults.push({
                        resident_id: proxRecipientUserId,
                        resident_name: resRow.resident_name,
                        request_id: resRow.request_id,
                        shift: activeShift.title,
                        distance_meters: distMeters,
                        notified: true
                    });

                    geofenceEvents.push({
                        event: "ENTER",
                        resident_id: proxRecipientUserId,
                        resident_name: resRow.resident_name,
                        request_id: resRow.request_id,
                        shift: activeShift.title,
                        distance_meters: distMeters,
                        notification_type: "ProviderNear"
                    });
                } else {
                    proximityResults.push({
                        resident_id: proxRecipientUserId,
                        resident_name: resRow.resident_name,
                        request_id: resRow.request_id,
                        shift: activeShift.title,
                        distance_meters: distMeters,
                        notified: false,
                        reason: "Already notified for today's delivery"
                    });
                }
            }
        } else if (trackGeofenceState && distMeters > EXIT_RADIUS_METERS && wasInside) {
            await pool.request()
                .input("provider_user_id", sql.Int, providerUserId)
                .input("resident_id", sql.Int, resRow.resident_id)
                .input("request_id", sql.Int, resRow.request_id)
                .input("pakistan_date", sql.Date, todayPakistanDate)
                .input("dist_meters", sql.Int, distMeters)
                .query(`
                    UPDATE ProviderGeofenceState
                    SET is_inside = 0, last_distance_meters = @dist_meters, last_transition_time = SYSDATETIME(), updated_at = SYSDATETIME()
                    WHERE provider_user_id = @provider_user_id
                      AND resident_user_id = @resident_id
                      AND request_id = @request_id
                      AND service_date = @pakistan_date
                `);

            if (proxRecipientUserId) {
                const dupLeftNotif = await pool.request()
                    .input("user_id", sql.Int, proxRecipientUserId)
                    .input("sender_user_id", sql.Int, providerUserId)
                    .input("request_id", sql.Int, resRow.request_id)
                    .input("service_date", sql.Date, todayPakistanDate)
                    .input("notification_type", sql.NVarChar(30), "ProviderLeft")
                    .query(`
                        SELECT TOP 1 notification_id
                        FROM Notifications
                        WHERE user_id = @user_id
                          AND sender_user_id = @sender_user_id
                          AND request_id = @request_id
                          AND service_date = @service_date
                          AND notification_type = @notification_type
                    `);

                if (dupLeftNotif.recordset.length === 0) {
                    const notifTitle = `Provider Left (${resRow.service_name})`;
                    const notifMessage = `Your ${resRow.service_name} provider (${resRow.provider_name}) has left your delivery area (currently ${distMeters}m away).`;

                    await pool.request()
                        .input("user_id", sql.Int, proxRecipientUserId)
                        .input("request_id", sql.Int, resRow.request_id)
                        .input("notification_type", sql.NVarChar(30), "ProviderLeft")
                        .input("title", sql.NVarChar(100), notifTitle)
                        .input("message", sql.NVarChar(500), notifMessage)
                        .input("is_read", sql.Bit, 0)
                        .input("service_date", sql.Date, todayPakistanDate)
                        .input("sender_user_id", sql.Int, providerUserId)
                        .query(`
                            INSERT INTO Notifications (
                                user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
                            ) VALUES (
                                @user_id, @request_id, @notification_type, @title, @message, @is_read, SYSDATETIME(), @service_date, @sender_user_id
                            )
                        `);
                }
            }

            geofenceEvents.push({
                event: "EXIT",
                resident_id: resRow.resident_id,
                resident_name: resRow.resident_name,
                request_id: resRow.request_id,
                distance_meters: distMeters,
                notification_type: "ProviderLeft"
            });
        } else {
            if (trackGeofenceState) {
                if (prevState) {
                    await pool.request()
                        .input("provider_user_id", sql.Int, providerUserId)
                        .input("resident_id", sql.Int, resRow.resident_id)
                        .input("request_id", sql.Int, resRow.request_id)
                        .input("pakistan_date", sql.Date, todayPakistanDate)
                        .input("dist_meters", sql.Int, distMeters)
                        .query(`
                            UPDATE ProviderGeofenceState
                            SET last_distance_meters = @dist_meters, updated_at = SYSDATETIME()
                            WHERE provider_user_id = @provider_user_id
                              AND resident_user_id = @resident_id
                              AND request_id = @request_id
                              AND service_date = @pakistan_date
                        `);
                } else if (distMeters > NEAR_RADIUS_METERS) {
                    await pool.request()
                        .input("provider_user_id", sql.Int, providerUserId)
                        .input("resident_id", sql.Int, resRow.resident_id)
                        .input("request_id", sql.Int, resRow.request_id)
                        .input("pakistan_date", sql.Date, todayPakistanDate)
                        .input("dist_meters", sql.Int, distMeters)
                        .query(`
                            INSERT INTO ProviderGeofenceState (provider_user_id, resident_user_id, request_id, service_date, is_inside, last_distance_meters, last_transition_time, created_at, updated_at)
                            VALUES (@provider_user_id, @resident_id, @request_id, @pakistan_date, 0, @dist_meters, SYSDATETIME(), SYSDATETIME(), SYSDATETIME())
                        `);
                }
            }

            proximityResults.push({
                resident_id: resRow.resident_id,
                resident_name: resRow.resident_name,
                request_id: resRow.request_id,
                distance_meters: distMeters,
                notified: false,
                reason: `Outside ${NEAR_RADIUS_METERS}m threshold`
            });
        }
    }

    return { proximityResults, geofenceEvents };
}

module.exports = {
    NEAR_RADIUS_METERS,
    EXIT_RADIUS_METERS,
    calculateDistanceMeters,
    getPakistanDateString,
    getPakistanTimeString,
    getDayNameFromDateString,
    normalizeTimeHHmm,
    isCurrentTimeInWindow,
    parseScheduleData,
    resolveTodayShiftWindowsForSubscription,
    evaluateProximityAndNotify
};
