// /**
//  * @swagger
//  * /test:
//  *   get:
//  *     summary: Swagger test
//  *     responses:
//  *       200:
//  *         description: Test successful
//  */

const express = require("express");
const { sql, poolPromise } = require("../db");
const {
    toPublicProfileImagePath,
    safeDeleteProfileImage,
    handleOptionalProfileImageUpload,
    handleRequiredProfileImageUpload,
    extractAuthenticatedUserId,
} = require("../utils/profile_upload");

const router = express.Router();


// ========================================
// SIGNUP
// ========================================

/**
 * @swagger
 * /api/auth/signup:
 *   post:
 *     summary: Create a new user
 *     description: Register a new Daily Visitor user
 *     tags:
 *       - Authentication
 *     requestBody:
 *       required: true
 *       content:
 *         application/json:
 *           schema:
 *             type: object
 *             required:
 *               - user_name
 *               - user_email
 *               - user_password
 *               - confirm_password
 *               - gender
 *               - contact_no
 *               - role
 *             properties:
 *               user_name:
 *                 type: string
 *                 example: Iqra Bibi
 *               user_email:
 *                 type: string
 *                 example: iqra@gmail.com
 *               user_password:
 *                 type: string
 *                 example: 123456
 *               confirm_password:
 *                 type: string
 *                 example: 123456
 *               gender:
 *                 type: string
 *                 example: Female
 *               contact_no:
 *                 type: string
 *                 example: 03001234567
 *               role:
 *                 type: string
 *                 example: RESIDENT
 *     responses:
 *       201:
 *         description: Signup successful
 *       400:
 *         description: Passwords do not match or email already exists
 *       500:
 *         description: Server error
 */
router.post("/signup", handleOptionalProfileImageUpload, async (req, res) => {

    // Get signup data from request body (supporting both Flutter naming and standard aliases)
    const user_name = req.body.user_name || req.body.name;
    const user_email = req.body.user_email || req.body.email;
    const user_password = req.body.user_password || req.body.password;
    const confirm_password = req.body.confirm_password || req.body.user_password || req.body.password;
    const gender = req.body.gender || "Other";
    const contact_no = req.body.contact_no || req.body.phone || "0000000000";
    const role = req.body.role;
    const service_name = req.body.service_name || req.body.service_type;
    const service_type = req.body.service_type || req.body.service_name;
    const uploadedImagePath = req.file ? toPublicProfileImagePath(req.file.filename) : null;

    try {
        // Check password
        if (user_password !== confirm_password) {
            safeDeleteProfileImage(uploadedImagePath);
            return res.status(400).json({
                message: "Passwords do not match"
            });
        }

        // Get database connection
        const pool = await poolPromise;

        // Check if email already exists
        const existingUser = await pool.request()
            .input("user_email", sql.NVarChar(150), user_email)
            .query(`
                SELECT user_id
                FROM Users
                WHERE user_email = @user_email
            `);

        if (existingUser.recordset.length > 0) {
            safeDeleteProfileImage(uploadedImagePath);
            return res.status(400).json({
                message: "Email already exists"
            });
        }

        // Determine provider service name if role is PROVIDER
        const normalizedRole = (role || "").trim().toUpperCase();
        const providerServiceName = normalizedRole === "PROVIDER"
            ? ((service_name || service_type || "").trim() || null)
            : null;

        // Save user (including optional profile image path)
        const userResult = await pool.request()
            .input("user_name", sql.NVarChar(100), user_name)
            .input("user_email", sql.NVarChar(150), user_email)
            .input("user_password", sql.NVarChar(255), user_password)
            .input("gender", sql.NVarChar(10), gender)
            .input("contact_no", sql.NVarChar(20), contact_no)
            .input("role", sql.NVarChar(20), normalizedRole)
            .input("service_name", sql.NVarChar(50), providerServiceName)
            .input("user_image", sql.NVarChar(255), uploadedImagePath)
            .query(`
                INSERT INTO Users
                (
                    user_name,
                    user_email,
                    user_password,
                    gender,
                    contact_no,
                    role,
                    service_name,
                    user_image
                )
                OUTPUT
                    INSERTED.user_id,
                    INSERTED.user_name,
                    INSERTED.user_email,
                    INSERTED.gender,
                    INSERTED.contact_no,
                    INSERTED.role,
                    INSERTED.service_name,
                    INSERTED.user_image
                VALUES
                (
                    @user_name,
                    @user_email,
                    @user_password,
                    @gender,
                    @contact_no,
                    @role,
                    @service_name,
                    @user_image
                )
            `);

        // Get newly created user record
        const createdUser = userResult.recordset[0];
        const user_id = createdUser.user_id;

        if (normalizedRole === "PROVIDER") {
            // Add morning, afternoon, and evening shift defaults reliably with parameterized query
            await pool.request()
                .input("provider_id", sql.Int, user_id)
                .query(`
                    INSERT INTO ProviderShift (title, from_time, to_time, provider_id)
                    VALUES
                    ('Morning', CAST('06:00' AS time), CAST('10:00' AS time), @provider_id),
                    ('Afternoon', CAST('12:00' AS time), CAST('16:00' AS time), @provider_id),
                    ('Evening', CAST('18:00' AS time), CAST('22:00' AS time), @provider_id);
                `);
        }

        // Signup completed
        res.status(201).json({
            message: "Signup successful",
            user_id: user_id,
            role: normalizedRole,
            service_name: providerServiceName,
            user_image: createdUser.user_image || null,
            user: {
                user_id: createdUser.user_id,
                user_name: createdUser.user_name,
                user_email: createdUser.user_email,
                gender: createdUser.gender,
                contact_no: createdUser.contact_no,
                role: createdUser.role,
                service_name: createdUser.service_name,
                user_image: createdUser.user_image || null,
                has_saved_location: false
            }
        });

  } catch (error) {
    safeDeleteProfileImage(uploadedImagePath);
    console.log("SIGNUP ERROR:", error);

    res.status(500).json({
        message: error.message
    });
}
});


