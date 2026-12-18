const express = require("express");
const { sql, poolPromise } = require("../db");
const {
    normalizeShiftKey,
    canonicalShiftTitle,
    defaultTimesForShift,
    computeOneHourWindow,
    isWindowContainedInShift
} = require("../utils/shift_validation");
const { ensureRatingsSchema } = require("../utils/ratings_service");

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

const router = express.Router();

// ============================================================
// Helper Function: Calculate Distance in Kilometers (Haversine)
// ============================================================
// Calculates straight-line geographic distance between two coordinates in km.
// If coordinates are missing, returns 0.0 as safe fallback.
function calculateDistanceKm(lat1, lon1, lat2, lon2) {
    if (lat1 == null || lon1 == null || lat2 == null || lon2 == null) {
        return 0.0;
    }
    const nLat1 = parseFloat(lat1);
    const nLon1 = parseFloat(lon1);
    const nLat2 = parseFloat(lat2);
    const nLon2 = parseFloat(lon2);
    if (isNaN(nLat1) || isNaN(nLon1) || isNaN(nLat2) || isNaN(nLon2)) {
        return 0.0;
    }
    const toRad = (value) => (value * Math.PI) / 180;
    const earthRadiusKm = 6371;
    const dLat = toRad(nLat2 - nLat1);
    const dLon = toRad(nLon2 - nLon1);
    const a =
        Math.sin(dLat / 2) * Math.sin(dLat / 2) +
        Math.cos(toRad(nLat1)) * Math.cos(toRad(nLat2)) *
        Math.sin(dLon / 2) * Math.sin(dLon / 2);
    const c = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
    return parseFloat((earthRadiusKm * c).toFixed(1));
}

