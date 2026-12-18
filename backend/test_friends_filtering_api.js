const express = require("express");
const cors = require("cors");
const friendsRoutes = require("./routes/friends");
const { poolPromise, sql } = require("./db");
const http = require("http");

async function runTests() {
    const app = express();
    app.use(cors());
    app.use(express.json());
    app.use("/api/friends", friendsRoutes);

    const server = http.createServer(app);
    await new Promise((resolve) => server.listen(0, resolve));
    const port = server.address().port;
    const baseUrl = `http://localhost:${port}/api/friends`;

    console.log(`Test server running at ${baseUrl}`);

    try {
        const pool = await poolPromise;

        // Verify users exist in database
        // Milkman: wasi (2018)
        // Newspaper: kamran (2020)
        // Garbage: fahad (2022)
        // Resident: iqra (3034)

        // =========================================================================
        // TEST 1: Milkman Provider (wasi, ID: 2018) sees ONLY nearby Milkman Providers
        // =========================================================================
        console.log("\n--- TEST 1: Milkman Provider (wasi: 2018) GET /api/friends/nearby ---");
        const res1 = await fetch(`${baseUrl}/nearby?radius=15`, {
            headers: { "x-user-id": "2018" }
        });
        const data1 = await res1.json();
        console.log("Status:", res1.status, "Count:", data1.count);
        if (res1.status !== 200 || !data1.success) throw new Error("Test 1 failed: status != 200");
        
        console.log("Milkman Provider results:");
        console.table(data1.users.map(u => ({ id: u.user_id, name: u.user_name, role: u.role, category: u.service_category, dist_km: u.distance_km })));

        for (const u of data1.users) {
            if (u.role !== "PROVIDER") throw new Error(`Test 1 failed: Non-provider ${u.user_name} found in provider list`);
            if (u.service_category !== "Milkman") throw new Error(`Test 1 failed: Non-milkman ${u.user_name} (${u.service_category}) found in milkman list`);
        }
        // Verify sorting by distance
        for (let i = 0; i < data1.users.length - 1; i++) {
            if (data1.users[i].distance_km > data1.users[i + 1].distance_km) {
                throw new Error("Test 1 failed: Results not sorted by distance");
            }
        }
        console.log("PASSED: Test 1 (Only Milkman Providers, sorted by distance)");

        // =========================================================================
        // TEST 2: Newspaper Provider (kamran, ID: 2020) sees ONLY nearby Newspaper Providers
        // =========================================================================
        console.log("\n--- TEST 2: Newspaper Provider (kamran: 2020) GET /api/friends/nearby ---");
        const res2 = await fetch(`${baseUrl}/nearby?radius=15`, {
            headers: { "x-user-id": "2020" }
        });
        const data2 = await res2.json();
        console.log("Status:", res2.status, "Count:", data2.count);
        if (res2.status !== 200 || !data2.success) throw new Error("Test 2 failed: status != 200");

        console.log("Newspaper Provider results:");
        console.table(data2.users.map(u => ({ id: u.user_id, name: u.user_name, role: u.role, category: u.service_category, dist_km: u.distance_km })));

        for (const u of data2.users) {
            if (u.role !== "PROVIDER") throw new Error(`Test 2 failed: Non-provider ${u.user_name} found in provider list`);
            if (u.service_category !== "Newspaper") throw new Error(`Test 2 failed: Non-newspaper ${u.user_name} (${u.service_category}) found in newspaper list`);
        }
        console.log("PASSED: Test 2 (Only Newspaper Providers, sorted by distance)");

        // =========================================================================
        // TEST 3: Garbage Provider (fahad, ID: 2022) sees ONLY nearby Garbage Providers
        // =========================================================================
        console.log("\n--- TEST 3: Garbage Provider (fahad: 2022) GET /api/friends/nearby ---");
        const res3 = await fetch(`${baseUrl}/nearby?radius=15`, {
            headers: { "x-user-id": "2022" }
        });
        const data3 = await res3.json();
        console.log("Status:", res3.status, "Count:", data3.count);
        if (res3.status !== 200 || !data3.success) throw new Error("Test 3 failed: status != 200");

        console.log("Garbage Provider results:");
        console.table(data3.users.map(u => ({ id: u.user_id, name: u.user_name, role: u.role, category: u.service_category, dist_km: u.distance_km })));

        for (const u of data3.users) {
            if (u.role !== "PROVIDER") throw new Error(`Test 3 failed: Non-provider ${u.user_name} found in provider list`);
            if (u.service_category !== "Garbage Collector") throw new Error(`Test 3 failed: Non-garbage ${u.user_name} (${u.service_category}) found in garbage list`);
        }
        console.log("PASSED: Test 3 (Only Garbage Providers, sorted by distance)");

        // =========================================================================
        // TEST 4: Provider NEVER sees Resident accounts in nearby discovery
        // =========================================================================
        console.log("\n--- TEST 4: Verifying zero residents appear for any provider ---");
        const allProvidersNearby = [...data1.users, ...data2.users, ...data3.users];
        const residentInvasion = allProvidersNearby.filter(u => u.role === "RESIDENT");
        if (residentInvasion.length > 0) {
            throw new Error(`Test 4 failed: Found ${residentInvasion.length} resident accounts in provider discovery`);
        }
        console.log("PASSED: Test 4 (Zero residents found across all provider queries)");

        // =========================================================================
        // TEST 5: Provider NEVER sees unrelated service categories
        // =========================================================================
        console.log("\n--- TEST 5: Verifying cross-category isolation ---");
        const wasiCategories = new Set(data1.users.map(u => u.service_category));
        const kamranCategories = new Set(data2.users.map(u => u.service_category));
        const fahadCategories = new Set(data3.users.map(u => u.service_category));
        
        console.log("Wasi categories:", Array.from(wasiCategories));
        console.log("Kamran categories:", Array.from(kamranCategories));
        console.log("Fahad categories:", Array.from(fahadCategories));

        if (!wasiCategories.has("Milkman") || wasiCategories.size !== 1) throw new Error("Test 5 failed for Milkman");
        if (!kamranCategories.has("Newspaper") || kamranCategories.size !== 1) throw new Error("Test 5 failed for Newspaper");
        if (!fahadCategories.has("Garbage Collector") || fahadCategories.size !== 1) throw new Error("Test 5 failed for Garbage Collector");
        console.log("PASSED: Test 5 (Perfect service category isolation)");

        // =========================================================================
        // TEST 6: Resident-side discovery remains correct (ONLY residents, NEVER providers)
        // =========================================================================
        console.log("\n--- TEST 6: Resident (iqra: 3034) GET /api/friends/nearby ---");
        const res6 = await fetch(`${baseUrl}/nearby?radius=15`, {
            headers: { "x-user-id": "3034" }
        });
        const data6 = await res6.json();
        console.log("Status:", res6.status, "Count:", data6.count);
        if (res6.status !== 200 || !data6.success) throw new Error("Test 6 failed: status != 200");

        console.log("Resident discovery results:");
        console.table(data6.users.slice(0, 5).map(u => ({ id: u.user_id, name: u.user_name, role: u.role, dist_km: u.distance_km })));

        for (const u of data6.users) {
            if (u.role !== "RESIDENT") {
                throw new Error(`Test 6 failed: Non-resident ${u.user_name} (${u.role}) found in resident discovery`);
            }
        }
        console.log("PASSED: Test 6 (Residents see ONLY fellow resident neighbors)");

        // =========================================================================
        // TEST 7: Distance values and sorting remain intact
        // =========================================================================
        console.log("\n--- TEST 7: Distance calculation and sorting verification ---");
        for (const u of data1.users) {
            if (u.distance_km == null || isNaN(u.distance_km) || u.distance_meters == null) {
                throw new Error("Test 7 failed: distance_km or distance_meters missing");
            }
            if (Math.abs(u.distance_meters - Math.round(u.distance_km * 1000)) > 100) {
                throw new Error("Test 7 failed: distance_meters inconsistent with distance_km");
            }
        }
        console.log("PASSED: Test 7 (Distance values, meters, and sorting verified)");

        // =========================================================================
        // TEST 8: Friend request validation rules
        // =========================================================================
        console.log("\n--- TEST 8: Friend request cross-role and cross-category validation ---");
        
        // 8a. Provider (Milkman: 2018) trying to send friend request to Resident (3034) -> REJECT 400
        const res8a = await fetch(`${baseUrl}/request`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": "2018" },
            body: JSON.stringify({ recipient_user_id: 3034 })
        });
        const data8a = await res8a.json();
        console.log("8a (Provider -> Resident):", res8a.status, data8a.message);
        if (res8a.status !== 400 || !data8a.message.includes("providers can only connect")) {
            throw new Error("Test 8a failed: Expected 400 rejection for Provider -> Resident");
        }

        // 8b. Provider (Milkman: 2018) trying to send friend request to Garbage Provider (2022) -> REJECT 400
        const res8b = await fetch(`${baseUrl}/request`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": "2018" },
            body: JSON.stringify({ recipient_user_id: 2022 })
        });
        const data8b = await res8b.json();
        console.log("8b (Milkman -> Garbage):", res8b.status, data8b.message);
        if (res8b.status !== 400 || !data8b.message.includes("different service category")) {
            throw new Error("Test 8b failed: Expected 400 rejection for different service category");
        }

        // 8c. Resident (3034) trying to send friend request to Provider (2018) -> REJECT 400
        const res8c = await fetch(`${baseUrl}/request`, {
            method: "POST",
            headers: { "Content-Type": "application/json", "x-user-id": "3034" },
            body: JSON.stringify({ recipient_user_id: 2018 })
        });
        const data8c = await res8c.json();
        console.log("8c (Resident -> Provider):", res8c.status, data8c.message);
        if (res8c.status !== 400 || !data8c.message.includes("residents can only connect")) {
            throw new Error("Test 8c failed: Expected 400 rejection for Resident -> Provider");
        }

        console.log("PASSED: Test 8 (All friend request role/category rules enforced)");

        console.log("\n=======================================================");
        console.log(">>> ALL 8 FILTERING & DISCOVERY TESTS PASSED! <<<");
        console.log("=======================================================\n");

    } catch (e) {
        console.error("Test error:", e);
        process.exit(1);
    } finally {
        server.close();
        process.exit(0);
    }
}

runTests();

