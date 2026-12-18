const express = require("express");

const router = express.Router();

// In-memory cache for place search and reverse geocoding to prevent excessive external requests
const searchCache = new Map();
const reverseCache = new Map();
const CACHE_TTL_MS = 10 * 60 * 1000; // 10 minutes

function getCached(cache, key) {
    const item = cache.get(key);
    if (!item) return null;
    if (Date.now() - item.timestamp > CACHE_TTL_MS) {
        cache.delete(key);
        return null;
    }
    return item.data;
}

function setCache(cache, key, data) {
    if (cache.size > 200) {
        // Evict oldest entry
        const oldestKey = cache.keys().next().value;
        cache.delete(oldestKey);
    }
    cache.set(key, { data, timestamp: Date.now() });
}

function extractPlaceName(item) {
    if (item.name && item.name.trim().length > 0) {
        return item.name.trim();
    }
    const addr = item.address || {};
    return (
        addr.amenity ||
        addr.hospital ||
        addr.shop ||
        addr.building ||
        addr.suburb ||
        addr.neighbourhood ||
        addr.road ||
        item.display_name.split(",")[0].trim() ||
        "Selected Place"
    );
}

const PAKISTAN_BOUNDS = {
    minLat: 23.5,
    maxLat: 37.25,
    minLon: 60.8,
    maxLon: 77.9
};

// Known neighboring/Indian region names that can overlap Pakistan's rectangular bounding box
const FOREIGN_REGION_EXCLUSIONS = [
    "india",
    "delhi",
    "new delhi",
    "himachal pradesh",
    "madhya pradesh",
    "uttar pradesh",
    "rajasthan",
    "haryana",
    "maharashtra",
    "gujarat",
    "ladakh",
    "uttarakhand",
    "jammu and kashmir",
    "afghanistan",
    "iran",
    "tajikistan"
];

const PUNJAB_DISTRICTS_AND_CITIES = [
    "punjab",
    "lahore",
    "faisalabad",
    "multan",
    "gujranwala",
    "sialkot",
    "bahawalpur",
    "sargodha",
    "gujrat",
    "jhelum",
    "attock",
    "chakwal",
    "mianwali",
    "rahim yar khan",
    "dera ghazi khan",
    "sheikhupura",
    "kasur",
    "okara",
    "sahiwal",
    "vehari",
    "khanewal",
    "hafizabad",
    "jhang",
    "toba tek singh",
    "chiniot",
    "narowal",
    "mandi bahauddin",
    "pakpattan",
    "khushab",
    "bhakkar",
    "layyah",
    "muzaffargarh",
    "rajanpur",
    "bahawalnagar",
    "lodhran",
    "nankana sahib",
    "taxila",
    "wah cantt",
    "murree",
    "kamoke",
    "wazirabad",
    "daska",
    "burewala"
];

function extractArea(addr, displayName) {
    if (!addr) return displayName ? displayName.split(",")[0].trim() : "Area";
    return (
        addr.suburb ||
        addr.neighbourhood ||
        addr.residential ||
        addr.road ||
        addr.quarter ||
        addr.town ||
        (displayName ? displayName.split(",")[0].trim() : "Area")
    );
}

function extractCity(addr) {
    if (!addr) return "";
    return (
        addr.city ||
        addr.town ||
        addr.municipality ||
        addr.county ||
        addr.state_district ||
        addr.village ||
        ""
    );
}

function extractProvince(addr) {
    if (!addr) return "";
    return addr.state || addr.province || addr.region || "";
}

function extractCountry(addr) {
    if (!addr) return "";
    return addr.country || "";
}

function extractCountryCode(addr) {
    if (!addr || !addr.country_code) return "";
    return addr.country_code.toString().trim().toLowerCase();
}

function isInsidePakistanBounds(lat, lon) {
    return (
        Number.isFinite(lat) &&
        Number.isFinite(lon) &&
        lat >= PAKISTAN_BOUNDS.minLat &&
        lat <= PAKISTAN_BOUNDS.maxLat &&
        lon >= PAKISTAN_BOUNDS.minLon &&
        lon <= PAKISTAN_BOUNDS.maxLon
    );
}