// ========================================
// LOGIN
// ========================================

/**
 * @swagger
 * /api/auth/login_user:
 *   get:
 *     summary: Login user
 *     description: Login using email and password
 *     tags:
 *       - Authentication
 *     parameters:
 *       - in: query
 *         name: user_email
 *         required: true
 *         description: User email
 *         schema:
 *           type: string
 *         example: iqra@gmail.com
 *
 *       - in: query
 *         name: user_password
 *         required: true
 *         description: User password
 *         schema:
 *           type: string
 *         example: 123456
 *
 *     responses:
 *       200:
 *         description: Login successful
 *       401:
 *         description: Invalid email and/or password
 *       500:
 *         description: Login failed
 */
router.get("/login_user", async (req, res) => {

    // Get login data from URL (support both user_email/user_password and email/password)
    const user_email = req.query.user_email || req.query.email;
    const user_password = req.query.user_password || req.query.password;


    try {

        const pool = await poolPromise;


        // Find user by email
        const result = await pool.request()
            .input("user_email", sql.NVarChar(150), user_email)
            .input("user_password", sql.NVarChar(255), user_password)
            .query(`
                SELECT
                    user_id,
                    user_name,
                    user_email,
                    user_password,
                    gender,
                    contact_no,
                    role,
                    user_image,
                    service_name
                FROM Users
                WHERE user_email = @user_email
                and user_password = @user_password
            `);


        // Email does not exist
        if (result.recordset.length === 0) {

            return res.status(401).json({
                message: "Invalid email and/or password"
            });

        }


        const user = result.recordset[0];

        // If provider has null service_name, infer dynamically from existing offerings
        if (user.role === "PROVIDER" && !user.service_name) {
            const spCheck = await pool.request()
                .input("user_id", sql.Int, user.user_id)
                .query(`
                    SELECT TOP 1 ss.service_name
                    FROM ServiceProviders sp
                    INNER JOIN SubService ss ON sp.subservice_id = ss.Id
                    WHERE sp.user_id = @user_id
                `);
            if (spCheck.recordset.length > 0) {
                user.service_name = spCheck.recordset[0].service_name;
            }
        }

        // Check whether user already has a saved location in Addresses
        const locationCheck = await pool.request()
            .input("user_id", sql.Int, user.user_id)
            .query(`
                SELECT TOP 1 address_id
                FROM Addresses
                WHERE user_id = @user_id
                  AND latitude IS NOT NULL
                  AND longitude IS NOT NULL
                ORDER BY address_id DESC
            `);
        const hasSavedLocation = locationCheck.recordset.length > 0;
        user.has_saved_location = hasSavedLocation;

        // Login successful
        res.json({
            message: "Login successful",
            has_saved_location: hasSavedLocation,
            user: user
        });

    }

    catch (error) {

        console.log(error.message);

        res.status(500).json({
            message: "Login failed"
        });

    }

});


