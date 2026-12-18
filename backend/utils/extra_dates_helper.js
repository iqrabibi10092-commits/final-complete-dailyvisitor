/**
 * Shared helper for normalizing, summarizing, and formatting multi-date
 * Extra Service requests and their independent per-date statuses.
 */

function getDayNameFromYmd(ymd) {
    if (!ymd) return "";
    const clean = String(ymd).trim().slice(0, 10);
    const parts = clean.split("-").map(Number);
    if (parts.length < 3 || parts.some(isNaN)) return "";
    const dt = new Date(Date.UTC(parts[0], parts[1] - 1, parts[2]));
    const days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
    return days[dt.getUTCDay()];
}

function formatReadableExtraDate(ymd) {
    if (!ymd) return "";
    const clean = String(ymd).trim().slice(0, 10);
    const parts = clean.split("-").map(Number);
    if (parts.length < 3 || parts.some(isNaN)) return clean;
    const months = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December"
    ];
    return `${parts[2]} ${months[parts[1] - 1]} ${parts[0]}`;
}

function normalizeDateStatus(rawStatus, fallbackStatus = "Pending") {
    const s = (rawStatus || fallbackStatus || "Pending").toString().trim().toLowerCase();
    if (s === "accepted") return "Accepted";
    if (s === "rejected" || s === "declined") return "Rejected";
    if (s === "cancelled" || s === "canceled") return "Cancelled";
    return "Pending";
}

function normalizeExtraDates(rawSelectedDates, fallbackParentStatus = "Pending") {
    if (!Array.isArray(rawSelectedDates)) return [];
    const seen = new Set();
    const out = [];

    for (const item of rawSelectedDates) {
        let dateStr = "";
        let qty = null;
        let rawStatus = null;
        let respondedAt = null;
        let respondedBy = null;

        if (typeof item === "string") {
            dateStr = item.trim().slice(0, 10);
        } else if (item && typeof item === "object") {
            dateStr = (item.date || item.service_date || "").toString().trim().slice(0, 10);
            qty = item.quantity != null ? item.quantity : null;
            rawStatus = item.status || null;
            respondedAt = item.responded_at || null;
            respondedBy = item.responded_by_user_id || null;
        }

        if (!dateStr || seen.has(dateStr)) continue;
        seen.add(dateStr);

        out.push({
            date: dateStr,
            day_name: (item && typeof item === "object" && item.day_name) ? item.day_name : getDayNameFromYmd(dateStr),
            ...(qty != null ? { quantity: qty } : {}),
            status: normalizeDateStatus(rawStatus, fallbackParentStatus),
            ...(respondedAt ? { responded_at: respondedAt } : {}),
            ...(respondedBy != null ? { responded_by_user_id: respondedBy } : {}),
        });
    }

    return out;
}

function computeExtraGroupSummary(normalizedDates) {
    const list = Array.isArray(normalizedDates) ? normalizedDates : [];
    let pendingCount = 0;
    let acceptedCount = 0;
    let rejectedCount = 0;

    for (const d of list) {
        const st = normalizeDateStatus(d && d.status);
        if (st === "Accepted") acceptedCount++;
        else if (st === "Rejected") rejectedCount++;
        else if (st === "Pending") pendingCount++;
    }

    const totalCount = list.length;
    let groupStatus = "Pending";
    if (totalCount > 0 && pendingCount === 0) {
        groupStatus = "Fully Processed";
    } else if (pendingCount < totalCount && pendingCount > 0) {
        groupStatus = "Partially Processed";
    }

    // Parent ServiceRequests.status must respect CK_ServiceRequests_Status ('Pending', 'Accepted', 'Rejected')
    let parentSqlStatus = "Pending";
    if (acceptedCount > 0) {
        parentSqlStatus = "Accepted";
    } else if (totalCount > 0 && pendingCount === 0 && rejectedCount > 0) {
        parentSqlStatus = "Rejected";
    }

    return {
        total_count: totalCount,
        pending_count: pendingCount,
        accepted_count: acceptedCount,
        rejected_count: rejectedCount,
        group_status: groupStatus,
        parent_sql_status: parentSqlStatus,
    };
}

function isExtraDateAccepted(dateEntry, parentRowStatus = "Pending") {
    if (dateEntry && typeof dateEntry === "object" && dateEntry.status) {
        return normalizeDateStatus(dateEntry.status) === "Accepted";
    }
    return normalizeDateStatus(parentRowStatus) === "Accepted";
}

function buildExtraSummaryLines(normalizedDates) {
    return (normalizedDates || []).map((d, idx) => {
        const day = d.day_name || getDayNameFromYmd(d.date);
        const readable = formatReadableExtraDate(d.date);
        const st = normalizeDateStatus(d.status);
        return `${idx + 1}. ${day} – ${readable} – ${st}`;
    });
}

function buildExtraGroupedNotificationMessage({ residentName, subserviceName, normalizedDates }) {
    const count = normalizedDates.length;
    const header = `${residentName || "Resident"} requested ${count} extra ${subserviceName || "service"} date(s):`;
    const lines = buildExtraSummaryLines(normalizedDates);
    const full = [header, ...lines].join("\n");
    return full.length > 495 ? `${full.slice(0, 492)}...` : full;
}

module.exports = {
    getDayNameFromYmd,
    formatReadableExtraDate,
    normalizeDateStatus,
    normalizeExtraDates,
    computeExtraGroupSummary,
    isExtraDateAccepted,
    buildExtraSummaryLines,
    buildExtraGroupedNotificationMessage,
};