function isValidPakistanPlace(place) {
    if (!place) return false;
    const lat = Number(place.latitude);
    const lon = Number(place.longitude);
    if (!isInsidePakistanBounds(lat, lon)) return false;

    const addr = place.address || {};
    const countryCode = (addr.country_code || place.country_code || "").toString().trim().toLowerCase();
    const country = (addr.country || place.country || "").toString().trim().toLowerCase();
    const province = (addr.province || addr.state || "").toString().trim().toLowerCase();
    const display = (place.display_name || "").toString().trim().toLowerCase();

    // Strict country verification: must explicitly match Pakistan ('pk' / 'pakistan')
    if (countryCode && countryCode !== "pk") return false;
    if (country && country !== "pakistan" && !country.includes("pakistan")) return false;
    if (!countryCode && !country) return false;

    // Guard against foreign state leaks sharing coordinate bounding boxes (e.g. Indian states)
    for (const excluded of FOREIGN_REGION_EXCLUSIONS) {
        if (province === excluded || province.includes(excluded)) return false;
        if (display.endsWith(`, ${excluded}`) || display.includes(`, ${excluded},`)) return false;
    }

    return true;
}

function normalizeText(value) {
    return (value || "")
        .toString()
        .toLowerCase()
        .replace(/[^a-z0-9\s]/g, " ")
        .replace(/\s+/g, " ")
        .trim();
}

function stripAdminSuffix(norm) {
    return norm
        .replace(/\b(division|district|city tehsil|cantonment tehsil|tehsil|cantonment|metropolitan corporation)\b/g, " ")
        .replace(/\s+/g, " ")
        .trim();
}

function getPakistanRegionPriorityTier(place) {
    const addr = place.address || {};
    const combined = normalizeText([
        place.name,
        addr.area,
        addr.city,
        addr.province,
        place.display_name
    ].join(" "));

    if (combined.includes("rawalpindi")) {
        return 1; // Priority 1: Rawalpindi
    }
    if (combined.includes("islamabad") || combined.includes("federal capital")) {
        return 2; // Priority 2: Islamabad
    }
    for (const kw of PUNJAB_DISTRICTS_AND_CITIES) {
        if (combined.includes(kw)) {
            return 3; // Priority 3: Punjab
        }
    }
    return 4; // Priority 4: Other Pakistani provinces & territories (Sindh, KPK, Balochistan, GB, AJK)
}

const MAJOR_PAKISTAN_CITIES = new Set([
    "rawalpindi",
    "islamabad",
    "lahore",
    "karachi",
    "faisalabad",
    "multan",
    "peshawar",
    "quetta",
    "gilgit",
    "muzaffarabad",
    "gujranwala",
    "sialkot",
    "bahawalpur",
    "sargodha",
    "hyderabad",
    "sukkur",
    "larkana",
    "abbottabad",
    "mardan",
    "swat",
    "mingora",
    "gwadar",
    "turbat",
    "khuzdar",
    "mirpur",
    "skardu",
    "chitral",
    "jhelum",
    "gujrat",
    "attock",
    "chakwal",
    "mianwali",
    "sahiwal",
    "okara",
    "kasur",
    "sheikhupura",
    "rahim yar khan",
    "dera ghazi khan",
    "dera ismail khan",
    "bannu",
    "kohat",
    "nawabshah"
]);

function isMajorCityMatch(place, qNorm) {
    const type = (place.type || "").toString().toLowerCase();
    const osmClass = (place.osm_class || "").toString().toLowerCase();
    const addrType = (place.addresstype || "").toString().toLowerCase();
    if (type === "village" || type === "hamlet" || type === "house" || type === "shop" || type === "tea") {
        return false;
    }
    const strippedName = stripAdminSuffix(normalizeText(place.name));
    const isAdminCity =
        type === "city" ||
        addrType === "city" ||
        (osmClass === "boundary" && type === "administrative");
    if (!isAdminCity) return false;
    return strippedName === qNorm || (MAJOR_PAKISTAN_CITIES.has(qNorm) && strippedName === qNorm);
}

