const express = require("express");
const { sql, poolPromise } = require("../db");
const { getLifecycleInfo, formatTerminationRecord } = require("./subscription_termination");
const { fetchActivePausesMapByRequestIds, formatTemporaryPauseRow, getAppTodayDateString } = require("../utils/temporary_pause_service");
const {
    NEAR_RADIUS_METERS,
    evaluateProximityAndNotify
} = require("../utils/proximity_helper");
const {
    ensureAttendanceSchema,
    processExpiredConfirmations,
    formatAttendanceRow,
} = require("../utils/attendance_service");
const { ensureRatingsSchema, formatRatingRow } = require("../utils/ratings_service");

const {
    normalizeShiftKey,
    canonicalShiftTitle
} = require("../utils/shift_validation");

const router = express.Router();

const CANONICAL_WEEKDAYS = {
    monday: "Monday",
    mon: "Monday",
    tuesday: "Tuesday",
    tue: "Tuesday",
    tues: "Tuesday",
    wednesday: "Wednesday",
    wed: "Wednesday",
    thursday: "Thursday",
    thu: "Thursday",
    thur: "Thursday",
    thurs: "Thursday",
    friday: "Friday",
    fri: "Friday",
    saturday: "Saturday",
    sat: "Saturday",
    sunday: "Sunday",
    sun: "Sunday"
};

function normalizeDayTitle(raw) {
    if (!raw) return "";
    const key = raw.toString().trim().toLowerCase();
    if (!key) return "";
    if (CANONICAL_WEEKDAYS[key]) return CANONICAL_WEEKDAYS[key];
    const cleaned = raw.toString().trim();
    return cleaned.charAt(0).toUpperCase() + cleaned.slice(1);
}

/**
 * Ensures ProviderShift rows exist for userId, validates/resolves every item in dayShifts
 * (by shift_id first, then by normalized shift_title fallback), normalizes weekday names,
 * and deduplicates (day_title, shift_id) pairs so duplicate detail rows are never inserted.
 */
async function resolveProviderDayShifts(transaction, userId, dayShifts) {
    let providerShiftsRes = await transaction.request()
        .input("user_id", sql.Int, userId)
        .query(`
            SELECT shift_id, title
            FROM ProviderShift
            WHERE provider_id = @user_id
            ORDER BY shift_id
        `);

    if (providerShiftsRes.recordset.length === 0) {
        await transaction.request()
            .input("user_id", sql.Int, userId)
            .query(`
                INSERT INTO ProviderShift (title, from_time, to_time, provider_id)
                VALUES
                ('Morning', CAST('06:00' AS time), CAST('10:00' AS time), @user_id),
                ('Afternoon', CAST('12:00' AS time), CAST('16:00' AS time), @user_id),
                ('Evening', CAST('18:00' AS time), CAST('22:00' AS time), @user_id);
            `);

        providerShiftsRes = await transaction.request()
            .input("user_id", sql.Int, userId)
            .query(`
                SELECT shift_id, title
                FROM ProviderShift
                WHERE provider_id = @user_id
                ORDER BY shift_id
            `);
    }

    const validShiftsById = new Map();
    const validShiftsByKey = new Map();
    for (const row of providerShiftsRes.recordset) {
        validShiftsById.set(Number(row.shift_id), row);
        const key = normalizeShiftKey(row.title);
        if (key && !validShiftsByKey.has(key)) {
            validShiftsByKey.set(key, row);
        }
    }

    const resolved = [];
    const seenPairs = new Set();

    for (const item of dayShifts) {
        if (!item || typeof item !== "object") continue;
        const dayTitle = normalizeDayTitle(item.day_title || item.day);
        if (!dayTitle || !CANONICAL_WEEKDAYS[dayTitle.toLowerCase()]) {
            return { error: `Invalid weekday: '${item.day_title || ""}'` };
        }

        const parsedShiftId = item.shift_id != null ? parseInt(item.shift_id, 10) : NaN;
        let matchedShift = !isNaN(parsedShiftId) ? validShiftsById.get(parsedShiftId) : null;

        if (!matchedShift && (item.shift_title || item.title)) {
            const titleKey = normalizeShiftKey(item.shift_title || item.title);
            matchedShift = validShiftsByKey.get(titleKey) || null;
        }

        if (!matchedShift) {
            return { error: `Invalid shift ID: ${item.shift_id}` };
        }

        const pairKey = `${dayTitle.toLowerCase()}|${matchedShift.shift_id}`;
        if (!seenPairs.has(pairKey)) {
            seenPairs.add(pairKey);
            resolved.push({
                day_title: dayTitle,
                shift_id: Number(matchedShift.shift_id),
                shift_title: canonicalShiftTitle(matchedShift.title)
            });
        }
    }

    if (resolved.length === 0) {
        return { error: "At least one valid available day and shift must be selected" };
    }

    return { resolved };
}

function normalizeServiceName(name) {
    if (!name) return null;
    const s = name.toString().trim().toLowerCase();
    if (s.includes("milk")) return "Milkman";
    if (s.includes("garbage")) return "Garbage Collector";
    if (s.includes("news")) return "Newspaper";
    return name.toString().trim();
}

// ============================================================
// 1. GET PROVIDER SUBSERVICES
// ============================================================

/**
 * @swagger
 * /api/provider/services/{user_id}:
 *   get:
 *     summary: Get subservices available for the provider
 *     tags:
 *       - Provider
 *     parameters:
 *       - in: path
 *         name: user_id
 *         required: true
 *         schema:
 *           type: integer
 *         description: Logged-in provider user ID
 *     responses:
 *       200:
 *         description: Subservices returned successfully
 *       404:
 *         description: Provider not found
 *       500:
 *         description: Server error
 */
router.get("/services/:user_id", async (req, res) => {
    try {
        const userId = parseInt(req.params.user_id);

        const pool = await poolPromise;

        // Get provider's main service
        const userResult = await pool.request()
            .input("user_id", sql.Int, userId)
            .query(`
                SELECT user_id, service_name, role
                FROM Users
                WHERE user_id = @user_id
            `);

        if (userResult.recordset.length === 0) {
            return res.status(404).json({
                success: false,
                message: "Provider not found"
            });
        }

        const user = userResult.recordset[0];

        if (user.role !== "PROVIDER") {
            return res.status(400).json({
                success: false,
                message: "User is not a provider"
            });
        }

        // Fetch all parent categories from Services
        const categoriesResult = await pool.request()
            .query(`
                SELECT service_id, service_name
                FROM Services
                ORDER BY service_name
            `);
        const categories = categoriesResult.recordset.map(c => c.service_name);

        // Determine canonical service name from query, user profile, or existing provider services
        let requestedService = req.query.service_name || req.query.serviceType || user.service_name;
        let canonicalName = normalizeServiceName(requestedService);

        if (!canonicalName) {
            const existingServiceResult = await pool.request()
                .input("user_id", sql.Int, userId)
                .query(`
                    SELECT TOP 1 ss.service_name
                    FROM ServiceProviders sp
                    INNER JOIN SubService ss ON sp.subservice_id = ss.id
                    WHERE sp.user_id = @user_id
                `);
            if (existingServiceResult.recordset.length > 0) {
                canonicalName = normalizeServiceName(existingServiceResult.recordset[0].service_name);
            }
        }

        let queryText;
        const request = pool.request();

        if (canonicalName) {
            request.input("service_name", sql.NVarChar(100), canonicalName);
            queryText = `
                SELECT
                    id,
                    name,
                    unit,
                    service_name
                FROM SubService
                WHERE service_name = @service_name
                ORDER BY
                    CASE
                        WHEN LOWER(name) = 'milk' THEN 0
                        ELSE 1
                    END,
                    name
            `;
        } else {
            queryText = `
                SELECT
                    id,
                    name,
                    unit,
                    service_name
                FROM SubService
                ORDER BY
                    service_name,
                    name
            `;
        }

        const result = await request.query(queryText);
        console.log(
            "API DATABASE RESULT:",
            JSON.stringify(result.recordset, null, 2)
        );

        res.json({
            success: true,
            service_name: canonicalName || user.service_name || null,
            categories: categories,
            services: result.recordset
        });

    } catch (error) {
        console.error("Get provider services error:", error);

        res.status(500).json({
            success: false,
            message: "Server error"
        });
    }
});


// ============================================================
// 2. GET PROVIDER SHIFTS
// ============================================================

/**
 * @swagger
 * /api/provider/shifts/{user_id}:
 *   get:
 *     summary: Get provider shift settings
 *     tags:
 *       - Provider
 *     parameters:
 *       - in: path
 *         name: user_id
 *         required: true
 *         schema:
 *           type: integer
 *         description: Logged-in provider user ID
 *     responses:
 *       200:
 *         description: Shifts returned successfully
 *       500:
 *         description: Server error
 */
router.get("/shifts/:user_id", async (req, res) => {
    try {
        const userId = parseInt(req.params.user_id);

        const pool = await poolPromise;

        let result = await pool.request()
            .input("user_id", sql.Int, userId)
            .query(`
                SELECT
                    shift_id,
                    title,
                    CONVERT(varchar(5), from_time, 108) AS from_time,
                    CONVERT(varchar(5), to_time, 108) AS to_time
                FROM ProviderShift
                WHERE provider_id = @user_id
                ORDER BY shift_id
            `);
        console.log(
            "API DATABASE RESULT:",
            JSON.stringify(result.recordset, null, 2)
        );

        // If provider has no shifts configured yet, seed the default 3 shifts
        if (result.recordset.length === 0) {
            await pool.request()
                .input("user_id", sql.Int, userId)
                .query(`
                    INSERT INTO ProviderShift (title, from_time, to_time, provider_id)
                    VALUES
                    ('Morning', CAST('06:00' AS time), CAST('10:00' AS time), @user_id),
                    ('Afternoon', CAST('12:00' AS time), CAST('16:00' AS time), @user_id),
                    ('Evening', CAST('18:00' AS time), CAST('22:00' AS time), @user_id);
                `);

            result = await pool.request()
                .input("user_id", sql.Int, userId)
                .query(`
                    SELECT
                        shift_id,
                        title,
                        CONVERT(varchar(5), from_time, 108) AS from_time,
                        CONVERT(varchar(5), to_time, 108) AS to_time
                    FROM ProviderShift
                    WHERE provider_id = @user_id
                    ORDER BY shift_id
                `);
        }

        res.json({
            success: true,
            shifts: result.recordset
        });

    } catch (error) {
        console.error("Get provider shifts error:", error);

        res.status(500).json({
            success: false,
            message: "Server error"
        });
    }
});


// ============================================================
// 3. UPDATE PROVIDER SHIFTS
// ============================================================

/**
 * @swagger
 * /api/provider/shifts/{user_id}:
 *   put:
 *     summary: Update provider shift timings
 *     tags:
 *       - Provider
 *     parameters:
 *       - in: path
 *         name: user_id
 *         required: true
 *         schema:
 *           type: integer
 *     requestBody:
 *       required: true
 *       content:
 *         application/json:
 *           schema:
 *             type: object
 *             required:
 *               - shifts
 *             properties:
 *               shifts:
 *                 type: array
 *                 items:
 *                   type: object
 *                   required:
 *                     - shift_id
 *                     - title
 *                     - from_time
 *                     - to_time
 *                   properties:
 *                     shift_id:
 *                       type: integer
 *                     title:
 *                       type: string
 *                     from_time:
 *                       type: string
 *                       example: "08:00"
 *                     to_time:
 *                       type: string
 *                       example: "12:00"
 *     responses:
 *       200:
 *         description: Shifts updated successfully
 *       500:
 *         description: Server error
 */