// ============================================================
// API 3: SEARCH PROVIDERS
// ============================================================
// URL: POST /api/resident/providers/search
// Calling Screen: resident_search_providers.dart (ResidentSearchProviders)
// Purpose: Searches for active service providers offering the requested subservice.
// Validates service and subservice against database, checks optional requested days/shifts,
// computes geographic distance using resident and provider addresses, and returns
// provider profiles, unit prices, service radius, and available shift schedules.
// Database Tables: SubService, Addresses, ServiceProviders, Users, ServiceProviderDetail, ProviderShift (Read)
const searchResidentProvidersHandler = async (req, res) => {
    try {
        // Step 1: Extract request fields sent by resident_search_providers.dart
        const {
            resident_id,
            subservice_id,
            sub_service_id,
            service_name,
            schedule,
            availability_start_time,
            start_time,
            from_time,
        } = req.body;

        const rawAvailStart = availability_start_time ?? start_time ?? from_time;
        let requestedWindow = null;
        if (rawAvailStart !== undefined && rawAvailStart !== null && rawAvailStart.toString().trim() !== "") {
            requestedWindow = computeOneHourWindow(rawAvailStart);
            if (!requestedWindow) {
                return res.status(400).json({
                    success: false,
                    message: "Invalid availability_start_time format. Use HH:mm or h:mm AM/PM."
                });
            }
        }

        // Step 2: Validate subservice_id
        const subserviceIdNum = parseInt(subservice_id || sub_service_id, 10);
        if (!subserviceIdNum || isNaN(subserviceIdNum)) {
            return res.status(400).json({
                success: false,
                message: "A valid subservice_id is required for provider search."
            });
        }

        // Step 3: Connect to existing SQL Server connection pool
        const pool = await poolPromise;

        // Step 4: Verify the subservice exists in the SubService table
        const subserviceCheck = await pool.request()
            .input("subservice_id", sql.Int, subserviceIdNum)
            .query(`
                SELECT
                    Id AS id,
                    name,
                    service_name,
                    unit
                FROM SubService
                WHERE Id = @subservice_id
            `);

        if (subserviceCheck.recordset.length === 0) {
            return res.status(404).json({
                success: false,
                message: "Subservice does not exist."
            });
        }

        const subserviceRecord = subserviceCheck.recordset[0];

        // Step 5: If service_name was supplied in request body, validate against subservice category
        if (service_name && typeof service_name === "string" && service_name.trim().length > 0) {
            if (subserviceRecord.service_name.trim().toLowerCase() !== service_name.trim().toLowerCase()) {
                return res.status(400).json({
                    success: false,
                    message: `Invalid combination: '${subserviceRecord.name}' belongs to '${subserviceRecord.service_name}', not '${service_name}'.`
                });
            }
        }

        // Step 6: Retrieve resident's saved location coordinates (if resident_id is provided)
        let residentLat = null;
        let residentLon = null;
        if (resident_id) {
            const residentAddrResult = await pool.request()
                .input("resident_id", sql.Int, parseInt(resident_id, 10))
                .query(`
                    SELECT TOP 1
                        latitude,
                        longitude
                    FROM Addresses
                    WHERE user_id = @resident_id
                    ORDER BY address_id DESC
                `);

            if (residentAddrResult.recordset.length > 0) {
                residentLat = residentAddrResult.recordset[0].latitude;
                residentLon = residentAddrResult.recordset[0].longitude;
            }
        }

        // Step 7: Query providers registered for this subservice with shifts & addresses
        const providersResult = await pool.request()
            .input("subservice_id", sql.Int, subserviceIdNum)
            .query(`
                SELECT
                    sp.provider_id,
                    sp.user_id,
                    sp.subservice_id,
                    sp.service_radius_km,
                    sp.unit_price,

                    s.name AS subservice_name,
                    s.service_name,
                    s.unit,

                    u.user_name AS provider_name,
                    u.contact_no AS provider_contact,
                    u.user_image AS provider_image,
                    u.user_image AS user_image,

                    a_prov.latitude AS provider_lat,
                    a_prov.longitude AS provider_lon,

                    spd.detail_id,
                    spd.day_title,
                    spd.shift_id,

                    ps.title AS shift_title,
                    CONVERT(varchar(5), ps.from_time, 108) AS from_time,
                    CONVERT(varchar(5), ps.to_time, 108) AS to_time

                FROM ServiceProviders sp

                INNER JOIN SubService s
                    ON sp.subservice_id = s.Id

                INNER JOIN Users u
                    ON sp.user_id = u.user_id

                OUTER APPLY (
                    SELECT TOP 1 latitude, longitude
                    FROM Addresses
                    WHERE user_id = sp.user_id
                    ORDER BY address_id DESC
                ) a_prov

                LEFT JOIN ServiceProviderDetail spd
                    ON sp.provider_id = spd.provider_id

                LEFT JOIN ProviderShift ps
                    ON spd.shift_id = ps.shift_id
                    AND ps.provider_id = sp.user_id

                WHERE sp.subservice_id = @subservice_id
                  AND UPPER(LTRIM(RTRIM(u.role))) = 'PROVIDER'
                  AND sp.is_active = 1
                  AND sp.unit_price IS NOT NULL
                  AND sp.unit_price > 0
                  AND sp.service_radius_km IS NOT NULL
                  AND sp.service_radius_km > 0

                ORDER BY
                    sp.provider_id,
                    spd.day_title,
                    spd.shift_id
            `);

        const rows = providersResult.recordset;

        // If no providers are registered for this subservice, return 200 with empty list
        if (rows.length === 0) {
            return res.status(200).json({
                success: true,
                message: "No providers found for this service.",
                providers: []
            });
        }

        // Step 8: Group multiple shift rows by provider_id
        const providerMap = new Map();
        const hasResidentCoords = residentLat != null && residentLon != null &&
            !isNaN(parseFloat(residentLat)) && !isNaN(parseFloat(residentLon));

        for (const row of rows) {
            const providerId = row.provider_id;

            if (!providerMap.has(providerId)) {
                const hasProviderCoords = row.provider_lat != null && row.provider_lon != null &&
                    !isNaN(parseFloat(row.provider_lat)) && !isNaN(parseFloat(row.provider_lon));

                // Calculate geographic distance in km
                const distanceKm = (hasResidentCoords && hasProviderCoords)
                    ? calculateDistanceKm(
                        residentLat,
                        residentLon,
                        row.provider_lat,
                        row.provider_lon
                    )
                    : 0.0;

                providerMap.set(providerId, {
                    provider_id: row.provider_id,
                    user_id: row.user_id,
                    provider_name: row.provider_name || "Provider",
                    provider_contact: row.provider_contact || "",
                    provider_image: row.provider_image || null,
                    user_image: row.provider_image || null,
                    service_name: row.service_name || subserviceRecord.service_name,
                    subservice_name: row.subservice_name || subserviceRecord.name,
                    unit_price: row.unit_price,
                    service_radius_km: row.service_radius_km,
                    unit: row.unit || subserviceRecord.unit || "unit",
                    distance_km: distanceKm,
                    has_configured_schedule: false,
                    availability_type: "open",
                    _within_radius: (!hasResidentCoords || !hasProviderCoords)
                        ? true
                        : distanceKm <= parseFloat(row.service_radius_km),
                    schedule: []
                });
            }

            const currentProvider = providerMap.get(providerId);
            if (row.detail_id != null) {
                currentProvider.has_configured_schedule = true;
                currentProvider.availability_type = "fixed";
            }

            // Append normalized shift schedule entry if available
            const normDay = normalizeDayTitle(row.day_title);
            if (normDay && row.shift_title) {
                const cleanShiftTitle = canonicalShiftTitle(row.shift_title);
                const defaults = defaultTimesForShift(cleanShiftTitle);
                const fromTime = row.from_time || defaults.from_time;
                const toTime = row.to_time || defaults.to_time;
                // Avoid duplicate shift entries (case-insensitive)
                const alreadyExists = currentProvider.schedule.some(
                    (s) =>
                        s.day_title.toLowerCase() === normDay.toLowerCase() &&
                        normalizeShiftKey(s.shift_title) === normalizeShiftKey(cleanShiftTitle) &&
                        s.from_time === fromTime &&
                        s.to_time === toTime
                );

                if (!alreadyExists) {
                    currentProvider.schedule.push({
                        day_title: normDay,
                        shift_title: cleanShiftTitle,
                        from_time: fromTime,
                        to_time: toTime
                    });
                }
            }
        }

        let providerList = Array.from(providerMap.values()).filter((p) => {
            // Radius-based eligibility: exclude providers outside their configured delivery radius
            if (!p._within_radius) return false;
            return true;
        });

        // Fetch ProviderShift map by provider user_id so even Open Availability providers
        // are validated against their actual configured shift timings when a 1-hour window is requested.
        const providerShiftsByUserId = new Map();
        if (requestedWindow && providerList.length > 0) {
            const pUids = [...new Set(providerList.map((p) => Number(p.user_id)).filter((id) => !Number.isNaN(id)))];
            if (pUids.length > 0) {
                const psReq = pool.request();
                const psPh = pUids.map((uid, idx) => {
                    psReq.input(`psuid_${idx}`, sql.Int, uid);
                    return `@psuid_${idx}`;
                });
                const psRes = await psReq.query(`
                    SELECT
                        provider_id,
                        title,
                        CONVERT(varchar(5), from_time, 108) AS from_time,
                        CONVERT(varchar(5), to_time, 108) AS to_time
                    FROM ProviderShift
                    WHERE provider_id IN (${psPh.join(",")})
                `);
                for (const row of psRes.recordset) {
                    const uid = Number(row.provider_id);
                    if (!providerShiftsByUserId.has(uid)) providerShiftsByUserId.set(uid, []);
                    providerShiftsByUserId.get(uid).push({
                        shift_key: normalizeShiftKey(row.title),
                        from_time: row.from_time,
                        to_time: row.to_time,
                    });
                }
            }
        }

        // Step 9: Apply requested weekday, shift, and full 1-hour availability window filtering
        if (Array.isArray(schedule) && schedule.length > 0) {
            const requestedSchedule = schedule
                .filter((item) => item && item.day_title && item.day_title.toString().trim().length > 0)
                .map((item) => {
                    const normDay = normalizeDayTitle(item.day_title);
                    const dayLower = normDay.toLowerCase();
                    const rawShifts = Array.isArray(item.shifts) ? item.shifts : [];
                    const shiftKeys = rawShifts
                        .map((sh) =>
                            typeof sh === "object" && sh !== null
                                ? normalizeShiftKey(sh.title)
                                : normalizeShiftKey(sh)
                        )
                        .filter(Boolean);
                    return { dayLower, shiftKeys };
                });

            if (requestedSchedule.length > 0) {
                providerList = providerList.filter((provider) => {
                    if (!provider.has_configured_schedule && provider.schedule.length === 0) {
                        if (!requestedWindow) return true;
                        const userShifts = providerShiftsByUserId.get(Number(provider.user_id)) || [];
                        return requestedSchedule.every((reqDay) => {
                            const keysToCheck = reqDay.shiftKeys.length > 0 ? reqDay.shiftKeys : ["morning"];
                            return keysToCheck.some((reqKey) => {
                                const matching = userShifts.filter((us) => us.shift_key === reqKey);
                                if (matching.length > 0) {
                                    return matching.some((m) =>
                                        isWindowContainedInShift(
                                            requestedWindow.start_minutes,
                                            requestedWindow.end_minutes,
                                            m.from_time,
                                            m.to_time
                                        )
                                    );
                                }
                                const def = defaultTimesForShift(reqKey);
                                return isWindowContainedInShift(
                                    requestedWindow.start_minutes,
                                    requestedWindow.end_minutes,
                                    def.from_time,
                                    def.to_time
                                );
                            });
                        });
                    }
                    if (provider.schedule.length === 0) {
                        return false; // Had ServiceProviderDetail rows but none matched valid shifts
                    }
                    return requestedSchedule.every((reqDay) => {
                        const offeredForDay = provider.schedule.filter(
                            (s) => (s.day_title || "").toString().trim().toLowerCase() === reqDay.dayLower
                        );
                        if (offeredForDay.length === 0) {
                            return false;
                        }
                        if (reqDay.shiftKeys.length === 0) {
                            if (!requestedWindow) return true;
                            return offeredForDay.some((s) =>
                                isWindowContainedInShift(
                                    requestedWindow.start_minutes,
                                    requestedWindow.end_minutes,
                                    s.from_time,
                                    s.to_time
                                )
                            );
                        }
                        return reqDay.shiftKeys.some((reqKey) => {
                            const matchingShifts = offeredForDay.filter(
                                (s) => normalizeShiftKey(s.shift_title) === reqKey
                            );
                            if (matchingShifts.length === 0) return false;
                            if (!requestedWindow) return true;
                            return matchingShifts.some((s) =>
                                isWindowContainedInShift(
                                    requestedWindow.start_minutes,
                                    requestedWindow.end_minutes,
                                    s.from_time,
                                    s.to_time
                                )
                            );
                        });
                    });
                });
            }
        } else if (requestedWindow) {
            providerList = providerList.filter((provider) => {
                if (provider.schedule.length > 0) {
                    return provider.schedule.some((s) =>
                        isWindowContainedInShift(
                            requestedWindow.start_minutes,
                            requestedWindow.end_minutes,
                            s.from_time,
                            s.to_time
                        )
                    );
                }
                const userShifts = providerShiftsByUserId.get(Number(provider.user_id)) || [];
                if (userShifts.length > 0) {
                    return userShifts.some((us) =>
                        isWindowContainedInShift(
                            requestedWindow.start_minutes,
                            requestedWindow.end_minutes,
                            us.from_time,
                            us.to_time
                        )
                    );
                }
                return false;
            });
        }

        // Remove internal helper fields before serializing response
        providerList = providerList.map(({ _within_radius, ...cleanProvider }) => cleanProvider);

        // Attach real average star rating and review count from DeliveryRatings
        if (providerList.length > 0) {
            await ensureRatingsSchema(pool);
            const userIds = [...new Set(providerList.map((p) => Number(p.user_id)).filter((id) => !Number.isNaN(id)))];
            const ratingMap = new Map();
            if (userIds.length > 0) {
                const reqRatings = pool.request();
                const placeholders = userIds.map((uid, idx) => {
                    reqRatings.input(`ruid_${idx}`, sql.Int, uid);
                    return `@ruid_${idx}`;
                });
                const ratingsRes = await reqRatings.query(`
                    SELECT
                        ratee_user_id,
                        COUNT(*) AS total_ratings,
                        ROUND(AVG(CAST(stars AS DECIMAL(4,2))), 1) AS average_rating,
                        MAX(CASE WHEN comment IS NOT NULL AND LEN(LTRIM(RTRIM(comment))) > 0 THEN comment ELSE NULL END) AS sample_comment
                    FROM DeliveryRatings
                    WHERE ratee_user_id IN (${placeholders.join(",")})
                    GROUP BY ratee_user_id
                `);
                for (const r of ratingsRes.recordset) {
                    ratingMap.set(Number(r.ratee_user_id), {
                        average_rating: r.average_rating != null ? Number(r.average_rating) : 0.0,
                        total_ratings: Number(r.total_ratings || 0),
                        latest_review_comment: r.sample_comment || "",
                    });
                }
            }
            providerList = providerList.map((p) => {
                const stats = ratingMap.get(Number(p.user_id)) || {
                    average_rating: 0.0,
                    total_ratings: 0,
                    latest_review_comment: "",
                };
                return {
                    ...p,
                    average_rating: stats.average_rating,
                    total_ratings: stats.total_ratings,
                    latest_review_comment: stats.latest_review_comment,
                };
            });
        }

        // Step 10: Sort by distance (nearest first)
        providerList.sort((a, b) => a.distance_km - b.distance_km);

        // Step 11: Return matching providers matching Flutter's expectations
        return res.status(200).json({
            success: true,
            message: "Matching providers retrieved successfully",
            providers: providerList
        });

    } catch (error) {
        console.error("Error searching providers:", error.message);
        return res.status(500).json({
            success: false,
            message: "Server error while searching providers",
            error: error.message
        });
    }
};

