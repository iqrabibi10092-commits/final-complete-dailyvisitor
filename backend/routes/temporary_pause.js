const express = require("express");
const { sql, poolPromise } = require("../db");
const { getLifecycleInfo } = require("./subscription_termination");
const { parseSelectedDaysSafe } = require("../utils/attendance_service");
const {
    getAppTodayDateString,
    formatSqlDate,
    ensureTemporaryPauseSchema,
    reconcileExpiredTemporaryPauses,
    formatTemporaryPauseRow,
    getEligibleSubscriptionBlockReason,
    createTemporaryPauses,
    resumeTemporaryPauses,
} = require("../utils/temporary_pause_service");

const router = express.Router();

function resolveAuthUserId(req) {
    const raw =
        req.headers["x-user-id"] ||
        (req.body && (req.body.user_id || req.body.resident_id || req.body.provider_user_id)) ||
        (req.query && (req.query.user_id || req.query.resident_id || req.query.provider_user_id));
    const parsed = parseInt(raw, 10);
    return Number.isInteger(parsed) && parsed > 0 ? parsed : null;
}

function buildDisplayService(parentName, subName) {
    const p = (parentName || "").toString().trim();
    const s = (subName || "").toString().trim();
    if (p && s && p.toLowerCase() !== s.toLowerCase()) return `${p} • ${s}`;
    return s || p || "Service";
}

function extractDaysAndShiftSummary(rawSelectedDays, fromTime, toTime) {
    const parsed = parseSelectedDaysSafe(rawSelectedDays);
    const daysList = Array.isArray(parsed.days) ? parsed.days : [];
    const deliveryDays = [];
    const shiftSet = new Set();
    let qty = "";

    for (const d of daysList) {
        if (typeof d === "string") {
            if (!deliveryDays.includes(d)) deliveryDays.push(d);
        } else if (d && typeof d === "object") {
            if (d.day_title && !deliveryDays.includes(d.day_title)) {
                deliveryDays.push(d.day_title);
            }
            if (d.quantity && !qty) {
                qty = d.quantity.toString();
            }
            if (Array.isArray(d.shifts)) {
                for (const sh of d.shifts) {
                    const t = typeof sh === "object" && sh !== null ? sh.title : sh;
                    if (t && t.toString().trim()) shiftSet.add(t.toString().trim());
                }
            }
        }
    }

    const repeatType = (parsed.repeat_type || "Weekly").toString();
    if (deliveryDays.length === 0 && repeatType.toLowerCase() === "daily") {
        deliveryDays.push("Every day");
    }

    return {
        delivery_days: deliveryDays,
        shifts: [...shiftSet],
        quantity: qty,
        from_time: fromTime || null,
        to_time: toTime || null,
    };
}

// ============================================================
// RESIDENT ENDPOINTS
// ============================================================

