const express = require("express");
const { poolPromise } = require("../db");
const {
    submitRating,
    updateRating,
    getAttendanceRatings,
    getUserReputation,
} = require("../utils/ratings_service");

const router = express.Router();

function extractUserId(req) {
    const raw = req.headers["x-user-id"] || req.body?.user_id || req.query?.user_id;
    const parsed = parseInt(raw, 10);
    return !parsed || Number.isNaN(parsed) ? null : parsed;
}

// POST /api/ratings
router.post("/", async (req, res) => {
    try {
        const raterUserId = extractUserId(req);
        if (!raterUserId) {
            return res.status(401).json({ success: false, message: "Authenticated user ID is required." });
        }

        const attendanceId = parseInt(req.body?.attendance_id, 10);
        if (!attendanceId || Number.isNaN(attendanceId)) {
            return res.status(400).json({ success: false, message: "Valid attendance_id is required." });
        }

        const pool = await poolPromise;
        const result = await submitRating(pool, {
            attendanceId,
            raterUserId,
            stars: req.body?.stars,
            comment: req.body?.comment,
        });

        return res.status(result.statusCode).json({
            success: result.ok,
            message: result.message,
            rating: result.rating || null,
            ratee_reputation: result.ratee_reputation || null,
        });
    } catch (error) {
        console.error("POST /api/ratings error:", error);
        return res.status(500).json({ success: false, message: "Server error submitting rating.", error: error.message });
    }
});

// PUT /api/ratings/:ratingId
router.put("/:ratingId", async (req, res) => {
    try {
        const raterUserId = extractUserId(req);
        if (!raterUserId) {
            return res.status(401).json({ success: false, message: "Authenticated user ID is required." });
        }

        const ratingId = parseInt(req.params.ratingId, 10);
        if (!ratingId || Number.isNaN(ratingId)) {
            return res.status(400).json({ success: false, message: "Valid ratingId is required." });
        }

        const pool = await poolPromise;
        const result = await updateRating(pool, {
            ratingId,
            raterUserId,
            stars: req.body?.stars,
            comment: req.body?.comment,
        });

        return res.status(result.statusCode).json({
            success: result.ok,
            message: result.message,
            rating: result.rating || null,
            ratee_reputation: result.ratee_reputation || null,
        });
    } catch (error) {
        console.error("PUT /api/ratings/:ratingId error:", error);
        return res.status(500).json({ success: false, message: "Server error updating rating.", error: error.message });
    }
});

// GET /api/ratings/attendance/:attendanceId
router.get("/attendance/:attendanceId", async (req, res) => {
    try {
        const viewerUserId = extractUserId(req);
        if (!viewerUserId) {
            return res.status(401).json({ success: false, message: "Authenticated user ID is required." });
        }

        const attendanceId = parseInt(req.params.attendanceId, 10);
        if (!attendanceId || Number.isNaN(attendanceId)) {
            return res.status(400).json({ success: false, message: "Valid attendanceId is required." });
        }

        const pool = await poolPromise;
        const result = await getAttendanceRatings(pool, { attendanceId, viewerUserId });

        return res.status(result.statusCode).json({
            success: result.ok,
            ...result,
        });
    } catch (error) {
        console.error("GET /api/ratings/attendance/:attendanceId error:", error);
        return res.status(500).json({ success: false, message: "Server error loading attendance ratings.", error: error.message });
    }
});

// GET /api/ratings/user/:userId
router.get("/user/:userId", async (req, res) => {
    try {
        const targetUserId = parseInt(req.params.userId, 10);
        if (!targetUserId || Number.isNaN(targetUserId)) {
            return res.status(400).json({ success: false, message: "Valid userId is required." });
        }

        const pool = await poolPromise;
        const result = await getUserReputation(pool, targetUserId);

        return res.status(result.statusCode).json({
            success: result.ok,
            ...result,
        });
    } catch (error) {
        console.error("GET /api/ratings/user/:userId error:", error);
        return res.status(500).json({ success: false, message: "Server error loading user reputation.", error: error.message });
    }
});

module.exports = router;