// Register route
router.post("/providers/search", searchResidentProvidersHandler);

// ============================================================
// RESIDENT LOCATION: GET & PUT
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
                location_type: row.location_type || "Home",
                title: row.title || row.area || "My Location"
            }
        });
    } catch (err) {
        console.error("Get resident location error:", err);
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

        // Verify resident user exists
        const userCheck = await pool.request()
            .input("user_id", sql.Int, userId)
            .query("SELECT user_id FROM Users WHERE user_id = @user_id");

        if (userCheck.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Resident user not found." });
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
                .input("loc_type", sql.NVarChar(50), location_type || "Home")
                .input("title", sql.NVarChar(50), title || area || "My Location")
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
                .input("loc_type", sql.NVarChar(50), location_type || "Home")
                .input("title", sql.NVarChar(50), title || area || "My Location")
                .query(`
                    INSERT INTO Addresses (user_id, latitude, longitude, country, province, city, area, location_type, created_at, title)
                    OUTPUT INSERTED.address_id
                    VALUES (@user_id, @lat, @lon, @country, @province, @city, @area, @loc_type, SYSDATETIME(), @title)
                `);
            addressId = insertResult.recordset[0].address_id;
        }

        return res.status(200).json({
            success: true,
            message: "Location saved.",
            location: {
                address_id: addressId,
                user_id: userId,
                latitude: lat,
                longitude: lon,
                country: country || "Pakistan",
                province: province || "Punjab",
                city: city || "Rawalpindi",
                area: area || "Area",
                location_type: location_type || "Home",
                title: title || area || "My Location"
            }
        });
    } catch (err) {
        console.error("Save resident location error:", err);
        return res.status(500).json({ success: false, message: "Server error saving location." });
    }
});