// 1. GET /api/pause/resident/services
// Returns active/eligible subscriptions AND currently active/upcoming pauses for the Resident
router.get("/resident/services", async (req, res) => {
    try {
        const residentId = resolveAuthUserId(req);
        if (!residentId) {
            return res.status(401).json({ success: false, message: "Valid resident user ID is required." });
        }

        const pool = await poolPromise;
        await ensureTemporaryPauseSchema(pool);
        await reconcileExpiredTemporaryPauses(pool);
        const today = getAppTodayDateString();

        const result = await pool.request()
            .input("resident_id", sql.Int, residentId)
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
                    sr.service_price,
                    sr.price_unit,
                    s.name AS subservice_name,
                    s.service_name AS parent_service_name,
                    s.unit AS subservice_unit,
                    sp.provider_id AS resolved_sp_provider_id,
                    COALESCE(sp.user_id, sr.provider_id) AS provider_user_id,
                    u_prov.user_name AS provider_name,
                    u_prov.user_image AS provider_image,
                    term.termination_id AS term_id,
                    term.status AS term_status,
                    term.paused_from_date AS term_paused_from_date
                FROM dbo.ServiceRequests sr
                LEFT JOIN dbo.SubService s ON sr.sub_service_id = s.Id
                OUTER APPLY (
                    SELECT TOP 1 sp.provider_id, sp.user_id
                    FROM dbo.ServiceProviders sp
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
                LEFT JOIN dbo.Users u_prov ON COALESCE(sp.user_id, sr.provider_id) = u_prov.user_id
                OUTER APPLY (
                    SELECT TOP 1 tr.termination_id, tr.status, tr.paused_from_date
                    FROM dbo.SubscriptionTerminationRequests tr
                    WHERE tr.request_id = sr.request_id
                    ORDER BY tr.termination_id DESC
                ) term
                WHERE sr.resident_id = @resident_id
                  AND UPPER(sr.status) IN ('ACCEPTED', 'IN PROGRESS', 'ACTIVE')
                ORDER BY sr.request_id DESC
            `);

        const activePausesRes = await pool.request()
            .input("resident_id", sql.Int, residentId)
            .query(`
                SELECT
                    tp.*,
                    sr.status AS request_status,
                    sr.selected_days,
                    sr.sub_service_id,
                    s.name AS subservice_name,
                    s.service_name AS parent_service_name,
                    u_res.user_name AS resident_name,
                    u_prov.user_name AS provider_name,
                    u_prov.user_image AS provider_image
                FROM dbo.TemporaryServicePauses tp
                INNER JOIN dbo.ServiceRequests sr ON tp.request_id = sr.request_id
                LEFT JOIN dbo.SubService s ON sr.sub_service_id = s.Id
                INNER JOIN dbo.Users u_res ON tp.resident_id = u_res.user_id
                INNER JOIN dbo.Users u_prov ON tp.provider_user_id = u_prov.user_id
                WHERE tp.resident_id = @resident_id
                  AND tp.status = N'Active'
                ORDER BY tp.from_date ASC, tp.pause_id DESC
            `);

        const activePausesByRequest = new Map();
        const activePauses = [];
        for (const pRow of activePausesRes.recordset) {
            const lc = getLifecycleInfo(pRow.selected_days);
            const eligible =
                ["ACCEPTED", "IN PROGRESS", "ACTIVE"].includes((pRow.request_status || "").toUpperCase()) &&
                !lc.is_ended &&
                !lc.is_paused;
            const formatted = formatTemporaryPauseRow({ ...pRow, subscription_eligible: eligible }, today);
            activePauses.push(formatted);
            if (!activePausesByRequest.has(pRow.request_id)) {
                activePausesByRequest.set(pRow.request_id, []);
            }
            activePausesByRequest.get(pRow.request_id).push(formatted);
        }

        const services = [];
        for (const row of result.recordset) {
            const termRow = row.term_id
                ? { termination_id: row.term_id, status: row.term_status, paused_from_date: row.term_paused_from_date }
                : null;
            if (getEligibleSubscriptionBlockReason(row, termRow)) {
                continue;
            }
            const summary = extractDaysAndShiftSummary(row.selected_days, row.from_time, row.to_time);
            const reqPauses = activePausesByRequest.get(row.request_id) || [];
            services.push({
                request_id: row.request_id,
                resident_id: row.resident_id,
                provider_id: row.provider_id,
                provider_user_id: row.provider_user_id,
                provider_name: row.provider_name || "Provider",
                provider_image: row.provider_image || null,
                sub_service_id: row.sub_service_id,
                service_name: row.subservice_name || row.parent_service_name || "Service",
                parent_service: row.parent_service_name || "",
                display_service: buildDisplayService(row.parent_service_name, row.subservice_name),
                start_date: formatSqlDate(row.start_date),
                delivery_days: summary.delivery_days,
                shifts: summary.shifts,
                quantity: summary.quantity,
                from_time: summary.from_time,
                to_time: summary.to_time,
                active_pauses: reqPauses,
                active_temporary_pause: reqPauses.length > 0 ? reqPauses[0] : null,
            });
        }

        res.json({
            success: true,
            today_date: today,
            services,
            active_pauses: activePauses,
        });
    } catch (err) {
        console.error("Error in GET /api/pause/resident/services:", err);
        res.status(500).json({ success: false, message: "Server error loading resident services for temporary pause." });
    }
});

// 2. GET /api/pause/resident/pauses
router.get("/resident/pauses", async (req, res) => {
    try {
        const residentId = resolveAuthUserId(req);
        if (!residentId) {
            return res.status(401).json({ success: false, message: "Valid resident user ID is required." });
        }
        const pool = await poolPromise;
        await ensureTemporaryPauseSchema(pool);
        await reconcileExpiredTemporaryPauses(pool);
        const today = getAppTodayDateString();
        const includeHistory = (req.query.include_history || "").toString().toLowerCase() === "true";

        const result = await pool.request()
            .input("resident_id", sql.Int, residentId)
            .query(`
                SELECT
                    tp.*,
                    sr.status AS request_status,
                    sr.selected_days,
                    sr.sub_service_id,
                    s.name AS subservice_name,
                    s.service_name AS parent_service_name,
                    u_res.user_name AS resident_name,
                    u_prov.user_name AS provider_name,
                    u_prov.user_image AS provider_image
                FROM dbo.TemporaryServicePauses tp
                INNER JOIN dbo.ServiceRequests sr ON tp.request_id = sr.request_id
                LEFT JOIN dbo.SubService s ON sr.sub_service_id = s.Id
                INNER JOIN dbo.Users u_res ON tp.resident_id = u_res.user_id
                INNER JOIN dbo.Users u_prov ON tp.provider_user_id = u_prov.user_id
                WHERE tp.resident_id = @resident_id
                  ${includeHistory ? "" : "AND tp.status = N'Active'"}
                ORDER BY CASE WHEN tp.status = N'Active' THEN 0 ELSE 1 END, tp.from_date ASC, tp.pause_id DESC
            `);

        const pauses = result.recordset.map((r) => {
            const lc = getLifecycleInfo(r.selected_days);
            const eligible =
                ["ACCEPTED", "IN PROGRESS", "ACTIVE"].includes((r.request_status || "").toUpperCase()) &&
                !lc.is_ended &&
                !lc.is_paused;
            return formatTemporaryPauseRow({ ...r, subscription_eligible: eligible }, today);
        });

        res.json({ success: true, today_date: today, pauses });
    } catch (err) {
        console.error("Error in GET /api/pause/resident/pauses:", err);
        res.status(500).json({ success: false, message: "Server error loading resident temporary pauses." });
    }
});

// 3. POST /api/pause/resident
router.post("/resident", async (req, res) => {
    try {
        const residentId = resolveAuthUserId(req);
        if (!residentId) {
            return res.status(401).json({ success: false, message: "Valid resident user ID is required." });
        }
        const requestId = parseInt(req.body.request_id, 10);
        const fromDate = (req.body.from_date || "").toString().trim();
        const toDate = (req.body.to_date || "").toString().trim();
        const reason = req.body.reason;

        const pool = await poolPromise;
        const created = await createTemporaryPauses(pool, {
            userId: residentId,
            role: "RESIDENT",
            requestIds: [requestId],
            fromDate,
            toDate,
            reason,
        });

        res.status(201).json({
            success: true,
            message: `Service temporarily paused from ${fromDate} to ${toDate}. Provider has been notified.`,
            pause: created[0],
        });
    } catch (err) {
        const statusCode = err.statusCode || 500;
        if (statusCode >= 500) console.error("Error in POST /api/pause/resident:", err);
        res.status(statusCode).json({ success: false, message: err.message || "Failed to pause service." });
    }
});

// 4. POST /api/pause/resident/:pauseId/resume
router.post("/resident/:pauseId/resume", async (req, res) => {
    try {
        const residentId = resolveAuthUserId(req);
        if (!residentId) {
            return res.status(401).json({ success: false, message: "Valid resident user ID is required." });
        }
        const pauseId = parseInt(req.params.pauseId, 10);
        const pool = await poolPromise;
        const resumed = await resumeTemporaryPauses(pool, {
            userId: residentId,
            role: "RESIDENT",
            pauseIds: [pauseId],
        });

        res.json({
            success: true,
            message: `Service resumed from ${resumed[0].effective_resume_date}. Provider has been notified.`,
            pause: resumed[0],
        });
    } catch (err) {
        const statusCode = err.statusCode || 500;
        if (statusCode >= 500) console.error("Error in POST /api/pause/resident/:pauseId/resume:", err);
        res.status(statusCode).json({ success: false, message: err.message || "Failed to resume service." });
    }
});

// ============================================================
// PROVIDER ENDPOINTS
// ============================================================

// 5. GET /api/pause/provider/services
// Returns provider's active service offerings that have active customer subscriptions
router.get("/provider/services", async (req, res) => {
    try {
        const providerUserId = resolveAuthUserId(req);
        if (!providerUserId) {
            return res.status(401).json({ success: false, message: "Valid provider user ID is required." });
        }

        const pool = await poolPromise;
        await ensureTemporaryPauseSchema(pool);
        await reconcileExpiredTemporaryPauses(pool);
        const today = getAppTodayDateString();

        const result = await pool.request()
            .input("provider_user_id", sql.Int, providerUserId)
            .query(`
                SELECT
                    sr.request_id,
                    sr.sub_service_id,
                    sr.status,
                    sr.selected_days,
                    s.name AS subservice_name,
                    s.service_name AS parent_service_name,
                    sp.provider_id AS provider_offering_id,
                    term.termination_id AS term_id,
                    term.status AS term_status,
                    term.paused_from_date AS term_paused_from_date
                FROM dbo.ServiceRequests sr
                INNER JOIN dbo.ServiceProviders sp
                    ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
                LEFT JOIN dbo.SubService s ON sr.sub_service_id = s.Id
                OUTER APPLY (
                    SELECT TOP 1 tr.termination_id, tr.status, tr.paused_from_date
                    FROM dbo.SubscriptionTerminationRequests tr
                    WHERE tr.request_id = sr.request_id
                    ORDER BY tr.termination_id DESC
                ) term
                WHERE sp.user_id = @provider_user_id
                  AND (sr.provider_id = sp.provider_id OR (sr.provider_id = sp.user_id AND sp.subservice_id = sr.sub_service_id))
                  AND UPPER(sr.status) IN ('ACCEPTED', 'IN PROGRESS', 'ACTIVE')
            `);

        const grouped = new Map();
        for (const row of result.recordset) {
            const termRow = row.term_id
                ? { termination_id: row.term_id, status: row.term_status, paused_from_date: row.term_paused_from_date }
                : null;
            if (getEligibleSubscriptionBlockReason(row, termRow)) continue;

            const key = row.sub_service_id;
            if (!grouped.has(key)) {
                grouped.set(key, {
                    sub_service_id: row.sub_service_id,
                    provider_offering_id: row.provider_offering_id,
                    service_name: row.subservice_name || row.parent_service_name || "Service",
                    parent_service: row.parent_service_name || "",
                    display_service: buildDisplayService(row.parent_service_name, row.subservice_name),
                    active_customer_count: 0,
                    _seenReqs: new Set(),
                });
            }
            const g = grouped.get(key);
            if (!g._seenReqs.has(row.request_id)) {
                g._seenReqs.add(row.request_id);
                g.active_customer_count++;
            }
        }

        const services = [...grouped.values()].map(({ _seenReqs, ...rest }) => rest);
        res.json({ success: true, today_date: today, services });
    } catch (err) {
        console.error("Error in GET /api/pause/provider/services:", err);
        res.status(500).json({ success: false, message: "Server error loading provider active services." });
    }
});

// 6. GET /api/pause/provider/services/:subServiceId/customers
// Lists ONLY eligible active customer subscriptions for that provider + service
router.get("/provider/services/:subServiceId/customers", async (req, res) => {
    try {
        const providerUserId = resolveAuthUserId(req);
        const subServiceId = parseInt(req.params.subServiceId, 10);
        if (!providerUserId) {
            return res.status(401).json({ success: false, message: "Valid provider user ID is required." });
        }
        if (!subServiceId || isNaN(subServiceId)) {
            return res.status(400).json({ success: false, message: "Valid service ID is required." });
        }

        const pool = await poolPromise;
        await ensureTemporaryPauseSchema(pool);
        await reconcileExpiredTemporaryPauses(pool);
        const today = getAppTodayDateString();

        const result = await pool.request()
            .input("provider_user_id", sql.Int, providerUserId)
            .input("sub_service_id", sql.Int, subServiceId)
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
                    s.name AS subservice_name,
                    s.service_name AS parent_service_name,
                    u_res.user_name AS resident_name,
                    u_res.contact_no AS resident_contact,
                    u_res.user_image AS resident_image,
                    addr_res.title AS house_name,
                    addr_res.area AS resident_area,
                    addr_res.city AS resident_city,
                    term.termination_id AS term_id,
                    term.status AS term_status,
                    term.paused_from_date AS term_paused_from_date
                FROM dbo.ServiceRequests sr
                INNER JOIN dbo.ServiceProviders sp
                    ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
                LEFT JOIN dbo.SubService s ON sr.sub_service_id = s.Id
                INNER JOIN dbo.Users u_res ON sr.resident_id = u_res.user_id
                OUTER APPLY (
                    SELECT TOP 1 title, area, city
                    FROM dbo.Addresses
                    WHERE user_id = u_res.user_id
                    ORDER BY address_id DESC
                ) addr_res
                OUTER APPLY (
                    SELECT TOP 1 tr.termination_id, tr.status, tr.paused_from_date
                    FROM dbo.SubscriptionTerminationRequests tr
                    WHERE tr.request_id = sr.request_id
                    ORDER BY tr.termination_id DESC
                ) term
                WHERE sp.user_id = @provider_user_id
                  AND sr.sub_service_id = @sub_service_id
                  AND (sr.provider_id = sp.provider_id OR (sr.provider_id = sp.user_id AND sp.subservice_id = sr.sub_service_id))
                  AND UPPER(sr.status) IN ('ACCEPTED', 'IN PROGRESS', 'ACTIVE')
                ORDER BY u_res.user_name ASC, sr.request_id DESC
            `);

        const seenReqIds = new Set();
        const eligibleRows = [];
        for (const r of result.recordset) {
            if (seenReqIds.has(r.request_id)) continue;
            seenReqIds.add(r.request_id);
            const termRow = r.term_id
                ? { termination_id: r.term_id, status: r.term_status, paused_from_date: r.term_paused_from_date }
                : null;
            if (getEligibleSubscriptionBlockReason(r, termRow)) continue;
            eligibleRows.push(r);
        }

        const pauseMap = new Map();
        if (eligibleRows.length > 0) {
            const ids = eligibleRows.map((r) => r.request_id);
            const pRes = await pool.request().query(`
                SELECT *
                FROM dbo.TemporaryServicePauses
                WHERE request_id IN (${ids.join(",")})
                  AND status = N'Active'
                ORDER BY from_date ASC
            `);
            for (const p of pRes.recordset) {
                if (!pauseMap.has(p.request_id)) pauseMap.set(p.request_id, []);
                pauseMap.get(p.request_id).push(formatTemporaryPauseRow(p, today));
            }
        }

        const customers = eligibleRows.map((row) => {
            const summary = extractDaysAndShiftSummary(row.selected_days, row.from_time, row.to_time);
            const reqPauses = pauseMap.get(row.request_id) || [];
            return {
                request_id: row.request_id,
                resident_id: row.resident_id,
                resident_name: row.resident_name || `Resident #${row.resident_id}`,
                resident_contact: row.resident_contact || "",
                resident_image: row.resident_image || null,
                house_name: row.house_name || "",
                area: row.resident_area || "",
                city: row.resident_city || "",
                sub_service_id: row.sub_service_id,
                service_name: buildDisplayService(row.parent_service_name, row.subservice_name),
                delivery_days: summary.delivery_days,
                shifts: summary.shifts,
                active_pauses: reqPauses,
                active_temporary_pause: reqPauses.length > 0 ? reqPauses[0] : null,
            };
        });

        res.json({ success: true, today_date: today, customers });
    } catch (err) {
        console.error("Error in GET /api/pause/provider/services/:subServiceId/customers:", err);
        res.status(500).json({ success: false, message: "Server error loading customer list." });
    }
});

