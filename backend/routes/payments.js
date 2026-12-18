const express = require("express");
const { sql, poolPromise } = require("../db");
const {
    syncAllFinalizedPayments,
    getAppTodayDateString,
} = require("../utils/attendance_service");
const { buildMonthlyAttendanceCalendar } = require("./attendance");

const router = express.Router();

// Helper: Format date YYYY-MM-DD
function formatDate(d) {
    if (!d) return null;
    return typeof d === "string"
        ? d.substring(0, 10)
        : new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Karachi" }).format(new Date(d));
}

// ============================================================
// Sync Billable Occurrences to Payments Table
// ============================================================
// Generates/reconciles Payment records strictly from finalized
// DeliveryAttendances ('Confirmed' and 'Auto-confirmed').
// Disputed, Awaiting Resident, and Scheduled deliveries are NEVER billed.
// ============================================================
async function syncActiveServicePayments(pool) {
    try {
        await syncAllFinalizedPayments(pool);
    } catch (err) {
        console.error("Error in syncActiveServicePayments:", err);
    }
}

// ============================================================
// 1. GET /api/payments/resident/:userId
// Returns payments for resident, optionally filtered by month=YYYY-MM
// ============================================================
router.get("/resident/:userId", async (req, res) => {
    try {
        const userId = parseInt(req.params.userId, 10);
        if (!userId || isNaN(userId)) {
            return res.status(400).json({ success: false, message: "Valid user ID is required." });
        }

        const pool = await poolPromise;
        await syncActiveServicePayments(pool);

        const monthParam = req.query.month; // e.g. "2026-10"
        let sqlQuery = `
            SELECT
                p.payment_id,
                p.request_id,
                p.payment_type,
                CONVERT(varchar(10), p.billing_period_start, 120) AS billing_period_start,
                CONVERT(varchar(10), p.service_date, 120) AS service_date,
                p.quantity,
                p.unit_price,
                p.amount,
                p.amount_paid,
                p.status,
                p.payment_method,
                p.created_at,
                p.updated_at,
                s.name AS subservice_name,
                s.service_name AS service_name,
                s.unit AS unit,
                u_prov.user_name AS provider_name,
                u_prov.user_image AS provider_image,
                u_prov.user_image AS user_image
            FROM Payments p
            INNER JOIN ServiceRequests sr ON p.request_id = sr.request_id
            INNER JOIN SubService s ON sr.sub_service_id = s.Id
            INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
            INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
            WHERE sr.resident_id = @user_id
        `;

        const request = pool.request().input("user_id", sql.Int, userId);

        if (monthParam && monthParam.length === 7) {
            request.input("month_prefix", sql.VarChar(7), monthParam);
            sqlQuery += `
                AND (
                    CONVERT(varchar(7), p.billing_period_start, 120) = @month_prefix
                    OR CONVERT(varchar(7), p.service_date, 120) = @month_prefix
                    OR (p.billing_period_start IS NULL AND p.service_date IS NULL AND CONVERT(varchar(7), p.created_at, 120) = @month_prefix)
                )
            `;
        }

        sqlQuery += ` ORDER BY p.created_at DESC `;

        const result = await request.query(sqlQuery);
        const targetMonth = (monthParam && /^\d{4}-\d{2}$/.test(monthParam))
            ? monthParam
            : getAppTodayDateString().substring(0, 7);
        const calendar = await buildMonthlyAttendanceCalendar(pool, {
            userId,
            role: "RESIDENT",
            month: targetMonth
        });

        return res.status(200).json({
            success: true,
            count: result.recordset.length,
            payments: result.recordset,
            calendar
        });

    } catch (e) {
        console.error("Get resident payments error:", e);
        return res.status(500).json({ success: false, message: "Server error getting payments.", error: e.message });
    }
});

