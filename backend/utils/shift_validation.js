/**
 * Shared shift normalization, ServiceProviderDetail lookup, and weekday shift
 * validation/filtering helpers used across booking, resident services, and
 * provider visits endpoints.
 */

function normalizeShiftKey(raw) {
    const s = (raw || "").toString().trim().toLowerCase();
    if (!s) return "";
    if (s === "morning" || s === "morning shift") return "morning";
    if (s === "afternoon" || s === "afternoon shift") return "afternoon";
    if (s === "evening" || s === "evening shift") return "evening";
    return s;
}

function canonicalShiftTitle(raw) {
    const key = normalizeShiftKey(raw);
    if (key === "morning") return "Morning";
    if (key === "afternoon") return "Afternoon";
    if (key === "evening") return "Evening";
    const trimmed = (raw || "").toString().trim();
    return trimmed || "Morning";
}

function defaultTimesForShift(title) {
    const key = normalizeShiftKey(title);
    if (key === "afternoon") return { from_time: "12:00", to_time: "16:00" };
    if (key === "evening") return { from_time: "18:00", to_time: "22:00" };
    return { from_time: "06:00", to_time: "10:00" };
}

/**
 * Fetches offered shifts from ServiceProviderDetail joined with ProviderShift
 * for a list of ServiceProviders.provider_id values.
 *
 * Returns Map<providerId, Map<dayLower, Array<{ shift_id, title, shift_key, from_time, to_time }>>>
 * Only providers that have rows in ServiceProviderDetail appear in the outer map.
 */
async function fetchProviderOfferedShiftsMap(pool, providerIds) {
    const map = new Map();
    const cleanIds = Array.from(
        new Set(
            (providerIds || [])
                .map((id) => parseInt(id, 10))
                .filter((id) => Number.isInteger(id) && id > 0)
        )
    );

    if (cleanIds.length === 0) {
        return map;
    }

    const result = await pool.request().query(`
        SELECT
            spd.provider_id,
            spd.day_title,
            ps.shift_id,
            ps.title,
            CONVERT(varchar(5), ps.from_time, 108) AS from_time,
            CONVERT(varchar(5), ps.to_time, 108) AS to_time
        FROM ServiceProviderDetail spd
        INNER JOIN ServiceProviders sp
            ON spd.provider_id = sp.provider_id
        INNER JOIN ProviderShift ps
            ON spd.shift_id = ps.shift_id
            AND ps.provider_id = sp.user_id
        WHERE spd.provider_id IN (${cleanIds.join(",")})
        ORDER BY spd.provider_id, spd.day_title, spd.shift_id
    `);

    for (const row of result.recordset) {
        const provId = row.provider_id;
        const dayLower = (row.day_title || "").toString().trim().toLowerCase();
        if (!dayLower) continue;

        if (!map.has(provId)) {
            map.set(provId, new Map());
        }
        const dayMap = map.get(provId);
        if (!dayMap.has(dayLower)) {
            dayMap.set(dayLower, []);
        }

        const title = canonicalShiftTitle(row.title);
        const shiftKey = normalizeShiftKey(title);
        const list = dayMap.get(dayLower);
        if (!list.some((item) => item.shift_key === shiftKey)) {
            const defaults = defaultTimesForShift(title);
            list.push({
                shift_id: row.shift_id,
                title,
                shift_key: shiftKey,
                from_time: row.from_time || defaults.from_time,
                to_time: row.to_time || defaults.to_time
            });
        }
    }

    return map;
}

/**
 * Normalizes and filters a day's shift list against the provider's configured
 * ServiceProviderDetail shifts for that weekday (when configured).
 * Deduplicates by normalized shift key and never drops an active subscription day
 * if legacy data has no intersection (falls back to the provider's first offered shift).
 */