// ============================================================
// GET AVAILABLE SERVICE PROVIDERS FOR RESIDENT MAP
// URL: GET /api/resident/providers/map
// Returns all active providers who have a saved location in Addresses
// ============================================================
router.get("/providers/map", async (req, res) => {
    try {
        const pool = await poolPromise;
        const { service_category } = req.query;

        let query = `
            SELECT
                sp.provider_id,
                sp.user_id,
                u.user_name AS provider_name,
                u.contact_no AS provider_contact,
                u.user_email AS provider_email,
                u.user_image AS provider_image,
                u.user_image AS user_image,
                s.service_name,
                s.name AS subservice_name,
                s.unit,
                sp.unit_price,
                sp.service_radius_km,
                a.address_id,
                a.area,
                a.city,
                a.province,
                a.title AS address_title,
                a.latitude,
                a.longitude
            FROM ServiceProviders sp
            INNER JOIN Users u ON sp.user_id = u.user_id
            INNER JOIN SubService s ON sp.subservice_id = s.Id
            OUTER APPLY (
                SELECT TOP 1 *
                FROM Addresses
                WHERE user_id = u.user_id
                ORDER BY address_id DESC
            ) a
            WHERE u.role = 'PROVIDER'
              AND sp.is_active = 1
              AND a.latitude IS NOT NULL
              AND a.longitude IS NOT NULL
        `;

        if (service_category && service_category.trim().length > 0 && service_category.toLowerCase() !== 'all') {
            query += ` AND LOWER(s.service_name) LIKE LOWER(@service_category) `;
        }

        query += ` ORDER BY s.service_name ASC, u.user_name ASC `;

        const request = pool.request();
        if (service_category && service_category.trim().length > 0 && service_category.toLowerCase() !== 'all') {
            request.input("service_category", sql.NVarChar, `%${service_category.trim()}%`);
        }

        const result = await request.query(query);

        return res.status(200).json({
            success: true,
            total: result.recordset.length,
            providers: result.recordset
        });
    } catch (err) {
        console.error("Error fetching map providers:", err);
        return res.status(500).json({
            success: false,
            message: "Failed to fetch providers for map: " + err.message
        });
    }
});

module.exports = router;