function scorePakistanPlace(place, rawQuery) {
    const qNorm = normalizeText(rawQuery);
    const qTokens = qNorm.split(" ").filter((t) => t.length >= 2);
    const nameNorm = normalizeText(place.name);
    const strippedNameNorm = stripAdminSuffix(nameNorm);
    const addr = place.address || {};
    const fullText = normalizeText([
        place.name,
        addr.area,
        addr.city,
        addr.province,
        place.display_name
    ].join(" "));

    let score = 0;

    // 1. Authoritative Pakistani city/capital match (ensures "Karachi" returns Karachi Sindh, not a Chakwal village)
    if (isMajorCityMatch(place, qNorm)) {
        score += 1600;
    }

    // 2. Query match relevance (with word-boundary preference so "Dharuggi" doesn't outrank "DHA")
    const escapedQ = qNorm.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const wordPrefixRegex = escapedQ ? new RegExp(`(?:^|\\s)${escapedQ}(?:\\s|$)`) : null;

    if (nameNorm === qNorm || strippedNameNorm === qNorm) {
        score += 480;
    } else if (wordPrefixRegex && wordPrefixRegex.test(nameNorm)) {
        score += 420;
    } else if (nameNorm.startsWith(qNorm) || strippedNameNorm.startsWith(qNorm)) {
        score += 210;
    } else if (nameNorm.includes(qNorm)) {
        score += 140;
    } else if (fullText.includes(qNorm)) {
        score += 100;
    }

    if (qTokens.length > 0) {
        let matched = 0;
        for (const tok of qTokens) {
            const tokRe = new RegExp(`(?:^|\\s)${tok.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}(?:\\s|$)`);
            if (tokRe.test(fullText)) matched += 2;
            else if (fullText.includes(tok)) matched += 1;
        }
        score += matched * 55;
        if (matched >= qTokens.length * 2 && qTokens.length >= 2) {
            score += 220;
        }
    }

    // 3. Place prominence
    const type = (place.type || "").toString().toLowerCase();
    const osmClass = (place.osm_class || "").toString().toLowerCase();
    const addrType = (place.addresstype || "").toString().toLowerCase();

    if (
        type !== "village" &&
        type !== "hamlet" &&
        (type === "city" ||
            addrType === "city" ||
            (osmClass === "boundary" && type === "administrative"))
    ) {
        score += 240;
    } else if (
        type === "district" ||
        type === "county" ||
        type === "state" ||
        type === "province"
    ) {
        score += 160;
    } else if (
        type === "town" ||
        type === "suburb" ||
        type === "neighbourhood" ||
        type === "quarter" ||
        type === "residential" ||
        type === "locality"
    ) {
        score += 130;
    } else if (
        type === "road" ||
        type === "street" ||
        type === "primary" ||
        type === "secondary" ||
        type === "hospital" ||
        type === "university" ||
        type === "school" ||
        type === "mall" ||
        type === "market" ||
        type === "station"
    ) {
        score += 80;
    } else if (type === "village" || type === "hamlet") {
        score += 20;
    }

    if (
        (type === "house" || type === "shop" || type === "tea" || type === "restaurant" || type === "place_of_worship" || type === "yes") &&
        qTokens.length <= 2
    ) {
        score -= 60;
    }

    // Boost authoritative Nominatim importance gently
    const importance = Number(place.importance);
    if (Number.isFinite(importance) && importance > 0) {
        score += Math.round(importance * 120);
    }

    // 4. Required regional priority: 1. Rawalpindi -> 2. Islamabad -> 3. Punjab -> 4. Other Pakistan
    const tier = getPakistanRegionPriorityTier(place);
    if (tier === 1) score += 1050;
    else if (tier === 2) score += 700;
    else if (tier === 3) score += 350;
    else score += 0;

    return score;
}

function rankPakistanPlaces(candidates, query, limit) {
    const valid = (Array.isArray(candidates) ? candidates : []).filter(isValidPakistanPlace);
    const scored = valid
        .map((place) => ({
            place,
            score: scorePakistanPlace(place, query),
            tier: getPakistanRegionPriorityTier(place)
        }))
        .sort((a, b) => {
            if (b.score !== a.score) return b.score - a.score;
            return a.tier - b.tier;
        });

    const merged = [];
    for (const entry of scored) {
        const candidate = entry.place;
        const duplicate = merged.some((m) =>
            Math.abs(m.latitude - candidate.latitude) < 0.002 &&
            Math.abs(m.longitude - candidate.longitude) < 0.002 &&
            stripAdminSuffix(normalizeText(m.name)) === stripAdminSuffix(normalizeText(candidate.name))
        );
        if (!duplicate) {
            // Strip internal scoring fields from API payload while keeping normalized fields clean
            const { osm_class, addresstype, importance, ...publicPlace } = candidate;
            merged.push(publicPlace);
            if (merged.length >= limit) break;
        }
    }
    return merged;
}

/**
 * @swagger
 * /api/location/search:
 *   get:
 *     summary: Search for real places and get coordinates
 *     tags:
 *       - Location
 *     parameters:
 *       - in: query
 *         name: q
 *         required: true
 *         schema:
 *           type: string
 *         description: Search query (e.g. place name, area, hospital, street)
 *       - in: query
 *         name: limit
 *         schema:
 *           type: integer
 *           default: 6
 *     responses:
 *       200:
 *         description: List of place suggestions
 */