router.post("/shifts/:user_id", async (req, res) => {
    try {
        const userId = parseInt(req.params.user_id);
        const shifts = Array.isArray(req.body.shifts)
            ? req.body.shifts
            : (req.body && req.body.shift_id ? [req.body] : null);

        if (!shifts || shifts.length === 0) {
            return res.status(400).json({
                success: false,
                message: "shifts must be provided as an array or shift object"
            });
        }

        const pool = await poolPromise;

        for (const shift of shifts) {
            const shiftId = parseInt(shift.shift_id, 10);
            if (!shiftId || isNaN(shiftId)) continue;

            const shiftTitle = shift.title ? shift.title.trim() : null;

            await pool.request()
                .input("shift_id", sql.Int, shiftId)
                .input("user_id", sql.Int, userId)
                .input("from_time", sql.VarChar(10), shift.from_time)
                .input("to_time", sql.VarChar(10), shift.to_time)
                .query(`
                    UPDATE ProviderShift
                    SET
                        from_time = CAST(@from_time AS time),
                        to_time = CAST(@to_time AS time)
                    WHERE
                        shift_id = @shift_id
                        AND provider_id = @user_id
                `);

            // Synchronize active service requests following this provider's shift
            if (shiftTitle && shift.from_time && shift.to_time) {
                try {
                    const activeReqs = await pool.request()
                        .input("provider_user_id", sql.Int, userId)
                        .query(`
                            SELECT sr.request_id, sr.selected_days, sr.from_time, sr.to_time
                            FROM ServiceRequests sr
                            INNER JOIN ServiceProviders sp ON sr.provider_id = sp.provider_id
                            WHERE sp.user_id = @provider_user_id
                              AND UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE', 'PENDING')
                        `);

                    for (const reqRow of activeReqs.recordset) {
                        let parsed = {};
                        try {
                            parsed = JSON.parse(reqRow.selected_days || "{}");
                        } catch (_) {
                            parsed = {};
                        }

                        let modified = false;
                        if (Array.isArray(parsed.days)) {
                            for (const d of parsed.days) {
                                if (Array.isArray(d.shifts)) {
                                    for (const s of d.shifts) {
                                        if (typeof s === "object" && s !== null && s.title && s.title.toLowerCase() === shiftTitle.toLowerCase()) {
                                            s.from_time = shift.from_time;
                                            s.to_time = shift.to_time;
                                            modified = true;
                                        }
                                    }
                                }
                            }
                        }

                        if (modified) {
                            await pool.request()
                                .input("req_id", sql.Int, reqRow.request_id)
                                .input("sd", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
                                .input("new_from", sql.VarChar(10), shift.from_time)
                                .input("new_to", sql.VarChar(10), shift.to_time)
                                .query(`
                                    UPDATE ServiceRequests
                                    SET selected_days = @sd,
                                        from_time = CAST(@new_from AS time),
                                        to_time = CAST(@new_to AS time)
                                    WHERE request_id = @req_id
                                `);
                        }
                    }
                } catch (syncErr) {
                    console.error("Error synchronizing active service shift timings:", syncErr);
                }
            }
        }

        res.json({
            success: true,
            message: "Provider shifts updated successfully"
        });

    } catch (error) {
        console.error("Update provider shifts error:", error);

        res.status(500).json({
            success: false,
            message: "Server error"
        });
    }
});


// ============================================================
// PROVIDER LOCATION: GET & PUT
// ============================================================

router.get("/location/:user_id", async (req, res) => {
    try {
        const userId = parseInt(req.params.user_id, 10);
        if (!userId || isNaN(userId)) {
            return res.status(400).json({ success: false, message: "Valid user_id is required." });
        }

        const pool = await poolPromise;
        const result = await pool.request()
            .input("user_id", sql.Int, userId)
            .query(`
                SELECT TOP 1
                    address_id,
                    user_id,
                    latitude,
                    longitude,
                    country,
                    province,
                    city,
                    area,
                    location_type,
                    title,
                    created_at
                FROM Addresses
                WHERE user_id = @user_id
                ORDER BY address_id DESC
            `);
        console.log(
            "API DATABASE RESULT:",
            JSON.stringify(result.recordset, null, 2)
        );
        if (result.recordset.length === 0) {
            return res.status(200).json({
                success: true,
                location: null
            });
        }

        const row = result.recordset[0];
        return res.status(200).json({
            success: true,
            location: {
                address_id: row.address_id,
                user_id: row.user_id,
                latitude: parseFloat(row.latitude),
                longitude: parseFloat(row.longitude),
                country: row.country || "Pakistan",
                province: row.province || "Punjab",
                city: row.city || "Rawalpindi",
                area: row.area || "Area",
                location_type: row.location_type || "Business",
                title: row.title || row.area || "Provider Location"
            }
        });
    } catch (err) {
        console.error("Get provider location error:", err);
        return res.status(500).json({ success: false, message: "Server error getting location." });
    }
});

router.put("/location/:user_id", async (req, res) => {
    try {
        const userId = parseInt(req.params.user_id, 10);
        const { latitude, longitude, country, province, city, area, location_type, title } = req.body;

        if (!userId || isNaN(userId)) {
            return res.status(400).json({ success: false, message: "Valid user_id is required." });
        }

        const authUserId = req.headers["x-user-id"] ? parseInt(req.headers["x-user-id"], 10) : null;
        if (authUserId && !isNaN(authUserId) && authUserId !== userId) {
            return res.status(403).json({ success: false, message: "Forbidden: Cannot update location for another user." });
        }

        const lat = parseFloat(latitude);
        const lon = parseFloat(longitude);
        if (isNaN(lat) || isNaN(lon) || lat < -90 || lat > 90 || lon < -180 || lon > 180) {
            return res.status(400).json({ success: false, message: "Valid latitude and longitude are required." });
        }

        const pool = await poolPromise;

        // Verify provider user exists
        const userCheck = await pool.request()
            .input("user_id", sql.Int, userId)
            .query("SELECT user_id FROM Users WHERE user_id = @user_id");

        if (userCheck.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Provider user not found." });
        }

        // Check if address exists
        const existing = await pool.request()
            .input("user_id", sql.Int, userId)
            .query("SELECT TOP 1 address_id FROM Addresses WHERE user_id = @user_id ORDER BY address_id DESC");

        let addressId;
        if (existing.recordset.length > 0) {
            addressId = existing.recordset[0].address_id;
            await pool.request()
                .input("address_id", sql.Int, addressId)
                .input("lat", sql.Decimal(10, 7), lat)
                .input("lon", sql.Decimal(10, 7), lon)
                .input("country", sql.NVarChar(100), country || "Pakistan")
                .input("province", sql.NVarChar(100), province || "Punjab")
                .input("city", sql.NVarChar(100), city || "Rawalpindi")
                .input("area", sql.NVarChar(100), area || "Area")
                .input("loc_type", sql.NVarChar(50), location_type || "Business")
                .input("title", sql.NVarChar(50), title || area || "Business Location")
                .query(`
                    UPDATE Addresses
                    SET latitude = @lat,
                        longitude = @lon,
                        country = @country,
                        province = @province,
                        city = @city,
                        area = @area,
                        location_type = @loc_type,
                        title = @title
                    WHERE address_id = @address_id
                `);
        } else {
            const insertResult = await pool.request()
                .input("user_id", sql.Int, userId)
                .input("lat", sql.Decimal(10, 7), lat)
                .input("lon", sql.Decimal(10, 7), lon)
                .input("country", sql.NVarChar(100), country || "Pakistan")
                .input("province", sql.NVarChar(100), province || "Punjab")
                .input("city", sql.NVarChar(100), city || "Rawalpindi")
                .input("area", sql.NVarChar(100), area || "Area")
                .input("loc_type", sql.NVarChar(50), location_type || "Business")
                .input("title", sql.NVarChar(50), title || area || "Business Location")
                .query(`
                    INSERT INTO Addresses (user_id, latitude, longitude, country, province, city, area, location_type, created_at, title)
                    OUTPUT INSERTED.address_id
                    VALUES (@user_id, @lat, @lon, @country, @province, @city, @area, @loc_type, SYSDATETIME(), @title)
                `);
            addressId = insertResult.recordset[0].address_id;
        }

        return res.status(200).json({
            success: true,
            message: "Location saved successfully.",
            location: {
                address_id: addressId,
                user_id: userId,
                latitude: lat,
                longitude: lon,
                country: country || "Pakistan",
                province: province || "Punjab",
                city: city || "Rawalpindi",
                area: area || "Area",
                location_type: location_type || "Business",
                title: title || area || "Business Location"
            }
        });
    } catch (err) {
        console.error("Save provider location error:", err);
        return res.status(500).json({ success: false, message: "Server error saving location." });
    }
});


// ============================================================
// 4. ADD NEW PROVIDER SERVICE
// ============================================================

/**
 * @swagger
 * /api/provider/service:
 *   post:
 *     summary: Add a new service for a provider
 *     tags:
 *       - Provider
 *     requestBody:
 *       required: true
 *       content:
 *         application/json:
 *           schema:
 *             type: object
 *             required:
 *               - user_id
 *               - subservice_id
 *               - service_radius_km
 *               - unit_price
 *               - day_shifts
 *             properties:
 *               user_id:
 *                 type: integer
 *                 example: 5
 *               subservice_id:
 *                 type: integer
 *                 example: 1004
 *               service_radius_km:
 *                 type: integer
 *                 example: 5
 *               unit_price:
 *                 type: number
 *                 example: 250
 *               day_shifts:
 *                 type: array
 *                 items:
 *                   type: object
 *                   properties:
 *                     day_title:
 *                       type: string
 *                       example: Monday
 *                     shift_id:
 *                       type: integer
 *                       example: 1
 *     responses:
 *       201:
 *         description: Service added successfully
 *       400:
 *         description: Invalid data
 *       500:
 *         description: Server error
 */
router.post("/service", async (req, res) => {

    const transaction = new sql.Transaction(await poolPromise);

    try {

        const {
            user_id,
            subservice_id,
            service_radius_km,
            unit_price,
            day_shifts,
            reactivate_if_exists
        } = req.body;

        if (
            !user_id ||
            !subservice_id ||
            service_radius_km === undefined ||
            unit_price === undefined ||
            !Array.isArray(day_shifts)
        ) {
            return res.status(400).json({
                success: false,
                message: "Required service data is missing"
            });
        }

        const parsedRadius = parseInt(service_radius_km, 10);
        const parsedPrice = parseFloat(unit_price);

        if (isNaN(parsedRadius) || parsedRadius <= 0) {
            return res.status(400).json({
                success: false,
                message: "Service radius must be a positive number greater than zero"
            });
        }

        if (isNaN(parsedPrice) || parsedPrice <= 0) {
            return res.status(400).json({
                success: false,
                message: "Unit price must be a positive number greater than zero"
            });
        }

        if (day_shifts.length === 0) {
            return res.status(400).json({
                success: false,
                message: "At least one available day and shift must be selected"
            });
        }

        const pool = await poolPromise;

        await transaction.begin();

        // ----------------------------------------------------
        // Check provider
        // ----------------------------------------------------

        const userResult = await transaction.request()
            .input("user_id", sql.Int, user_id)
            .query(`
                SELECT role, service_name
                FROM Users
                WHERE user_id = @user_id
            `);

        if (userResult.recordset.length === 0) {
            await transaction.rollback();

            return res.status(400).json({
                success: false,
                message: "Provider not found"
            });
        }

        const user = userResult.recordset[0];

        if (user.role !== "PROVIDER") {
            await transaction.rollback();

            return res.status(400).json({
                success: false,
                message: "User is not a provider"
            });
        }

        // ----------------------------------------------------
        // Check subservice
        // ----------------------------------------------------

        const subserviceResult = await transaction.request()
            .input("subservice_id", sql.Int, subservice_id)
            .query(`
                SELECT id, name, service_name
                FROM SubService
                WHERE id = @subservice_id
            `);

        if (subserviceResult.recordset.length === 0) {
            await transaction.rollback();

            return res.status(400).json({
                success: false,
                message: "Invalid subservice"
            });
        }

        const selectedSubservice = subserviceResult.recordset[0];
        const userCanonicalService = normalizeServiceName(user.service_name);

        if (userCanonicalService) {
            if (userCanonicalService !== selectedSubservice.service_name) {
                await transaction.rollback();

                return res.status(400).json({
                    success: false,
                    message: `Subservice '${selectedSubservice.name}' does not belong to provider's service category (${userCanonicalService})`
                });
            }
        } else {
            // Provider had no service_name set yet, assign subservice's parent category
            await transaction.request()
                .input("service_name", sql.NVarChar(100), selectedSubservice.service_name)
                .input("user_id", sql.Int, user_id)
                .query(`
                    UPDATE Users
                    SET service_name = @service_name
                    WHERE user_id = @user_id
                `);
        }

        // ----------------------------------------------------
        // Validate & normalize day_shifts against provider's ProviderShift rows
        // ----------------------------------------------------
        const { error: shiftError, resolved: normalizedDayShifts } =
            await resolveProviderDayShifts(transaction, user_id, day_shifts);

        if (shiftError) {
            await transaction.rollback();
            return res.status(400).json({
                success: false,
                message: shiftError
            });
        }

        // ----------------------------------------------------
        // Check for existing ACTIVE offering for this provider & subservice
        // ----------------------------------------------------
        const existingActiveResult = await transaction.request()
            .input("user_id", sql.Int, user_id)
            .input("subservice_id", sql.Int, subservice_id)
            .query(`
                SELECT provider_id
                FROM ServiceProviders
                WHERE user_id = @user_id
                  AND subservice_id = @subservice_id
                  AND is_active = 1
            `);

        if (existingActiveResult.recordset.length > 0) {
            await transaction.rollback();
            return res.status(409).json({
                success: false,
                conflict_type: "ALREADY_ACTIVE",
                existing_provider_id: existingActiveResult.recordset[0].provider_id,
                message: "You already have an active offering for this service. Please edit your existing offering instead."
            });
        }

        // ----------------------------------------------------
        // Check for existing INACTIVE offering for this provider & subservice
        // ----------------------------------------------------
        const existingInactiveResult = await transaction.request()
            .input("user_id", sql.Int, user_id)
            .input("subservice_id", sql.Int, subservice_id)
            .query(`
                SELECT TOP 1 sp.provider_id
                FROM ServiceProviders sp
                WHERE sp.user_id = @user_id
                  AND sp.subservice_id = @subservice_id
                  AND sp.is_active = 0
                ORDER BY
                    CASE WHEN EXISTS (SELECT 1 FROM ServiceProviderDetail spd WHERE spd.provider_id = sp.provider_id) THEN 0 ELSE 1 END,
                    sp.provider_id DESC
            `);

        if (existingInactiveResult.recordset.length > 0) {
            const existingInactiveId = existingInactiveResult.recordset[0].provider_id;

            if (reactivate_if_exists === true) {
                // Reactivate and update the existing offering record without creating a duplicate row
                await transaction.request()
                    .input("provider_id", sql.Int, existingInactiveId)
                    .input("service_radius_km", sql.Int, parsedRadius)
                    .input("unit_price", sql.Decimal(10, 2), parsedPrice)
                    .query(`
                        UPDATE ServiceProviders
                        SET
                            is_active = 1,
                            service_radius_km = @service_radius_km,
                            unit_price = @unit_price
                        WHERE provider_id = @provider_id
                    `);

                await transaction.request()
                    .input("provider_id", sql.Int, existingInactiveId)
                    .query(`DELETE FROM ServiceProviderDetail WHERE provider_id = @provider_id`);

                for (const item of normalizedDayShifts) {
                    await transaction.request()
                        .input("provider_id", sql.Int, existingInactiveId)
                        .input("day_title", sql.NVarChar(50), item.day_title)
                        .input("shift_id", sql.Int, item.shift_id)
                        .query(`
                            INSERT INTO ServiceProviderDetail (provider_id, day_title, shift_id)
                            VALUES (@provider_id, @day_title, @shift_id)
                        `);
                }

                await transaction.commit();

                return res.status(200).json({
                    success: true,
                    message: "Existing inactive service offering reactivated and updated successfully",
                    provider_id: existingInactiveId,
                    reactivated: true,
                    service_radius_km: parsedRadius,
                    unit_price: parsedPrice,
                    day_shifts: normalizedDayShifts
                });
            } else {
                await transaction.rollback();
                return res.status(409).json({
                    success: false,
                    conflict_type: "INACTIVE_EXISTS",
                    existing_provider_id: existingInactiveId,
                    message: "This service was previously offered and is currently inactive. You can reactivate it instead of creating a duplicate."
                });
            }
        }

        // ----------------------------------------------------
        // Insert new ServiceProviders offering
        // ----------------------------------------------------

        const providerResult = await transaction.request()
            .input("subservice_id", sql.Int, subservice_id)
            .input("service_radius_km", sql.Int, parsedRadius)
            .input("unit_price", sql.Decimal(10, 2), parsedPrice)
            .input("user_id", sql.Int, user_id)
            .query(`
                INSERT INTO ServiceProviders
                (
                    subservice_id,
                    service_radius_km,
                    unit_price,
                    user_id,
                    is_active
                )
                OUTPUT INSERTED.provider_id
                VALUES
                (
                    @subservice_id,
                    @service_radius_km,
                    @unit_price,
                    @user_id,
                    1
                )
            `);

        const providerId = providerResult.recordset[0].provider_id;

        // ----------------------------------------------------
        // Insert ServiceProviderDetail and verify persisted count
        // ----------------------------------------------------

        for (const item of normalizedDayShifts) {

            await transaction.request()
                .input("provider_id", sql.Int, providerId)
                .input("day_title", sql.NVarChar(50), item.day_title)
                .input("shift_id", sql.Int, item.shift_id)
                .query(`
                    INSERT INTO ServiceProviderDetail
                    (
                        provider_id,
                        day_title,
                        shift_id
                    )
                    VALUES
                    (
                        @provider_id,
                        @day_title,
                        @shift_id
                    )
                `);
        }

        const verifyDetailRes = await transaction.request()
            .input("provider_id", sql.Int, providerId)
            .query(`SELECT COUNT(*) AS cnt FROM ServiceProviderDetail WHERE provider_id = @provider_id`);
        if ((verifyDetailRes.recordset[0].cnt || 0) !== normalizedDayShifts.length) {
            throw new Error("Failed to persist complete availability schedule.");
        }

        await transaction.commit();

        res.status(201).json({
            success: true,
            message: "Service added successfully",
            provider_id: providerId,
            service_radius_km: parsedRadius,
            unit_price: parsedPrice,
            day_shifts: normalizedDayShifts
        });

    } catch (error) {

        try {
            await transaction.rollback();
        } catch (rollbackError) {
            console.error("Rollback error:", rollbackError);
        }

        // Handle unique constraint / index violation in case of concurrent requests
        if (error.number === 2601 || error.number === 2627) {
            return res.status(409).json({
                success: false,
                conflict_type: "ALREADY_ACTIVE",
                message: "You already have an active offering for this service. Please edit your existing offering."
            });
        }

        console.error("Add provider service error:", error);

        res.status(500).json({
            success: false,
            message: "Server error"
        });
    }
});


// ============================================================
// 5. UPDATE PROVIDER SERVICE
// ============================================================

/**
 * @swagger
 * /api/provider/service/{provider_id}:
 *   put:
 *     summary: Update an existing provider service
 *     tags:
 *       - Provider
 *     parameters:
 *       - in: path
 *         name: provider_id
 *         required: true
 *         schema:
 *           type: integer
 *     requestBody:
 *       required: true
 *       content:
 *         application/json:
 *           schema:
 *             type: object
 *             required:
 *               - user_id
 *               - subservice_id
 *               - service_radius_km
 *               - unit_price
 *               - day_shifts
 *             properties:
 *               user_id:
 *                 type: integer
 *                 example: 5
 *               subservice_id:
 *                 type: integer
 *                 example: 1004
 *               service_radius_km:
 *                 type: integer
 *                 example: 5
 *               unit_price:
 *                 type: number
 *                 example: 250
 *               day_shifts:
 *                 type: array
 *                 items:
 *                   type: object
 *                   properties:
 *                     day_title:
 *                       type: string
 *                       example: Monday
 *                     shift_id:
 *                       type: integer
 *                       example: 1
 *     responses:
 *       200:
 *         description: Service updated successfully
 *       404:
 *         description: Provider service not found
 *       500:
 *         description: Server error
 */
router.put("/service/:provider_id", async (req, res) => {

    const transaction = new sql.Transaction(await poolPromise);

    try {

        const providerId = parseInt(req.params.provider_id);

        const {
            user_id,
            subservice_id,
            service_radius_km,
            unit_price,
            day_shifts
        } = req.body;

        if (
            !user_id ||
            !subservice_id ||
            service_radius_km === undefined ||
            unit_price === undefined ||
            !Array.isArray(day_shifts)
        ) {
            return res.status(400).json({
                success: false,
                message: "Required service data is missing"
            });
        }

        const parsedRadius = parseInt(service_radius_km, 10);
        const parsedPrice = parseFloat(unit_price);

        if (isNaN(parsedRadius) || parsedRadius <= 0) {
            return res.status(400).json({
                success: false,
                message: "Service radius must be a positive number greater than zero"
            });
        }

        if (isNaN(parsedPrice) || parsedPrice <= 0) {
            return res.status(400).json({
                success: false,
                message: "Unit price must be a positive number greater than zero"
            });
        }

        if (day_shifts.length === 0) {
            return res.status(400).json({
                success: false,
                message: "At least one available day and shift must be selected"
            });
        }

        await transaction.begin();

        // ----------------------------------------------------
        // Check existing provider service offering
        // ----------------------------------------------------

        const existingResult = await transaction.request()
            .input("provider_id", sql.Int, providerId)
            .query(`
                SELECT provider_id, user_id, subservice_id, is_active
                FROM ServiceProviders
                WHERE provider_id = @provider_id
            `);

        if (existingResult.recordset.length === 0) {
            await transaction.rollback();
            return res.status(404).json({
                success: false,
                message: "Provider service not found"
            });
        }

        const existingOffering = existingResult.recordset[0];

        // Ownership check: unauthorized providers cannot modify another provider's offering
        const callerUserId = parseInt(req.headers["x-user-id"] || req.headers["user-id"] || user_id, 10);
        if (existingOffering.user_id !== callerUserId && existingOffering.user_id !== user_id) {
            await transaction.rollback();
            return res.status(403).json({
                success: false,
                message: "Unauthorized: You do not have permission to modify another provider's offering"
            });
        }

        // ----------------------------------------------------
        // Check duplicate conflict if changing subservice or active status
        // ----------------------------------------------------
        if (subservice_id !== existingOffering.subservice_id) {
            const conflictResult = await transaction.request()
                .input("user_id", sql.Int, user_id)
                .input("subservice_id", sql.Int, subservice_id)
                .input("provider_id", sql.Int, providerId)
                .query(`
                    SELECT provider_id
                    FROM ServiceProviders
                    WHERE user_id = @user_id
                      AND subservice_id = @subservice_id
                      AND provider_id != @provider_id
                      AND is_active = 1
                `);

            if (conflictResult.recordset.length > 0) {
                await transaction.rollback();
                return res.status(409).json({
                    success: false,
                    conflict_type: "ALREADY_ACTIVE",
                    existing_provider_id: conflictResult.recordset[0].provider_id,
                    message: "You already have another active offering for this service."
                });
            }
        }

        // ----------------------------------------------------
        // Get main service
        // ----------------------------------------------------

        const userResult = await transaction.request()
            .input("user_id", sql.Int, user_id)
            .query(`
                SELECT role, service_name
                FROM Users
                WHERE user_id = @user_id
            `);

        if (userResult.recordset.length === 0) {

            await transaction.rollback();

            return res.status(400).json({
                success: false,
                message: "Provider not found"
            });
        }

        const user = userResult.recordset[0];

        if (user.role !== "PROVIDER") {

            await transaction.rollback();

            return res.status(400).json({
                success: false,
                message: "User is not a provider"
            });
        }

        // ----------------------------------------------------
        // Check subservice
        // ----------------------------------------------------

        const subserviceResult = await transaction.request()
            .input("subservice_id", sql.Int, subservice_id)
            .query(`
                SELECT id, name, service_name
                FROM SubService
                WHERE id = @subservice_id
            `);

        if (subserviceResult.recordset.length === 0) {
            await transaction.rollback();

            return res.status(400).json({
                success: false,
                message: "Invalid subservice"
            });
        }

        const selectedSubservice = subserviceResult.recordset[0];
        const userCanonicalService = normalizeServiceName(user.service_name);

        if (userCanonicalService) {
            if (userCanonicalService !== selectedSubservice.service_name) {
                await transaction.rollback();

                return res.status(400).json({
                    success: false,
                    message: `Subservice '${selectedSubservice.name}' does not belong to provider's service category (${userCanonicalService})`
                });
            }
        } else {
            await transaction.request()
                .input("service_name", sql.NVarChar(100), selectedSubservice.service_name)
                .input("user_id", sql.Int, user_id)
                .query(`
                    UPDATE Users
                    SET service_name = @service_name
                    WHERE user_id = @user_id
                `);
        }

        // ----------------------------------------------------
        // Validate & normalize day_shifts
        // ----------------------------------------------------
        const { error: shiftError, resolved: normalizedDayShifts } =
            await resolveProviderDayShifts(transaction, existingOffering.user_id, day_shifts);

        if (shiftError) {
            await transaction.rollback();
            return res.status(400).json({
                success: false,
                message: shiftError
            });
        }

        // ----------------------------------------------------
        // Update ServiceProviders (updates existing record ID without creating duplicate)
        // ----------------------------------------------------

        await transaction.request()
            .input("provider_id", sql.Int, providerId)
            .input("subservice_id", sql.Int, subservice_id)
            .input("service_radius_km", sql.Int, parsedRadius)
            .input("unit_price", sql.Decimal(10, 2), parsedPrice)
            .query(`
                UPDATE ServiceProviders
                SET
                    subservice_id = @subservice_id,
                    service_radius_km = @service_radius_km,
                    unit_price = @unit_price
                WHERE provider_id = @provider_id
            `);

        // ----------------------------------------------------
        // Remove old days/shifts
        // ----------------------------------------------------

        await transaction.request()
            .input("provider_id", sql.Int, providerId)
            .query(`
                DELETE FROM ServiceProviderDetail
                WHERE provider_id = @provider_id
            `);

        // ----------------------------------------------------
        // Insert deduplicated normalized days/shifts
        // ----------------------------------------------------

        for (const item of normalizedDayShifts) {

            await transaction.request()
                .input("provider_id", sql.Int, providerId)
                .input("day_title", sql.NVarChar(50), item.day_title)
                .input("shift_id", sql.Int, item.shift_id)
                .query(`
                    INSERT INTO ServiceProviderDetail
                    (
                        provider_id,
                        day_title,
                        shift_id
                    )
                    VALUES
                    (
                        @provider_id,
                        @day_title,
                        @shift_id
                    )
                `);
        }

        await transaction.commit();

        res.json({
            success: true,
            message: "Service updated successfully",
            provider_id: providerId,
            service_radius_km: parsedRadius,
            unit_price: parsedPrice,
            day_shifts: normalizedDayShifts
        });

    } catch (error) {

        try {
            await transaction.rollback();
        } catch (rollbackError) {
            console.error("Rollback error:", rollbackError);
        }

        if (error.number === 2601 || error.number === 2627) {
            return res.status(409).json({
                success: false,
                conflict_type: "ALREADY_ACTIVE",
                message: "An active offering for this service already exists."
            });
        }

        console.error("Update provider service error:", error);

        res.status(500).json({
            success: false,
            message: "Server error"
        });
    }
});


// ============================================================
// 5.1 DEACTIVATE PROVIDER SERVICE
// ============================================================

/**
 * @swagger
 * /api/provider/service/{provider_id}/deactivate:
 *   patch:
 *     summary: Deactivate an offering
 *     tags:
 *       - Provider
 *     parameters:
 *       - in: path
 *         name: provider_id
 *         required: true
 *         schema:
 *           type: integer
 */
const deactivateHandler = async (req, res) => {
    const providerId = parseInt(req.params.provider_id, 10);
    if (isNaN(providerId) || providerId <= 0) {
        return res.status(400).json({
            success: false,
            message: "Invalid provider_id"
        });
    }

    const rawUserId =
        req.headers["x-user-id"] ||
        req.headers["user-id"] ||
        req.body.user_id ||
        req.query.user_id;
    const callerUserId = rawUserId ? parseInt(rawUserId, 10) : null;

    const pool = await poolPromise;
    const transaction = new sql.Transaction(pool);

    try {
        await transaction.begin();

        const offeringResult = await new sql.Request(transaction)
            .input("provider_id", sql.Int, providerId)
            .query(`
                SELECT
                    sp.provider_id,
                    sp.user_id,
                    sp.subservice_id,
                    sp.is_active,
                    s.name AS subservice_name,
                    s.service_name AS parent_service_name
                FROM ServiceProviders sp WITH (UPDLOCK, HOLDLOCK)
                LEFT JOIN SubService s ON sp.subservice_id = s.Id
                WHERE sp.provider_id = @provider_id
            `);

        if (offeringResult.recordset.length === 0) {
            await transaction.rollback();
            return res.status(404).json({
                success: false,
                message: "Provider service not found"
            });
        }

        const offering = offeringResult.recordset[0];

        // Authorization check: must own this offering
        if (callerUserId && offering.user_id !== callerUserId) {
            await transaction.rollback();
            return res.status(403).json({
                success: false,
                message: "Unauthorized: You do not have permission to modify another provider's offering"
            });
        }

        await new sql.Request(transaction)
            .input("provider_id", sql.Int, providerId)
            .query(`
                UPDATE ServiceProviders
                SET is_active = 0
                WHERE provider_id = @provider_id
            `);

        const commitmentResult = await new sql.Request(transaction)
            .input("provider_id", sql.Int, providerId)
            .input("owner_user_id", sql.Int, offering.user_id)
            .input("subservice_id", sql.Int, offering.subservice_id)
            .query(`
                SELECT
                    request_id,
                    resident_id,
                    provider_id,
                    sub_service_id,
                    status,
                    selected_days
                FROM ServiceRequests WITH (UPDLOCK, HOLDLOCK)
                WHERE (
                    provider_id = @provider_id
                    OR (provider_id = @owner_user_id AND sub_service_id = @subservice_id)
                )
                  AND status IN ('Accepted', 'In Progress', 'Pending')
            `);

        const commitments = commitmentResult.recordset || [];
        const todayStr = getAppTodayDateString();
        const nowIso = new Date().toISOString();
        const serviceDisplayName = offering.subservice_name || offering.parent_service_name || "Service";

        let terminatedCount = 0;
        const residentNotificationTargets = new Map();

        for (const sr of commitments) {
            const lc = getLifecycleInfo(sr.selected_days);
            if (lc.is_ended) {
                continue;
            }

            let parsed = {};
            if (sr.selected_days) {
                const rawStr = sr.selected_days.toString().trim();
                if (rawStr.startsWith("{") || rawStr.startsWith("[")) {
                    try {
                        const tmp = JSON.parse(rawStr);
                        parsed = Array.isArray(tmp) ? { days: tmp } : (tmp && typeof tmp === "object" ? tmp : {});
                    } catch (_) {
                        parsed = {};
                    }
                } else if (rawStr.length > 0) {
                    const dayTitles = rawStr.split(",").map((s) => s.trim()).filter(Boolean);
                    parsed = {
                        days: dayTitles.map((dayTitle) => ({
                            day_title: dayTitle,
                            shifts: [{ title: "Morning" }]
                        }))
                    };
                }
            }

            const existingLc = (parsed.subscription_lifecycle && typeof parsed.subscription_lifecycle === "object")
                ? parsed.subscription_lifecycle
                : {};

            parsed.subscription_lifecycle = {
                ...existingLc,
                state: "Ended",
                ended_from_date: todayStr,
                reason: "Service discontinued by provider",
                initiator_user_id: offering.user_id,
                initiator_role: "PROVIDER",
                status: "Approved",
                terminated_by_deactivation: true,
                ended_at: nowIso
            };

            const isPending = (sr.status || "").toString().trim().toLowerCase() === "pending";
            if (isPending) {
                await new sql.Request(transaction)
                    .input("request_id", sql.Int, sr.request_id)
                    .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
                    .query(`
                        UPDATE ServiceRequests
                        SET status = 'Rejected',
                            selected_days = @selected_days
                        WHERE request_id = @request_id
                    `);
            } else {
                await new sql.Request(transaction)
                    .input("request_id", sql.Int, sr.request_id)
                    .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
                    .query(`
                        UPDATE ServiceRequests
                        SET selected_days = @selected_days
                        WHERE request_id = @request_id
                    `);
            }

            await new sql.Request(transaction)
                .input("request_id", sql.Int, sr.request_id)
                .query(`
                    IF OBJECT_ID('dbo.TemporaryServicePauses', 'U') IS NOT NULL
                    BEGIN
                        UPDATE TemporaryServicePauses
                        SET status = 'Cancelled',
                            updated_at = SYSDATETIME()
                        WHERE request_id = @request_id
                          AND status IN ('Active', 'Scheduled')
                    END
                `);

            terminatedCount++;
            if (sr.resident_id && !residentNotificationTargets.has(sr.resident_id)) {
                residentNotificationTargets.set(sr.resident_id, sr.request_id);
            }
        }

        let notifiedCount = 0;
        const notifTitle = `Service Discontinued: ${serviceDisplayName}`.substring(0, 100);
        const notifMessage = "Your provider has discontinued this service. Future deliveries for this service have been stopped.";

        for (const [residentId, repRequestId] of residentNotificationTargets.entries()) {
            const insertRes = await new sql.Request(transaction)
                .input("user_id", sql.Int, residentId)
                .input("request_id", sql.Int, repRequestId)
                .input("notification_type", sql.NVarChar(30), "TerminationApproved")
                .input("title", sql.NVarChar(100), notifTitle)
                .input("message", sql.NVarChar(500), notifMessage)
                .input("service_date", sql.Date, todayStr)
                .input("sender_user_id", sql.Int, offering.user_id)
                .query(`
                    IF NOT EXISTS (
                        SELECT 1
                        FROM Notifications
                        WHERE user_id = @user_id
                          AND request_id = @request_id
                          AND notification_type = @notification_type
                          AND message = @message
                    )
                    BEGIN
                        INSERT INTO Notifications (
                            user_id, request_id, notification_type, title, message,
                            is_read, created_at, service_date, sender_user_id
                        )
                        VALUES (
                            @user_id, @request_id, @notification_type, @title, @message,
                            0, SYSDATETIME(), @service_date, @sender_user_id
                        );
                        SELECT 1 AS inserted;
                    END
                    ELSE
                    BEGIN
                        SELECT 0 AS inserted;
                    END
                `);

            if (insertRes.recordset[0] && insertRes.recordset[0].inserted === 1) {
                notifiedCount++;
            }
        }

        await transaction.commit();

        return res.status(200).json({
            success: true,
            message: "Service offering deactivated successfully.",
            provider_id: providerId,
            is_active: false,
            active_commitments: commitments.length,
            terminated_subscriptions: terminatedCount,
            notified_residents: notifiedCount,
            note: terminatedCount > 0
                ? `${terminatedCount} active or pending subscription(s) were ended, future deliveries stopped, and ${notifiedCount} resident(s) notified.`
                : null
        });

    } catch (error) {
        try {
            await transaction.rollback();
        } catch (_) { }
        console.error("Deactivate provider service error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error"
        });
    }
};