// router.post("/login", async (req, res) => {

//     // Get login data
//     const {
//         user_email,
//         user_password
//     } = req.body;


//     try {

//         const pool = await poolPromise;


//         // Find user by email
//         const result = await pool.request()
//             .input("user_email", sql.NVarChar(150), user_email)
//             .query(`
//                 SELECT
//                     user_id,
//                     user_name,
//                     user_email,
//                     user_password,
//                     gender,
//                     contact_no,
//                     role,
//                     user_image
//                 FROM Users
//                 WHERE user_email = @user_email
//             `);


//         // Email does not exist
//         if (result.recordset.length === 0) {
//             return res.status(401).json({
//                 message: "Invalid email or password"
//             });
//         }


//         const user = result.recordset[0];


//         // Check password
//         const passwordMatch = await bcrypt.compare(
//             user_password,
//             user.user_password
//         );


//         if (!passwordMatch) {
//             return res.status(401).json({
//                 message: "Invalid email or password"
//             });
//         }


//         // Do not send password to Flutter
//         delete user.user_password;


//         // Login successful
//         res.json({
//             message: "Login successful",
//             user: user
//         });

//     } catch (error) {

//         console.log(error.message);

//         res.status(500).json({
//             message: "Login failed"
//         });
//     }
// });


// ========================================
// PROFILE FETCH & PROFILE PICTURE MANAGEMENT
// ========================================

router.get("/profile/:userId", async (req, res) => {
    const userId = parseInt(req.params.userId, 10);
    if (!Number.isInteger(userId) || userId <= 0) {
        return res.status(400).json({
            success: false,
            message: "Invalid user_id parameter."
        });
    }

    try {
        const pool = await poolPromise;
        const result = await pool.request()
            .input("user_id", sql.Int, userId)
            .query(`
                SELECT
                    user_id,
                    user_name,
                    user_email,
                    gender,
                    contact_no,
                    role,
                    user_image,
                    service_name
                FROM Users
                WHERE user_id = @user_id
            `);

        if (result.recordset.length === 0) {
            return res.status(404).json({
                success: false,
                message: "User not found."
            });
        }

        const user = result.recordset[0];
        return res.json({
            success: true,
            user_image: user.user_image || null,
            user
        });
    } catch (error) {
        console.error("GET PROFILE ERROR:", error);
        return res.status(500).json({
            success: false,
            message: "Failed to load profile.",
            error: error.message
        });
    }
});

