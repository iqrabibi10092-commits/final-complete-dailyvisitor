const express = require("express");
const { sql, poolPromise } = require("../db");
const { getLifecycleInfo } = require("./subscription_termination");
const { getCachedClockSnapshot } = require("../utils/app_clock_service");

const router = express.Router();

// Helper: Haversine distance in km
function calculateDistanceKm(lat1, lon1, lat2, lon2) {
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

// Helper: Canonical Service Category Normalizer
function getCanonicalCategory(name) {
    if (!name || typeof name !== 'string') return null;
    const lower = name.trim().toLowerCase();
    if (lower.includes("milk") || lower.includes("dairy")) {
        return "Milkman";
    }
    if (lower.includes("newspaper") || lower.includes("paper")) {
        return "Newspaper";
    }
    if (lower.includes("garbage") || lower.includes("waste")) {
        return "Garbage Collector";
    }
    return name.trim();
}

// Helper: Resolve canonical service categories for a user
async function getUserCategories(pool, userId, explicitHint = null) {
    const categories = new Set();
    if (explicitHint) {
        const hintCat = getCanonicalCategory(explicitHint);
        if (hintCat) categories.add(hintCat);
    }

    const result = await pool.request()
        .input("user_id", sql.Int, userId)
        .query(`
            SELECT DISTINCT sub.service_name AS sub_category, u.service_name AS user_service_name, u.user_name
            FROM Users u
            LEFT JOIN ServiceProviders sp ON u.user_id = sp.user_id AND (sp.is_active = 1 OR sp.is_active IS NULL)
            LEFT JOIN SubService sub ON sp.subservice_id = sub.Id
            WHERE u.user_id = @user_id
        `);

    for (const row of result.recordset) {
        const c1 = getCanonicalCategory(row.sub_category);
        if (c1) categories.add(c1);
        const c2 = getCanonicalCategory(row.user_service_name);
        if (c2) categories.add(c2);
        if (categories.size === 0 && row.user_name) {
            const c3 = getCanonicalCategory(row.user_name);
            if (c3) categories.add(c3);
        }
    }
    return categories;
}

// ============================================================
// 1. GET /api/friends/nearby
router.get("/nearby", async (req, res) => {
    try {
        const rawUserId = req.headers["x-user-id"] || req.query.user_id;
        const currentUserId = parseInt(rawUserId, 10);
        if (!currentUserId || isNaN(currentUserId)) {
            return res.status(401).json({ success: false, message: "Valid authenticated user ID is required." });
        }

        const radiusKm = parseFloat(req.query.radius || 1);
        const searchQuery = (req.query.search || "").trim().toLowerCase();

        const pool = await poolPromise;
        await expirePendingArrangements(pool);

        // 1. Get current user profile and latest saved address
        const currentUserQuery = await pool.request()
            .input("user_id", sql.Int, currentUserId)
            .query(`
                SELECT TOP 1
                    u.user_id, u.user_name, u.role, u.service_name,
                    a.latitude, a.longitude, a.area, a.city
                FROM Users u
                LEFT JOIN Addresses a ON u.user_id = a.user_id
                WHERE u.user_id = @user_id
                ORDER BY a.address_id DESC
            `);

        if (currentUserQuery.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Current user not found." });
        }

        const currentUser = currentUserQuery.recordset[0];
        const curLat = currentUser.latitude;
        const curLon = currentUser.longitude;

        if (curLat == null || curLon == null) {
            return res.status(200).json({
                success: true,
                message: "Please set your location first to discover nearby users.",
                current_user_has_location: false,
                current_radius_km: radiusKm,
                users: []
            });
        }

        // Determine effective role & service categories
        const effectiveRole = (req.query.role || currentUser.role || "").toUpperCase().trim();
        let myCategories = new Set();
        if (effectiveRole === "PROVIDER") {
            myCategories = await getUserCategories(
                pool,
                currentUserId,
                req.query.service_category || req.query.service_name || currentUser.service_name
            );
        }

        // 2. Fetch all other registered users filtered strictly by role
        let querySql = "";
        if (effectiveRole === "PROVIDER") {
            querySql = `
                WITH LatestAddresses AS (
                    SELECT
                        user_id, latitude, longitude, area, city,
                        ROW_NUMBER() OVER (PARTITION BY user_id ORDER BY address_id DESC) AS rn
                    FROM Addresses
                )
                SELECT
                    u.user_id,
                    u.user_name,
                    u.user_email,
                    u.role,
                    u.contact_no,
                    u.user_image,
                    la.latitude,
                    la.longitude,
                    la.area,
                    la.city
                FROM Users u
                LEFT JOIN LatestAddresses la ON u.user_id = la.user_id AND la.rn = 1
                WHERE u.user_id <> @current_user_id
                  AND u.role = 'PROVIDER'
            `;
        } else {
            querySql = `
                WITH LatestAddresses AS (
                    SELECT
                        user_id, latitude, longitude, area, city,
                        ROW_NUMBER() OVER (PARTITION BY user_id ORDER BY address_id DESC) AS rn
                    FROM Addresses
                )
                SELECT
                    u.user_id,
                    u.user_name,
                    u.user_email,
                    u.role,
                    u.contact_no,
                    u.user_image,
                    la.latitude,
                    la.longitude,
                    la.area,
                    la.city
                FROM Users u
                LEFT JOIN LatestAddresses la ON u.user_id = la.user_id AND la.rn = 1
                WHERE u.user_id <> @current_user_id
                  AND u.role = 'RESIDENT'
            `;
        }

        const otherUsersQuery = await pool.request()
            .input("current_user_id", sql.Int, currentUserId)
            .query(querySql);

        // 3. Fetch friend request statuses between current user and others
        const friendRequestsQuery = await pool.request()
            .input("current_user_id", sql.Int, currentUserId)
            .query(`
                SELECT
                    friend_request_id,
                    requester_user_id,
                    recipient_user_id,
                    status
                FROM ResidentFriendRequests
                WHERE requester_user_id = @current_user_id
                   OR recipient_user_id = @current_user_id
            `);

        // Build lookup map for friend status
        const friendStatusMap = new Map();
        for (const fr of friendRequestsQuery.recordset) {
            const peerId = fr.requester_user_id === currentUserId
                ? fr.recipient_user_id
                : fr.requester_user_id;

            friendStatusMap.set(peerId, {
                status: fr.status,
                friend_request_id: fr.friend_request_id,
                is_requester: fr.requester_user_id === currentUserId
            });
        }

        const eligibleUsers = [];

        for (const row of otherUsersQuery.recordset) {
            // For providers: candidate MUST share a matching registered service category
            let matchedCategory = null;
            if (effectiveRole === "PROVIDER") {
                const candidateCats = await getUserCategories(pool, row.user_id);
                for (const c of myCategories) {
                    if (candidateCats.has(c)) {
                        matchedCategory = c;
                        break;
                    }
                }
                if (!matchedCategory) {
                    continue; // Skip candidates from different service categories
                }
            }

            // Apply text search query
            if (searchQuery) {
                const nameMatch = (row.user_name || "").toLowerCase().includes(searchQuery);
                const emailMatch = (row.user_email || "").toLowerCase().includes(searchQuery);
                const contactMatch = (row.contact_no || "").toLowerCase().includes(searchQuery);
                const areaMatch = (row.area || "").toLowerCase().includes(searchQuery);
                const cityMatch = (row.city || "").toLowerCase().includes(searchQuery);
                const catMatch = matchedCategory ? matchedCategory.toLowerCase().includes(searchQuery) : false;

                if (!nameMatch && !emailMatch && !contactMatch && !areaMatch && !cityMatch && !catMatch) {
                    continue;
                }
            }

            // Calculate distance
            let dist = null;
            if (row.latitude != null && row.longitude != null) {
                dist = calculateDistanceKm(curLat, curLon, row.latitude, row.longitude);
            }

            // Exclude users outside selected radius
            if (dist == null || dist > radiusKm) {
                continue;
            }

            const frInfo = friendStatusMap.get(row.user_id);
            let friendStatus = "None";
            let requestId = null;

            if (frInfo) {
                requestId = frInfo.friend_request_id;
                if (frInfo.status === "Accepted") {
                    // Do not show accepted friends in Add New Friend discovery
                    continue;
                } else if (frInfo.status === "Pending") {
                    friendStatus = frInfo.is_requester ? "RequestSent" : "RequestReceived";
                }
            }

            eligibleUsers.push({
                user_id: row.user_id,
                user_name: row.user_name,
                role: row.role,
                service_category: matchedCategory,
                contact_no: row.contact_no || "",
                user_image: row.user_image || null,
                area: row.area || "",
                city: row.city || "",
                distance_km: dist,
                distance_meters: Math.round(dist * 1000),
                friend_status: friendStatus,
                friend_request_id: requestId
            });
        }

        eligibleUsers.sort((a, b) => a.distance_km - b.distance_km);

        return res.status(200).json({
            success: true,
            current_user_has_location: true,
            current_radius_km: radiusKm,
            count: eligibleUsers.length,
            users: eligibleUsers
        });

    } catch (error) {
        console.error("Get nearby users error:", error);
        return res.status(500).json({ success: false, message: "Server error getting nearby users.", error: error.message });
    }
});

// ============================================================
// 2. GET /api/friends/accepted
router.get("/accepted", async (req, res) => {
    try {
        const rawUserId = req.headers["x-user-id"] || req.query.user_id;
        const currentUserId = parseInt(rawUserId, 10);
        if (!currentUserId || isNaN(currentUserId)) {
            return res.status(401).json({ success: false, message: "Valid user ID is required." });
        }

        const pool = await poolPromise;
        await expirePendingArrangements(pool);

        // Current user details & location
        const curUserQuery = await pool.request()
            .input("user_id", sql.Int, currentUserId)
            .query(`
                SELECT TOP 1 u.user_id, u.user_name, u.role, u.service_name, a.latitude, a.longitude
                FROM Users u
                LEFT JOIN Addresses a ON u.user_id = a.user_id
                WHERE u.user_id = @user_id
                ORDER BY a.address_id DESC
            `);
        if (curUserQuery.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "User not found." });
        }
        const currentUser = curUserQuery.recordset[0];
        const curLat = currentUser.latitude;
        const curLon = currentUser.longitude;

        const effectiveRole = (req.query.role || currentUser.role || "").toUpperCase().trim();
        let myCategories = new Set();
        if (effectiveRole === "PROVIDER") {
            myCategories = await getUserCategories(
                pool,
                currentUserId,
                req.query.service_category || req.query.service_name || currentUser.service_name
            );
        }

        const friendsQuery = await pool.request()
            .input("current_user_id", sql.Int, currentUserId)
            .input("target_role", sql.NVarChar(20), effectiveRole)
            .query(`
                WITH LatestAddresses AS (
                    SELECT user_id, title, area, city, province, country, latitude, longitude,
                           ROW_NUMBER() OVER (PARTITION BY user_id ORDER BY address_id DESC) AS rn
                    FROM Addresses
                )
                SELECT
                    rfr.friend_request_id,
                    rfr.status,
                    rfr.created_at,
                    rfr.responded_at,
                    peer.user_id,
                    peer.user_name,
                    peer.user_email,
                    peer.role,
                    peer.contact_no,
                    peer.user_image,
                    la.title AS address_title,
                    la.area,
                    la.city,
                    la.province,
                    la.country,
                    la.latitude,
                    la.longitude
                FROM ResidentFriendRequests rfr
                CROSS APPLY (
                    SELECT CASE WHEN rfr.requester_user_id = @current_user_id THEN rfr.recipient_user_id ELSE rfr.requester_user_id END AS peer_user_id
                ) p
                INNER JOIN Users peer ON peer.user_id = p.peer_user_id
                LEFT JOIN LatestAddresses la ON peer.user_id = la.user_id AND la.rn = 1
                WHERE (rfr.requester_user_id = @current_user_id OR rfr.recipient_user_id = @current_user_id)
                  AND rfr.status = 'Accepted'
                  AND peer.role = @target_role
                ORDER BY peer.user_name ASC
            `);

        const friends = [];
        for (const row of friendsQuery.recordset) {
            let matchedCategory = null;
            if (effectiveRole === "PROVIDER") {
                const candidateCats = await getUserCategories(pool, row.user_id);
                for (const c of myCategories) {
                    if (candidateCats.has(c)) {
                        matchedCategory = c;
                        break;
                    }
                }
                if (!matchedCategory) {
                    continue; // Skip accepted friends from different service categories
                }
            }

            const dist = (curLat != null && curLon != null && row.latitude != null && row.longitude != null)
                ? calculateDistanceKm(curLat, curLon, row.latitude, row.longitude)
                : null;

            const addrParts = [];
            if (row.address_title && row.address_title.trim() && row.address_title.trim() !== "Not available") addrParts.push(row.address_title.trim());
            if (row.area && row.area.trim() && row.area.trim() !== "Not available") addrParts.push(row.area.trim());
            if (row.city && row.city.trim() && row.city.trim() !== "Not available") addrParts.push(row.city.trim());
            if (row.province && row.province.trim() && row.province.trim() !== "Not available") addrParts.push(row.province.trim());
            const fullAddress = addrParts.join(", ");

            friends.push({
                friend_request_id: row.friend_request_id,
                user_id: row.user_id,
                user_name: row.user_name,
                role: row.role,
                service_category: matchedCategory,
                contact_no: row.contact_no || "",
                user_image: row.user_image || null,
                address_title: row.address_title || "",
                area: row.area || "",
                city: row.city || "",
                province: row.province || "",
                country: row.country || "",
                full_address: fullAddress,
                has_saved_address: row.latitude != null && row.longitude != null,
                distance_km: dist,
                distance_meters: dist != null ? Math.round(dist * 1000) : null,
                accepted_at: row.responded_at || row.created_at
            });
        }

        return res.status(200).json({
            success: true,
            count: friends.length,
            friends: friends
        });

    } catch (error) {
        console.error("Get accepted friends error:", error);
        return res.status(500).json({ success: false, message: "Server error getting friends.", error: error.message });
    }
});