router.patch("/service/:provider_id/deactivate", deactivateHandler);
router.put("/service/:provider_id/deactivate", deactivateHandler);

// ============================================================
// 5.2 REACTIVATE PROVIDER SERVICE
// ============================================================

/**
 * @swagger
 * /api/provider/service/{provider_id}/reactivate:
 *   patch:
 *     summary: Reactivate an offering
 *     tags:
 *       - Provider
 *     parameters:
 *       - in: path
 *         name: provider_id
 *         required: true
 *         schema:
 *           type: integer
 */
const reactivateHandler = async (req, res) => {
    try {
        const providerId = parseInt(req.params.provider_id);
        const rawUserId =
            req.headers["x-user-id"] ||
            req.headers["user-id"] ||
            req.body.user_id ||
            req.query.user_id;
        const callerUserId = rawUserId ? parseInt(rawUserId, 10) : null;

        const pool = await poolPromise;

        const offeringResult = await pool.request()
            .input("provider_id", sql.Int, providerId)
            .query(`
                SELECT provider_id, user_id, subservice_id, is_active
                FROM ServiceProviders
                WHERE provider_id = @provider_id
            `);

        if (offeringResult.recordset.length === 0) {
            return res.status(404).json({
                success: false,
                message: "Provider service not found"
            });
        }

        const offering = offeringResult.recordset[0];

        // Authorization check
        if (callerUserId && offering.user_id !== callerUserId) {
            return res.status(403).json({
                success: false,
                message: "Unauthorized: You do not have permission to modify another provider's offering"
            });
        }

        // Conflict check: does the provider already have another active offering for this subservice?
        const conflictResult = await pool.request()
            .input("user_id", sql.Int, offering.user_id)
            .input("subservice_id", sql.Int, offering.subservice_id)
            .input("provider_id", sql.Int, providerId)
            .query(`
                SELECT provider_id
                FROM ServiceProviders
                WHERE user_id = @user_id
                  AND subservice_id = @subservice_id
                  AND is_active = 1
                  AND provider_id != @provider_id
            `);

        if (conflictResult.recordset.length > 0) {
            return res.status(409).json({
                success: false,
                conflict_type: "ALREADY_ACTIVE",
                message: "Cannot reactivate: You already have another active offering for this service. Please edit or deactivate that offering first.",
                existing_provider_id: conflictResult.recordset[0].provider_id
            });
        }

        // Optional body updates (e.g. price, radius, shifts) upon reactivation
        const { service_radius_km, unit_price, day_shifts } = req.body || {};

        if (service_radius_km !== undefined || unit_price !== undefined || Array.isArray(day_shifts)) {
            const transaction = new sql.Transaction(pool);
            await transaction.begin();

            try {
                const reqUpdate = transaction.request()
                    .input("provider_id", sql.Int, providerId);

                const updateClauses = ["is_active = 1"];
                if (service_radius_km !== undefined) {
                    const parsedRadius = parseInt(service_radius_km, 10);
                    if (!isNaN(parsedRadius) && parsedRadius > 0) {
                        reqUpdate.input("service_radius_km", sql.Int, parsedRadius);
                        updateClauses.push("service_radius_km = @service_radius_km");
                    }
                }
                if (unit_price !== undefined) {
                    const parsedPrice = parseFloat(unit_price);
                    if (!isNaN(parsedPrice) && parsedPrice > 0) {
                        reqUpdate.input("unit_price", sql.Decimal(10, 2), parsedPrice);
                        updateClauses.push("unit_price = @unit_price");
                    }
                }

                await reqUpdate.query(`
                    UPDATE ServiceProviders
                    SET ${updateClauses.join(", ")}
                    WHERE provider_id = @provider_id
                `);

                if (Array.isArray(day_shifts) && day_shifts.length > 0) {
                    const { error: shiftError, resolved: normalizedDayShifts } =
                        await resolveProviderDayShifts(transaction, offering.user_id, day_shifts);
                    if (shiftError) {
                        await transaction.rollback();
                        return res.status(400).json({
                            success: false,
                            message: shiftError
                        });
                    }

                    await transaction.request()
                        .input("provider_id", sql.Int, providerId)
                        .query(`DELETE FROM ServiceProviderDetail WHERE provider_id = @provider_id`);

                    for (const item of normalizedDayShifts) {
                        await transaction.request()
                            .input("provider_id", sql.Int, providerId)
                            .input("day_title", sql.NVarChar(50), item.day_title)
                            .input("shift_id", sql.Int, item.shift_id)
                            .query(`
                                INSERT INTO ServiceProviderDetail (provider_id, day_title, shift_id)
                                VALUES (@provider_id, @day_title, @shift_id)
                            `);
                    }
                }

                await transaction.commit();

            } catch (txErr) {
                await transaction.rollback();
                throw txErr;
            }
        } else {
            await pool.request()
                .input("provider_id", sql.Int, providerId)
                .query(`
                    UPDATE ServiceProviders
                    SET is_active = 1
                    WHERE provider_id = @provider_id
                `);
        }

        // Return restored availability schedule alongside reactivation confirmation
        const restoredRes = await pool.request()
            .input("provider_id", sql.Int, providerId)
            .query(`
                SELECT
                    spd.day_title,
                    spd.shift_id,
                    ps.title AS shift_title,
                    CONVERT(varchar(5), ps.from_time, 108) AS from_time,
                    CONVERT(varchar(5), ps.to_time, 108) AS to_time
                FROM ServiceProviderDetail spd
                INNER JOIN ServiceProviders sp ON spd.provider_id = sp.provider_id
                LEFT JOIN ProviderShift ps ON spd.shift_id = ps.shift_id AND ps.provider_id = sp.user_id
                WHERE spd.provider_id = @provider_id
                ORDER BY spd.day_title, spd.shift_id
            `);

        const restoredDayShifts = {};
        const restoredShiftLabels = {};
        const restoredSchedule = [];
        for (const r of restoredRes.recordset) {
            const normDay = normalizeDayTitle(r.day_title);
            if (r.shift_id && r.shift_title) {
                restoredShiftLabels[r.shift_id] = canonicalShiftTitle(r.shift_title);
            }
            if (normDay && r.shift_id) {
                if (!restoredDayShifts[normDay]) restoredDayShifts[normDay] = [];
                if (!restoredDayShifts[normDay].includes(r.shift_id)) {
                    restoredDayShifts[normDay].push(r.shift_id);
                    restoredSchedule.push({
                        day_title: normDay,
                        shift_id: r.shift_id,
                        shift_title: r.shift_title ? canonicalShiftTitle(r.shift_title) : `Shift ${r.shift_id}`,
                        from_time: r.from_time || null,
                        to_time: r.to_time || null
                    });
                }
            }
        }

        return res.status(200).json({
            success: true,
            message: "Service offering reactivated successfully.",
            provider_id: providerId,
            is_active: true,
            day_shifts: restoredDayShifts,
            shift_labels: restoredShiftLabels,
            schedule: restoredSchedule
        });

    } catch (error) {
        if (error.number === 2601 || error.number === 2627) {
            return res.status(409).json({
                success: false,
                conflict_type: "ALREADY_ACTIVE",
                message: "Cannot reactivate: You already have another active offering for this service."
            });
        }
        console.error("Reactivate provider service error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error"
        });
    }
};

