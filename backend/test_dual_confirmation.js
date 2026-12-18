/**
 * Comprehensive integration test for Dual Confirmation Attendance & Payment System.
 * Covers all 12 required scenarios against real Express routes and SQL Server.
 */
const assert = require("assert");
const http = require("http");
const express = require("express");
const cors = require("cors");

const { sql, poolPromise } = require("./db");
const { router: attendanceRoutes } = require("./routes/attendance");
const paymentRoutes = require("./routes/payments");
const notificationRoutes = require("./routes/notifications");
const providerRoutes = require("./routes/provider");
const providerVisitsRoutes = require("./routes/provider_visits");
const residentMyServicesRoutes = require("./routes/resident_my_services");
const { ensureAttendanceSchema, processExpiredConfirmations } = require("./utils/attendance_service");

function buildTestApp() {
    const app = express();
    app.use(cors());
    app.use(express.json());
    app.use(express.urlencoded({ extended: true }));
    app.use("/api/attendance", attendanceRoutes);
    app.use("/api/payments", paymentRoutes);
    app.use("/api/notifications", notificationRoutes);
    app.use("/api/provider", providerRoutes);
    app.use("/api/visits", providerVisitsRoutes);
    app.use("/api/resident", residentMyServicesRoutes);
    return app;
}

