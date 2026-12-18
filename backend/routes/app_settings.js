const express = require("express");
const { sql, poolPromise } = require("../db");
const {
    ensureAppSettingsSchema,
    getAppClockSnapshot,
    parseAppDateTimeToUtcMs,
    updateAppDateTime,
} = require("../utils/app_clock_service");

const router = express.Router();

// GET /api/settings/app-datetime
router.get("/app-datetime", async (req, res) => {
    try {
        const pool = await poolPromise;
        await ensureAppSettingsSchema(pool);
        const snapshot = await getAppClockSnapshot(pool);
        return res.status(200).json({
            success: true,
            ...snapshot,
        });
    } catch (error) {
        console.error("[AppClock] GET /app-datetime error:", error.message);
        return res.status(500).json({
            success: false,
            message: "Failed to load shared App Date & Time.",
            error: error.message,
        });
    }
});

// PUT /api/settings/app-datetime
router.put("/app-datetime", async (req, res) => {
    try {
        const pool = await poolPromise;
        await ensureAppSettingsSchema(pool);

        const rawUserId = req.headers["x-user-id"] || req.body.user_id;
        const userId = parseInt(rawUserId, 10);
        if (!userId || Number.isNaN(userId)) {
            return res.status(401).json({
                success: false,
                message: "Authenticated user ID is required to update App Date & Time.",
            });
        }

        const userRes = await pool.request()
            .input("uid", sql.Int, userId)
            .query("SELECT TOP 1 user_id, role FROM Users WHERE user_id = @uid");

        if (userRes.recordset.length === 0) {
            return res.status(404).json({
                success: false,
                message: "User not found.",
            });
        }

        const role = (userRes.recordset[0].role || "").toString().toUpperCase().trim();
        if (role !== "RESIDENT" && role !== "PROVIDER") {
            return res.status(403).json({
                success: false,
                message: "Only Resident or Provider users can update App Date & Time.",
            });
        }

        const { app_datetime, date, time, reset_to_real_time } = req.body || {};

        let targetUtcMs = null;
        if (reset_to_real_time === true) {
            targetUtcMs = Date.now();
        } else if (app_datetime !== undefined && app_datetime !== null) {
            targetUtcMs = parseAppDateTimeToUtcMs(app_datetime.toString());
        } else if (date) {
            const combined = time ? `${date.toString().trim()}T${time.toString().trim()}` : date.toString().trim();
            targetUtcMs = parseAppDateTimeToUtcMs(combined);
        }

        if (targetUtcMs === null || Number.isNaN(targetUtcMs)) {
            return res.status(400).json({
                success: false,
                message: "Valid app_datetime (ISO or YYYY-MM-DDTHH:mm) or date/time is required.",
            });
        }

        const snapshot = await updateAppDateTime(pool, {
            targetUtcMs,
            userId,
            role,
        });

        return res.status(200).json({
            success: true,
            message: "Shared App Date & Time updated successfully.",
            ...snapshot,
        });
    } catch (error) {
        console.error("[AppClock] PUT /app-datetime error:", error.message);
        return res.status(500).json({
            success: false,
            message: "Failed to update shared App Date & Time.",
            error: error.message,
        });
    }
});

module.exports = router;