function filterDayShiftsByProviderConfig(
    rawShifts,
    offeredForDay,
    providerHasConfig,
    fallbackFromTime,
    fallbackToTime
) {
    const normalizedEntries = [];
    const seenKeys = new Set();

    const list = Array.isArray(rawShifts) ? rawShifts : [];
    for (const entry of list) {
        let title = "";
        let fromTime = null;
        let toTime = null;

        if (typeof entry === "object" && entry !== null) {
            title = canonicalShiftTitle(entry.title);
            fromTime = entry.from_time || null;
            toTime = entry.to_time || null;
        } else if (typeof entry === "string" && entry.trim().length > 0) {
            title = canonicalShiftTitle(entry);
        } else {
            continue;
        }

        const key = normalizeShiftKey(title);
        if (!key || seenKeys.has(key)) continue;
        seenKeys.add(key);

        const defaults = defaultTimesForShift(title);
        normalizedEntries.push({
            title,
            shift_key: key,
            from_time: fromTime || fallbackFromTime || defaults.from_time,
            to_time: toTime || fallbackToTime || defaults.to_time
        });
    }

    if (providerHasConfig && Array.isArray(offeredForDay) && offeredForDay.length > 0) {
        const matched = [];
        const matchedKeys = new Set();

        for (const reqShift of normalizedEntries) {
            const offered = offeredForDay.find((o) => o.shift_key === reqShift.shift_key);
            if (offered && !matchedKeys.has(offered.shift_key)) {
                matchedKeys.add(offered.shift_key);
                matched.push({
                    title: offered.title,
                    from_time: offered.from_time,
                    to_time: offered.to_time
                });
            }
        }

        if (matched.length > 0) {
            return matched;
        }

        // Legacy/corrupt row fallback: use provider's configured shift(s) for that day
        return [
            {
                title: offeredForDay[0].title,
                from_time: offeredForDay[0].from_time,
                to_time: offeredForDay[0].to_time
            }
        ];
    }

    if (normalizedEntries.length === 0) {
        const title = "Morning";
        const defaults = defaultTimesForShift(title);
        return [
            {
                title,
                from_time: fallbackFromTime || defaults.from_time,
                to_time: fallbackToTime || defaults.to_time
            }
        ];
    }

    return normalizedEntries.map((e) => ({
        title: e.title,
        from_time: e.from_time,
        to_time: e.to_time
    }));
}

function parseTimeToMinutes(rawTime) {
    if (rawTime === undefined || rawTime === null) return null;
    const str = rawTime.toString().trim();
    if (!str) return null;

    // 12-hour format e.g. "6:00 AM", "12:30 PM"
    const amPmMatch = str.match(/^(\d{1,2}):(\d{2})(?::\d{2})?\s*(AM|PM)$/i);
    if (amPmMatch) {
        let h = parseInt(amPmMatch[1], 10);
        const m = parseInt(amPmMatch[2], 10);
        const meridiem = amPmMatch[3].toUpperCase();
        if (h < 1 || h > 12 || m < 0 || m > 59) return null;
        if (meridiem === "AM") {
            if (h === 12) h = 0;
        } else {
            if (h !== 12) h += 12;
        }
        return h * 60 + m;
    }

    // 24-hour format e.g. "06:00", "17:30", "06:00:00"
    const h24Match = str.match(/^(\d{1,2}):(\d{2})(?::\d{2})?$/);
    if (h24Match) {
        const h = parseInt(h24Match[1], 10);
        const m = parseInt(h24Match[2], 10);
        if (h < 0 || h > 23 || m < 0 || m > 59) return null;
        return h * 60 + m;
    }

    return null;
}

function formatMinutesToHhMm(totalMinutes) {
    const wrapped = ((totalMinutes % 1440) + 1440) % 1440;
    const h = Math.floor(wrapped / 60);
    const m = wrapped % 60;
    return `${String(h).padStart(2, "0")}:${String(m).padStart(2, "0")}`;
}

/**
 * Computes a fixed 1-hour availability window from a start time string.
 * Always enforces end = start + 60 minutes.
 */
function computeOneHourWindow(rawStartTime) {
    const startMin = parseTimeToMinutes(rawStartTime);
    if (startMin === null) return null;
    const endMin = startMin + 60;
    return {
        start_time: formatMinutesToHhMm(startMin),
        end_time: formatMinutesToHhMm(endMin),
        start_minutes: startMin,
        end_minutes: endMin
    };
}

/**
 * Mandatory full-containment check:
 * resident_start >= provider_shift_start AND resident_end <= provider_shift_end.
 * Partial overlap NEVER qualifies.
 */
function isWindowContainedInShift(resStartTime, resEndTime, provStartTime, provEndTime) {
    const rStart = typeof resStartTime === "number" ? resStartTime : parseTimeToMinutes(resStartTime);
    let rEnd = typeof resEndTime === "number" ? resEndTime : parseTimeToMinutes(resEndTime);
    const pStart = typeof provStartTime === "number" ? provStartTime : parseTimeToMinutes(provStartTime);
    let pEnd = typeof provEndTime === "number" ? provEndTime : parseTimeToMinutes(provEndTime);

    if (rStart === null || rEnd === null || pStart === null || pEnd === null) {
        return false;
    }
    if (pEnd <= pStart) pEnd += 1440;
    if (rEnd <= rStart) rEnd += 1440;

    return rStart >= pStart && rEnd <= pEnd;
}

module.exports = {
    normalizeShiftKey,
    canonicalShiftTitle,
    defaultTimesForShift,
    fetchProviderOfferedShiftsMap,
    filterDayShiftsByProviderConfig,
    parseTimeToMinutes,
    formatMinutesToHhMm,
    computeOneHourWindow,
    isWindowContainedInShift
};