router.patch("/service/:provider_id/reactivate", reactivateHandler);
router.put("/service/:provider_id/reactivate", reactivateHandler);

// Combined status change endpoint
router.patch("/service/:provider_id/status", async (req, res) => {
    const { is_active, status } = req.body || {};
    const shouldActivate = is_active === true || is_active === 1 || (typeof status === "string" && status.toLowerCase() === "active");
    if (shouldActivate) {
        return reactivateHandler(req, res);
    } else {
        return deactivateHandler(req, res);
    }
});


// ============================================================
// 6. GET MY SERVICES
// ============================================================

/**
 * @swagger
 * /api/provider/{user_id}:
 *   get:
 *     summary: Get all services saved by a provider
 *     tags:
 *       - Provider
 *     parameters:
 *       - in: path
 *         name: user_id
 *         required: true
 *         schema:
 *           type: integer
 *         description: Logged-in provider user ID
 *     responses:
 *       200:
 *         description: Provider services returned successfully
 *       500:
 *         description: Server error
 */

// ============================================================
// 15. GET PROVIDER'S SUBSCRIBED CUSTOMERS (RESIDENTS)
// ============================================================

/**
 * @swagger
 * /api/provider/customers/{provider_id}:
 *   get:
 *     summary: Get all residents who have subscribed to the authenticated provider's services
 *     tags:
 *       - Provider
 *     parameters:
 *       - in: path
 *         name: provider_id
 *         required: true
 *         schema:
 *           type: integer
 *         description: Provider user ID
 *     responses:
 *       200:
 *         description: Customers fetched successfully
 *       400:
 *         description: Invalid provider ID
 *       404:
 *         description: Provider not found
 *       500:
 *         description: Server error
 */
