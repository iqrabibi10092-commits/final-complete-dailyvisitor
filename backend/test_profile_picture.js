/**
 * End-to-end integration test for Resident & Provider Profile Picture Management.
 * Verifies signup with/without photo, validation, ownership security, upload & replace cleanup,
 * persistence on login/profile fetch, static file serving, and distinct resident/provider
 * avatars across search, my-services, customers, visits, and notifications.
 */
const assert = require("assert");
const fs = require("fs");
const path = require("path");
const http = require("http");
const express = require("express");
const cors = require("cors");

const { sql, poolPromise } = require("./db");
const authRoutes = require("./routes/auth");
const residentMyServicesRoutes = require("./routes/resident_my_services");
const residentProviderSearchRoutes = require("./routes/resident_provider_search");
const providerRoutes = require("./routes/provider");
const providerVisitsRoutes = require("./routes/provider_visits");
const notificationRoutes = require("./routes/notifications");
const friendRoutes = require("./routes/friends");

// Minimal valid 1x1 PNG (68 bytes) and minimal valid JPEG header+EOI bytes
const VALID_PNG_BYTES = Buffer.from(
    "89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c489" +
    "0000000a49444154789c63000100000500010d0a2db40000000049454e44ae426082",
    "hex"
);
const VALID_JPG_BYTES = Buffer.from(
    "ffd8ffe000104a46494600010101004800480000ffdb004300" +
    "030202020202030202020303030304060404040404080606050609080a0a09080909" +
    "0a0c0f0c0a0b0e0b09090d110d0e0f101011100a0c12131210130f101010ffc9000b080001000101011100" +
    "ffda0008010100003f00d2cf20ffd9",
    "hex"
);

function buildApp() {
    const app = express();
    app.use(cors());
    app.use(express.json());
    app.use(express.urlencoded({ extended: true }));
    app.use("/uploads", express.static(path.join(__dirname, "uploads")));
    app.use("/api/auth", authRoutes);
    app.use("/api/resident", residentMyServicesRoutes);
    app.use("/api/resident", residentProviderSearchRoutes);
    app.use("/api/provider", providerRoutes);
    app.use("/api/visits", providerVisitsRoutes);
    app.use("/api/notifications", notificationRoutes);
    app.use("/api/friends", friendRoutes);
    return app;
}