// 7. GET /api/pause/provider/pauses
router.get("/provider/pauses", async (req, res) => {
    try {
        const providerUserId = resolveAuthUserId(req);
        if (!providerUserId) {
            return res.status(401).json({ success: false, message: "Valid provider user ID is required." });
        }
        const pool = await poolPromise;
        await ensureTemporaryPauseSchema(pool);
        await reconcileExpiredTemporaryPauses(pool);
        const today = getAppTodayDateString();
        const includeHistory = (req.query.include_history || "").toString().toLowerCase() === "true";

        const result = await pool.request()
            .input("provider_user_id", sql.Int, providerUserId)
            .query(`
                SELECT
                    tp.*,
                    sr.status AS request_status,
                    sr.selected_days,
                    sr.sub_service_id,
                    s.name AS subservice_name,
                    s.service_name AS parent_service_name,
                    u_res.user_name AS resident_name,
                    u_res.user_image AS resident_image,
                    addr_res.area AS resident_area,
                    addr_res.city AS resident_city,
                    u_prov.user_name AS provider_name
                FROM dbo.TemporaryServicePauses tp
                INNER JOIN dbo.ServiceRequests sr ON tp.request_id = sr.request_id
                LEFT JOIN dbo.SubService s ON sr.sub_service_id = s.Id
                INNER JOIN dbo.Users u_res ON tp.resident_id = u_res.user_id
                OUTER APPLY (
                    SELECT TOP 1 area, city
                    FROM dbo.Addresses
                    WHERE user_id = u_res.user_id
                    ORDER BY address_id DESC
                ) addr_res
                INNER JOIN dbo.Users u_prov ON tp.provider_user_id = u_prov.user_id
                WHERE tp.provider_user_id = @provider_user_id
                  ${includeHistory ? "" : "AND tp.status = N'Active'"}
                ORDER BY CASE WHEN tp.status = N'Active' THEN 0 ELSE 1 END, tp.from_date ASC, tp.pause_id DESC
            `);

        const pauses = result.recordset.map((r) => {
            const lc = getLifecycleInfo(r.selected_days);
            const eligible =
                ["ACCEPTED", "IN PROGRESS", "ACTIVE"].includes((r.request_status || "").toUpperCase()) &&
                !lc.is_ended &&
                !lc.is_paused;
            return formatTemporaryPauseRow({ ...r, subscription_eligible: eligible }, today);
        });

        res.json({ success: true, today_date: today, pauses });
    } catch (err) {
        console.error("Error in GET /api/pause/provider/pauses:", err);
        res.status(500).json({ success: false, message: "Server error loading provider paused deliveries." });
    }
});