async function getProviderCustomersHandler(req, res) {
    try {
        const rawProviderId = req.params.provider_id || req.query.provider_id || req.headers["x-user-id"];
        const providerUserId = parseInt(rawProviderId, 10);

        if (!providerUserId || isNaN(providerUserId)) {
            return res.status(400).json({
                success: false,
                message: "A valid provider_id is required"
            });
        }

        const pool = await poolPromise;

        // Verify provider exists in Users table
        const userCheck = await pool.request()
            .input("user_id", sql.Int, providerUserId)
            .query("SELECT user_id, user_name, role FROM Users WHERE user_id = @user_id");

        if (userCheck.recordset.length === 0) {
            return res.status(404).json({
                success: false,
                message: "Provider not found"
            });
        }

        const user = userCheck.recordset[0];
        if (user.role !== "PROVIDER") {
            return res.status(403).json({
                success: false,
                message: "User is not a provider"
            });
        }

        // Fetch all subscribed customer requests for this provider
        // Exclude Cancelled or Rejected service requests
        const result = await pool.request()
            .input("provider_user_id", sql.Int, providerUserId)
            .query(`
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
                    sr.created_at,
                    sr.service_price,
                    sr.price_unit,

                    -- SubService details
                    s.name AS subservice_name,
                    s.service_name AS parent_service_name,
                    s.unit AS subservice_unit,

                    -- Resident User details
                    u_res.user_id AS resident_user_id,
                    u_res.user_name AS resident_name,
                    u_res.user_email AS resident_email,
                    u_res.contact_no AS resident_contact,
                    u_res.gender AS resident_gender,
                    u_res.user_image AS resident_image,

                    -- Resident Address details (latest address)
                    addr_res.address_id,
                    addr_res.title AS house_name,
                    addr_res.area AS resident_area,
                    addr_res.city AS resident_city,
                    addr_res.province AS resident_province,
                    addr_res.latitude AS resident_lat,
                    addr_res.longitude AS resident_lon,
                    addr_res.location_type,

                    -- Latest Subscription Termination Request details
                    term.termination_id AS term_id,
                    term.initiator_user_id AS term_initiator_user_id,
                    term.initiator_role AS term_initiator_role,
                    term.initiator_name AS term_initiator_name,
                    term.recipient_user_id AS term_recipient_user_id,
                    term.recipient_role AS term_recipient_role,
                    term.recipient_name AS term_recipient_name,
                    term.reason AS term_reason,
                    term.status AS term_status,
                    term.paused_from_date AS term_paused_from_date,
                    term.created_at AS term_created_at,
                    term.responded_at AS term_responded_at,
                    term.responded_by_user_id AS term_responded_by_user_id

                FROM ServiceRequests sr
                INNER JOIN ServiceProviders sp
                    ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
                LEFT JOIN SubService s
                    ON sr.sub_service_id = s.Id
                INNER JOIN Users u_res
                    ON sr.resident_id = u_res.user_id
                OUTER APPLY (
                    SELECT TOP 1 *
                    FROM Addresses
                    WHERE user_id = u_res.user_id
                    ORDER BY address_id DESC
                ) addr_res
                OUTER APPLY (
                    SELECT TOP 1
                        tr.termination_id,
                        tr.request_id,
                        tr.initiator_user_id,
                        tr.initiator_role,
                        u_init.user_name AS initiator_name,
                        tr.recipient_user_id,
                        tr.recipient_role,
                        u_rec.user_name AS recipient_name,
                        tr.reason,
                        tr.status,
                        tr.paused_from_date,
                        tr.created_at,
                        tr.responded_at,
                        tr.responded_by_user_id
                    FROM SubscriptionTerminationRequests tr
                    INNER JOIN Users u_init ON tr.initiator_user_id = u_init.user_id
                    INNER JOIN Users u_rec ON tr.recipient_user_id = u_rec.user_id
                    WHERE tr.request_id = sr.request_id
                    ORDER BY tr.created_at DESC, tr.termination_id DESC
                ) term
                WHERE (sp.user_id = @provider_user_id OR sr.provider_id = @provider_user_id)
                  AND UPPER(sr.status) NOT IN ('CANCELLED', 'REJECTED')
                ORDER BY u_res.user_name ASC, sr.created_at DESC
            `);

        const rows = result.recordset;
        const activePausesMap = await fetchActivePausesMapByRequestIds(pool, rows.map(r => r.request_id));
        const todayYmd = getAppTodayDateString();

        // Group services by resident_user_id so each resident appears as a single clean customer profile
        const customersMap = new Map();

        for (const row of rows) {
            const residentId = row.resident_user_id;

            if (!customersMap.has(residentId)) {
                // Build clean formatted address
                const addressParts = [];
                if (row.house_name && row.house_name.trim()) addressParts.push(row.house_name.trim());
                if (row.resident_area && row.resident_area.trim()) addressParts.push(row.resident_area.trim());
                if (row.resident_city && row.resident_city.trim()) addressParts.push(row.resident_city.trim());
                if (row.resident_province && row.resident_province.trim()) addressParts.push(row.resident_province.trim());

                const formattedAddress = addressParts.length > 0
                    ? addressParts.join(", ")
                    : "Address not available";

                customersMap.set(residentId, {
                    resident_id: residentId,
                    resident_name: row.resident_name || "Resident",
                    resident_email: row.resident_email || null,
                    resident_contact: row.resident_contact || null,
                    resident_gender: row.resident_gender || null,
                    resident_image: row.resident_image || null,
                    address: {
                        address_id: row.address_id || null,
                        house_name: row.house_name || null,
                        area: row.resident_area || null,
                        city: row.resident_city || null,
                        province: row.resident_province || null,
                        latitude: row.resident_lat != null ? parseFloat(row.resident_lat) : null,
                        longitude: row.resident_lon != null ? parseFloat(row.resident_lon) : null,
                        location_type: row.location_type || "Home",
                        formatted_address: formattedAddress
                    },
                    services: []
                });
            }

            // Parse selected_days / timing / request_kind / schedule / history if available
            let parsedDays = null;
            let requestKind = "Regular";
            let shiftTitle = null;
            const deliveryDays = [];
            let quantityStr = "";
            const visitHistory = [];

            if (row.selected_days) {
                try {
                    parsedDays = JSON.parse(row.selected_days);
                    if (parsedDays && typeof parsedDays === "object") {
                        if (parsedDays.request_kind) requestKind = parsedDays.request_kind;
                        const dayItems = Array.isArray(parsedDays)
                            ? parsedDays
                            : (Array.isArray(parsedDays.days) ? parsedDays.days : []);
                        for (const d of dayItems) {
                            if (typeof d === "string" && d.trim()) {
                                if (!deliveryDays.includes(d.trim())) deliveryDays.push(d.trim());
                            } else if (d && typeof d === "object") {
                                if (d.day_title && !deliveryDays.includes(d.day_title)) {
                                    deliveryDays.push(d.day_title);
                                }
                                if (d.quantity && !quantityStr) {
                                    quantityStr = `${d.quantity} ${row.subservice_unit || row.price_unit || ""}`.trim();
                                }
                                if (Array.isArray(d.shifts) && d.shifts.length > 0 && !shiftTitle) {
                                    const s = d.shifts[0];
                                    shiftTitle = typeof s === "object" ? s.title : s;
                                }
                            }
                        }
                        if (parsedDays.visit_statuses && typeof parsedDays.visit_statuses === "object") {
                            for (const [dateStr, vInfo] of Object.entries(parsedDays.visit_statuses)) {
                                if (vInfo && typeof vInfo === "object") {
                                    visitHistory.push({
                                        service_date: dateStr,
                                        status: vInfo.status || "Pending",
                                        reason: vInfo.reason || ""
                                    });
                                }
                            }
                            visitHistory.sort((a, b) => (b.service_date || "").localeCompare(a.service_date || ""));
                        }
                    }
                } catch (_) {
                    if (typeof row.selected_days === "string" && row.selected_days.trim()) {
                        for (const d of row.selected_days.split(",").map(x => x.trim()).filter(Boolean)) {
                            if (!deliveryDays.includes(d)) deliveryDays.push(d);
                        }
                    }
                    parsedDays = null;
                }
            }

            const latestTermRow = row.term_id
                ? {
                    termination_id: row.term_id,
                    request_id: row.request_id,
                    initiator_user_id: row.term_initiator_user_id,
                    initiator_role: row.term_initiator_role,
                    initiator_name: row.term_initiator_name,
                    recipient_user_id: row.term_recipient_user_id,
                    recipient_role: row.term_recipient_role,
                    recipient_name: row.term_recipient_name,
                    reason: row.term_reason,
                    status: row.term_status,
                    paused_from_date: row.term_paused_from_date,
                    created_at: row.term_created_at,
                    responded_at: row.term_responded_at,
                    responded_by_user_id: row.term_responded_by_user_id
                }
                : null;
            const lifecycle = getLifecycleInfo(row.selected_days, latestTermRow);
            const effectiveStatus = lifecycle.is_ended
                ? "Ended"
                : (lifecycle.is_paused ? "Paused" : row.status);

            const subName = row.subservice_name || "General Service";
            const parentName = row.parent_service_name || "";
            const displayService = parentName && parentName.toLowerCase() !== subName.toLowerCase()
                ? `${parentName} • ${subName}`
                : subName;

            let startDateFormatted = null;
            if (row.start_date) {
                try {
                    startDateFormatted = new Date(row.start_date).toISOString().split("T")[0];
                } catch (_) {
                    startDateFormatted = row.start_date.toString();
                }
            }

            const rowPauses = (activePausesMap.get(row.request_id) || []).map((p) => formatTemporaryPauseRow(p, todayYmd));
            const primaryTempPause = rowPauses.find((p) => p.is_paused_today) || rowPauses[0] || null;
            const isTempPausedToday = rowPauses.some((p) => p.is_paused_today);

            customersMap.get(residentId).services.push({
                request_id: row.request_id,
                resident_id: residentId,
                service_name: subName,
                parent_service: parentName,
                display_service: displayService,
                subservice_unit: row.subservice_unit || row.price_unit || "",
                status: effectiveStatus,
                raw_status: row.status,
                subscription_state: lifecycle.state,
                is_paused: lifecycle.is_paused,
                is_ended: lifecycle.is_ended,
                is_temporarily_paused_today: isTempPausedToday,
                active_temporary_pause: primaryTempPause,
                temporary_pauses: rowPauses,
                termination_request: formatTerminationRecord(latestTermRow),
                delivery_days: deliveryDays,
                quantity: quantityStr,
                visits: visitHistory,
                start_date: startDateFormatted,
                created_at: row.created_at,
                service_price: row.service_price != null ? parseFloat(row.service_price) : null,
                price_unit: row.price_unit || row.subservice_unit || null,
                request_kind: requestKind,
                shift: shiftTitle,
                from_time: row.from_time || null,
                to_time: row.to_time || null
            });
        }

        // Fetch Provider's latest live GPS location
        let provLoc = null;
        try {
            const provLocQuery = await pool.request()
                .input("provider_user_id", sql.Int, providerUserId)
                .query(`
                    SELECT latitude, longitude, accuracy, updated_at
                    FROM ProviderLiveLocation
                    WHERE provider_user_id = @provider_user_id
                `);
            if (provLocQuery.recordset.length > 0) {
                const r = provLocQuery.recordset[0];
                provLoc = {
                    latitude: parseFloat(r.latitude),
                    longitude: parseFloat(r.longitude),
                    accuracy: r.accuracy != null ? parseFloat(r.accuracy) : null,
                    updated_at: r.updated_at
                };
            }
        } catch (_) { }

        // Fetch ProviderGeofenceState for today's Pakistan business date
        const todayPakistanDate = getPakistanDateString();
        await ensureAttendanceSchema(pool);
        await processExpiredConfirmations(pool);

        // Fetch today's DeliveryAttendances for all requests belonging to this provider
        const todayAttMap = new Map();
        const custReqIds = [];
        for (const c of customersMap.values()) {
            for (const s of c.services) {
                if (s.request_id) custReqIds.push(s.request_id);
            }
        }
        if (custReqIds.length > 0) {
            await ensureRatingsSchema(pool);
            const attRes = await pool.request()
                .input("today_date", sql.Date, todayPakistanDate)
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
                    WHERE da.delivery_date = @today_date
                      AND da.request_id IN (${custReqIds.join(",")})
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
                todayAttMap.set(a.request_id, formattedAtt);
            }
        }
        for (const c of customersMap.values()) {
            for (const s of c.services) {
                const todayAtt = todayAttMap.get(s.request_id) || null;
                s.today_date = todayPakistanDate;
                s.today_attendance = todayAtt;
                s.today_attendance_status = todayAtt ? todayAtt.attendance_status : "Scheduled";
            }
        }

        const geofenceMap = new Map();
        try {
            const geofenceStatesQuery = await pool.request()
                .input("provider_user_id", sql.Int, providerUserId)
                .input("service_date", sql.Date, todayPakistanDate)
                .query(`
                    SELECT resident_user_id, request_id, is_inside, last_distance_meters, last_transition_time
                    FROM ProviderGeofenceState
                    WHERE provider_user_id = @provider_user_id
                      AND service_date = @service_date
                `);
            for (const gs of geofenceStatesQuery.recordset) {
                geofenceMap.set(gs.resident_user_id, gs);
            }
        } catch (_) { }

        // Attach geofence_status and distance_meters to each customer
        for (const customer of customersMap.values()) {
            const residentId = customer.resident_id;
            const custLat = customer.address?.latitude;
            const custLon = customer.address?.longitude;

            if (geofenceMap.has(residentId)) {
                const gs = geofenceMap.get(residentId);
                const isInside = gs.is_inside === 1 || gs.is_inside === true;
                customer.geofence_status = isInside ? "inside" : "outside";
                customer.distance_meters = gs.last_distance_meters != null
                    ? gs.last_distance_meters
                    : (provLoc && custLat != null && custLon != null
                        ? calculateDistanceMeters(provLoc.latitude, provLoc.longitude, custLat, custLon)
                        : null);
                customer.last_transition_time = gs.last_transition_time;
            } else if (provLoc && custLat != null && custLon != null) {
                const dist = calculateDistanceMeters(provLoc.latitude, provLoc.longitude, custLat, custLon);
                customer.distance_meters = dist;
                customer.geofence_status = (dist != null && dist <= NEAR_RADIUS_METERS) ? "inside" : "outside";
                customer.last_transition_time = null;
            } else {
                customer.distance_meters = null;
                customer.geofence_status = "unknown";
                customer.last_transition_time = null;
            }
        }

        const customers = Array.from(customersMap.values());
        const totalSubscriptions = rows.length;

        return res.status(200).json({
            success: true,
            provider_id: providerUserId,
            provider_location: provLoc,
            total_customers: customers.length,
            total_subscriptions: totalSubscriptions,
            customers: customers
        });

    } catch (error) {
        console.error("Get provider customers error:", error);
        return res.status(500).json({
            success: false,
            message: "Failed to fetch provider customers: " + error.message
        });
    }
}