// ============================================================
// 3. POST /api/friends/request
// ============================================================
router.post("/request", async (req, res) => {
    const pool = await poolPromise;
    const transaction = new sql.Transaction(pool);

    try {
        const rawUserId = req.headers["x-user-id"] || req.body.requester_user_id;
        const currentUserId = parseInt(rawUserId, 10);
        const recipientUserId = parseInt(req.body.recipient_user_id, 10);

        if (!currentUserId || isNaN(currentUserId)) {
            return res.status(401).json({ success: false, message: "Valid authenticated user ID is required." });
        }
        if (!recipientUserId || isNaN(recipientUserId)) {
            return res.status(400).json({ success: false, message: "Recipient user ID is required." });
        }
        if (currentUserId === recipientUserId) {
            return res.status(400).json({ success: false, message: "You cannot send a friend request to yourself." });
        }

        // Verify recipient exists
        const recipientCheck = await pool.request()
            .input("recipient_id", sql.Int, recipientUserId)
            .query("SELECT user_id, user_name, role FROM Users WHERE user_id = @recipient_id");

        if (recipientCheck.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Recipient user not found." });
        }
        const recipientUser = recipientCheck.recordset[0];

        // Fetch sender details
        const senderCheck = await pool.request()
            .input("sender_id", sql.Int, currentUserId)
            .query("SELECT user_id, user_name, role FROM Users WHERE user_id = @sender_id");
        const senderUser = senderCheck.recordset[0];

        // Validate role & service category compatibility
        const senderRole = (senderUser.role || "").toUpperCase().trim();
        const recipientRole = (recipientUser.role || "").toUpperCase().trim();

        if (senderRole === "PROVIDER") {
            if (recipientRole !== "PROVIDER") {
                return res.status(400).json({
                    success: false,
                    message: "Cannot send friend request: providers can only connect with providers of the same service category."
                });
            }
            const senderCats = await getUserCategories(pool, currentUserId);
            const recipientCats = await getUserCategories(pool, recipientUserId);
            let hasCommon = false;
            for (const c of senderCats) {
                if (recipientCats.has(c)) {
                    hasCommon = true;
                    break;
                }
            }
            if (!hasCommon) {
                return res.status(400).json({
                    success: false,
                    message: "Cannot send friend request: provider is in a different service category."
                });
            }
        } else if (senderRole === "RESIDENT") {
            if (recipientRole !== "RESIDENT") {
                return res.status(400).json({
                    success: false,
                    message: "Cannot send friend request: residents can only connect with fellow resident neighbors."
                });
            }
        }

        // Check for existing pending or accepted friend request
        const existingCheck = await pool.request()
            .input("u1", sql.Int, currentUserId)
            .input("u2", sql.Int, recipientUserId)
            .query(`
                SELECT friend_request_id, status, requester_user_id
                FROM ResidentFriendRequests
                WHERE ((requester_user_id = @u1 AND recipient_user_id = @u2)
                    OR (requester_user_id = @u2 AND recipient_user_id = @u1))
                  AND status IN ('Pending', 'Accepted')
            `);

        if (existingCheck.recordset.length > 0) {
            const existing = existingCheck.recordset[0];
            if (existing.status === "Accepted") {
                return res.status(409).json({ success: false, message: "You are already friends with this user." });
            }
            if (existing.status === "Pending") {
                if (existing.requester_user_id === currentUserId) {
                    return res.status(409).json({ success: false, message: "Friend request is already pending." });
                } else {
                    return res.status(409).json({ success: false, message: "This user has already sent you a friend request. You can accept it." });
                }
            }
        }

        await transaction.begin();

        // Insert into ResidentFriendRequests
        const insertRequest = new sql.Request(transaction);
        const insertResult = await insertRequest
            .input("requester_id", sql.Int, currentUserId)
            .input("recipient_id", sql.Int, recipientUserId)
            .input("status", sql.NVarChar(20), "Pending")
            .query(`
                INSERT INTO ResidentFriendRequests (requester_user_id, recipient_user_id, status, created_at)
                OUTPUT INSERTED.friend_request_id, INSERTED.created_at
                VALUES (@requester_id, @recipient_id, @status, SYSDATETIME())
            `);

        const createdRequestId = insertResult.recordset[0].friend_request_id;

        // Insert Notification for recipient
        const notifRequest = new sql.Request(transaction);
        await notifRequest
            .input("user_id", sql.Int, recipientUserId)
            .input("friend_request_id", sql.Int, createdRequestId)
            .input("notification_type", sql.NVarChar(30), "FriendRequest")
            .input("title", sql.NVarChar(100), "New Friend Request")
            .input("message", sql.NVarChar(500), `${senderUser.user_name} has sent you a friend request.`)
            .input("sender_user_id", sql.Int, currentUserId)
            .query(`
                INSERT INTO Notifications (user_id, request_id, friend_request_id, notification_type, title, message, is_read, created_at, sender_user_id)
                VALUES (@user_id, NULL, @friend_request_id, @notification_type, @title, @message, 0, SYSDATETIME(), @sender_user_id)
            `);

        await transaction.commit();

        return res.status(201).json({
            success: true,
            message: "Friend request sent successfully.",
            friend_request_id: createdRequestId
        });

    } catch (error) {
        try { await transaction.rollback(); } catch (_) {}
        console.error("Send friend request error:", error);
        return res.status(500).json({ success: false, message: "Server error sending friend request.", error: error.message });
    }
});

