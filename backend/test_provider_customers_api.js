const express = require("express");
const cors = require("cors");
const providerRoutes = require("./routes/provider");
const http = require("http");

async function runApiIntegrationTests() {
    const app = express();
    app.use(cors());
    app.use(express.json());
    app.use("/api/provider", providerRoutes);

    const server = http.createServer(app);
    await new Promise((resolve) => server.listen(0, resolve));
    const port = server.address().port;
    const baseUrl = `http://localhost:${port}/api/provider`;

    console.log(`Test server running at ${baseUrl}`);

    try {
        // Test 1: Valid provider 2022 by path param
        console.log("\n--- Test 1: GET /api/provider/customers/2022 ---");
        const res1 = await fetch(`${baseUrl}/customers/2022`);
        const json1 = await res1.json();
        console.log("Status:", res1.status);
        console.log("Success:", json1.success);
        console.log("Total Customers:", json1.total_customers);
        console.log("Total Subscriptions:", json1.total_subscriptions);
        if (res1.status !== 200 || !json1.success || json1.total_customers < 1) {
            throw new Error("Test 1 failed: Expected 200 and customers array");
        }
        console.log("Customer 1 services count:", json1.customers[0].services.length);
        console.log("Customer 1 address:", json1.customers[0].address.formatted_address);
        console.log("PASSED: Test 1");

        // Test 2: Valid provider 2022 by query param
        console.log("\n--- Test 2: GET /api/provider/customers?provider_id=2022 ---");
        const res2 = await fetch(`${baseUrl}/customers?provider_id=2022`);
        const json2 = await res2.json();
        console.log("Status:", res2.status);
        if (res2.status !== 200 || json2.total_customers !== json1.total_customers) {
            throw new Error("Test 2 failed: Query param should match path param result");
        }
        console.log("PASSED: Test 2");

        // Test 3: Non-existent provider
        console.log("\n--- Test 3: GET /api/provider/customers/999999 ---");
        const res3 = await fetch(`${baseUrl}/customers/999999`);
        const json3 = await res3.json();
        console.log("Status:", res3.status);
        console.log("Message:", json3.message);
        if (res3.status !== 404 || json3.success !== false) {
            throw new Error("Test 3 failed: Expected 404 Provider not found");
        }
        console.log("PASSED: Test 3");

        // Test 4: Resident user (role !== PROVIDER)
        console.log("\n--- Test 4: GET /api/provider/customers/1 (Resident ID) ---");
        const res4 = await fetch(`${baseUrl}/customers/1`);
        const json4 = await res4.json();
        console.log("Status:", res4.status);
        console.log("Message:", json4.message);
        if (res4.status !== 403 || json4.success !== false) {
            throw new Error("Test 4 failed: Expected 403 User is not a provider");
        }
        console.log("PASSED: Test 4");

        // Test 5: Invalid provider ID string
        console.log("\n--- Test 5: GET /api/provider/customers/notanid ---");
        const res5 = await fetch(`${baseUrl}/customers/notanid`);
        const json5 = await res5.json();
        console.log("Status:", res5.status);
        console.log("Message:", json5.message);
        if (res5.status !== 400 || json5.success !== false) {
            throw new Error("Test 5 failed: Expected 400 Invalid provider ID");
        }
        console.log("PASSED: Test 5");

        console.log("\n=========================================");
        console.log("ALL BACKEND API INTEGRATION TESTS PASSED!");
        console.log("=========================================\n");
    } finally {
        server.close();
        process.exit(0);
    }
}

runApiIntegrationTests().catch((err) => {
    console.error("Integration test error:", err);
    process.exit(1);
});