router.get("/customers/:provider_id", getProviderCustomersHandler);
router.get("/customers", getProviderCustomersHandler);

// ============================================================
// PROVIDER CURRENT LOCATION & HISTORY (I AM HERE)
// Note: Must be registered before the generic /:user_id route
// ============================================================
router.post("/location-history", handleSaveProviderLocation);
router.post("/location-history/:user_id", handleSaveProviderLocation);
router.post("/current-location", handleSaveProviderLocation);
router.post("/current-location/:user_id", handleSaveProviderLocation);
router.post("/i-am-here", handleSaveProviderLocation);

// Automatic live background GPS updates & 200m geofencing
router.post("/live-location", handleProviderLiveLocationUpdate);
router.post("/live-location/:user_id", handleProviderLiveLocationUpdate);

router.get("/location-history", handleGetProviderLocationHistory);
router.get("/location-history/:user_id", handleGetProviderLocationHistory);
router.get("/current-location", handleGetProviderLocationHistory);
router.get("/current-location/:user_id", handleGetProviderLocationHistory);
router.get("/i-am-here", handleGetProviderLocationHistory);

router.get("/:user_id", async (req, res, next) => {

    try {

        const userId = parseInt(req.params.user_id, 10);
        if (isNaN(userId)) {
            return next ? next() : res.status(404).json({ success: false, message: "Invalid user ID" });
        }

        const pool = await poolPromise;

        const result = await pool.request()
            .input("user_id", sql.Int, userId)
            .query(`
                SELECT
                    sp.provider_id,
                    sp.user_id,
                    sp.subservice_id,
                    sp.service_radius_km,
                    sp.unit_price,
                    sp.is_active,

                    s.service_name,
                    s.name AS subservice_name,
                    s.unit,

                    spd.detail_id,
                    spd.day_title,
                    spd.shift_id,

                    ps.title AS shift_title,
                    CONVERT(varchar(5), ps.from_time, 108) AS from_time,
                    CONVERT(varchar(5), ps.to_time, 108) AS to_time,

                    (
                        SELECT COUNT(*)
                        FROM ServiceRequests sr
                        WHERE sr.provider_id = sp.provider_id
                          AND sr.status IN ('Accepted', 'Pending')
                    ) AS active_commitments_count

                FROM ServiceProviders sp

                INNER JOIN SubService s
                    ON sp.subservice_id = s.id

                LEFT JOIN ServiceProviderDetail spd
                    ON sp.provider_id = spd.provider_id

                LEFT JOIN ProviderShift ps
                    ON spd.shift_id = ps.shift_id
                    AND ps.provider_id = sp.user_id

                WHERE sp.user_id = @user_id

                ORDER BY
                    sp.is_active DESC,
                    sp.provider_id DESC,
                    spd.day_title,
                    spd.shift_id
            `);
        console.log(
            "API DATABASE RESULT:",
            JSON.stringify(result.recordset, null, 2)
        );
        // Group rows into structured service objects
        const serviceMap = {};
        for (const row of result.recordset) {
            const pid = row.provider_id;
            if (!serviceMap[pid]) {
                serviceMap[pid] = {
                    provider_id: pid,
                    user_id: row.user_id,
                    subservice_id: row.subservice_id,
                    subservice_name: row.subservice_name,
                    service_name: row.service_name,
                    unit: row.unit,
                    unit_price: row.unit_price,
                    service_radius_km: row.service_radius_km,
                    is_active: row.is_active === 1 || row.is_active === true,
                    active_commitments: row.active_commitments_count || 0,
                    day_shifts: {},
                    shift_labels: {},
                    schedule: []
                };
            }

            if (row.shift_id) {
                serviceMap[pid].shift_labels[row.shift_id] = row.shift_title
                    ? canonicalShiftTitle(row.shift_title)
                    : `Shift ${row.shift_id}`;
            }

            const normDay = normalizeDayTitle(row.day_title);
            if (normDay && row.shift_id) {
                if (!serviceMap[pid].day_shifts[normDay]) {
                    serviceMap[pid].day_shifts[normDay] = [];
                }
                if (!serviceMap[pid].day_shifts[normDay].includes(row.shift_id)) {
                    serviceMap[pid].day_shifts[normDay].push(row.shift_id);
                    serviceMap[pid].schedule.push({
                        day_title: normDay,
                        shift_id: row.shift_id,
                        shift_title: row.shift_title ? canonicalShiftTitle(row.shift_title) : `Shift ${row.shift_id}`,
                        from_time: row.from_time || null,
                        to_time: row.to_time || null
                    });
                }
            }
        }

        const allServices = Object.values(serviceMap);
        const activeServices = allServices.filter(s => s.is_active);
        const inactiveServices = allServices.filter(s => !s.is_active);

        const requestedStatus = (req.query.status || "").toLowerCase();
        const legacyRows = result.recordset;

        if (requestedStatus === "active") {
            const activeRows = legacyRows.filter(r => r.is_active === 1 || r.is_active === true);
            return res.json({
                success: true,
                services: activeRows,
                active_services: activeServices,
                inactive_services: [],
                total_active: activeServices.length,
                total_inactive: 0
            });
        } else if (requestedStatus === "inactive") {
            const inactiveRows = legacyRows.filter(r => r.is_active === 0 || r.is_active === false);
            return res.json({
                success: true,
                services: inactiveRows,
                active_services: [],
                inactive_services: inactiveServices,
                total_active: 0,
                total_inactive: inactiveServices.length
            });
        }

        // Default or status=all:
        // services contains active offerings for backwards compatibility
        const activeRows = legacyRows.filter(r => r.is_active === 1 || r.is_active === true);

        res.json({
            success: true,
            services: activeRows,
            active_services: activeServices,
            inactive_services: inactiveServices,
            total_active: activeServices.length,
            total_inactive: inactiveServices.length
        });

    } catch (error) {

        console.error("Get my services error:", error);

        res.status(500).json({
            success: false,
            message: "Server error"
        });
    }
});