// ============================================================
// 4. POST /api/friends/respond
// ============================================================
router.post("/respond", async (req, res) => {
    const pool = await poolPromise;
    const transaction = new sql.Transaction(pool);

    try {
        const rawUserId = req.headers["x-user-id"] || req.body.user_id;
        const currentUserId = parseInt(rawUserId, 10);
        const friendRequestId = parseInt(req.body.friend_request_id, 10);
        const action = (req.body.action || "").trim().toLowerCase();

        if (!currentUserId || isNaN(currentUserId)) {
            return res.status(401).json({ success: false, message: "Valid authenticated user ID is required." });
        }
        if (!friendRequestId || isNaN(friendRequestId)) {
            return res.status(400).json({ success: false, message: "Valid friend_request_id is required." });
        }
        if (action !== "accept" && action !== "reject") {
            return res.status(400).json({ success: false, message: "Action must be 'accept' or 'reject'." });
        }

        // Find the friend request
        const frQuery = await pool.request()
            .input("friend_request_id", sql.Int, friendRequestId)
            .query(`
                SELECT
                    fr.friend_request_id,
                    fr.requester_user_id,
                    fr.recipient_user_id,
                    fr.status,
                    u_req.user_name AS requester_name,
                    u_rec.user_name AS recipient_name
                FROM ResidentFriendRequests fr
                INNER JOIN Users u_req ON fr.requester_user_id = u_req.user_id
                INNER JOIN Users u_rec ON fr.recipient_user_id = u_rec.user_id
                WHERE fr.friend_request_id = @friend_request_id
            `);

        if (frQuery.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Friend request not found." });
        }

        const fr = frQuery.recordset[0];

        // Ensure current user is the recipient of the request
        if (fr.recipient_user_id !== currentUserId) {
            return res.status(403).json({ success: false, message: "Only the recipient can respond to this friend request." });
        }

        if (fr.status !== "Pending") {
            return res.status(400).json({ success: false, message: `This friend request is already ${fr.status.toLowerCase()}.` });
        }

        const newStatus = action === "accept" ? "Accepted" : "Rejected";

        await transaction.begin();

        // 1. Update friend request status
        const updateRequest = new sql.Request(transaction);
        await updateRequest
            .input("friend_request_id", sql.Int, friendRequestId)
            .input("status", sql.NVarChar(20), newStatus)
            .query(`
                UPDATE ResidentFriendRequests
                SET status = @status, responded_at = SYSDATETIME()
                WHERE friend_request_id = @friend_request_id
            `);

        // 2. Mark pending FriendRequest notification as read
        const markNotifRead = new sql.Request(transaction);
        await markNotifRead
            .input("user_id", sql.Int, currentUserId)
            .input("friend_request_id", sql.Int, friendRequestId)
            .query(`
                UPDATE Notifications
                SET is_read = 1
                WHERE user_id = @user_id
                  AND friend_request_id = @friend_request_id
                  AND notification_type = 'FriendRequest'
            `);

        // 3. If accepted, send notification to original requester
        if (action === "accept") {
            const acceptNotif = new sql.Request(transaction);
            await acceptNotif
                .input("user_id", sql.Int, fr.requester_user_id)
                .input("friend_request_id", sql.Int, friendRequestId)
                .input("notification_type", sql.NVarChar(30), "FriendAccepted")
                .input("title", sql.NVarChar(100), "Friend Request Accepted")
                .input("message", sql.NVarChar(500), `${fr.recipient_name} accepted your friend request.`)
                .input("sender_user_id", sql.Int, currentUserId)
                .query(`
                    INSERT INTO Notifications (user_id, request_id, friend_request_id, notification_type, title, message, is_read, created_at, sender_user_id)
                    VALUES (@user_id, NULL, @friend_request_id, @notification_type, @title, @message, 0, SYSDATETIME(), @sender_user_id)
                `);
        }

        await transaction.commit();

        return res.status(200).json({
            success: true,
            status: newStatus,
            message: action === "accept"
                ? `You and ${fr.requester_name} are now friends.`
                : "Friend request declined."
        });

    } catch (error) {
        try { await transaction.rollback(); } catch (_) {}
        console.error("Respond friend request error:", error);
        return res.status(500).json({ success: false, message: "Server error responding to friend request.", error: error.message });
    }
});