function normalizePhotonFeature(feature) {
    const props = feature.properties || {};
    const coords = feature.geometry && Array.isArray(feature.geometry.coordinates)
        ? feature.geometry.coordinates
        : null;
    if (!coords || coords.length < 2) return null;

    const lon = parseFloat(coords[0]);
    const lat = parseFloat(coords[1]);
    if (isNaN(lat) || isNaN(lon)) return null;

    const name = (
        props.name ||
        props.street ||
        props.district ||
        props.locality ||
        props.city ||
        "Selected Place"
    ).toString().trim();

    const city = (props.city || props.town || props.county || "").toString().trim();
    const area = (props.district || props.locality || props.street || name).toString().trim();
    const province = (props.state || "").toString().trim();
    const country = (props.country || "").toString().trim();
    const countryCode = (props.countrycode || "").toString().trim().toLowerCase();
    const parts = [props.name, props.street, props.district || props.locality, props.city, props.state, props.country]
        .filter((v, idx, arr) => v && v.toString().trim().length > 0 && arr.indexOf(v) === idx);

    return {
        place_id: props.osm_id ? `photon_${props.osm_type || "n"}_${props.osm_id}` : `photon_${lat.toFixed(5)},${lon.toFixed(5)}`,
        name,
        display_name: parts.join(", ") || name,
        latitude: lat,
        longitude: lon,
        type: props.osm_value || props.osm_key || props.type || "place",
        osm_class: props.osm_key || "",
        addresstype: props.osm_value || "",
        address: {
            country,
            country_code: countryCode,
            province,
            city,
            area,
            title: name
        }
    };
}

async function queryPhotonPlaces(query, limit) {
    const encodedQuery = encodeURIComponent(query);
    // All-Pakistan bounding box (Punjab, Sindh, KPK, Balochistan, Islamabad, GB, AJK)
    const fetchLimit = Math.min(Math.max(limit * 3, 12), 20);
    const url = `https://photon.komoot.io/api/?q=${encodedQuery}&bbox=60.87,23.63,77.84,37.15&limit=${fetchLimit}&lang=en`;
    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), 4500);
    try {
        const response = await fetch(url, {
            signal: controller.signal,
            headers: {
                "User-Agent": "DailyVisitorApp/1.0 (dailyvisitor.fyp2@gmail.com)"
            }
        });
        if (!response.ok) return [];
        const data = await response.json();
        const features = Array.isArray(data && data.features) ? data.features : [];
        // Strict Pakistan validation — NEVER fall back to unvalidated/foreign results
        return features
            .map(normalizePhotonFeature)
            .filter(isValidPakistanPlace);
    } catch (_) {
        return [];
    } finally {
        clearTimeout(timeoutId);
    }
}

async function queryNominatimPlaces(query, limit) {
    const encodedQuery = encodeURIComponent(query);
    // Strict Pakistan countrycodes=pk with all-Pakistan viewbox
    const fetchLimit = Math.min(Math.max(limit * 3, 12), 25);
    const url = `https://nominatim.openstreetmap.org/search?q=${encodedQuery}&countrycodes=pk&viewbox=60.87,37.15,77.84,23.63&bounded=1&format=json&addressdetails=1&accept-language=en&limit=${fetchLimit}`;
    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), 5500);
    try {
        const response = await fetch(url, {
            signal: controller.signal,
            headers: {
                "User-Agent": "DailyVisitorApp/1.0 (dailyvisitor.fyp2@gmail.com)",
                "Accept-Language": "en-US,en;q=0.9"
            }
        });
        if (!response.ok) return [];
        const rawResults = await response.json();
        if (!Array.isArray(rawResults)) return [];
        return rawResults.map((item) => {
            const lat = parseFloat(item.lat);
            const lon = parseFloat(item.lon);
            const name = extractPlaceName(item);
            const area = extractArea(item.address, item.display_name);
            const city = extractCity(item.address);
            const province = extractProvince(item.address);
            const country = extractCountry(item.address);
            const countryCode = extractCountryCode(item.address);

            return {
                place_id: item.place_id ? item.place_id.toString() : `${lat},${lon}`,
                name,
                display_name: item.display_name,
                latitude: lat,
                longitude: lon,
                type: item.type || item.addresstype || "place",
                osm_class: item.class || "",
                addresstype: item.addresstype || "",
                importance: item.importance || 0,
                address: {
                    country,
                    country_code: countryCode,
                    province,
                    city,
                    area,
                    title: name
                }
            };
        }).filter(isValidPakistanPlace);
    } catch (_) {
        return [];
    } finally {
        clearTimeout(timeoutId);
    }
}