async function runTests() {
    const app = buildTestApp();
    const server = await new Promise((resolve) => {
        const s = http.createServer(app);
        s.listen(0, "127.0.0.1", () => resolve(s));
    });
    const baseUrl = `http://127.0.0.1:${server.address().port}`;
    const pool = await poolPromise;
    await ensureAttendanceSchema(pool);

    const createdUserIds = [];
    const createdReqIds = [];
    const createdSpIds = [];
    const ts = Date.now();

    const dateDay1 = "2026-12-03";
    const dateDay2 = "2026-12-04";

    try {
        // Seed Resident, Provider, and unauthorized intruder user
        const uRes = await pool.request().query(`
            INSERT INTO Users (user_name, user_email, user_password, gender, contact_no, role)
            OUTPUT INSERTED.user_id
            VALUES
              ('Test Dual Resident', 'dual_res_${ts}@test.com', 'pass', 'Female', '03001110001', 'RESIDENT'),
              ('Test Dual Provider', 'dual_prov_${ts}@test.com', 'pass', 'Male', '03001110002', 'PROVIDER'),
              ('Test Intruder User', 'dual_int_${ts}@test.com', 'pass', 'Male', '03001110003', 'RESIDENT');
        `);
        const residentId = uRes.recordset[0].user_id;
        const providerUserId = uRes.recordset[1].user_id;
        const intruderUserId = uRes.recordset[2].user_id;
        createdUserIds.push(residentId, providerUserId, intruderUserId);

        // Fetch 4 subservices (or reuse available ones) for Milk, Butter, Eggs, Bread independence test
        const subRes = await pool.request().query("SELECT TOP 4 Id, name FROM SubService ORDER BY Id ASC");
        assert.ok(subRes.recordset.length >= 1, "At least 1 SubService row must exist");

        const serviceSpecs = [
            { label: "Milk", qty: 2, price: 200, kind: "Regular", serviceType: "Regular" },
            { label: "Butter", qty: 1, price: 500, kind: "Regular", serviceType: "Regular" },
            { label: "Eggs", qty: 3, price: 150, kind: "Extra", serviceType: "One-Time" },
            { label: "Bread", qty: 1, price: 120, kind: "Regular", serviceType: "One-Time" },
        ];

        for (let i = 0; i < serviceSpecs.length; i++) {
            const sub = subRes.recordset[i % subRes.recordset.length];
            const spec = serviceSpecs[i];
            const spIns = await pool.request()
                .input("uid", sql.Int, providerUserId)
                .input("sid", sql.Int, sub.Id)
                .input("price", sql.Decimal(10, 2), spec.price)
                .query(`
                    INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active)
                    OUTPUT INSERTED.provider_id
                    VALUES (@uid, @sid, 10, @price, 1);
                `);
            const spId = spIns.recordset[0].provider_id;
            createdSpIds.push(spId);

            const selectedDaysObj =
                spec.kind === "Extra"
                    ? {
                          request_kind: "Extra",
                          service_type: "One-Time",
                          selected_dates: [{ date: dateDay1, quantity: spec.qty }],
                      }
                    : {
                          request_kind: "Regular",
                          service_type: spec.serviceType,
                          repeat_type: "Daily",
                          days: [
                              {
                                  day_title: "Thursday",
                                  quantity: spec.qty,
                                  shifts: [{ title: "Morning", from_time: "06:00", to_time: "10:00" }],
                              },
                              {
                                  day_title: "Friday",
                                  quantity: spec.qty,
                                  shifts: [{ title: "Morning", from_time: "06:00", to_time: "10:00" }],
                              },
                          ],
                      };

            const srIns = await pool.request()
                .input("res_id", sql.Int, residentId)
                .input("sp_id", sql.Int, spId)
                .input("sub_id", sql.Int, sub.Id)
                .input("sd", sql.NVarChar(sql.MAX), JSON.stringify(selectedDaysObj))
                .input("price", sql.Decimal(10, 2), spec.price)
                .query(`
                    INSERT INTO ServiceRequests (
                        resident_id, provider_id, sub_service_id, start_date, selected_days,
                        from_time, to_time, status, service_price, price_unit
                    )
                    OUTPUT INSERTED.request_id
                    VALUES (
                        @res_id, @sp_id, @sub_id, '2026-12-01', @sd,
                        '06:00', '10:00', 'Accepted', @price, 'unit'
                    );
                `);
            spec.requestId = srIns.recordset[0].request_id;
            createdReqIds.push(spec.requestId);
        }

        const milkReq = serviceSpecs[0];
        const butterReq = serviceSpecs[1];
        const eggsReq = serviceSpecs[2];
        const breadReq = serviceSpecs[3];

        // Ownership checks (Unauthorized Provider & Resident)
        const unauthProvResp = await fetch(`${baseUrl}/api/attendance/provider/complete`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                request_id: milkReq.requestId,
                delivery_date: dateDay1,
                provider_user_id: intruderUserId,
            }),
        });
        assert.strictEqual(unauthProvResp.status, 403, "Unauthorized user must not mark provider complete");

        // Scenario 4: Before Provider completes Bread, Resident cannot confirm it AND auto-confirm ignores it
        const earlyConfirmResp = await fetch(`${baseUrl}/api/attendance/resident/confirm`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                request_id: breadReq.requestId,
                delivery_date: dateDay1,
                resident_user_id: residentId,
                delivered: true,
            }),
        });
        assert.strictEqual(earlyConfirmResp.status, 400, "Resident must not confirm uncompleted service");

        // Scenario 1 + 8: Provider marks Milk Complete on dateDay1 (twice to verify idempotency)
        const milkComp1 = await fetch(`${baseUrl}/api/attendance/provider/complete`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                request_id: milkReq.requestId,
                delivery_date: dateDay1,
                provider_user_id: providerUserId,
            }),
        });
        const milkComp1Json = await milkComp1.json();
        assert.strictEqual(milkComp1.status, 200);
        assert.strictEqual(milkComp1Json.attendance.attendance_status, "Awaiting Resident");
        assert.strictEqual(milkComp1Json.attendance.is_billable, false, "Provider completion alone must NOT make charge billable");

        // Duplicate tap on Provider Complete -> idempotent 200, no duplicate record
        const milkComp2 = await fetch(`${baseUrl}/api/attendance/provider/complete`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                request_id: milkReq.requestId,
                delivery_date: dateDay1,
                provider_user_id: providerUserId,
            }),
        });
        const milkComp2Json = await milkComp2.json();
        assert.strictEqual(milkComp2.status, 200);
        assert.strictEqual(milkComp2Json.idempotent, true);

        // Verify NO Payments exist yet before Resident confirmation
        const prePayRes = await pool.request()
            .input("rid", sql.Int, residentId)
            .query(`
                SELECT COUNT(*) AS cnt
                FROM Payments p INNER JOIN ServiceRequests sr ON p.request_id = sr.request_id
                WHERE sr.resident_id = @rid
            `);
        assert.strictEqual(prePayRes.recordset[0].cnt, 0, "No payment must exist while only Awaiting Resident");

        // Scenario 5 Check: Butter, Eggs, Bread must NOT be affected when Milk is completed
        const eggsPre = await pool.request()
            .input("req_id", sql.Int, eggsReq.requestId)
            .query("SELECT COUNT(*) AS cnt FROM DeliveryAttendances WHERE request_id = @req_id");
        assert.strictEqual(eggsPre.recordset[0].cnt, 0, "Eggs attendance must stay independent from Milk");

        // Ownership check for Resident confirmation
        const unauthResConfirm = await fetch(`${baseUrl}/api/attendance/resident/confirm`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                request_id: milkReq.requestId,
                delivery_date: dateDay1,
                resident_user_id: intruderUserId,
                delivered: true,
            }),
        });
        assert.strictEqual(unauthResConfirm.status, 403);

        // Resident confirms Milk Delivered -> Confirmed + billable Rs 400 (2 * 200)
        const milkResConfirm = await fetch(`${baseUrl}/api/attendance/resident/confirm`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                request_id: milkReq.requestId,
                delivery_date: dateDay1,
                resident_user_id: residentId,
                delivered: true,
            }),
        });
        const milkResConfirmJson = await milkResConfirm.json();
        assert.strictEqual(milkResConfirm.status, 200);
        assert.strictEqual(milkResConfirmJson.attendance.attendance_status, "Confirmed");
        assert.strictEqual(milkResConfirmJson.attendance.applicable_charge, 400);
        assert.ok(milkResConfirmJson.payment_id, "Payment record must be linked on Confirmed delivery");

        // Scenario 8: Resident cannot change finalized Confirmed delivery to Disputed
        const milkFlipAttempt = await fetch(`${baseUrl}/api/attendance/resident/confirm`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                request_id: milkReq.requestId,
                delivery_date: dateDay1,
                resident_user_id: residentId,
                delivered: false,
                reason: "Changed mind",
            }),
        });
        assert.strictEqual(milkFlipAttempt.status, 409, "Finalized attendance must not be altered");

        // Scenario 6: Different date on Milk (dateDay2) -> independent timer & adds another 400 to Monthly bill!
        const milkDay2Comp = await fetch(`${baseUrl}/api/attendance/provider/complete`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                request_id: milkReq.requestId,
                delivery_date: dateDay2,
                provider_user_id: providerUserId,
            }),
        });
        assert.strictEqual(milkDay2Comp.status, 200);
        const milkDay2Confirm = await fetch(`${baseUrl}/api/attendance/resident/confirm`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                request_id: milkReq.requestId,
                delivery_date: dateDay2,
                resident_user_id: residentId,
                delivered: true,
            }),
        });
        assert.strictEqual(milkDay2Confirm.status, 200);

        // Scenario 2: Eggs (Extra) -> Provider Complete -> Resident Not Delivered -> Disputed & non-billable
        const eggsComp = await fetch(`${baseUrl}/api/attendance/provider/complete`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                request_id: eggsReq.requestId,
                delivery_date: dateDay1,
                provider_user_id: providerUserId,
            }),
        });
        assert.strictEqual(eggsComp.status, 200);
        const eggsDispute = await fetch(`${baseUrl}/api/attendance/resident/confirm`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                request_id: eggsReq.requestId,
                delivery_date: dateDay1,
                resident_user_id: residentId,
                delivered: false,
                reason: "Gate stayed locked, no eggs left",
            }),
        });
        const eggsDisputeJson = await eggsDispute.json();
        assert.strictEqual(eggsDispute.status, 200);
        assert.strictEqual(eggsDisputeJson.attendance.attendance_status, "Disputed");
        assert.strictEqual(eggsDisputeJson.attendance.is_billable, false);
        assert.strictEqual(eggsDisputeJson.payment_id, null, "Disputed delivery must not generate payment");

        // Verify Provider received AttendanceDisputed notification
        const provNotifsResp = await fetch(`${baseUrl}/api/notifications/${providerUserId}`);
        const provNotifsJson = await provNotifsResp.json();
        assert.ok(
            provNotifsJson.notifications.some(
                (n) => n.notification_type === "AttendanceDisputed" && n.request_id === eggsReq.requestId
            ),
            "Provider must be notified of Resident dispute"
        );

        // Scenario 3 & 7: Butter -> Provider marks Complete with shortened 2-second test deadline; no Resident action -> auto-confirm!
        const butterComp = await fetch(`${baseUrl}/api/attendance/provider/complete`, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
                request_id: butterReq.requestId,
                delivery_date: dateDay1,
                provider_user_id: providerUserId,
                deadline_seconds: 2,
            }),
        });
        assert.strictEqual(butterComp.status, 200);

        // Wait 2.6 seconds so SQL Server SYSUTCDATETIME() passes confirmation_deadline
        await new Promise((r) => setTimeout(r, 2600));

        // Simulate app closed: run backend scheduler task directly
        const autoConfirmedRecords = await processExpiredConfirmations(pool);
        const butterAuto = autoConfirmedRecords.find((a) => a.request_id === butterReq.requestId);
        assert.ok(butterAuto, "Butter must be auto-confirmed after 2s deadline");
        assert.strictEqual(butterAuto.attendance_status, "Auto-confirmed");
        assert.strictEqual(butterAuto.confirmation_mode, "Automatic");
        assert.ok(butterAuto.auto_confirmed_at);
        assert.strictEqual(butterAuto.applicable_charge, 500);

        // Re-running scheduler must be idempotent (zero duplicate auto-confirms / notifications)
        const rerun = await processExpiredConfirmations(pool);
        assert.strictEqual(
            rerun.some((a) => a.request_id === butterReq.requestId),
            false,
            "Already Auto-confirmed delivery must not re-process"
        );

        // Check BOTH Resident & Provider received AttendanceAutoConfirmed notification (exactly 1 each)
        const resNotifsResp = await fetch(`${baseUrl}/api/notifications/${residentId}`);
        const resNotifsJson = await resNotifsResp.json();
        const resAutoNotifs = resNotifsJson.notifications.filter(
            (n) => n.notification_type === "AttendanceAutoConfirmed" && n.request_id === butterReq.requestId
        );
        assert.strictEqual(resAutoNotifs.length, 1, "Resident must receive exactly 1 auto-confirm notification");

        const provNotifsAfterAuto = await (await fetch(`${baseUrl}/api/notifications/${providerUserId}`)).json();
        const provAutoNotifs = provNotifsAfterAuto.notifications.filter(
            (n) => n.notification_type === "AttendanceAutoConfirmed" && n.request_id === butterReq.requestId
        );
        assert.strictEqual(provAutoNotifs.length, 1, "Provider must receive exactly 1 auto-confirm notification");

        // Bread was NEVER completed by Provider -> verify it NEVER auto-confirmed and has NO DeliveryAttendances row
        const breadAttCheck = await pool.request()
            .input("req_id", sql.Int, breadReq.requestId)
            .query("SELECT COUNT(*) AS cnt FROM DeliveryAttendances WHERE request_id = @req_id");
        assert.strictEqual(breadAttCheck.recordset[0].cnt, 0, "Uncompleted Bread must never auto-confirm");

        // Scenario 9 & 10 & 11: Payments & Calendar API accuracy + Resident/Provider consistency
        const resPayResp = await fetch(`${baseUrl}/api/payments/resident/${residentId}?month=2026-12`);
        const resPayJson = await resPayResp.json();
        assert.strictEqual(resPayResp.status, 200);

        // Total billable across all services:
        // Milk (dateDay1 400 + dateDay2 400 = 800 Monthly) + Butter (dateDay1 500 Auto-confirmed Monthly) = Rs 1300!
        // Eggs (Disputed = 0) + Bread (Scheduled = 0)
        const totalPayable = resPayJson.payments.reduce((sum, p) => sum + parseFloat(p.amount), 0);
        assert.strictEqual(totalPayable, 1300, `Expected Rs 1300 total payable (Milk 800 + Butter 500), got ${totalPayable}`);

        // Verify Provider receives the exact same payment total and calendar statuses
        const provPayResp = await fetch(`${baseUrl}/api/payments/provider/${providerUserId}?month=2026-12`);
        const provPayJson = await provPayResp.json();
        const provPayable = provPayJson.payments.reduce((sum, p) => sum + parseFloat(p.amount), 0);
        assert.strictEqual(provPayable, 1300, "Provider and Resident payment totals must match");

        // Check dateDay1 calendar shows all 4 services independently on 2026-12-03
        const day1Entries = resPayJson.calendar.dates[dateDay1] || [];
        assert.strictEqual(day1Entries.length, 4, "Calendar on 2026-12-03 must show all 4 services separately");
        const milkEntry = day1Entries.find((e) => e.request_id === milkReq.requestId);
        const butterEntry = day1Entries.find((e) => e.request_id === butterReq.requestId);
        const eggsEntry = day1Entries.find((e) => e.request_id === eggsReq.requestId);
        const breadEntry = day1Entries.find((e) => e.request_id === breadReq.requestId);

        assert.strictEqual(milkEntry.attendance_status, "Confirmed");
        assert.strictEqual(milkEntry.confirmation_mode, "Manual");
        assert.strictEqual(butterEntry.attendance_status, "Auto-confirmed");
        assert.strictEqual(butterEntry.confirmation_mode, "Automatic");
        assert.strictEqual(butterEntry.payment_status, "Pending"); // Attendance finalized, payment still Pending!
        assert.strictEqual(eggsEntry.attendance_status, "Disputed");
        assert.strictEqual(eggsEntry.is_billable, false);
        assert.strictEqual(breadEntry.attendance_status, "Scheduled");

        // Scenario 12: Mark Paid on Butter payment keeps Mark Paid intact and leaves Attendance intact
        const butterPayRow = resPayJson.payments.find((p) => p.request_id === butterReq.requestId);
        assert.ok(butterPayRow);
        const markPaidResp = await fetch(`${baseUrl}/api/payments/${butterPayRow.payment_id}/status`, {
            method: "PUT",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ user_id: providerUserId, status: "Paid" }),
        });
        assert.strictEqual(markPaidResp.status, 200);

        const afterPayCalendar = await (await fetch(`${baseUrl}/api/attendance/calendar?user_id=${residentId}&role=RESIDENT&month=2026-12`)).json();
        const butterCalAfterPay = afterPayCalendar.dates[dateDay1].find((e) => e.request_id === butterReq.requestId);
        assert.strictEqual(butterCalAfterPay.attendance_status, "Auto-confirmed");
        assert.strictEqual(butterCalAfterPay.payment_status, "Paid");

        console.log("ALL DUAL CONFIRMATION BACKEND TESTS PASSED (10/10 verification groups)");
    } finally {
        try {
            if (createdReqIds.length > 0) {
                const reqList = createdReqIds.join(",");
                await pool.request().query(`DELETE FROM Notifications WHERE request_id IN (${reqList})`);
                await pool.request().query(`DELETE FROM DeliveryAttendances WHERE request_id IN (${reqList})`);
                await pool.request().query(`DELETE FROM Payments WHERE request_id IN (${reqList})`);
                await pool.request().query(`DELETE FROM ServiceRequests WHERE request_id IN (${reqList})`);
            }
            if (createdSpIds.length > 0) {
                await pool.request().query(`DELETE FROM ServiceProviders WHERE provider_id IN (${createdSpIds.join(",")})`);
            }
            if (createdUserIds.length > 0) {
                await pool.request().query(`DELETE FROM Users WHERE user_id IN (${createdUserIds.join(",")})`);
            }
        } catch (cleanupErr) {
            console.warn("Cleanup warning:", cleanupErr.message);
        }
        server.close();
    }
}

runTests()
    .then(() => process.exit(0))
    .catch((err) => {
        console.error("TEST FAILED:", err);
        process.exit(1);
    });