// ============================================================
// 2. GET /api/payments/provider/:userId
// Returns payments for provider, optionally filtered by month=YYYY-MM
// ============================================================
router.get("/provider/:userId", async (req, res) => {
    try {
        const userId = parseInt(req.params.userId, 10);
        if (!userId || isNaN(userId)) {
            return res.status(400).json({ success: false, message: "Valid provider user ID is required." });
        }

        const pool = await poolPromise;
        await syncActiveServicePayments(pool);

        const monthParam = req.query.month;
        let sqlQuery = `
            SELECT
                p.payment_id,
                p.request_id,
                p.payment_type,
                CONVERT(varchar(10), p.billing_period_start, 120) AS billing_period_start,
                CONVERT(varchar(10), p.service_date, 120) AS service_date,
                p.quantity,
                p.unit_price,
                p.amount,
                p.amount_paid,
                p.status,
                p.payment_method,
                p.created_at,
                p.updated_at,
                s.name AS subservice_name,
                s.service_name AS service_name,
                s.unit AS unit,
                u_res.user_name AS resident_name,
                u_res.user_name AS client_name,
                u_res.user_image AS resident_image,
                u_res.user_image AS user_image
            FROM Payments p
            INNER JOIN ServiceRequests sr ON p.request_id = sr.request_id
            INNER JOIN SubService s ON sr.sub_service_id = s.Id
            INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
            INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
            WHERE sp.user_id = @user_id
        `;

        const request = pool.request().input("user_id", sql.Int, userId);

        if (monthParam && monthParam.length === 7) {
            request.input("month_prefix", sql.VarChar(7), monthParam);
            sqlQuery += `
                AND (
                    CONVERT(varchar(7), p.billing_period_start, 120) = @month_prefix
                    OR CONVERT(varchar(7), p.service_date, 120) = @month_prefix
                    OR (p.billing_period_start IS NULL AND p.service_date IS NULL AND CONVERT(varchar(7), p.created_at, 120) = @month_prefix)
                )
            `;
        }

        sqlQuery += ` ORDER BY p.created_at DESC `;

        const result = await request.query(sqlQuery);
        const targetMonth = (monthParam && /^\d{4}-\d{2}$/.test(monthParam))
            ? monthParam
            : getAppTodayDateString().substring(0, 7);
        const calendar = await buildMonthlyAttendanceCalendar(pool, {
            userId,
            role: "PROVIDER",
            month: targetMonth
        });

        return res.status(200).json({
            success: true,
            count: result.recordset.length,
            payments: result.recordset,
            calendar
        });

    } catch (e) {
        console.error("Get provider payments error:", e);
        return res.status(500).json({ success: false, message: "Server error getting payments.", error: e.message });
    }
});

// ============================================================
// 3. PUT /api/payments/:paymentId/status
// Updates payment status (e.g. 'Paid', 'Cancelled')
// ============================================================
router.put("/:paymentId/status", async (req, res) => {
    try {
        const paymentId = parseInt(req.params.paymentId, 10);
        const { user_id, status } = req.body;

        if (!paymentId || isNaN(paymentId)) {
            return res.status(400).json({ success: false, message: "Valid payment ID is required." });
        }

        const validStatuses = ["Pending", "Paid", "Cancelled"];
        if (!validStatuses.includes(status)) {
            return res.status(400).json({ success: false, message: `Status must be one of: ${validStatuses.join(", ")}` });
        }

        const pool = await poolPromise;

        // Fetch payment details
        const pQuery = await pool.request()
            .input("payment_id", sql.Int, paymentId)
            .query("SELECT * FROM Payments WHERE payment_id = @payment_id");

        if (pQuery.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Payment record not found." });
        }
        const payment = pQuery.recordset[0];

        const amountPaid = (status === "Paid") ? payment.amount : 0;

        await pool.request()
            .input("payment_id", sql.Int, paymentId)
            .input("status", sql.NVarChar(20), status)
            .input("amount_paid", sql.Decimal(10, 2), amountPaid)
            .query(`
                UPDATE Payments
                SET status = @status,
                    amount_paid = @amount_paid,
                    updated_at = SYSDATETIME()
                WHERE payment_id = @payment_id
            `);

        return res.status(200).json({
            success: true,
            message: `Payment status updated to ${status}.`,
            payment_id: paymentId,
            status: status
        });

    } catch (e) {
        console.error("Update payment status error:", e);
        return res.status(500).json({ success: false, message: "Server error updating payment status.", error: e.message });
    }
});

module.exports = router;