router.get("/search", async (req, res) => {
    try {
        const query = (req.query.q || req.query.query || "").toString().replace(/\s+/g, " ").trim();
        const limit = Math.min(Math.max(parseInt(req.query.limit, 10) || 8, 1), 15);

        if (!query || query.length < 2) {
            return res.status(200).json({
                success: true,
                places: []
            });
        }

        const cacheKey = `pk_v2_${query.toLowerCase()}_${limit}`;
        const cached = getCached(searchCache, cacheKey);
        if (cached) {
            return res.status(200).json({
                success: true,
                places: cached,
                cached: true
            });
        }

        const [nominatimResults, photonResults] = await Promise.all([
            queryNominatimPlaces(query, limit),
            queryPhotonPlaces(query, limit)
        ]);

        // Nominatim (countrycodes=pk) + strictly filtered Photon ranked by Rawalpindi -> Islamabad -> Punjab -> Other Pakistan
        const merged = rankPakistanPlaces([...nominatimResults, ...photonResults], query, limit);

        setCache(searchCache, cacheKey, merged);

        return res.status(200).json({
            success: true,
            places: merged
        });
    } catch (error) {
        console.error("Location search error:", error.message || error);
        return res.status(200).json({
            success: true,
            places: [],
            warning: "Location search service unavailable, please try again or tap the map directly."
        });
    }
});

/**
 * @swagger
 * /api/location/reverse:
 *   get:
 *     summary: Reverse geocode coordinates to place details
 *     tags:
 *       - Location
 *     parameters:
 *       - in: query
 *         name: lat
 *         required: true
 *       - in: query
 *         name: lon
 *         required: true
 */
router.get("/reverse", async (req, res) => {
    try {
        const lat = parseFloat(req.query.lat || req.query.latitude);
        const lon = parseFloat(req.query.lon || req.query.longitude);

        if (isNaN(lat) || isNaN(lon) || lat < -90 || lat > 90 || lon < -180 || lon > 180) {
            return res.status(400).json({
                success: false,
                message: "Valid latitude (-90 to 90) and longitude (-180 to 180) are required."
            });
        }

        const roundedLat = lat.toFixed(5);
        const roundedLon = lon.toFixed(5);
        const cacheKey = `${roundedLat},${roundedLon}`;
        const cached = getCached(reverseCache, cacheKey);
        if (cached) {
            return res.status(200).json({
                success: true,
                place: cached,
                cached: true
            });
        }

        const url = `https://nominatim.openstreetmap.org/reverse?lat=${lat}&lon=${lon}&format=json&addressdetails=1`;

        const controller = new AbortController();
        const timeoutId = setTimeout(() => controller.abort(), 6000);

        let response;
        try {
            response = await fetch(url, {
                signal: controller.signal,
                headers: {
                    "User-Agent": "DailyVisitorApp/1.0 (dailyvisitor.fyp2@gmail.com)",
                    "Accept-Language": "en-US,en;q=0.9"
                }
            });
        } finally {
            clearTimeout(timeoutId);
        }

        if (!response.ok) {
            throw new Error(`Nominatim reverse returned status ${response.status}`);
        }

        const item = await response.json();
        const name = extractPlaceName(item);
        const area = extractArea(item.address, item.display_name);
        const city = extractCity(item.address);
        const province = extractProvince(item.address);
        const country = extractCountry(item.address) || (isInsidePakistanBounds(lat, lon) ? "Pakistan" : "");
        const countryCode = extractCountryCode(item.address);

        const place = {
            place_id: item.place_id ? item.place_id.toString() : `${lat},${lon}`,
            name: name,
            display_name: item.display_name || [area, city, province].filter(Boolean).join(", "),
            latitude: lat,
            longitude: lon,
            address: {
                country,
                country_code: countryCode,
                province,
                city,
                area,
                title: name
            }
        };

        setCache(reverseCache, cacheKey, place);

        return res.status(200).json({
            success: true,
            place
        });
    } catch (error) {
        console.error("Reverse geocoding error:", error.message || error);
        return res.status(200).json({
            success: true,
            place: {
                place_id: `${req.query.lat},${req.query.lon}`,
                name: "Pinned Location",
                display_name: `Pinned Location (${req.query.lat}, ${req.query.lon})`,
                latitude: parseFloat(req.query.lat),
                longitude: parseFloat(req.query.lon),
                address: {
                    country: "Pakistan",
                    province: "",
                    city: "",
                    area: "Pinned Area",
                    title: "Pinned Location"
                }
            }
        });
    }
});

router.testHelpers = {
    isValidPakistanPlace,
    scorePakistanPlace,
    rankPakistanPlaces,
    getPakistanRegionPriorityTier,
    normalizePhotonFeature,
    queryPhotonPlaces,
    queryNominatimPlaces
};

module.exports = router;