// ============================================================
// 5. POST /api/friends/share-service
// Step 3 & 4: Original user (Provider or Resident) shares service with an accepted friend.
// Stores pending arrangement in ResidentNeighbourArrangements and notifies the friend.
// ============================================================
router.post("/share-service", async (req, res) => {
    const pool = await poolPromise;
    const transaction = new sql.Transaction(pool);

    try {
        const rawUserId = req.headers["x-user-id"] || req.body.user_id;
        const currentUserId = parseInt(rawUserId, 10);
        const {
            service_request_id,
            friend_user_id,
            service_date,
            shift_title,
            instructions,
            selected_days,
            quantity,
            delivery_address
        } = req.body;

        const requestId = parseInt(service_request_id, 10);
        const recipientUserId = parseInt(friend_user_id, 10);

        if (!currentUserId || isNaN(currentUserId)) {
            return res.status(401).json({ success: false, message: "Valid authenticated user ID is required." });
        }
        if (!requestId || isNaN(requestId)) {
            return res.status(400).json({ success: false, message: "Valid service_request_id is required." });
        }
        if (!recipientUserId || isNaN(recipientUserId)) {
            return res.status(400).json({ success: false, message: "Valid friend_user_id is required." });
        }
        if (currentUserId === recipientUserId) {
            return res.status(400).json({ success: false, message: "You cannot share a service with yourself." });
        }

        // 1. Verify that friend is an Accepted friend
        const friendCheck = await pool.request()
            .input("u1", sql.Int, currentUserId)
            .input("u2", sql.Int, recipientUserId)
            .query(`
                SELECT friend_request_id, status
                FROM ResidentFriendRequests
                WHERE ((requester_user_id = @u1 AND recipient_user_id = @u2)
                    OR (requester_user_id = @u2 AND recipient_user_id = @u1))
                  AND status = 'Accepted'
            `);

        if (friendCheck.recordset.length === 0) {
            return res.status(403).json({
                success: false,
                message: "You can only share services with users who are your accepted friends."
            });
        }

        // 2. Fetch original service request details
        const srQuery = await pool.request()
            .input("request_id", sql.Int, requestId)
            .query(`
                SELECT
                    sr.request_id,
                    sr.resident_id,
                    sr.provider_id,
                    sr.sub_service_id,
                    sr.start_date,
                    sr.selected_days,
                    sr.from_time,
                    sr.to_time,
                    sr.status,
                    sr.service_price,
                    sr.price_unit,
                    s.name AS service_name,
                    s.unit AS subservice_unit,
                    u_prov.user_name AS provider_name,
                    sp.user_id AS provider_user_id,
                    u_res.user_name AS resident_name,
                    a_res.area AS resident_area,
                    a_res.city AS resident_city,
                    a_res.title AS house_name
                FROM ServiceRequests sr
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
                INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
                INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
                LEFT JOIN Addresses a_res ON u_res.user_id = a_res.user_id
                WHERE sr.request_id = @request_id
            `);

        if (srQuery.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Service request not found." });
        }

        const sr = srQuery.recordset[0];
        const lifecycle = getLifecycleInfo(sr.selected_days);
        if (lifecycle.is_paused || lifecycle.is_ended) {
            return res.status(400).json({
                success: false,
                message: lifecycle.is_ended
                    ? "This subscription has ended and can no longer be shared."
                    : "This subscription is paused pending an unsubscribe request."
            });
        }

        // Ensure current user is the owner: either the resident or the service provider
        const isResidentOwner = (sr.resident_id === currentUserId);
        const isProviderOwner = (sr.provider_user_id === currentUserId || sr.provider_id === currentUserId);

        if (!isResidentOwner && !isProviderOwner) {
            return res.status(403).json({
                success: false,
                message: "Unauthorized: You do not own or serve this service request."
            });
        }

        // Fetch sender and recipient names
        const usersQuery = await pool.request()
            .input("sender_id", sql.Int, currentUserId)
            .input("recipient_id", sql.Int, recipientUserId)
            .query("SELECT user_id, user_name, role FROM Users WHERE user_id IN (@sender_id, @recipient_id)");

        const senderUser = usersQuery.recordset.find(u => u.user_id === currentUserId);
        const recipientUser = usersQuery.recordset.find(u => u.user_id === recipientUserId);

        if (!recipientUser) {
            return res.status(404).json({ success: false, message: "Selected friend not found." });
        }

        const isResidentToResident =
            (senderUser && (senderUser.role || "").toUpperCase().trim() === "RESIDENT") &&
            (recipientUser && (recipientUser.role || "").toUpperCase().trim() === "RESIDENT") &&
            isResidentOwner;

        const targetDate = service_date || getCachedClockSnapshot().app_date;

        // Normalize selected_days if sent from client (array of weekday strings or comma-separated)
        let normalizedSelectedDays = [];
        if (Array.isArray(selected_days)) {
            normalizedSelectedDays = selected_days.map(d => d.toString().trim()).filter(Boolean);
        } else if (typeof selected_days === 'string' && selected_days.trim().length > 0) {
            normalizedSelectedDays = selected_days.split(',').map(d => d.trim()).filter(Boolean);
        }

        let effectiveDeliveryAddress = delivery_address ? delivery_address.toString().trim() : "";

        if (isResidentToResident) {
            // Resident-to-Resident sharing:
            // 1. Validate at least one delivery day is chosen (do not enforce Provider's customer-day rule).
            if (normalizedSelectedDays.length === 0) {
                return res.status(400).json({
                    success: false,
                    message: "Please select at least one delivery day to share with your friend."
                });
            }

            // 2. Always verify and retrieve Resident B's saved delivery address from Addresses table
            const recAddrRes = await pool.request()
                .input("recipient_id", sql.Int, recipientUserId)
                .query(`
                    SELECT TOP 1 address_id, title, area, city, province, country, latitude, longitude
                    FROM Addresses
                    WHERE user_id = @recipient_id
                    ORDER BY address_id DESC
                `);

            if (recAddrRes.recordset.length === 0) {
                return res.status(400).json({
                    success: false,
                    message: `${recipientUser.user_name} does not have a saved delivery address yet.`
                });
            }

            const recAddr = recAddrRes.recordset[0];
            const recAddrParts = [
                recAddr.title,
                recAddr.area,
                recAddr.city,
                recAddr.province
            ]
                .map(v => (v || "").toString().trim())
                .filter(v => v.length > 0 && v !== "Not available");
            const dbRecipientAddress = recAddrParts.join(", ");
            if (!dbRecipientAddress) {
                return res.status(400).json({
                    success: false,
                    message: `${recipientUser.user_name} does not have a valid saved delivery address.`
                });
            }
            // Enforce Resident B's saved destination address rather than Resident A's or Provider's address
            effectiveDeliveryAddress = dbRecipientAddress;
        } else {
            // Provider-side validation:
            // The Original Provider's selected customer's subscription weekdays are the source of truth for the shared delivery.
            if (sr.selected_days) {
                let parsedDays = null;
                if (typeof sr.selected_days === 'string' && (sr.selected_days.startsWith('{') || sr.selected_days.startsWith('['))) {
                    try {
                        parsedDays = JSON.parse(sr.selected_days);
                    } catch (_) {
                        parsedDays = null;
                    }
                } else if (typeof sr.selected_days === 'object' && sr.selected_days !== null) {
                    parsedDays = sr.selected_days;
                }

                try {
                    let scheduledWeekdays = [];

                    if (parsedDays && typeof parsedDays === 'object') {
                        if (parsedDays.repeat_type && parsedDays.repeat_type.toLowerCase() === 'daily') {
                            scheduledWeekdays = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];
                        } else if (Array.isArray(parsedDays.days) && parsedDays.days.length > 0) {
                            scheduledWeekdays = parsedDays.days.map(d => {
                                if (typeof d === 'string') return d.trim().toLowerCase();
                                if (d && typeof d === 'object') {
                                    return (d.day_title || d.day || d.name || '').toString().trim().toLowerCase();
                                }
                                return '';
                            }).filter(Boolean);
                        } else if (Array.isArray(parsedDays) && parsedDays.length > 0) {
                            scheduledWeekdays = parsedDays.map(d => {
                                if (typeof d === 'string') return d.trim().toLowerCase();
                                if (d && typeof d === 'object') {
                                    return (d.day_title || d.day || d.name || '').toString().trim().toLowerCase();
                                }
                                return '';
                            }).filter(Boolean);
                        }

                        if (Array.isArray(parsedDays.selected_dates) && parsedDays.selected_dates.length > 0) {
                            const dateWeekdays = parsedDays.selected_dates.map(dateStr => {
                                try {
                                    return new Date(dateStr + 'T00:00:00').toLocaleDateString('en-US', { weekday: 'long' }).toLowerCase();
                                } catch (_) { return ''; }
                            }).filter(Boolean);
                            scheduledWeekdays = Array.from(new Set([...scheduledWeekdays, ...dateWeekdays]));
                        }
                    } else if (typeof sr.selected_days === 'string' && !sr.selected_days.startsWith('{') && !sr.selected_days.startsWith('[')) {
                        scheduledWeekdays = sr.selected_days.split(',').map(d => d.trim().toLowerCase()).filter(Boolean);
                    }

                    // If explicit delivery days were selected by the provider, verify they belong to this subscription
                    if (normalizedSelectedDays.length > 0 && scheduledWeekdays.length > 0) {
                        const invalidDays = normalizedSelectedDays.filter(
                            d => !scheduledWeekdays.includes(d.toLowerCase())
                        );
                        if (invalidDays.length > 0) {
                            return res.status(400).json({
                                success: false,
                                message: `Selected day(s) (${invalidDays.join(', ')}) are not scheduled delivery days for this subscription. Customer's scheduled days are: ${scheduledWeekdays.join(', ')}.`
                            });
                        }
                    }

                    // Validate that targetDate corresponds to one of the selected/scheduled days
                    if (parsedDays && Array.isArray(parsedDays.selected_dates) && parsedDays.selected_dates.length > 0) {
                        if (!parsedDays.selected_dates.includes(targetDate)) {
                            return res.status(400).json({
                                success: false,
                                message: `Selected date ${targetDate} is not a scheduled delivery date for this service.`
                            });
                        }
                    } else if (scheduledWeekdays.length > 0) {
                        const targetDayOfWeek = new Date(targetDate + 'T00:00:00').toLocaleDateString('en-US', { weekday: 'long' });
                        const allowedDays = normalizedSelectedDays.length > 0
                            ? normalizedSelectedDays.map(d => d.toLowerCase())
                            : scheduledWeekdays;

                        if (!allowedDays.includes(targetDayOfWeek.toLowerCase())) {
                            return res.status(400).json({
                                success: false,
                                message: `Selected date ${targetDate} falls on ${targetDayOfWeek}, which is not among the chosen delivery days (${allowedDays.join(', ')}).`
                            });
                        }
                    }
                } catch (_) {}
            }
        }

        // 3. Prevent duplicate active or pending arrangements for this service date & friend
        const duplicateCheck = await pool.request()
            .input("req_id", sql.Int, requestId)
            .input("recipient_id", sql.Int, recipientUserId)
            .input("service_date", sql.Date, targetDate)
            .query(`
                SELECT arrangement_id, status
                FROM ResidentNeighbourArrangements
                WHERE service_request_id = @req_id
                  AND recipient_user_id = @recipient_id
                  AND service_date = @service_date
                  AND status IN ('Pending', 'Accepted')
            `);

        if (duplicateCheck.recordset.length > 0) {
            const existing = duplicateCheck.recordset[0];
            return res.status(409).json({
                success: false,
                message: `An alternative request for this service on ${targetDate} is already ${existing.status.toLowerCase()}.`
            });
        }

        await transaction.begin();

        const effectiveShift = shift_title || (isResidentToResident ? "Morning Shift" : "Alternative Service");
        const metaDetails = [];
        if (normalizedSelectedDays.length > 0) metaDetails.push(`Days: ${normalizedSelectedDays.join('/')}`);
        if (quantity && quantity.toString().trim().length > 0) metaDetails.push(`Qty: ${quantity.toString().trim()}`);
        if (effectiveDeliveryAddress) metaDetails.push(`Addr: ${effectiveDeliveryAddress}`);
        if (instructions && instructions.toString().trim().length > 0) metaDetails.push(`Notes: ${instructions.toString().trim()}`);
        const effectiveInstructions = metaDetails.length > 0 ? metaDetails.join(' | ') : (instructions || "");

        // 4. Insert into ResidentNeighbourArrangements
        const insertArrangement = new sql.Request(transaction);
        const arrResult = await insertArrangement
            .input("requester_id", sql.Int, currentUserId)
            .input("recipient_id", sql.Int, recipientUserId)
            .input("service_request_id", sql.Int, requestId)
            .input("service_date", sql.Date, targetDate)
            .input("shift_title", sql.NVarChar(50), effectiveShift.substring(0, 50))
            .input("status", sql.NVarChar(20), "Pending")
            .query(`
                INSERT INTO ResidentNeighbourArrangements (
                    requester_user_id,
                    recipient_user_id,
                    service_request_id,
                    service_date,
                    shift_title,
                    status,
                    created_at
                )
                OUTPUT INSERTED.arrangement_id
                VALUES (
                    @requester_id,
                    @recipient_id,
                    @service_request_id,
                    @service_date,
                    @shift_title,
                    @status,
                    SYSDATETIME()
                )
            `);

        const createdArrangementId = arrResult.recordset[0].arrangement_id;

        if (isResidentToResident) {
            let parsedMeta = {};
            try {
                if (sr.selected_days && (sr.selected_days.startsWith("{") || sr.selected_days.startsWith("["))) {
                    const tmp = JSON.parse(sr.selected_days);
                    parsedMeta = Array.isArray(tmp) ? { days: tmp } : (tmp || {});
                }
            } catch (_) {
                parsedMeta = {};
            }
            if (!parsedMeta.shared_arrangements || typeof parsedMeta.shared_arrangements !== "object") {
                parsedMeta.shared_arrangements = {};
            }
            parsedMeta.shared_arrangements[String(createdArrangementId)] = {
                arrangement_id: createdArrangementId,
                requester_user_id: currentUserId,
                requester_name: senderUser.user_name,
                recipient_user_id: recipientUserId,
                recipient_name: recipientUser.user_name,
                selected_days: normalizedSelectedDays,
                quantity: (quantity || "1").toString().trim(),
                shift_title: effectiveShift,
                delivery_address: effectiveDeliveryAddress,
                instructions: (instructions || "").toString().trim(),
                service_date: targetDate,
                status: "Pending",
                created_at: new Date().toISOString()
            };
            const updateMeta = new sql.Request(transaction);
            await updateMeta
                .input("req_id", sql.Int, requestId)
                .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(parsedMeta))
                .query("UPDATE ServiceRequests SET selected_days = @selected_days WHERE request_id = @req_id");
        }

        // 5. Send Notification to Alternative User (Friend)
        const qtySuffix = quantity ? ` (${quantity})` : "";
        let notifMsg = `${senderUser.user_name} has shared an alternative delivery request for ${sr.service_name}${qtySuffix} with you on ${targetDate}.`;
        if (effectiveInstructions) {
            notifMsg += ` [${effectiveInstructions}]`;
        }
        if (notifMsg.length > 500) {
            notifMsg = notifMsg.substring(0, 497) + "...";
        }

        const insertNotif = new sql.Request(transaction);
        await insertNotif
            .input("user_id", sql.Int, recipientUserId)
            .input("request_id", sql.Int, requestId)
            .input("notification_type", sql.NVarChar(30), "AlternativeProposed")
            .input("title", sql.NVarChar(100), "Alternative Service Request")
            .input("message", sql.NVarChar(500), notifMsg)
            .input("sender_user_id", sql.Int, currentUserId)
            .input("service_date", sql.Date, targetDate)
            .input("related_notif_id", sql.Int, createdArrangementId)
            .query(`
                INSERT INTO Notifications (
                    user_id,
                    request_id,
                    notification_type,
                    title,
                    message,
                    is_read,
                    created_at,
                    service_date,
                    sender_user_id,
                    related_notification_id
                )
                VALUES (
                    @user_id,
                    @request_id,
                    @notification_type,
                    @title,
                    @message,
                    0,
                    SYSDATETIME(),
                    @service_date,
                    @sender_user_id,
                    @related_notif_id
                )
            `);

        await transaction.commit();

        return res.status(201).json({
            success: true,
            message: `Alternative service request successfully shared with ${recipientUser.user_name}.`,
            arrangement_id: createdArrangementId,
            service_request_id: requestId,
            service_name: sr.service_name,
            service_date: targetDate,
            recipient: {
                user_id: recipientUser.user_id,
                user_name: recipientUser.user_name,
                role: recipientUser.role
            }
        });

    } catch (error) {
        try { await transaction.rollback(); } catch (_) {}
        console.error("Share service error:", error);
        return res.status(500).json({ success: false, message: "Server error sharing service.", error: error.message });
    }
});

