const express = require('express');
const http = require('http');
const { sql, poolPromise } = require('./db');
const residentServiceRequestRoutes = require('./routes/resident_service_request');
const residentMyServicesRoutes = require('./routes/resident_my_services');

async function testExtraServiceFlow() {
    const app = express();
    app.use(express.json());
    app.use('/api/resident', residentServiceRequestRoutes);
    app.use('/api/resident', residentMyServicesRoutes);

    const server = http.createServer(app);
    await new Promise(r => server.listen(0, r));
    const port = server.address().port;
    const baseUrl = `http://localhost:${port}/api/resident`;

    console.log(`Server listening at ${baseUrl}`);

    let createdExtraRequestId = null;
    try {
        // Step 1: Fetch subscriptions for resident 2021
        console.log('\n--- Step 1: GET /api/resident/services/2021 ---');
        const res1 = await fetch(`${baseUrl}/services/2021`);
        const json1 = await res1.json();
        console.log('Status:', res1.status);
        console.log('Total services:', json1.services?.length);

        const parentSub = json1.services.find(s => s.status === 'Accepted' && s.request_id === 9);
        if (!parentSub) {
            throw new Error('Could not find accepted parent subscription with request_id=9');
        }
        console.log('Found parent subscription 9:', {
            request_id: parentSub.request_id,
            resident_id: parentSub.resident_id,
            provider_id: parentSub.provider_id,
            provider_user_id: parentSub.provider_user_id,
            subservice_id: parentSub.subservice_id,
            sub_service_id: parentSub.sub_service_id,
            provider_name: parentSub.provider_name
        });

        // Step 2: Submit Extra Service request for parent 9
        console.log('\n--- Step 2: POST /api/resident/requests (Extra) ---');
        const testDates = [
            { date: '2026-11-20', quantity: 2 },
            { date: '2026-11-21', quantity: 3 }
        ];

        const payload = {
            resident_id: parentSub.resident_id,
            provider_id: parentSub.provider_id,
            provider_user_id: parentSub.provider_user_id,
            subservice_id: parentSub.subservice_id,
            service_type: 'One-Time',
            repeat_type: 'Weekly',
            schedule: parentSub.schedule || [{ day_title: 'Monday', shifts: ['Morning'], quantity: '2' }],
            price: parentSub.service_price || 70,
            request_kind: 'Extra',
            parent_request_id: parentSub.request_id,
            selected_dates: testDates,
            extra_details: 'Automated test extra collection'
        };

        const res2 = await fetch(`${baseUrl}/requests`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(payload)
        });
        const json2 = await res2.json();
        console.log('Status:', res2.status);
        console.log('Response:', json2);

        if (res2.status !== 201 || !json2.request_id) {
            throw new Error(`Failed to create extra service request: ${JSON.stringify(json2)}`);
        }
        createdExtraRequestId = json2.request_id;
        console.log(`Created extra request ID: ${createdExtraRequestId}`);

        // Step 3: Verify notification in database
        const pool = await poolPromise;
        const notifRes = await pool.request()
            .input('req_id', sql.Int, createdExtraRequestId)
            .query('SELECT * FROM Notifications WHERE request_id = @req_id');
        console.log('Created Notification:', notifRes.recordset);
        if (notifRes.recordset.length === 0) {
            throw new Error('Notification was not created for provider');
        }

        // Step 4: Verify in GET /services/2021 that extra request is nested under parent
        const res4 = await fetch(`${baseUrl}/services/2021`);
        const json4 = await res4.json();
        const updatedParent = json4.services.find(s => s.request_id === 9);
        const nestedExtra = updatedParent.extra_requests?.find(e => e.request_id === createdExtraRequestId);
        console.log('Nested extra request in parent:', nestedExtra);
        if (!nestedExtra) {
            throw new Error('Extra request was not nested in parent service');
        }

        console.log('\n=============================================');
        console.log('EXTRA SERVICE WORKFLOW VERIFIED SUCCESSFULLY!');
        console.log('=============================================\n');

    } finally {
        if (createdExtraRequestId) {
            console.log(`Cleaning up test extra request ${createdExtraRequestId}...`);
            const pool = await poolPromise;
            await pool.request()
                .input('req_id', sql.Int, createdExtraRequestId)
                .query('DELETE FROM Notifications WHERE request_id = @req_id; DELETE FROM ServiceRequests WHERE request_id = @req_id;');
            console.log('Cleaned up test extra request.');
        }
        server.close();
        process.exit(0);
    }
}

testExtraServiceFlow().catch(e => {
    console.error('Test error:', e);
    process.exit(1);
});