// 8. POST /api/pause/provider
router.post("/provider", async (req, res) => {
    try {
        const providerUserId = resolveAuthUserId(req);
        if (!providerUserId) {
            return res.status(401).json({ success: false, message: "Valid provider user ID is required." });
        }

        const rawIds = Array.isArray(req.body.request_ids)
            ? req.body.request_ids
            : (req.body.request_id ? [req.body.request_id] : []);
        const fromDate = (req.body.from_date || "").toString().trim();
        const toDate = (req.body.to_date || "").toString().trim();
        const reason = req.body.reason;

        const pool = await poolPromise;
        const created = await createTemporaryPauses(pool, {
            userId: providerUserId,
            role: "PROVIDER",
            requestIds: rawIds,
            fromDate,
            toDate,
            reason,
        });

        res.status(201).json({
            success: true,
            message: `${created.length} customer ${created.length === 1 ? "delivery" : "deliveries"} paused from ${fromDate} to ${toDate}. Affected customers have been notified.`,
            pauses: created,
        });
    } catch (err) {
        const statusCode = err.statusCode || 500;
        if (statusCode >= 500) console.error("Error in POST /api/pause/provider:", err);
        res.status(statusCode).json({ success: false, message: err.message || "Failed to pause deliveries." });
    }
});

// 9. POST /api/pause/provider/resume
router.post("/provider/resume", async (req, res) => {
    try {
        const providerUserId = resolveAuthUserId(req);
        if (!providerUserId) {
            return res.status(401).json({ success: false, message: "Valid provider user ID is required." });
        }

        const rawPauseIds = Array.isArray(req.body.pause_ids)
            ? req.body.pause_ids
            : (req.body.pause_id ? [req.body.pause_id] : []);

        const pool = await poolPromise;
        const resumed = await resumeTemporaryPauses(pool, {
            userId: providerUserId,
            role: "PROVIDER",
            pauseIds: rawPauseIds,
        });

        res.json({
            success: true,
            message: `${resumed.length} ${resumed.length === 1 ? "delivery" : "deliveries"} resumed. Affected residents have been notified.`,
            pauses: resumed,
        });
    } catch (err) {
        const statusCode = err.statusCode || 500;
        if (statusCode >= 500) console.error("Error in POST /api/pause/provider/resume:", err);
        res.status(statusCode).json({ success: false, message: err.message || "Failed to resume deliveries." });
    }
});

module.exports = router;