// ============================================================
// PROVIDER "I AM HERE" MANUAL LOCATION & HISTORY
// ============================================================

function formatPakistanTime(date) {
    if (!date) return "";
    try {
        const d = new Date(date);
        return new Intl.DateTimeFormat("en-PK", {
            timeZone: "Asia/Karachi",
            year: "numeric",
            month: "short",
            day: "2-digit",
            hour: "2-digit",
            minute: "2-digit",
            second: "2-digit",
            hour12: true
        }).format(d);
    } catch (_) {
        return date.toString();
    }
}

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

function getPakistanDateString(date = new Date()) {
    return new Intl.DateTimeFormat('en-CA', {
        timeZone: 'Asia/Karachi',
        year: 'numeric',
        month: '2-digit',
        day: '2-digit'
    }).format(date);
}

function extractProviderAuthUserId(req) {
    if (req.headers["x-user-id"]) {
        const parsed = parseInt(req.headers["x-user-id"], 10);
        if (!isNaN(parsed)) return parsed;
    }
    if (req.headers["user-id"]) {
        const parsed = parseInt(req.headers["user-id"], 10);
        if (!isNaN(parsed)) return parsed;
    }
    if (req.user && (req.user.user_id || req.user.id)) {
        const parsed = parseInt(req.user.user_id || req.user.id, 10);
        if (!isNaN(parsed)) return parsed;
    }
    if (req.headers["authorization"]) {
        const auth = req.headers["authorization"].trim();
        const token = auth.startsWith("Bearer ") ? auth.substring(7).trim() : auth;
        const rawNum = parseInt(token, 10);
        if (!isNaN(rawNum) && token === rawNum.toString()) {
            return rawNum;
        }
        try {
            const parts = token.split(".");
            if (parts.length === 3) {
                const payload = JSON.parse(Buffer.from(parts[1], "base64").toString("utf8"));
                if (payload && (payload.user_id || payload.id || payload.sub)) {
                    const parsed = parseInt(payload.user_id || payload.id || payload.sub, 10);
                    if (!isNaN(parsed)) return parsed;
                }
            }
        } catch (_) { }
    }
    return null;
}