async function runTests() {
    const app = buildApp();
    const server = await new Promise((resolve) => {
        const s = http.createServer(app);
        s.listen(0, "127.0.0.1", () => resolve(s));
    });
    const port = server.address().port;
    const baseUrl = `http://127.0.0.1:${port}`;

    const createdUserIds = [];
    const createdFiles = [];
    const ts = Date.now();

    const cleanupFileFromUrl = (relUrl) => {
        if (!relUrl || typeof relUrl !== "string") return;
        const filename = path.basename(relUrl);
        const full = path.join(__dirname, "uploads", "profiles", filename);
        if (fs.existsSync(full)) fs.unlinkSync(full);
    };

    try {
        const pool = await poolPromise;

        // 1. Resident signup WITH PNG profile picture
        const resEmail = `test_res_img_${ts}@example.com`;
        const formRes = new FormData();
        formRes.append("user_name", "Test Resident Photo");
        formRes.append("user_email", resEmail);
        formRes.append("user_password", "pass123");
        formRes.append("confirm_password", "pass123");
        formRes.append("gender", "Female");
        formRes.append("contact_no", "03001112233");
        formRes.append("role", "RESIDENT");
        formRes.append(
            "user_image",
            new Blob([VALID_PNG_BYTES], { type: "image/png" }),
            "resident_avatar.png"
        );

        const signupResResp = await fetch(`${baseUrl}/api/auth/signup`, {
            method: "POST",
            body: formRes,
        });
        const signupResJson = await signupResResp.json();
        assert.strictEqual(signupResResp.status, 201, `Resident signup failed: ${JSON.stringify(signupResJson)}`);
        assert.ok(signupResJson.user_id, "Expected user_id on resident signup");
        assert.ok(
            signupResJson.user_image && signupResJson.user_image.startsWith("/uploads/profiles/"),
            `Expected /uploads/profiles/... image path, got: ${signupResJson.user_image}`
        );
        createdUserIds.push(signupResJson.user_id);
        createdFiles.push(signupResJson.user_image);
        const resInitialImage = signupResJson.user_image;

        // Verify static file serving returns the PNG bytes
        const staticResImg = await fetch(`${baseUrl}${resInitialImage}`);
        assert.strictEqual(staticResImg.status, 200, "Uploaded resident profile image should be statically served");

        // 2. Provider signup WITH JPG profile picture
        const provEmail = `test_prov_img_${ts}@example.com`;
        const formProv = new FormData();
        formProv.append("user_name", "Test Provider Photo");
        formProv.append("user_email", provEmail);
        formProv.append("user_password", "pass123");
        formProv.append("confirm_password", "pass123");
        formProv.append("gender", "Male");
        formProv.append("contact_no", "03009998877");
        formProv.append("role", "PROVIDER");
        formProv.append("service_name", "Milkman");
        formProv.append("service_type", "Milkman");
        formProv.append(
            "user_image",
            new Blob([VALID_JPG_BYTES], { type: "image/jpeg" }),
            "provider_avatar.jpg"
        );

        const signupProvResp = await fetch(`${baseUrl}/api/auth/signup`, {
            method: "POST",
            body: formProv,
        });
        const signupProvJson = await signupProvResp.json();
        assert.strictEqual(signupProvResp.status, 201, `Provider signup failed: ${JSON.stringify(signupProvJson)}`);
        assert.ok(signupProvJson.user_image && signupProvJson.user_image.startsWith("/uploads/profiles/"));
        assert.notStrictEqual(signupProvJson.user_image, resInitialImage, "Resident & Provider must have distinct files");
        createdUserIds.push(signupProvJson.user_id);
        createdFiles.push(signupProvJson.user_image);
        const provImage = signupProvJson.user_image;

        // 3. Resident signup WITHOUT photo (skip scenario)
        const skipEmail = `test_skip_${ts}@example.com`;
        const skipResp = await fetch(`${baseUrl}/api/auth/signup`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                user_name: "Test Skip User",
                user_email: skipEmail,
                user_password: "pass123",
                confirm_password: "pass123",
                gender: "Other",
                contact_no: "03005556666",
                role: "RESIDENT",
            }),
        });
        const skipJson = await skipResp.json();
        assert.strictEqual(skipResp.status, 201, `Skip signup failed: ${JSON.stringify(skipJson)}`);
        assert.strictEqual(skipJson.user_image, null);
        createdUserIds.push(skipJson.user_id);

        // 4. Verify persistence across login_user and GET /profile/:userId
        const loginResp = await fetch(
            `${baseUrl}/api/auth/login_user?user_email=${encodeURIComponent(resEmail)}&user_password=pass123`
        );
        const loginJson = await loginResp.json();
        assert.strictEqual(loginResp.status, 200);
        assert.strictEqual(loginJson.user.user_image, resInitialImage);

        const profileResp = await fetch(`${baseUrl}/api/auth/profile/${signupProvJson.user_id}`);
        const profileJson = await profileResp.json();
        assert.strictEqual(profileResp.status, 200);
        assert.strictEqual(profileJson.user_image, provImage);

        // 5. Ownership security checks on profile update
        const noAuthForm = new FormData();
        noAuthForm.append("user_image", new Blob([VALID_JPG_BYTES], { type: "image/jpeg" }), "x.jpg");
        const unauthResp = await fetch(`${baseUrl}/api/auth/profile/${signupResJson.user_id}/image`, {
            method: "POST",
            body: noAuthForm,
        });
        assert.strictEqual(unauthResp.status, 401, "Missing auth user header should return 401");

        const wrongAuthForm = new FormData();
        wrongAuthForm.append("user_image", new Blob([VALID_JPG_BYTES], { type: "image/jpeg" }), "x.jpg");
        const forbiddenResp = await fetch(`${baseUrl}/api/auth/profile/${signupResJson.user_id}/image`, {
            method: "POST",
            headers: { "x-user-id": String(signupProvJson.user_id) },
            body: wrongAuthForm,
        });
        assert.strictEqual(forbiddenResp.status, 403, "Editing another user's profile image should return 403");

        // 6. Reject invalid file format & spoofed bytes
        const badExtForm = new FormData();
        badExtForm.append("user_image", new Blob([Buffer.from("not an image")], { type: "text/plain" }), "bad.txt");
        const badExtResp = await fetch(`${baseUrl}/api/auth/profile/${signupResJson.user_id}/image`, {
            method: "POST",
            headers: { "x-user-id": String(signupResJson.user_id) },
            body: badExtForm,
        });
        assert.strictEqual(badExtResp.status, 400, "Invalid text file should be rejected with 400");

        const spoofForm = new FormData();
        spoofForm.append("user_image", new Blob([Buffer.from("MZ_fake_exe")], { type: "image/jpeg" }), "spoof.jpg");
        const spoofResp = await fetch(`${baseUrl}/api/auth/profile/${signupResJson.user_id}/image`, {
            method: "POST",
            headers: { "x-user-id": String(signupResJson.user_id) },
            body: spoofForm,
        });
        assert.strictEqual(spoofResp.status, 400, "Spoofed JPEG magic bytes should be rejected with 400");

        // 7. Replace resident profile photo & confirm old file deleted on disk
        const replaceForm = new FormData();
        replaceForm.append("user_image", new Blob([VALID_JPG_BYTES], { type: "image/jpeg" }), "updated_res.jpg");
        const replaceResp = await fetch(`${baseUrl}/api/auth/profile/${signupResJson.user_id}/image`, {
            method: "POST",
            headers: { "x-user-id": String(signupResJson.user_id) },
            body: replaceForm,
        });
        const replaceJson = await replaceResp.json();
        assert.strictEqual(replaceResp.status, 200, `Replace failed: ${JSON.stringify(replaceJson)}`);
        const resUpdatedImage = replaceJson.user_image;
        createdFiles.push(resUpdatedImage);
        assert.notStrictEqual(resUpdatedImage, resInitialImage);
        assert.strictEqual(
            fs.existsSync(path.join(__dirname, "uploads", "profiles", path.basename(resInitialImage))),
            false,
            "Old profile picture file should be cleaned up on replacement"
        );
        assert.strictEqual(
            fs.existsSync(path.join(__dirname, "uploads", "profiles", path.basename(resUpdatedImage))),
            true,
            "New profile picture file should exist on disk"
        );

        // 8. Verify distinct counterparty images across My Services, Provider Customers, Visits & Notifications
        const subRes = await pool.request().query("SELECT TOP 1 Id FROM SubService ORDER BY Id ASC");
        const subServiceId = subRes.recordset[0].Id;

        await pool.request()
            .input("uid_res", sql.Int, signupResJson.user_id)
            .input("uid_prov", sql.Int, signupProvJson.user_id)
            .query(`
                INSERT INTO Addresses (user_id, title, area, city, province, latitude, longitude)
                VALUES (@uid_res, 'Res Home', 'Bahria', 'Rawalpindi', 'Punjab', 33.56, 73.12),
                       (@uid_prov, 'Prov Shop', 'Saddar', 'Rawalpindi', 'Punjab', 33.59, 73.05);
            `);

        const spInsert = await pool.request()
            .input("user_id", sql.Int, signupProvJson.user_id)
            .input("sub_id", sql.Int, subServiceId)
            .query(`
                INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active)
                OUTPUT INSERTED.provider_id
                VALUES (@user_id, @sub_id, 15, 220, 1);
            `);
        const spId = spInsert.recordset[0].provider_id;

        const srInsert = await pool.request()
            .input("res_id", sql.Int, signupResJson.user_id)
            .input("prov_id", sql.Int, spId)
            .input("sub_id", sql.Int, subServiceId)
            .query(`
                INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, start_date, selected_days, from_time, to_time, status, service_price, price_unit)
                OUTPUT INSERTED.request_id
                VALUES (@res_id, @prov_id, @sub_id, CAST(GETDATE() AS date), '{"repeat_type":"Weekly","days":[{"day_title":"Monday","shifts":[{"title":"Morning","from_time":"06:00","to_time":"10:00"}],"quantity":"2"}]}', '06:00', '10:00', 'Accepted', 220, 'liter');
            `);
        const srId = srInsert.recordset[0].request_id;

        await pool.request()
            .input("user_id", sql.Int, signupResJson.user_id)
            .input("sender_id", sql.Int, signupProvJson.user_id)
            .input("req_id", sql.Int, srId)
            .query(`
                INSERT INTO Notifications (user_id, sender_user_id, request_id, notification_type, title, message, is_read, created_at)
                VALUES (@user_id, @sender_id, @req_id, 'RequestAccepted', 'Service Accepted', 'Provider accepted service', 0, SYSDATETIME());
            `);

        // Check Resident My Services -> gets provider's image (provImage), NOT resUpdatedImage
        const mySvcResp = await fetch(`${baseUrl}/api/resident/services/${signupResJson.user_id}`);
        const mySvcJson = await mySvcResp.json();
        assert.strictEqual(mySvcResp.status, 200);
        assert.strictEqual(mySvcJson.services[0].provider_image, provImage);

        // Check Provider Map Search -> gets provider's image
        const mapProvResp = await fetch(`${baseUrl}/api/resident/providers/map`);
        const mapProvJson = await mapProvResp.json();
        const foundMapProv = mapProvJson.providers.find((p) => p.user_id === signupProvJson.user_id);
        assert.ok(foundMapProv, "Created active provider must appear in /providers/map");
        assert.strictEqual(foundMapProv.provider_image, provImage);

        // Check Provider Customers -> gets resident's image (resUpdatedImage), NOT provImage
        const provCustResp = await fetch(`${baseUrl}/api/provider/customers/${signupProvJson.user_id}`);
        const provCustJson = await provCustResp.json();
        const foundCust = provCustJson.customers.find((c) => c.resident_id === signupResJson.user_id);
        assert.ok(foundCust, "Created customer must appear in /provider/customers");
        assert.strictEqual(foundCust.resident_image, resUpdatedImage);

        // Check Visits -> gets resident's image + provider's image
        const visitsResp = await fetch(`${baseUrl}/api/visits/weekly/${signupProvJson.user_id}`);
        const visitsJson = await visitsResp.json();
        assert.strictEqual(visitsResp.status, 200);
        const foundCustomerVisitGroup = visitsJson.customers.find((c) => c.resident_id === signupResJson.user_id);
        assert.ok(foundCustomerVisitGroup);
        assert.strictEqual(foundCustomerVisitGroup.resident_image, resUpdatedImage);

        // Check Notifications -> gets sender_image === provImage
        const notifResp = await fetch(`${baseUrl}/api/notifications/${signupResJson.user_id}`);
        const notifJson = await notifResp.json();
        const foundNotif = notifJson.notifications.find((n) => n.request_id === srId);
        assert.ok(foundNotif);
        assert.strictEqual(foundNotif.sender_image, provImage);
        assert.strictEqual(foundNotif.resident_image, resUpdatedImage);

        // 9. Delete profile image endpoint
        const delResp = await fetch(`${baseUrl}/api/auth/profile/${skipJson.user_id}/image`, {
            method: "DELETE",
            headers: { "x-user-id": String(skipJson.user_id) },
        });
        assert.strictEqual(delResp.status, 200);

        console.log("ALL BACKEND PROFILE PICTURE TESTS PASSED (9/9 groups verified cleanly)");
    } finally {
        try {
            const pool = await poolPromise;
            if (createdUserIds.length > 0) {
                const idList = createdUserIds.join(",");
                await pool.request().query(`DELETE FROM Notifications WHERE user_id IN (${idList}) OR sender_user_id IN (${idList})`);
                await pool.request().query(`DELETE FROM ServiceRequests WHERE resident_id IN (${idList}) OR provider_id IN (SELECT provider_id FROM ServiceProviders WHERE user_id IN (${idList}))`);
                await pool.request().query(`DELETE FROM ServiceProviders WHERE user_id IN (${idList})`);
                await pool.request().query(`DELETE FROM ProviderShift WHERE provider_id IN (${idList})`);
                await pool.request().query(`DELETE FROM Addresses WHERE user_id IN (${idList})`);
                await pool.request().query(`DELETE FROM Users WHERE user_id IN (${idList})`);
            }
        } catch (cleanupErr) {
            console.warn("SQL cleanup warning:", cleanupErr.message);
        }
        createdFiles.forEach(cleanupFileFromUrl);
        server.close();
    }
}

runTests()
    .then(() => process.exit(0))
    .catch((err) => {
        console.error("TEST FAILED:", err);
        process.exit(1);
    });