// Helper function to expire pending arrangements older than 24 hours
async function expirePendingArrangements(pool) {
    try {
        const expiredRes = await pool.request().query(`
            SELECT
                rna.arrangement_id,
                rna.requester_user_id,
                rna.recipient_user_id,
                rna.service_request_id,
                CONVERT(varchar(10), rna.service_date, 120) AS service_date,
                s.name AS service_name,
                u_rec.user_name AS recipient_name
            FROM ResidentNeighbourArrangements rna
            INNER JOIN ServiceRequests sr ON rna.service_request_id = sr.request_id
            INNER JOIN SubService s ON sr.sub_service_id = s.Id
            INNER JOIN Users u_rec ON rna.recipient_user_id = u_rec.user_id
            WHERE rna.status = 'Pending'
              AND rna.created_at < DATEADD(hour, -24, SYSDATETIME())
        `);

        for (const item of expiredRes.recordset) {
            await pool.request()
                .input("arr_id", sql.Int, item.arrangement_id)
                .query(`UPDATE ResidentNeighbourArrangements SET status = 'Expired' WHERE arrangement_id = @arr_id`);

            // Notify Original Provider
            await pool.request()
                .input("user_id", sql.Int, item.requester_user_id)
                .input("request_id", sql.Int, item.service_request_id)
                .input("notification_type", sql.NVarChar(30), "AlternativeExpired")
                .input("title", sql.NVarChar(100), "Alternative Request Expired")
                .input("message", sql.NVarChar(500), `The alternative request for ${item.service_name} on ${item.service_date} expired because ${item.recipient_name} did not respond within 24 hours. The original delivery remains with you.`)
                .input("service_date", sql.Date, item.service_date)
                .input("related_notif_id", sql.Int, item.arrangement_id)
                .query(`
                    INSERT INTO Notifications (
                        user_id, request_id, notification_type, title, message, is_read, created_at, service_date, related_notification_id
                    ) VALUES (
                        @user_id, @request_id, @notification_type, @title, @message, 0, SYSDATETIME(), @service_date, @related_notif_id
                    )
                `);

            // Mark pending notification for alternative provider as read
            await pool.request()
                .input("user_id", sql.Int, item.recipient_user_id)
                .input("req_id", sql.Int, item.service_request_id)
                .input("service_date", sql.Date, item.service_date)
                .query(`
                    UPDATE Notifications
                    SET is_read = 1
                    WHERE user_id = @user_id
                      AND request_id = @req_id
                      AND (service_date = @service_date OR service_date IS NULL)
                      AND notification_type = 'AlternativeProposed'
                `);
        }
    } catch (e) {
        console.error("Error expiring pending arrangements:", e);
    }
}
// Step 5: Receiving friend responds (accept / reject) to shared alternative service.
// Saves alternative assignment, updates visit_statuses, notifies original user.
// ============================================================
router.post("/respond-service", async (req, res) => {
    const pool = await poolPromise;
    const transaction = new sql.Transaction(pool);

    try {
        const rawUserId = req.headers["x-user-id"] || req.body.user_id;
        const currentUserId = parseInt(rawUserId, 10);
        const {
            arrangement_id,
            service_request_id,
            service_date,
            action // 'accept' or 'reject'
        } = req.body;

        if (!currentUserId || isNaN(currentUserId)) {
            return res.status(401).json({ success: false, message: "Valid authenticated user ID is required." });
        }

        const normalizedAction = (action || "").trim().toLowerCase();
        if (normalizedAction !== "accept" && normalizedAction !== "reject") {
            return res.status(400).json({ success: false, message: "Action must be 'accept' or 'reject'." });
        }

        // Run expiry on pending arrangements older than 24 hours
        await expirePendingArrangements(pool);

        // Find arrangement either by arrangement_id or by (service_request_id + service_date + current user)
        let arrangement = null;
        if (arrangement_id) {
            const arrRes = await pool.request()
                .input("arr_id", sql.Int, parseInt(arrangement_id, 10))
                .query(`
                    SELECT * FROM ResidentNeighbourArrangements
                    WHERE arrangement_id = @arr_id
                `);
            if (arrRes.recordset.length > 0) arrangement = arrRes.recordset[0];
        }

        if (!arrangement && service_request_id && service_date) {
            const arrRes = await pool.request()
                .input("req_id", sql.Int, parseInt(service_request_id, 10))
                .input("service_date", sql.Date, service_date)
                .input("user_id", sql.Int, currentUserId)
                .query(`
                    SELECT TOP 1 * FROM ResidentNeighbourArrangements
                    WHERE service_request_id = @req_id
                      AND service_date = @service_date
                      AND recipient_user_id = @user_id
                    ORDER BY arrangement_id DESC
                `);
            if (arrRes.recordset.length > 0) arrangement = arrRes.recordset[0];
        }

        if (!arrangement) {
            return res.status(404).json({ success: false, message: "Alternative service arrangement not found." });
        }

        // Verify that current user is the recipient of the shared service
        if (arrangement.recipient_user_id !== currentUserId) {
            return res.status(403).json({ success: false, message: "Unauthorized: You are not the recipient of this arrangement." });
        }

        if (arrangement.status !== "Pending") {
            return res.status(400).json({
                success: false,
                message: `This arrangement has already been ${arrangement.status.toLowerCase()}.`
            });
        }

        const requestId = arrangement.service_request_id;
        const targetDate = typeof arrangement.service_date === 'string'
            ? arrangement.service_date.substring(0, 10)
            : new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Karachi' }).format(new Date(arrangement.service_date));

        // Fetch original ServiceRequest
        const srRes = await pool.request()
            .input("req_id", sql.Int, requestId)
            .query(`
                SELECT
                    sr.request_id,
                    sr.resident_id,
                    sr.provider_id,
                    sr.selected_days,
                    s.name AS service_name,
                    sp.user_id AS provider_user_id,
                    u_res.user_name AS resident_name,
                    u_prov.user_name AS provider_name
                FROM ServiceRequests sr
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN ServiceProviders sp ON sr.provider_id = sp.provider_id
                INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
                INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
                WHERE sr.request_id = @req_id
            `);

        if (srRes.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Original service request not found." });
        }
        const sr = srRes.recordset[0];

        // Fetch current user (friend) details and requester details
        const uRes = await pool.request()
            .input("user_id", sql.Int, currentUserId)
            .input("req_user_id", sql.Int, arrangement.requester_user_id)
            .query("SELECT user_id, user_name, role FROM Users WHERE user_id IN (@user_id, @req_user_id)");
        const currentUser = uRes.recordset.find(u => u.user_id === currentUserId);
        const requesterUser = uRes.recordset.find(u => u.user_id === arrangement.requester_user_id);

        const isResidentToResident =
            (requesterUser && (requesterUser.role || "").toUpperCase().trim() === "RESIDENT") &&
            (currentUser && (currentUser.role || "").toUpperCase().trim() === "RESIDENT");

        const newArrangementStatus = normalizedAction === "accept" ? "Accepted" : "Rejected";

        await transaction.begin();

        // 1. Update ResidentNeighbourArrangements status
        const updateArr = new sql.Request(transaction);
        await updateArr
            .input("arr_id", sql.Int, arrangement.arrangement_id)
            .input("status", sql.NVarChar(20), newArrangementStatus)
            .query(`
                UPDATE ResidentNeighbourArrangements
                SET status = @status, responded_at = SYSDATETIME()
                WHERE arrangement_id = @arr_id
            `);

        // 2. If accepted (or declined on Resident side), persist schedule/status cleanly
        if (isResidentToResident) {
            let parsed = {};
            try {
                const tmp = JSON.parse(sr.selected_days || "{}");
                parsed = Array.isArray(tmp) ? { days: tmp } : (tmp || {});
            } catch (e) {
                parsed = {};
            }
            if (!parsed.shared_arrangements || typeof parsed.shared_arrangements !== "object") {
                parsed.shared_arrangements = {};
            }

            const arrKey = String(arrangement.arrangement_id);
            const existingEntry = parsed.shared_arrangements[arrKey] || {};

            // Prevent duplicate accepted schedule entries for same arrangement
            if (normalizedAction === "accept" && existingEntry.status === "Accepted") {
                await transaction.rollback();
                return res.status(400).json({
                    success: false,
                    message: "This shared service has already been accepted and added to your Weekly Schedule."
                });
            }

            // Retrieve Resident B's latest saved address if not already recorded
            let destAddress = existingEntry.delivery_address || "";
            if (!destAddress) {
                const recAddrRes = await new sql.Request(transaction)
                    .input("rec_id", sql.Int, currentUserId)
                    .query(`
                        SELECT TOP 1 title, area, city, province
                        FROM Addresses
                        WHERE user_id = @rec_id
                        ORDER BY address_id DESC
                    `);
                if (recAddrRes.recordset.length > 0) {
                    const ra = recAddrRes.recordset[0];
                    destAddress = [ra.title, ra.area, ra.city, ra.province]
                        .map(v => (v || "").toString().trim())
                        .filter(v => v.length > 0 && v !== "Not available")
                        .join(", ");
                }
            }

            parsed.shared_arrangements[arrKey] = {
                ...existingEntry,
                arrangement_id: arrangement.arrangement_id,
                requester_user_id: arrangement.requester_user_id,
                requester_name: requesterUser.user_name,
                recipient_user_id: currentUser.user_id,
                recipient_name: currentUser.user_name,
                shift_title: existingEntry.shift_title || arrangement.shift_title || "Morning Shift",
                delivery_address: destAddress,
                service_date: targetDate,
                status: normalizedAction === "accept" ? "Accepted" : "Declined",
                responded_at: new Date().toISOString()
            };

            const updateSR = new sql.Request(transaction);
            await updateSR
                .input("req_id", sql.Int, requestId)
                .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
                .query("UPDATE ServiceRequests SET selected_days = @selected_days WHERE request_id = @req_id");
        } else if (normalizedAction === "accept") {
            let parsed = {};
            try {
                parsed = JSON.parse(sr.selected_days || "{}");
            } catch (e) {
                parsed = {};
            }
            if (!parsed.visit_statuses) parsed.visit_statuses = {};

            parsed.visit_statuses[targetDate] = {
                status: "Alternative Assigned",
                actual_provider_id: currentUser.user_id,
                alternative_user_id: currentUser.user_id,
                alternative_user_name: currentUser.user_name,
                alternative_user_role: currentUser.role,
                assigned_by_user_id: arrangement.requester_user_id,
                shift_title: arrangement.shift_title || "Alternative Service",
                arrangement_id: arrangement.arrangement_id,
                assigned_at: new Date().toISOString()
            };

            const updateSR = new sql.Request(transaction);
            await updateSR
                .input("req_id", sql.Int, requestId)
                .input("selected_days", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
                .query("UPDATE ServiceRequests SET selected_days = @selected_days WHERE request_id = @req_id");
        }

        // 3. Mark the incoming AlternativeProposed notification as read
        const markNotif = new sql.Request(transaction);
        await markNotif
            .input("user_id", sql.Int, currentUserId)
            .input("req_id", sql.Int, requestId)
            .input("service_date", sql.Date, targetDate)
            .query(`
                UPDATE Notifications
                SET is_read = 1
                WHERE user_id = @user_id
                  AND request_id = @req_id
                  AND (service_date = @service_date OR service_date IS NULL)
                  AND notification_type = 'AlternativeProposed'
            `);

        // 4. Send Notification back to the original requester
        const notifType = normalizedAction === "accept" ? "AlternativeAccepted" : "AlternativeRejected";
        const notifTitle = normalizedAction === "accept" ? "Alternative Service Accepted" : "Alternative Service Declined";
        const notifMsg = normalizedAction === "accept"
            ? `${currentUser.user_name} accepted the alternative service for ${sr.service_name} on ${targetDate}.`
            : `${currentUser.user_name} declined the alternative service request for ${sr.service_name} on ${targetDate}.`;

        const returnNotif = new sql.Request(transaction);
        await returnNotif
            .input("user_id", sql.Int, arrangement.requester_user_id)
            .input("request_id", sql.Int, requestId)
            .input("notification_type", sql.NVarChar(30), notifType)
            .input("title", sql.NVarChar(100), notifTitle)
            .input("message", sql.NVarChar(500), notifMsg)
            .input("sender_user_id", sql.Int, currentUserId)
            .input("service_date", sql.Date, targetDate)
            .input("related_notif_id", sql.Int, arrangement.arrangement_id)
            .query(`
                INSERT INTO Notifications (
                    user_id,
                    request_id,
                    notification_type,
                    title,
                    message,
                    is_read,
                    created_at,
                    service_date,
                    sender_user_id,
                    related_notification_id
                )
                VALUES (
                    @user_id,
                    @request_id,
                    @notification_type,
                    @title,
                    @message,
                    0,
                    SYSDATETIME(),
                    @service_date,
                    @sender_user_id,
                    @related_notif_id
                )
            `);

        // 5. For Provider-to-Provider sharing, if accepted, send INFORMATIONAL notification to Resident (NO approval needed)
        if (!isResidentToResident && normalizedAction === "accept" && sr.resident_id) {
            const shiftName = arrangement.shift_title || "scheduled shift";
            const resNotifMsg = `Your ${sr.service_name} delivery on ${targetDate} (${shiftName}) will be handled by ${currentUser.user_name} instead of ${sr.provider_name}.`;

            const residentNotif = new sql.Request(transaction);
            await residentNotif
                .input("resident_user_id", sql.Int, sr.resident_id)
                .input("request_id", sql.Int, requestId)
                .input("notification_type", sql.NVarChar(30), "AlternativeAssigned")
                .input("title", sql.NVarChar(100), "Service Update: Co-Service Provider Assigned")
                .input("message", sql.NVarChar(500), resNotifMsg)
                .input("sender_user_id", sql.Int, currentUserId)
                .input("service_date", sql.Date, targetDate)
                .input("related_notif_id", sql.Int, arrangement.arrangement_id)
                .query(`
                    INSERT INTO Notifications (
                        user_id,
                        request_id,
                        notification_type,
                        title,
                        message,
                        is_read,
                        created_at,
                        service_date,
                        sender_user_id,
                        related_notification_id
                    )
                    VALUES (
                        @resident_user_id,
                        @request_id,
                        @notification_type,
                        @title,
                        @message,
                        0,
                        SYSDATETIME(),
                        @service_date,
                        @sender_user_id,
                        @related_notif_id
                    )
                `);
        }

        await transaction.commit();

        return res.status(200).json({
            success: true,
            status: normalizedAction === "accept" ? "Accepted" : (isResidentToResident ? "Declined" : "Rejected"),
            message: normalizedAction === "accept"
                ? `You have accepted the alternative service for ${sr.service_name}.`
                : "You declined the alternative service request."
        });

    } catch (error) {
        try { await transaction.rollback(); } catch (_) {}
        console.error("Respond service error:", error);
        return res.status(500).json({ success: false, message: "Server error responding to alternative service.", error: error.message });
    }
});

// ============================================================
// 6b. POST /api/friends/arrangement/:arrangementId/received
// Alternate Provider / Friend marks a shared delivery as Received
// and sends a deduplicated notification to the Original Resident.
// ============================================================
router.post("/arrangement/:arrangementId/received", async (req, res) => {
    const arrangementId = parseInt(req.params.arrangementId, 10);
    const rawUserId = req.headers["x-user-id"] || req.body.user_id;
    const currentUserId = parseInt(rawUserId, 10);

    if (!arrangementId || isNaN(arrangementId)) {
        return res.status(400).json({ success: false, message: "Valid arrangementId is required." });
    }
    if (!currentUserId || isNaN(currentUserId)) {
        return res.status(401).json({ success: false, message: "Valid authenticated user ID is required." });
    }

    const pool = await poolPromise;
    const transaction = new sql.Transaction(pool);

    try {
        await transaction.begin();

        const arrRes = await new sql.Request(transaction)
            .input("arr_id", sql.Int, arrangementId)
            .query(`
                SELECT
                    rna.arrangement_id,
                    rna.requester_user_id,
                    rna.recipient_user_id,
                    rna.service_request_id,
                    CONVERT(varchar(10), rna.service_date, 120) AS service_date,
                    rna.status,
                    sr.resident_id,
                    sr.selected_days,
                    s.name AS service_name,
                    u_rec.user_name AS recipient_name
                FROM ResidentNeighbourArrangements rna WITH (UPDLOCK, HOLDLOCK)
                INNER JOIN ServiceRequests sr WITH (UPDLOCK, HOLDLOCK) ON rna.service_request_id = sr.request_id
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN Users u_rec ON rna.recipient_user_id = u_rec.user_id
                WHERE rna.arrangement_id = @arr_id
            `);

        if (arrRes.recordset.length === 0) {
            await transaction.rollback();
            return res.status(404).json({ success: false, message: "Arrangement not found." });
        }

        const arr = arrRes.recordset[0];
        if (arr.recipient_user_id !== currentUserId) {
            await transaction.rollback();
            return res.status(403).json({
                success: false,
                message: "Unauthorized: only the assigned Alternate Provider can mark this delivery as received."
            });
        }
        if ((arr.status || "").toLowerCase() !== "accepted") {
            await transaction.rollback();
            return res.status(400).json({
                success: false,
                message: `Cannot mark delivery received when arrangement status is ${arr.status}.`
            });
        }

        const targetDate = arr.service_date || getCachedClockSnapshot().app_date;
        const nowIso = new Date().toISOString();

        let parsed = {};
        try {
            if (arr.selected_days && (arr.selected_days.startsWith("{") || arr.selected_days.startsWith("["))) {
                const tmp = JSON.parse(arr.selected_days);
                parsed = Array.isArray(tmp) ? { days: tmp } : (tmp || {});
            }
        } catch (_) {
            parsed = {};
        }

        if (!parsed.visit_statuses || typeof parsed.visit_statuses !== "object") {
            parsed.visit_statuses = {};
        }
        parsed.visit_statuses[targetDate] = {
            ...(parsed.visit_statuses[targetDate] || {}),
            status: "Received",
            received_at: (parsed.visit_statuses[targetDate] && parsed.visit_statuses[targetDate].received_at) || nowIso,
            received_by_user_id: currentUserId,
            received_by_name: arr.recipient_name,
            alternative_user_id: currentUserId,
            alternative_user_name: arr.recipient_name,
            assigned_by_user_id: arr.requester_user_id,
            arrangement_id: arr.arrangement_id,
            updated_at: nowIso,
        };

        const arrKey = String(arr.arrangement_id);
        if (parsed.shared_arrangements && parsed.shared_arrangements[arrKey]) {
            parsed.shared_arrangements[arrKey] = {
                ...parsed.shared_arrangements[arrKey],
                delivery_status: "Received",
                received_at: parsed.shared_arrangements[arrKey].received_at || nowIso,
                received_by_user_id: currentUserId,
            };
        }

        await new sql.Request(transaction)
            .input("req_id", sql.Int, arr.service_request_id)
            .input("sd", sql.NVarChar(sql.MAX), JSON.stringify(parsed))
            .query("UPDATE ServiceRequests SET selected_days = @sd WHERE request_id = @req_id");

        const origResidentId = arr.resident_id || arr.requester_user_id;
        const notifMsg = "Your Alternate Provider has received your service delivery.";

        await new sql.Request(transaction)
            .input("user_id", sql.Int, origResidentId)
            .input("request_id", sql.Int, arr.service_request_id)
            .input("service_date", sql.Date, targetDate)
            .input("notification_type", sql.NVarChar(30), "ServiceArrived")
            .input("title", sql.NVarChar(100), "Delivery Received by Alternate Provider")
            .input("message", sql.NVarChar(500), notifMsg)
            .input("sender_user_id", sql.Int, currentUserId)
            .input("related_notif_id", sql.Int, arr.arrangement_id)
            .query(`
                IF NOT EXISTS (
                    SELECT 1 FROM Notifications
                    WHERE user_id = @user_id
                      AND request_id = @request_id
                      AND service_date = @service_date
                      AND notification_type = @notification_type
                      AND message = @message
                )
                BEGIN
                    INSERT INTO Notifications (
                        user_id, request_id, notification_type, title, message,
                        is_read, created_at, service_date, sender_user_id, related_notification_id
                    )
                    VALUES (
                        @user_id, @request_id, @notification_type, @title, @message,
                        0, SYSDATETIME(), @service_date, @sender_user_id, @related_notif_id
                    )
                END
            `);

        await transaction.commit();
        return res.status(200).json({
            success: true,
            status: "Received",
            delivery_status: "Received by Alternate Provider",
            service_date: targetDate,
            message: "Delivery marked as received."
        });
    } catch (error) {
        try { await transaction.rollback(); } catch (_) {}
        console.error("Mark arrangement received error:", error);
        return res.status(500).json({ success: false, message: "Server error marking delivery received.", error: error.message });
    }
});

// ============================================================
// 7. GET /api/friends/shared-details/:arrangementId
// View details of shared alternative service
// ============================================================
router.get("/shared-details/:arrangementId", async (req, res) => {
    try {
        const arrangementId = parseInt(req.params.arrangementId, 10);
        if (!arrangementId || isNaN(arrangementId)) {
            return res.status(400).json({ success: false, message: "Valid arrangement ID is required." });
        }

        const pool = await poolPromise;
        await expirePendingArrangements(pool);
        const result = await pool.request()
            .input("arr_id", sql.Int, arrangementId)
            .query(`
                SELECT
                    rna.arrangement_id,
                    rna.requester_user_id,
                    rna.recipient_user_id,
                    rna.service_request_id,
                    CONVERT(varchar(10), rna.service_date, 120) AS service_date,
                    rna.shift_title,
                    rna.status AS arrangement_status,
                    rna.created_at,
                    sr.sub_service_id,
                    s.name AS service_name,
                    sr.from_time,
                    sr.to_time,
                    sr.resident_id,
                    sr.provider_id,
                    u_req.user_name AS requester_name,
                    u_req.user_image AS requester_image,
                    u_rec.user_name AS recipient_name,
                    u_rec.user_image AS recipient_image,
                    u_prov.user_name AS provider_name,
                    u_prov.user_image AS provider_image,
                    u_res.user_name AS resident_name,
                    u_res.user_image AS resident_image,
                    a_res.area,
                    a_res.city,
                    a_res.province,
                    a_res.title AS address_title
                FROM ResidentNeighbourArrangements rna
                INNER JOIN ServiceRequests sr ON rna.service_request_id = sr.request_id
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN ServiceProviders sp ON sr.provider_id = sp.provider_id
                INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
                INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
                INNER JOIN Users u_req ON rna.requester_user_id = u_req.user_id
                INNER JOIN Users u_rec ON rna.recipient_user_id = u_rec.user_id
                LEFT JOIN Addresses a_res ON u_res.user_id = a_res.user_id
                WHERE rna.arrangement_id = @arr_id
            `);

        if (result.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "Arrangement not found." });
        }

        return res.status(200).json({
            success: true,
            details: result.recordset[0]
        });
    } catch (e) {
        console.error("Shared details error:", e);
        return res.status(500).json({ success: false, message: "Server error getting shared details.", error: e.message });
    }
});

