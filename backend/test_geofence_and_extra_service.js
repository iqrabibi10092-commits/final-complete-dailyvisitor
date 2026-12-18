
const http = require('http');
const { poolPromise, sql } = require('./db');

function request(method, path, body = null, headers = {}) {
  return new Promise((resolve, reject) => {
    const payload = body ? JSON.stringify(body) : null;
    const reqHeaders = { ...headers };
    if (payload) {
      reqHeaders['Content-Type'] = 'application/json';
      reqHeaders['Content-Length'] = Buffer.byteLength(payload);
    }
    const req = http.request({
      hostname: '127.0.0.1',
      port: 5000,
      path,
      method,
      headers: reqHeaders,
    }, res => {
      let data = '';
      res.on('data', chunk => data += chunk);
      res.on('end', () => {
        try {
          resolve({ status: res.statusCode, body: JSON.parse(data) });
        } catch (_) {
          resolve({ status: res.statusCode, raw: data });
        }
      });
    });
    req.on('error', reject);
    if (payload) req.write(payload);
    req.end();
  });
}

async function runTests() {
  console.log('========================================================');
  console.log('STARTING END-TO-END VERIFICATION');
  console.log('========================================================\n');

  const pool = await poolPromise;

  // -----------------------------------------------------------
  // TEST PART 1: Extra Service Persistence in API
  // -----------------------------------------------------------
  console.log('--- TEST 1: Extra Service Retrieval for Resident 3033 ---');
  const resServices = await request('GET', '/api/resident/services/3033');
  console.log('GET /api/resident/services/3033 -> HTTP', resServices.status);
  const parentService = resServices.body.services.find(s => s.request_id === 4042);
  console.log('Parent Service 4042 found:', !!parentService);
  console.log('Parent status:', parentService?.status);
  console.log('Extra requests count in parent:', parentService?.extra_requests?.length);
  const extraReq = parentService?.extra_requests?.[0];
  console.log('Extra request details:', {
    request_id: extraReq?.request_id,
    parent_request_id: extraReq?.parent_request_id,
    status: extraReq?.status,
    selected_dates: extraReq?.selected_dates,
  });

  if (!extraReq || extraReq.request_id !== 4044) {
    throw new Error('TEST 1 FAILED: Expected extra request 4044 to be nested in service 4042.');
  }
  console.log('>>> TEST 1 PASSED: Extra service requests properly nested and returned by API.\n');

  // -----------------------------------------------------------
  // TEST PART 2: Geofence Entry Detection & Deduplication
  // -----------------------------------------------------------
  console.log('--- TEST 2: Provider Live GPS & 200m Geofencing ---');

  // Find resident 3033's latest address
  const addrRes = await pool.request()
    .input('user_id', sql.Int, 3033)
    .query('SELECT TOP 1 latitude, longitude, area, city FROM Addresses WHERE user_id = @user_id ORDER BY address_id DESC');

  if (addrRes.recordset.length === 0) {
    throw new Error('Resident 3033 has no address record');
  }
  const residentLat = parseFloat(addrRes.recordset[0].latitude);
  const residentLon = parseFloat(addrRes.recordset[0].longitude);
  console.log(`Resident 3033 Address: (${residentLat}, ${residentLon}) - ${addrRes.recordset[0].area}`);

  // Provider user id for provider 2054 is 5084
  const provUserId = 5084;
  const todayStr = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Karachi',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit'
  }).format(new Date());
  console.log('Today Pakistan business date:', todayStr);

  // Clean test geofence state and notifications for this test pair
  await pool.request()
    .input('prov_id', sql.Int, provUserId)
    .input('res_id', sql.Int, 3033)
    .input('req_id', sql.Int, 4042)
    .input('sdate', sql.Date, todayStr)
    .query(`
      DELETE FROM ProviderGeofenceState WHERE provider_user_id = @prov_id AND resident_user_id = @res_id AND request_id = @req_id AND service_date = @sdate;
      DELETE FROM Notifications WHERE user_id = @res_id AND request_id = @req_id AND notification_type = 'ProviderNear' AND service_date = @sdate;
    `);
  console.log('Cleaned pre-existing geofence state & ProviderNear notifications for clean test run.');

  // Step A: Provider is OUTSIDE 200m (e.g. offset by ~0.01 deg lat, ~1100 meters away)
  const outsideLat = residentLat + 0.01;
  const outsideLon = residentLon;
  console.log(`Sending GPS update OUTSIDE 200m: (${outsideLat}, ${outsideLon})...`);
  const postOutside = await request('POST', '/api/provider/live-location', {
    provider_user_id: provUserId,
    latitude: outsideLat,
    longitude: outsideLon,
    accuracy: 10,
    heading: 0,
    speed: 5
  }, { 'x-user-id': `${provUserId}` });
  console.log('Outside update HTTP', postOutside.status, postOutside.body.message, 'Events:', postOutside.body.events);

  // Verify no notification was created
  const notifOutside = await pool.request()
    .input('res_id', sql.Int, 3033)
    .input('req_id', sql.Int, 4042)
    .input('sdate', sql.Date, todayStr)
    .query(`SELECT COUNT(*) AS cnt FROM Notifications WHERE user_id = @res_id AND request_id = @req_id AND notification_type = 'ProviderNear' AND service_date = @sdate`);
  console.log('Notifications count when outside:', notifOutside.recordset[0].cnt);
  if (notifOutside.recordset[0].cnt !== 0) {
    throw new Error('TEST 2A FAILED: ProviderNear notification created while outside 200m.');
  }

  // Step B: Provider ENTERS 200m (e.g. 50 meters away: offset by ~0.0004 deg)
  const insideLat = residentLat + 0.0004;
  const insideLon = residentLon;
  console.log(`\nSending GPS update INSIDE 200m: (${insideLat}, ${insideLon})...`);
  const postInside = await request('POST', '/api/provider/live-location', {
    provider_user_id: provUserId,
    latitude: insideLat,
    longitude: insideLon,
    accuracy: 10,
    heading: 0,
    speed: 5
  }, { 'x-user-id': `${provUserId}` });
  console.log('Inside update HTTP', postInside.status, postInside.body.message, 'Events:', postInside.body.events);

  // Verify exactly 1 notification was created
  const notifInside = await pool.request()
    .input('res_id', sql.Int, 3033)
    .input('req_id', sql.Int, 4042)
    .input('sdate', sql.Date, todayStr)
    .query(`SELECT notification_id, title, message, is_read, service_date FROM Notifications WHERE user_id = @res_id AND request_id = @req_id AND notification_type = 'ProviderNear' AND service_date = @sdate`);
  console.log('Notifications count when inside:', notifInside.recordset.length);
  if (notifInside.recordset.length !== 1) {
    throw new Error(`TEST 2B FAILED: Expected 1 ProviderNear notification, found ${notifInside.recordset.length}`);
  }
  console.log('Created Notification:', notifInside.recordset[0]);

  // Step C: Repeated GPS pings while remaining inside (pings 2 and 3)
  console.log('\nSending repeated GPS pings while remaining INSIDE 200m...');
  for (let i = 1; i <= 2; i++) {
    const repeatPing = await request('POST', '/api/provider/live-location', {
      provider_user_id: provUserId,
      latitude: insideLat + (i * 0.00001),
      longitude: insideLon,
      accuracy: 10,
      heading: 0,
      speed: 3
    }, { 'x-user-id': `${provUserId}` });
    console.log(`Ping ${i} HTTP ${repeatPing.status}: Events:`, repeatPing.body.events);
  }

  // Verify count is STILL exactly 1
  const notifRepeated = await pool.request()
    .input('res_id', sql.Int, 3033)
    .input('req_id', sql.Int, 4042)
    .input('sdate', sql.Date, todayStr)
    .query(`SELECT COUNT(*) AS cnt FROM Notifications WHERE user_id = @res_id AND request_id = @req_id AND notification_type = 'ProviderNear' AND service_date = @sdate`);
  console.log('Notifications count after repeated inside pings:', notifRepeated.recordset[0].cnt);
  if (notifRepeated.recordset[0].cnt !== 1) {
    throw new Error(`TEST 2C FAILED: Duplicate notifications were generated! Count: ${notifRepeated.recordset[0].cnt}`);
  }
  console.log('>>> TEST 2 PASSED: 200m geofence entry detected and duplicate notifications strictly prevented.\n');

  // Step D: Verify resident notifications endpoint returns the notification
  console.log('--- TEST 3: Resident Notifications Screen API Check ---');
  const resNotifs = await request('GET', '/api/notifications/3033');
  console.log('GET /api/notifications/3033 -> HTTP', resNotifs.status);
  const foundNearNotif = resNotifs.body.notifications.find(n => n.notification_type === 'ProviderNear' && n.request_id === 4042);
  console.log('Found ProviderNear in resident notifications:', !!foundNearNotif);
  console.log('Notification type formatted:', foundNearNotif?.type);
  console.log('Notification title:', foundNearNotif?.title);
  console.log('Notification message:', foundNearNotif?.message);

  if (!foundNearNotif) {
    throw new Error('TEST 3 FAILED: Resident did not receive the ProviderNear notification.');
  }
  console.log('>>> TEST 3 PASSED: Resident notifications API successfully serves the ProviderNear notification.\n');

  console.log('========================================================');
  console.log('ALL INTEGRATION TESTS COMPLETED SUCCESSFULLY!');
  console.log('========================================================');
  process.exit(0);
}

runTests().catch(err => {
  console.error('\nFAILED WITH ERROR:', err);
  process.exit(1);
});