async function handleSaveProviderLocation(req, res) {
    try {
        const authUserId = extractProviderAuthUserId(req);
        const explicitUserId = req.params?.user_id
            ? parseInt(req.params.user_id, 10)
            : (req.body.provider_user_id ? parseInt(req.body.provider_user_id, 10) : null);

        // Security: Prevent saving on behalf of another user if auth header exists
        if (authUserId && explicitUserId && authUserId !== explicitUserId) {
            return res.status(403).json({
                success: false,
                message: "Forbidden: Cannot save location history for another provider."
            });
        }

        const effectiveUserId = authUserId || explicitUserId;
        if (!effectiveUserId || isNaN(effectiveUserId)) {
            return res.status(401).json({
                success: false,
                message: "Authentication required: Valid provider user ID must be provided."
            });
        }

        const { latitude, longitude } = req.body;
        const lat = parseFloat(latitude);
        const lon = parseFloat(longitude);

        if (isNaN(lat) || isNaN(lon) || lat < -90 || lat > 90 || lon < -180 || lon > 180) {
            return res.status(400).json({
                success: false,
                message: "Valid latitude (-90 to 90) and longitude (-180 to 180) are required."
            });
        }

        const pool = await poolPromise;

        // Verify provider role
        const userCheck = await pool.request()
            .input("user_id", sql.Int, effectiveUserId)
            .query(`
                SELECT user_id, user_name, role
                FROM Users
                WHERE user_id = @user_id
            `);

        if (userCheck.recordset.length === 0) {
            return res.status(404).json({
                success: false,
                message: "Provider not found."
            });
        }

        const user = userCheck.recordset[0];
        if (user.role !== "PROVIDER") {
            return res.status(403).json({
                success: false,
                message: "Forbidden: Only providers can save location history."
            });
        }

        // Insert new record into ProviderLocationHistory (append-only)
        const insertResult = await pool.request()
            .input("provider_user_id", sql.Int, effectiveUserId)
            .input("latitude", sql.Decimal(10, 7), lat)
            .input("longitude", sql.Decimal(10, 7), lon)
            .query(`
                INSERT INTO CurrentLocation (provider_user_id, latitude, longitude, created_at)
                OUTPUT INSERTED.id, INSERTED.provider_user_id, INSERTED.latitude, INSERTED.longitude, INSERTED.created_at
                VALUES (@provider_user_id, @latitude, @longitude, SYSDATETIME())
            `);

        const row = insertResult.recordset[0];
        const record = {
            id: row.id,
            provider_user_id: row.provider_user_id,
            latitude: parseFloat(row.latitude),
            longitude: parseFloat(row.longitude),
            created_at: row.created_at,
            created_at_local: formatPakistanTime(row.created_at)
        };

        // ============================================================
        // 500m Shift & Day-Aware Proximity Detection & Notification
        // ============================================================
        let proximityResults = [];
        try {
            const evalResult = await evaluateProximityAndNotify({
                pool,
                sql,
                providerUserId: effectiveUserId,
                lat,
                lon,
                trackGeofenceState: true
            });
            proximityResults = evalResult.proximityResults;
        } catch (notifErr) {
            console.error("Proximity notification evaluation error:", notifErr);
        }

        return res.status(201).json({
            success: true,
            message: "Location saved successfully.",
            record: record,
            proximity: proximityResults
        });
    } catch (error) {
        console.error("Save provider location history error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error saving provider location history."
        });
    }
}

// ============================================================
// AUTOMATIC LIVE BACKGROUND GPS & 200M GEOFENCING (ENTER & EXIT)
// ============================================================
async function handleProviderLiveLocationUpdate(req, res) {
    try {
        const authUserId = extractProviderAuthUserId(req);
        const explicitUserId = req.params?.user_id
            ? parseInt(req.params.user_id, 10)
            : (req.body.provider_user_id ? parseInt(req.body.provider_user_id, 10) : null);

        // Security: Prevent updating on behalf of another user if auth header exists
        if (authUserId && explicitUserId && authUserId !== explicitUserId) {
            return res.status(403).json({
                success: false,
                message: "Forbidden: Cannot update live location for another provider."
            });
        }

        const effectiveUserId = authUserId || explicitUserId;
        if (!effectiveUserId || isNaN(effectiveUserId)) {
            return res.status(401).json({
                success: false,
                message: "Authentication required: Valid provider user ID must be provided."
            });
        }

        const { latitude, longitude, accuracy, heading, speed } = req.body;
        const lat = parseFloat(latitude);
        const lon = parseFloat(longitude);

        if (isNaN(lat) || isNaN(lon) || lat < -90 || lat > 90 || lon < -180 || lon > 180) {
            return res.status(400).json({
                success: false,
                message: "Valid latitude (-90 to 90) and longitude (-180 to 180) are required."
            });
        }

        const pool = await poolPromise;

        // Verify provider role
        const userCheck = await pool.request()
            .input("user_id", sql.Int, effectiveUserId)
            .query(`
                SELECT user_id, user_name, role
                FROM Users
                WHERE user_id = @user_id
            `);

        if (userCheck.recordset.length === 0) {
            return res.status(404).json({
                success: false,
                message: "Provider not found."
            });
        }

        const user = userCheck.recordset[0];
        if (user.role !== "PROVIDER") {
            return res.status(403).json({
                success: false,
                message: "Forbidden: Only providers can update live location."
            });
        }

        const parsedAcc = accuracy != null ? parseFloat(accuracy) : null;
        const parsedHeading = heading != null ? parseFloat(heading) : null;
        const parsedSpeed = speed != null ? parseFloat(speed) : null;

        // Update live coordinates table (separate from manual CurrentLocation history)
        await pool.request()
            .input("provider_user_id", sql.Int, effectiveUserId)
            .input("latitude", sql.Decimal(10, 7), lat)
            .input("longitude", sql.Decimal(10, 7), lon)
            .input("accuracy", sql.Float, parsedAcc)
            .input("heading", sql.Float, parsedHeading)
            .input("speed", sql.Float, parsedSpeed)
            .query(`
                MERGE ProviderLiveLocation AS target
                USING (SELECT @provider_user_id AS provider_user_id) AS source
                ON (target.provider_user_id = source.provider_user_id)
                WHEN MATCHED THEN
                    UPDATE SET latitude = @latitude, longitude = @longitude, accuracy = @accuracy, heading = @heading, speed = @speed, updated_at = SYSDATETIME()
                WHEN NOT MATCHED THEN
                    INSERT (provider_user_id, latitude, longitude, accuracy, heading, speed, updated_at)
                    VALUES (@provider_user_id, @latitude, @longitude, @accuracy, @heading, @speed, SYSDATETIME());
            `);

        // Skip geofence state transitions if accuracy is excessively poor (> 100 meters)
        if (parsedAcc != null && !isNaN(parsedAcc) && parsedAcc > 100) {
            return res.status(200).json({
                success: true,
                message: "Live location recorded; geofence skipped due to low accuracy.",
                events: []
            });
        }

        // 500-meter Shift & Day-Aware Geofencing (ENTER & EXIT with 30m hysteresis)
        const { geofenceEvents } = await evaluateProximityAndNotify({
            pool,
            sql,
            providerUserId: effectiveUserId,
            lat,
            lon,
            trackGeofenceState: true
        });
        return res.status(200).json({
            success: true,
            message: "Live location and geofence state updated successfully.",
            events: geofenceEvents
        });
    } catch (error) {
        console.error("Live provider location error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error updating live provider location."
        });
    }
}

async function handleGetProviderLocationHistory(req, res) {
    try {
        const authUserId = extractProviderAuthUserId(req);
        const explicitUserId = req.params?.user_id
            ? parseInt(req.params.user_id, 10)
            : (req.query.provider_user_id || req.query.user_id || req.query.provider_id
                ? parseInt(req.query.provider_user_id || req.query.user_id || req.query.provider_id, 10)
                : null);

        // Security: Prevent reading history of another user if auth header exists
        if (authUserId && explicitUserId && authUserId !== explicitUserId) {
            return res.status(403).json({
                success: false,
                message: "Forbidden: Cannot view location history of another provider."
            });
        }

        const effectiveUserId = authUserId || explicitUserId;
        if (!effectiveUserId || isNaN(effectiveUserId)) {
            return res.status(401).json({
                success: false,
                message: "Authentication required: Valid provider user ID must be provided."
            });
        }

        const pool = await poolPromise;

        // Verify user and role
        const userCheck = await pool.request()
            .input("user_id", sql.Int, effectiveUserId)
            .query(`
                SELECT user_id, user_name, role
                FROM Users
                WHERE user_id = @user_id
            `);

        if (userCheck.recordset.length === 0) {
            return res.status(404).json({
                success: false,
                message: "Provider not found."
            });
        }

        const user = userCheck.recordset[0];
        if (user.role !== "PROVIDER") {
            return res.status(403).json({
                success: false,
                message: "Forbidden: Only providers have location history."
            });
        }

        const historyResult = await pool.request()
            .input("provider_user_id", sql.Int, effectiveUserId)
            .query(`
                SELECT id, provider_user_id, latitude, longitude, created_at
                FROM CurrentLocation
                WHERE provider_user_id = @provider_user_id
                ORDER BY created_at DESC, id DESC
            `);

        const history = historyResult.recordset.map(row => ({
            id: row.id,
            provider_user_id: row.provider_user_id,
            latitude: parseFloat(row.latitude),
            longitude: parseFloat(row.longitude),
            created_at: row.created_at,
            created_at_local: formatPakistanTime(row.created_at)
        }));

        return res.status(200).json({
            success: true,
            count: history.length,
            history: history
        });
    } catch (error) {
        console.error("Get provider location history error:", error);
        return res.status(500).json({
            success: false,
            message: "Server error retrieving provider location history."
        });
    }
}

module.exports = router;
