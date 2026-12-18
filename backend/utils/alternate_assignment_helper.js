/**
 * Resolves per-date Alternate Provider / Shared Friend assignment metadata
 * from ServiceRequests.selected_days JSON without mutating subscription state.
 */

function resolveAlternateAssignmentForDate(parsedSelectedDays, dateStr, originalResidentId, originalProviderUserId = null) {
    const result = {
        has_alternate_recipient: false,
        alternate_recipient_user_id: null,
        alternate_recipient_name: null,
        alternate_delivery_address: null,
        arrangement_id: null,
        is_resident_shared_away: false,
        is_provider_substituted: false,
        alternate_provider_user_id: null,
        alternate_provider_name: null,
        alternate_user_role: null,
    };

    if (!parsedSelectedDays || typeof parsedSelectedDays !== "object" || !dateStr) {
        return result;
    }

    const cleanDate = String(dateStr).slice(0, 10);

    // 1. Check Resident-to-Resident shared_arrangements
    const shared = parsedSelectedDays.shared_arrangements;
    if (shared && typeof shared === "object") {
        for (const entry of Object.values(shared)) {
            if (!entry || typeof entry !== "object") continue;
            const entryStatus = (entry.status || "").toString().trim().toLowerCase();
            const entryDate = entry.service_date ? String(entry.service_date).slice(0, 10) : null;
            if (entryStatus === "accepted" && entryDate === cleanDate && entry.recipient_user_id) {
                result.has_alternate_recipient = true;
                result.is_resident_shared_away = true;
                result.alternate_recipient_user_id = Number(entry.recipient_user_id);
                result.alternate_recipient_name = entry.recipient_name || null;
                result.alternate_delivery_address = entry.delivery_address || null;
                result.arrangement_id = entry.arrangement_id ? Number(entry.arrangement_id) : null;
                result.alternate_user_role = "RESIDENT";
                break;
            }
        }
    }

    // 2. Check visit_statuses[dateStr]
    const v = parsedSelectedDays.visit_statuses && typeof parsedSelectedDays.visit_statuses === "object"
        ? parsedSelectedDays.visit_statuses[cleanDate]
        : null;

    if (v && typeof v === "object") {
        const altUid = v.alternative_user_id ? Number(v.alternative_user_id) : null;
        const actualProvId = v.actual_provider_id ? Number(v.actual_provider_id) : null;
        const assignedBy = v.assigned_by_user_id ? Number(v.assigned_by_user_id) : null;
        const vStatus = (v.status || "").toString().trim();

        if (
            altUid &&
            (
                (originalResidentId && assignedBy === Number(originalResidentId)) ||
                vStatus === "Alternative Assigned" ||
                v.arrangement_id != null
            )
        ) {
            result.is_resident_shared_away = true;
            result.alternate_provider_user_id = actualProvId || altUid;
            result.alternate_provider_name = v.alternative_user_name || v.proposed_alternative_provider_name || null;
            result.alternate_user_role = v.alternative_user_role || result.alternate_user_role;
            if (!result.arrangement_id && v.arrangement_id) {
                result.arrangement_id = Number(v.arrangement_id);
            }
        } else if (
            vStatus === "Alternative Accepted" ||
            (actualProvId && originalProviderUserId && actualProvId !== Number(originalProviderUserId))
        ) {
            result.is_provider_substituted = true;
            result.alternate_provider_user_id = actualProvId || altUid || (v.proposed_provider_id ? Number(v.proposed_provider_id) : null);
            result.alternate_provider_name = v.alternative_user_name || v.proposed_alternative_provider_name || null;
            result.alternate_user_role = v.alternative_user_role || "PROVIDER";
        }
    }

    return result;
}

function getSharedAwayDatesForResident(parsedSelectedDays, originalResidentId) {
    const dates = new Set();
    if (!parsedSelectedDays || typeof parsedSelectedDays !== "object") {
        return [];
    }

    const shared = parsedSelectedDays.shared_arrangements;
    if (shared && typeof shared === "object") {
        for (const entry of Object.values(shared)) {
            if (!entry || typeof entry !== "object") continue;
            const entryStatus = (entry.status || "").toString().trim().toLowerCase();
            const entryDate = entry.service_date ? String(entry.service_date).slice(0, 10) : null;
            if (entryStatus === "accepted" && entryDate) {
                dates.add(entryDate);
            }
        }
    }

    const visitStatuses = parsedSelectedDays.visit_statuses;
    if (visitStatuses && typeof visitStatuses === "object") {
        for (const [dStr, v] of Object.entries(visitStatuses)) {
            if (!v || typeof v !== "object") continue;
            const vStatus = (v.status || "").toString().trim();
            const assignedBy = v.assigned_by_user_id ? Number(v.assigned_by_user_id) : null;
            if (
                vStatus === "Alternative Assigned" ||
                (v.alternative_user_id && ((originalResidentId && assignedBy === Number(originalResidentId)) || v.arrangement_id != null))
            ) {
                dates.add(String(dStr).slice(0, 10));
            }
        }
    }

    return Array.from(dates);
}

module.exports = {
    resolveAlternateAssignmentForDate,
    getSharedAwayDatesForResident,
};
