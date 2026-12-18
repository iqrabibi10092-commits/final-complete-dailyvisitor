const express = require("express");
const cors = require("cors");
const providerVisitsRoutes = require("./routes/provider_visits");
const { poolPromise, sql } = require("./db");
const http = require("http");

async function runWorkflowTests() {
    const app = express();
    app.use(cors());
    app.use(express.json());

    app.use("/api/visits", providerVisitsRoutes);

    const server = http.createServer(app);
    await new Promise((resolve) => server.listen(0, resolve));
    const port = server.address().port;
    const baseUrl = `http://localhost:${port}/api/visits`;

    console.log(`Test server running at ${baseUrl}`);

    try {
        const pool = await poolPromise;

        // Find an approved/accepted service request
        const reqResult = await pool.request().query(`
            SELECT TOP 1 sr.request_id, sr.resident_id, sp.user_id AS provider_user_id, sr.selected_days
            FROM ServiceRequests sr
            INNER JOIN ServiceProviders sp ON sr.provider_id = sp.provider_id
            WHERE sr.status = 'ACCEPTED'
            ORDER BY sr.request_id ASC
        `);

        if (reqResult.recordset.length === 0) {
            console.log("No accepted service requests found to test against.");
            server.close();
            process.exit(0);
        }

        const testReq = reqResult.recordset[0];
        const requestId = testReq.request_id;
        const assignedProvUserId = testReq.provider_user_id;
        const testDate = "2026-11-04";
        const originalSelectedDays = testReq.selected_days;

        console.log(`Using Request ID: ${requestId}, Assigned Provider: ${assignedProvUserId}, Test Date: ${testDate}`);

        // Helper to reset visit status in DB
        const setVisitStatus = async (status, extraProps = {}) => {
            let data = {};
            try {
                if (originalSelectedDays) data = JSON.parse(originalSelectedDays);
            } catch (e) { }
            if (!data.visit_statuses) data.visit_statuses = {};
            data.visit_statuses[testDate] = {
                status: status,
                actual_provider_id: assignedProvUserId,
                ...extraProps
            };
            await pool.request()
                .input("rid", sql.Int, requestId)
                .input("days", sql.NVarChar(sql.MAX), JSON.stringify(data))
                .query(`UPDATE ServiceRequests SET selected_days = @days WHERE request_id = @rid`);
        };

        // Clean up test notifications
        await pool.request()
            .input("rid", sql.Int, requestId)
            .input("sdate", sql.Date, testDate)
            .query(`DELETE FROM Notifications WHERE request_id = @rid AND service_date = @sdate`);

        // ==========================================
        // PART 1: START VISIT TESTS (WITHOUT GPS)
        // ==========================================

        // Test 1: Start Visit missing provider identity
        console.log("\n--- Test 1: Start Visit missing provider_user_id should fail 400 ---");
        const res1 = await fetch(`${baseUrl}/requests/${requestId}/dates/${testDate}/status`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ status: "In Progress" })
        });
        const json1 = await res1.json();
        console.log("Status:", res1.status, json1.message);
        if (res1.status !== 400 || json1.success !== false) throw new Error("Test 1 failed");
        console.log("PASSED: Test 1");

        // Test 2: Start Visit unauthorized provider (403)
        console.log("\n--- Test 2: Start Visit unauthorized provider should fail 403 ---");
        await setVisitStatus("Pending");
        const res2 = await fetch(`${baseUrl}/requests/${requestId}/dates/${testDate}/status`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ status: "In Progress", provider_user_id: 999999 })
        });
        const json2 = await res2.json();
        console.log("Status:", res2.status, json2.message);
        if (res2.status !== 403 || json2.success !== false) throw new Error("Test 2 failed");
        console.log("PASSED: Test 2");

        // Test 3: Start Visit on already completed visit should fail 400
        console.log("\n--- Test 3: Start Visit on Completed visit should fail 400 ---");
        await setVisitStatus("Completed");
        const res3 = await fetch(`${baseUrl}/requests/${requestId}/dates/${testDate}/status`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ status: "In Progress", provider_user_id: assignedProvUserId })
        });
        const json3 = await res3.json();
        console.log("Status:", res3.status, json3.message);
        if (res3.status !== 400 || json3.success !== false) throw new Error("Test 3 failed");
        console.log("PASSED: Test 3");

        // Test 4: Start Visit with ZERO GPS coordinates (SUCCESS)
        console.log("\n--- Test 4: Start Visit with NO GPS parameters (success) ---");
        await setVisitStatus("Pending");
        const res4 = await fetch(`${baseUrl}/requests/${requestId}/dates/${testDate}/status`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                status: "In Progress",
                provider_user_id: assignedProvUserId
                // Notice: ZERO latitude/longitude passed!
            })
        });
        const json4 = await res4.json();
        console.log("Status:", res4.status, json4);
        if (res4.status !== 200 || json4.status !== "In Progress") {
            throw new Error("Test 4 failed: Start Visit without GPS failed");
        }

        // Verify DB recorded In Progress and started_at timestamp
        const checkDb1 = await pool.request().input("rid", sql.Int, requestId).query(`SELECT selected_days FROM ServiceRequests WHERE request_id = @rid`);
        const dbSchedule1 = JSON.parse(checkDb1.recordset[0].selected_days);
        const dayStatus1 = dbSchedule1.visit_statuses[testDate];
        if (dayStatus1.status !== "In Progress" || !dayStatus1.started_at) {
            throw new Error("Test 4 failed: DB did not record In Progress or started_at timestamp");
        }
        console.log("DB started_at timestamp:", dayStatus1.started_at);

        // Verify ServiceStarted notification was sent
        const notifCheck1 = await pool.request()
            .input("rid", sql.Int, requestId)
            .input("sdate", sql.Date, testDate)
            .query(`SELECT notification_id, notification_type, title, message FROM Notifications WHERE request_id = @rid AND service_date = @sdate AND notification_type = 'ServiceStarted'`);
        if (notifCheck1.recordset.length !== 1) {
            throw new Error("Test 4 failed: Expected exactly 1 ServiceStarted notification");
        }
        console.log("Notification sent:", notifCheck1.recordset[0].title, "-", notifCheck1.recordset[0].message);
        console.log("PASSED: Test 4");

        // Test 5: Duplicate Start Visit (Idempotent 200, no duplicate notification)
        console.log("\n--- Test 5: Duplicate Start Visit (Idempotent, no duplicate notif) ---");
        const res5 = await fetch(`${baseUrl}/requests/${requestId}/dates/${testDate}/status`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                status: "In Progress",
                provider_user_id: assignedProvUserId
            })
        });
        const json5 = await res5.json();
        console.log("Status:", res5.status, json5);
        if (res5.status !== 200 || json5.status !== "In Progress" || json5.message !== "Visit is already in progress.") {
            throw new Error("Test 5 failed: Idempotent duplicate check incorrect");
        }
        const notifCount1 = await pool.request()
            .input("rid", sql.Int, requestId)
            .input("sdate", sql.Date, testDate)
            .query(`SELECT COUNT(*) as count FROM Notifications WHERE request_id = @rid AND service_date = @sdate AND notification_type = 'ServiceStarted'`);
        if (notifCount1.recordset[0].count !== 1) {
            throw new Error("Test 5 failed: Duplicate notification was created!");
        }
        console.log("PASSED: Test 5 (No duplicate notification created)");

        // ==========================================
        // PART 2: I AM ARRIVED TESTS (WITHOUT GPS)
        // ==========================================

        // Test 6: Provider arrival with NO GPS parameters (success)
        console.log("\n--- Test 6: Provider arrival with NO GPS parameters (success) ---");
        const res6 = await fetch(`${baseUrl}/requests/${requestId}/dates/${testDate}/arrive`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ provider_user_id: assignedProvUserId }) // Zero GPS provided
        });
        const json6 = await res6.json();
        console.log("Status:", res6.status, json6);
        if (res6.status !== 200 || json6.status !== "Arrived") {
            throw new Error("Test 6 failed");
        }

        // Verify DB arrived_at
        const checkDb2 = await pool.request().input("rid", sql.Int, requestId).query(`SELECT selected_days FROM ServiceRequests WHERE request_id = @rid`);
        const dbSchedule2 = JSON.parse(checkDb2.recordset[0].selected_days);
        const dayStatus2 = dbSchedule2.visit_statuses[testDate];
        if (dayStatus2.status !== "Arrived" || !dayStatus2.arrived_at) {
            throw new Error("Test 6 failed: DB did not record Arrived status or arrived_at timestamp");
        }
        console.log("DB arrived_at timestamp:", dayStatus2.arrived_at);

        // Verify ServiceArrived notification was sent
        const notifCheck2 = await pool.request()
            .input("rid", sql.Int, requestId)
            .input("sdate", sql.Date, testDate)
            .query(`SELECT notification_id, notification_type, title, message FROM Notifications WHERE request_id = @rid AND service_date = @sdate AND notification_type = 'ServiceArrived'`);
        if (notifCheck2.recordset.length !== 1) {
            throw new Error("Test 6 failed: Expected exactly 1 ServiceArrived notification");
        }
        console.log("Notification sent:", notifCheck2.recordset[0].title, "-", notifCheck2.recordset[0].message);
        console.log("PASSED: Test 6");

        // Test 7: Duplicate Arrival check
        console.log("\n--- Test 7: Duplicate Arrival action (Idempotent 200) ---");
        const res7 = await fetch(`${baseUrl}/requests/${requestId}/dates/${testDate}/arrive`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ provider_user_id: assignedProvUserId })
        });
        const json7 = await res7.json();
        console.log("Status:", res7.status, json7);
        if (res7.status !== 200 || json7.status !== "Arrived" || json7.message !== "Provider already marked arrived.") {
            throw new Error("Test 7 failed: Duplicate arrival failed");
        }
        console.log("PASSED: Test 7");

        // Test 8: Complete delivery transition from Arrived state
        console.log("\n--- Test 8: Complete delivery transition from Arrived state ---");
        const res8 = await fetch(`${baseUrl}/requests/${requestId}/dates/${testDate}/status`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                status: "Completed",
                provider_user_id: assignedProvUserId
            })
        });
        const json8 = await res8.json();
        console.log("Status:", res8.status, json8);
        if (res8.status !== 200 || json8.status !== "Completed") {
            throw new Error("Test 8 failed: Complete delivery failed");
        }
        console.log("PASSED: Test 8");

        // Restore original DB state
        await pool.request()
            .input("rid", sql.Int, requestId)
            .input("days", sql.NVarChar(sql.MAX), originalSelectedDays)
            .query(`UPDATE ServiceRequests SET selected_days = @days WHERE request_id = @rid`);

        await pool.request()
            .input("rid", sql.Int, requestId)
            .input("sdate", sql.Date, testDate)
            .query(`DELETE FROM Notifications WHERE request_id = @rid AND service_date = @sdate`);

        console.log("\n>>> ALL 8 INTEGRATION TESTS PASSED SUCCESSFULLY! <<<\n");
    } catch (err) {
        console.error("Test error:", err);
        process.exit(1);
    } finally {
        server.close();
        process.exit(0);
    }
}

runWorkflowTests();
