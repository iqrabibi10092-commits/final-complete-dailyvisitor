/**
 * Shared helper for One-Time subscription detection, single delivery date boundary,
 * and automatic expiry checks across Resident, Provider, and Calendar APIs.
 */

function formatYmdSafe(val) {
    if (!val) return null;
    if (typeof val === "string") {
        const trimmed = val.trim();
        return trimmed.length >= 10 ? trimmed.slice(0, 10) : null;
    }
    if (val instanceof Date && !isNaN(val.getTime())) {
        return new Intl.DateTimeFormat("en-CA", {
            timeZone: "Asia/Karachi",
            year: "numeric",
            month: "2-digit",
            day: "2-digit",
        }).format(val);
    }
    return null;
}

function isOneTimeSubscription(parsedSelectedDays) {
    if (!parsedSelectedDays || typeof parsedSelectedDays !== "object" || Array.isArray(parsedSelectedDays)) {
        return false;
    }
    const kind = (parsedSelectedDays.request_kind || "").toString().trim().toLowerCase();
    if (kind === "extra") {
        return false;
    }
    const st = (parsedSelectedDays.service_type || "").toString().trim().toLowerCase();
    const rt = (parsedSelectedDays.repeat_type || "").toString().trim().toLowerCase();
    return (
        st === "one-time" ||
        st === "one time" ||
        st === "onetime" ||
        rt === "one-time" ||
        rt === "one time" ||
        rt === "onetime"
    );
}

function getOneTimeScheduledDate(parsedSelectedDays, rowStartDate = null) {
    if (!isOneTimeSubscription(parsedSelectedDays)) {
        return null;
    }
    const explicit =
        formatYmdSafe(parsedSelectedDays.one_time_date) ||
        formatYmdSafe(parsedSelectedDays.end_date) ||
        formatYmdSafe(parsedSelectedDays.expiry_date) ||
        formatYmdSafe(rowStartDate);
    if (explicit) {
        return explicit;
    }
    if (Array.isArray(parsedSelectedDays.selected_dates) && parsedSelectedDays.selected_dates.length > 0) {
        const first = parsedSelectedDays.selected_dates[0];
        return formatYmdSafe(typeof first === "object" && first !== null ? first.date : first);
    }
    return null;
}

function isOneTimeExpired(parsedSelectedDays, rowStartDate, todayYmd) {
    const oneTimeDate = getOneTimeScheduledDate(parsedSelectedDays, rowStartDate);
    if (!oneTimeDate || !todayYmd) {
        return false;
    }
    return oneTimeDate < String(todayYmd).slice(0, 10);
}

module.exports = {
    formatYmdSafe,
    isOneTimeSubscription,
    getOneTimeScheduledDate,
    isOneTimeExpired,
};