async function handleProfileImageUpdate(req, res) {
    const targetUserId = parseInt(req.params.userId, 10);
    const uploadedImagePath = req.file ? toPublicProfileImagePath(req.file.filename) : null;

    if (!Number.isInteger(targetUserId) || targetUserId <= 0) {
        safeDeleteProfileImage(uploadedImagePath);
        return res.status(400).json({
            success: false,
            message: "Invalid user_id parameter."
        });
    }

    const authUserId = extractAuthenticatedUserId(req);
    if (!authUserId) {
        safeDeleteProfileImage(uploadedImagePath);
        return res.status(401).json({
            success: false,
            message: "Authentication required to update profile picture."
        });
    }

    if (authUserId !== targetUserId) {
        safeDeleteProfileImage(uploadedImagePath);
        return res.status(403).json({
            success: false,
            message: "Unauthorized: You can only update your own profile picture."
        });
    }

    try {
        const pool = await poolPromise;
        const existingResult = await pool.request()
            .input("user_id", sql.Int, targetUserId)
            .query(`
                SELECT user_id, user_image
                FROM Users
                WHERE user_id = @user_id
            `);

        if (existingResult.recordset.length === 0) {
            safeDeleteProfileImage(uploadedImagePath);
            return res.status(404).json({
                success: false,
                message: "User not found."
            });
        }

        const oldImagePath = existingResult.recordset[0].user_image;

        const updateResult = await pool.request()
            .input("user_id", sql.Int, targetUserId)
            .input("user_image", sql.NVarChar(255), uploadedImagePath)
            .query(`
                UPDATE Users
                SET user_image = @user_image
                OUTPUT
                    INSERTED.user_id,
                    INSERTED.user_name,
                    INSERTED.user_email,
                    INSERTED.gender,
                    INSERTED.contact_no,
                    INSERTED.role,
                    INSERTED.user_image,
                    INSERTED.service_name
                WHERE user_id = @user_id
            `);

        if (oldImagePath && oldImagePath !== uploadedImagePath) {
            safeDeleteProfileImage(oldImagePath);
        }

        const updatedUser = updateResult.recordset[0];
        return res.json({
            success: true,
            message: "Profile picture updated successfully.",
            user_image: updatedUser.user_image,
            user: updatedUser
        });
    } catch (error) {
        safeDeleteProfileImage(uploadedImagePath);
        console.error("UPDATE PROFILE IMAGE ERROR:", error);
        return res.status(500).json({
            success: false,
            message: "Failed to save profile picture.",
            error: error.message
        });
    }
}

router.post("/profile/:userId/image", handleRequiredProfileImageUpload, handleProfileImageUpdate);
router.put("/profile/:userId/image", handleRequiredProfileImageUpload, handleProfileImageUpdate);

router.delete("/profile/:userId/image", async (req, res) => {
    const targetUserId = parseInt(req.params.userId, 10);
    if (!Number.isInteger(targetUserId) || targetUserId <= 0) {
        return res.status(400).json({
            success: false,
            message: "Invalid user_id parameter."
        });
    }

    const authUserId = extractAuthenticatedUserId(req);
    if (!authUserId) {
        return res.status(401).json({
            success: false,
            message: "Authentication required to remove profile picture."
        });
    }

    if (authUserId !== targetUserId) {
        return res.status(403).json({
            success: false,
            message: "Unauthorized: You can only remove your own profile picture."
        });
    }

    try {
        const pool = await poolPromise;
        const existingResult = await pool.request()
            .input("user_id", sql.Int, targetUserId)
            .query("SELECT user_id, user_image FROM Users WHERE user_id = @user_id");

        if (existingResult.recordset.length === 0) {
            return res.status(404).json({ success: false, message: "User not found." });
        }

        const oldImagePath = existingResult.recordset[0].user_image;
        const updateResult = await pool.request()
            .input("user_id", sql.Int, targetUserId)
            .query(`
                UPDATE Users
                SET user_image = NULL
                OUTPUT
                    INSERTED.user_id,
                    INSERTED.user_name,
                    INSERTED.user_email,
                    INSERTED.gender,
                    INSERTED.contact_no,
                    INSERTED.role,
                    INSERTED.user_image,
                    INSERTED.service_name
                WHERE user_id = @user_id
            `);

        if (oldImagePath) {
            safeDeleteProfileImage(oldImagePath);
        }

        return res.json({
            success: true,
            message: "Profile picture removed.",
            user_image: null,
            user: updateResult.recordset[0]
        });
    } catch (error) {
        console.error("DELETE PROFILE IMAGE ERROR:", error);
        return res.status(500).json({
            success: false,
            message: "Failed to remove profile picture.",
            error: error.message
        });
    }
});

module.exports = router;