// ============================================================
// 8. GET /api/friends/user-services
// Returns current user's active/accepted services eligible for sharing.
// For Providers: returns their active customer subscriptions with customer info, address, quantity, shift, instructions, and schedule days.
// For Residents: returns their active subscriptions.
// ============================================================
router.get("/user-services", async (req, res) => {
    try {
        const rawUserId = req.headers["x-user-id"] || req.query.user_id;
        const currentUserId = parseInt(rawUserId, 10);
        const requestedRole = (req.query.role || "").trim().toUpperCase();
        if (!currentUserId || isNaN(currentUserId)) {
            return res.status(401).json({ success: false, message: "Valid authenticated user ID is required." });
        }

        const pool = await poolPromise;
        await expirePendingArrangements(pool);

        const whereClause = requestedRole === "RESIDENT"
            ? "sr.resident_id = @user_id"
            : "(sr.resident_id = @user_id OR sp.user_id = @user_id OR sr.provider_id = @user_id)";

        const result = await pool.request()
            .input("user_id", sql.Int, currentUserId)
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
                    s.name AS service_name,
                    s.service_name AS parent_service,
                    s.unit AS subservice_unit,
                    u_prov.user_name AS provider_name,
                    u_prov.user_image AS provider_image,
                    u_res.user_name AS resident_name,
                    u_res.contact_no AS resident_contact,
                    u_res.user_image AS resident_image,
                    addr_res.title AS house_name,
                    addr_res.area AS resident_area,
                    addr_res.city AS resident_city,
                    addr_res.province AS resident_province
                FROM ServiceRequests sr
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
                INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
                INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
                OUTER APPLY (
                    SELECT TOP 1 *
                    FROM Addresses
                    WHERE user_id = u_res.user_id
                    ORDER BY address_id DESC
                ) addr_res
                WHERE ${whereClause}
                  AND UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE')
                ORDER BY sr.request_id DESC
            `);

        const filteredRows = result.recordset.filter(row => {
            const lc = getLifecycleInfo(row.selected_days);
            if (lc.is_paused || lc.is_ended) return false;
            if (requestedRole === "RESIDENT" && row.selected_days && typeof row.selected_days === 'string') {
                try {
                    const p = JSON.parse(row.selected_days);
                    return !(p && p.request_kind === 'Extra' && p.parent_request_id);
                } catch (_) {
                    return true;
                }
            }
            return true;
        });

        const formattedServices = filteredRows.map((row) => {
            let parsedDays = {};
            let scheduledDays = [];
            let quantity = "1";
            let shiftTitle = "Morning";
            let instructions = "";

            if (row.selected_days) {
                if (typeof row.selected_days === 'string' && (row.selected_days.startsWith('{') || row.selected_days.startsWith('['))) {
                    try {
                        parsedDays = JSON.parse(row.selected_days);
                    } catch (_) {
                        parsedDays = null;
                    }
                } else if (typeof row.selected_days === 'object' && row.selected_days !== null) {
                    parsedDays = row.selected_days;
                } else {
                    parsedDays = null;
                }

                try {
                    if (parsedDays && typeof parsedDays === 'object') {
                        if (parsedDays.extra_details) {
                            instructions = parsedDays.extra_details.toString();
                        }
                        if (parsedDays.repeat_type && parsedDays.repeat_type.toLowerCase() === 'daily') {
                            scheduledDays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
                        } else if (Array.isArray(parsedDays.days) && parsedDays.days.length > 0) {
                            scheduledDays = parsedDays.days.map((d) => {
                                if (typeof d === 'string') return d.trim();
                                if (d && typeof d === 'object') return (d.day_title || d.day || d.name || '').toString().trim();
                                return '';
                            }).filter(Boolean);
                            const firstDay = parsedDays.days[0];
                            if (firstDay && typeof firstDay === 'object') {
                                if (firstDay.quantity != null && firstDay.quantity !== "") {
                                    quantity = firstDay.quantity.toString();
                                }
                                if (Array.isArray(firstDay.shifts) && firstDay.shifts.length > 0) {
                                    const s = firstDay.shifts[0];
                                    shiftTitle = (typeof s === 'object' && s.title) ? s.title : s.toString();
                                }
                            }
                        } else if (Array.isArray(parsedDays) && parsedDays.length > 0) {
                            scheduledDays = parsedDays.map((d) => {
                                if (typeof d === 'string') return d.trim();
                                if (d && typeof d === 'object') return (d.day_title || d.day || d.name || '').toString().trim();
                                return '';
                            }).filter(Boolean);
                            const firstDay = parsedDays[0];
                            if (firstDay && typeof firstDay === 'object') {
                                if (firstDay.quantity != null && firstDay.quantity !== "") {
                                    quantity = firstDay.quantity.toString();
                                }
                                if (Array.isArray(firstDay.shifts) && firstDay.shifts.length > 0) {
                                    const s = firstDay.shifts[0];
                                    shiftTitle = (typeof s === 'object' && s.title) ? s.title : s.toString();
                                }
                            }
                        } else if (Array.isArray(parsedDays.selected_dates) && parsedDays.selected_dates.length > 0) {
                            scheduledDays = parsedDays.selected_dates.map(dateStr => {
                                try {
                                    return new Date(dateStr + 'T00:00:00').toLocaleDateString('en-US', { weekday: 'long' });
                                } catch (_) { return dateStr; }
                            }).filter(Boolean);
                        }
                    } else if (typeof row.selected_days === 'string' && !row.selected_days.startsWith('{') && !row.selected_days.startsWith('[')) {
                        scheduledDays = row.selected_days.split(',').map(d => d.trim()).filter(Boolean);
                    }
                } catch (_) {}
            }

            const addrParts = [];
            if (row.house_name && row.house_name.trim()) addrParts.push(row.house_name.trim());
            if (row.resident_area && row.resident_area.trim()) addrParts.push(row.resident_area.trim());
            if (row.resident_city && row.resident_city.trim()) addrParts.push(row.resident_city.trim());
            const fullAddress = addrParts.length > 0 ? addrParts.join(", ") : (row.resident_area || "Rawalpindi");

            const displayUnit = row.price_unit || row.subservice_unit || "unit";
            const fullQuantity = `${quantity} ${displayUnit}`.trim();

            return {
                request_id: row.request_id,
                resident_id: row.resident_id,
                provider_id: row.provider_id,
                sub_service_id: row.sub_service_id,
                start_date: row.start_date,
                selected_days: row.selected_days,
                scheduled_days: scheduledDays,
                customer_weekdays: scheduledDays,
                delivery_days: scheduledDays,
                from_time: row.from_time,
                to_time: row.to_time,
                status: row.status,
                service_name: row.service_name,
                parent_service: row.parent_service,
                provider_name: row.provider_name,
                provider_image: row.provider_image || null,
                resident_name: row.resident_name,
                resident_contact: row.resident_contact,
                resident_image: row.resident_image || null,
                address: fullAddress,
                area: row.resident_area,
                city: row.resident_city,
                quantity: fullQuantity,
                raw_quantity: quantity,
                unit: displayUnit,
                shift: shiftTitle,
                instructions: instructions
            };
        });

        return res.status(200).json({
            success: true,
            count: formattedServices.length,
            services: formattedServices
        });
    } catch (e) {
        console.error("User services error:", e);
        return res.status(500).json({ success: false, message: "Server error getting user services.", error: e.message });
    }
});

// ============================================================
// 9. GET /api/friends/shared-services
// Retrieves previously shared services for the authenticated Resident
// or Original Provider, synchronized with DeliveryAttendances & visit_statuses.
// ============================================================
function resolveSharedDeliveryStatus({ arrangementStatus, visitStatus, attendanceStatus }) {
    const arrLower = (arrangementStatus || "").toString().trim().toLowerCase();
    const visitLower = (visitStatus || "").toString().trim().toLowerCase();
    const attLower = (attendanceStatus || "").toString().trim().toLowerCase();

    if (arrLower === "cancelled" || visitLower === "alternative cancelled" || visitLower === "cancelled") {
        return "Cancelled";
    }
    if (arrLower === "rejected" || arrLower === "declined" || visitLower === "alternative rejected") {
        return "Rejected";
    }
    if (
        visitLower === "completed" ||
        attLower === "awaiting resident" ||
        attLower === "confirmed" ||
        attLower === "auto-confirmed"
    ) {
        return "Delivered";
    }
    if (
        visitLower === "received" ||
        visitLower === "arrived" ||
        visitLower === "in progress" ||
        arrLower === "accepted" ||
        visitLower === "alternative assigned" ||
        visitLower === "alternative accepted"
    ) {
        return "Delivery Pending";
    }
    return "Shared / Assigned";
}

router.get("/shared-services", async (req, res) => {
    try {
        const rawUserId = req.headers["x-user-id"] || req.query.user_id;
        const currentUserId = parseInt(rawUserId, 10);
        const requestedRole = (req.query.role || "").toString().trim().toUpperCase();

        if (!currentUserId || isNaN(currentUserId)) {
            return res.status(401).json({
                success: false,
                message: "Valid authenticated user ID is required."
            });
        }

        const pool = await poolPromise;

        const rnaQuery = await pool.request()
            .input("user_id", sql.Int, currentUserId)
            .input("role_filter", sql.NVarChar(20), requestedRole)
            .query(`
                SELECT
                    rna.arrangement_id,
                    rna.requester_user_id,
                    rna.recipient_user_id,
                    rna.service_request_id,
                    CONVERT(varchar(10), rna.service_date, 120) AS service_date,
                    rna.shift_title,
                    rna.status AS arrangement_status,
                    rna.created_at,
                    sr.resident_id,
                    sr.selected_days,
                    s.name AS subservice_name,
                    s.service_name AS service_name,
                    u_res.user_name AS resident_name,
                    u_res.user_image AS resident_image,
                    sp.user_id AS original_provider_id,
                    u_orig.user_name AS original_provider_name,
                    u_orig.user_image AS original_provider_image,
                    u_rec.user_name AS alternative_provider_name,
                    u_rec.user_image AS alternative_provider_image,
                    da.attendance_status
                FROM ResidentNeighbourArrangements rna
                INNER JOIN ServiceRequests sr ON rna.service_request_id = sr.request_id
                INNER JOIN SubService s ON sr.sub_service_id = s.Id
                INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
                OUTER APPLY (
                    SELECT TOP 1 sp.provider_id, sp.user_id
                    FROM ServiceProviders sp
                    WHERE sp.provider_id = sr.provider_id
                       OR (sp.user_id = sr.provider_id AND sp.subservice_id = sr.sub_service_id)
                       OR sp.user_id = sr.provider_id
                    ORDER BY CASE WHEN sp.provider_id = sr.provider_id THEN 0 ELSE 1 END, sp.provider_id DESC
                ) sp
                LEFT JOIN Users u_orig ON COALESCE(sp.user_id, sr.provider_id) = u_orig.user_id
                INNER JOIN Users u_rec ON rna.recipient_user_id = u_rec.user_id
                OUTER APPLY (
                    SELECT TOP 1 attendance_status
                    FROM DeliveryAttendances da
                    WHERE da.request_id = rna.service_request_id
                      AND da.delivery_date = rna.service_date
                    ORDER BY da.attendance_id DESC
                ) da
                WHERE rna.requester_user_id = @user_id
                  AND (
                      @role_filter = ''
                      OR (@role_filter = 'RESIDENT' AND sr.resident_id = @user_id)
                      OR (@role_filter = 'PROVIDER' AND (sp.user_id = @user_id OR sr.provider_id = @user_id))
                  )
                ORDER BY rna.service_date DESC, rna.arrangement_id DESC
            `);

        const sharedRecords = [];
        const seenKeys = new Set();

        for (const r of rnaQuery.recordset) {
            let parsed = {};
            try {
                if (r.selected_days && (r.selected_days.startsWith("{") || r.selected_days.startsWith("["))) {
                    const tmp = JSON.parse(r.selected_days);
                    parsed = Array.isArray(tmp) ? {} : (tmp || {});
                }
            } catch (_) {
                parsed = {};
            }

            const vEntry = (parsed.visit_statuses && typeof parsed.visit_statuses === "object")
                ? parsed.visit_statuses[r.service_date]
                : null;
            const rawVisitStatus = vEntry && vEntry.status ? vEntry.status : null;

            const displayStatus = resolveSharedDeliveryStatus({
                arrangementStatus: r.arrangement_status,
                visitStatus: rawVisitStatus,
                attendanceStatus: r.attendance_status,
            });

            const key = `${r.service_request_id}:${r.service_date}:${r.recipient_user_id}`;
            if (seenKeys.has(key)) continue;
            seenKeys.add(key);

            sharedRecords.push({
                arrangement_id: r.arrangement_id,
                request_id: r.service_request_id,
                service_date: r.service_date,
                shift_title: r.shift_title || (vEntry && vEntry.shift_title) || "Morning",
                service_name: r.service_name || r.subservice_name || "Service",
                subservice_name: r.subservice_name || "",
                resident_id: r.resident_id,
                resident_name: r.resident_name || "Resident",
                resident_image: r.resident_image || null,
                original_provider_id: r.original_provider_id || null,
                original_provider_name: r.original_provider_name || "Provider",
                original_provider_image: r.original_provider_image || null,
                alternative_provider_id: r.recipient_user_id,
                alternative_provider_name: r.alternative_provider_name || "Alternative Provider",
                alternative_provider_image: r.alternative_provider_image || null,
                status: displayStatus,
                raw_arrangement_status: r.arrangement_status,
                raw_visit_status: rawVisitStatus,
                attendance_status: r.attendance_status || null,
                created_at: r.created_at ? new Date(r.created_at).toISOString() : null,
            });
        }

        // Also include Provider-proposed alternatives stored directly in visit_statuses (not in ResidentNeighbourArrangements)
        if (requestedRole === "PROVIDER") {
            const provAltQuery = await pool.request()
                .input("user_id", sql.Int, currentUserId)
                .query(`
                    SELECT
                        sr.request_id,
                        sr.resident_id,
                        sr.selected_days,
                        s.name AS subservice_name,
                        s.service_name AS service_name,
                        u_res.user_name AS resident_name,
                        u_res.user_image AS resident_image,
                        sp.user_id AS original_provider_id,
                        u_orig.user_name AS original_provider_name,
                        u_orig.user_image AS original_provider_image
                    FROM ServiceRequests sr
                    INNER JOIN SubService s ON sr.sub_service_id = s.Id
                    INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
                    OUTER APPLY (
                        SELECT TOP 1 sp.provider_id, sp.user_id
                        FROM ServiceProviders sp
                        WHERE sp.provider_id = sr.provider_id
                           OR (sp.user_id = sr.provider_id AND sp.subservice_id = sr.sub_service_id)
                           OR sp.user_id = sr.provider_id
                        ORDER BY CASE WHEN sp.provider_id = sr.provider_id THEN 0 ELSE 1 END, sp.provider_id DESC
                    ) sp
                    LEFT JOIN Users u_orig ON COALESCE(sp.user_id, sr.provider_id) = u_orig.user_id
                    WHERE (sp.user_id = @user_id OR sr.provider_id = @user_id)
                      AND (
                          sr.selected_days LIKE '%"proposed_provider_id"%'
                          OR sr.selected_days LIKE '%"alternative_provider_id"%'
                      )
                `);

            const altUserIds = new Set();
            const parsedRows = [];
            for (const row of provAltQuery.recordset) {
                let parsed = {};
                try {
                    if (row.selected_days && row.selected_days.startsWith("{")) {
                        parsed = JSON.parse(row.selected_days);
                    }
                } catch (_) {
                    parsed = {};
                }
                const visitStatuses = (parsed.visit_statuses && typeof parsed.visit_statuses === "object")
                    ? parsed.visit_statuses
                    : {};
                for (const [dStr, v] of Object.entries(visitStatuses)) {
                    if (!v || typeof v !== "object") continue;
                    const altId = v.alternative_provider_id || v.proposed_provider_id || v.alternative_user_id;
                    if (!altId || Number(altId) === currentUserId) continue;
                    const key = `${row.request_id}:${dStr}:${altId}`;
                    if (seenKeys.has(key)) continue;
                    seenKeys.add(key);
                    altUserIds.add(Number(altId));
                    parsedRows.push({ row, dStr, v, altId: Number(altId) });
                }
            }

            const altUsersMap = new Map();
            if (altUserIds.size > 0) {
                const uRes = await pool.request().query(`
                    SELECT user_id, user_name, user_image
                    FROM Users
                    WHERE user_id IN (${Array.from(altUserIds).join(",")})
                `);
                for (const u of uRes.recordset) {
                    altUsersMap.set(Number(u.user_id), u);
                }
            }

            for (const { row, dStr, v, altId } of parsedRows) {
                const altUser = altUsersMap.get(altId);
                const attRes = await pool.request()
                    .input("req_id", sql.Int, row.request_id)
                    .input("ddate", sql.Date, dStr)
                    .query(`
                        SELECT TOP 1 attendance_status
                        FROM DeliveryAttendances
                        WHERE request_id = @req_id AND delivery_date = @ddate
                        ORDER BY attendance_id DESC
                    `);
                const attStatus = attRes.recordset[0] ? attRes.recordset[0].attendance_status : null;
                sharedRecords.push({
                    arrangement_id: v.arrangement_id || null,
                    request_id: row.request_id,
                    service_date: dStr,
                    shift_title: v.shift_title || "Morning",
                    service_name: row.service_name || row.subservice_name || "Service",
                    subservice_name: row.subservice_name || "",
                    resident_id: row.resident_id,
                    resident_name: row.resident_name || "Resident",
                    resident_image: row.resident_image || null,
                    original_provider_id: row.original_provider_id || null,
                    original_provider_name: row.original_provider_name || "Provider",
                    original_provider_image: row.original_provider_image || null,
                    alternative_provider_id: altId,
                    alternative_provider_name: (altUser && altUser.user_name) || v.proposed_alternative_provider_name || v.alternative_user_name || "Alternative Provider",
                    alternative_provider_image: (altUser && altUser.user_image) || null,
                    status: resolveSharedDeliveryStatus({
                        arrangementStatus: null,
                        visitStatus: v.status,
                        attendanceStatus: attStatus,
                    }),
                    raw_arrangement_status: null,
                    raw_visit_status: v.status || null,
                    attendance_status: attStatus,
                    created_at: v.assigned_at || v.updated_at || null,
                });
            }
        }

        sharedRecords.sort((a, b) => (b.service_date || "").localeCompare(a.service_date || ""));

        return res.status(200).json({
            success: true,
            count: sharedRecords.length,
            shared_services: sharedRecords,
        });
    } catch (e) {
        console.error("Get shared services error:", e);
        return res.status(500).json({
            success: false,
            message: "Server error getting shared services.",
            error: e.message
        });
    }
});

module.exports = router;
