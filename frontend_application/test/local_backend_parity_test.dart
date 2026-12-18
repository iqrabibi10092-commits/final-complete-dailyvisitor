import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/features/attendance_tracking_feature.dart';
import 'package:frontend_application/local_backend/helpers/app_helpers.dart';
import 'package:frontend_application/services/api_service.dart';
import 'package:frontend_application/services/service_schedule_helper.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Database db;
  final router = LocalBackendRouter.instance;

  Future<Map<String, dynamic>> callApi(
    String method,
    String endpoint, {
    Map<String, String>? query,
    Map<String, String>? headers,
    Map<String, dynamic>? body,
  }) async {
    final res = await router.dispatchWithDb(
      db,
      method,
      endpoint,
      queryParameters: query,
      headers: headers,
      body: body,
    );
    if (res.statusCode >= 500) {
      // ignore: avoid_print
      print('500 on $method $endpoint -> ${res.body}');
    }
    return {
      'status': res.statusCode,
      'headers': res.headers,
      'body': res.body,
    };
  }

  setUp(() {
    LocalMediaHelper.setCustomRootDirForTest(Directory.systemTemp.path);
    db = LocalDatabaseManager.instance.openInMemory();
  });

  tearDown(() {
    LocalDatabaseManager.instance.close();
  });

  test('Full end-to-end Node.js parity across all Daily Visitor modules', () async {
    // 1. Catalog seeded
    final catRes = await callApi('GET', '/api/resident/services');
    expect(catRes['status'], 200);
    final catBody = catRes['body'] as Map<String, dynamic>;
    final servicesList = catBody['services'] as List;
    expect(servicesList.isNotEmpty, true);
    final firstSvc = servicesList.first as Map;
    final subServiceId = (firstSvc['id'] ?? firstSvc['sub_service_id']) as int;

    // 2. Signup Provider & Resident
    final provSignup = await callApi('POST', '/api/auth/signup', body: {
      'user_name': 'Ali Milkman',
      'email': 'ali@example.com',
      'password': 'password123',
      'phone_num': '03001234567',
      'role': 'Provider',
      'address': 'Lahore Block A',
      'latitude': '31.5204',
      'longitude': '74.3587',
    });
    expect(provSignup['status'], 201);
    final provUserId = ((provSignup['body'] as Map)['user'] as Map)['user_id'] as int;

    final resSignup = await callApi('POST', '/api/auth/signup', body: {
      'user_name': 'Sara Resident',
      'email': 'sara@example.com',
      'password': 'password123',
      'phone_num': '03007654321',
      'role': 'Resident',
      'address': 'Lahore House 12',
      'latitude': '31.5210',
      'longitude': '74.3590',
    });
    expect(resSignup['status'], 201);
    final resUserId = ((resSignup['body'] as Map)['user'] as Map)['user_id'] as int;

    // Login check
    final loginRes = await callApi('POST', '/api/auth/login', body: {
      'email': 'sara@example.com',
      'password': 'password123',
    });
    expect(loginRes['status'], 200);
    expect(((loginRes['body'] as Map)['user'] as Map)['user_id'], resUserId);

    // 3. App Clock set & header propagation
    final setClock = await callApi(
      'PUT',
      '/api/settings/app-datetime',
      headers: {'x-user-id': provUserId.toString()},
      body: {'app_datetime': '2026-04-13T07:30:00'}, // Monday
    );
    expect(setClock['status'], 200);
    expect((setClock['headers'] as Map)['x-app-datetime'].toString(), startsWith('2026-04-13T07:30:00'));

    // 4. Provider shifts & overlap rejection
    final overlapShift = await callApi('POST', '/api/provider/shifts/$provUserId', body: {
      'shifts': [
        {'title': 'Morning', 'from_time': '06:00', 'to_time': '10:00'},
        {'title': 'Afternoon', 'from_time': '09:30', 'to_time': '13:00'},
      ],
    });
    expect(overlapShift['status'], 400);

    final saveShifts = await callApi('POST', '/api/provider/shifts/$provUserId', body: {
      'shifts': [
        {'title': 'Morning', 'from_time': '06:00', 'to_time': '10:00'},
        {'title': 'Evening', 'from_time': '17:00', 'to_time': '21:00'},
      ],
    });
    expect(saveShifts['status'], 200);
    final shifts = (saveShifts['body'] as Map)['shifts'] as List;
    expect(shifts.length, 2);
    final morningShiftId = (shifts.first as Map)['shift_id'] as int;
    final eveningShiftId = (shifts.last as Map)['shift_id'] as int;

    // Update shift times using ONLY shift_id + from_time + to_time (like provider_shift_settings.dart)
    final updateByIdOnly = await callApi('POST', '/api/provider/shifts/$provUserId', body: {
      'shifts': [
        {'shift_id': morningShiftId, 'from_time': '05:30', 'to_time': '09:30'},
        {'shift_id': eveningShiftId, 'from_time': '17:30', 'to_time': '21:30'},
      ],
    });
    expect(updateByIdOnly['status'], 200);
    final updatedShifts = (updateByIdOnly['body'] as Map)['shifts'] as List;
    expect((updatedShifts.first as Map)['from_time'], '05:30');
    expect((updatedShifts.last as Map)['from_time'], '17:30');

    // 5. Provider add service + deactivate/reactivate
    final addSvc = await callApi('POST', '/api/provider/service', body: {
      'user_id': provUserId,
      'sub_service_id': subServiceId,
      'unit_price': 220,
      'schedule': [
        {
          'day_title': 'Monday',
          'shifts': [
            {'shift_id': morningShiftId}
          ],
        },
        {
          'day_title': 'Tuesday',
          'shifts': [
            {'shift_id': morningShiftId}
          ],
        },
      ],
    });
    expect(addSvc['status'], 201);
    final providerOfferingId = (addSvc['body'] as Map)['provider_id'] as int;

    final deact = await callApi('PATCH', '/api/provider/service/$providerOfferingId/deactivate');
    expect(deact['status'], 200);
    expect((deact['body'] as Map)['is_active'], false);

    final react = await callApi('PATCH', '/api/provider/service/$providerOfferingId/reactivate');
    expect(react['status'], 200);
    expect((react['body'] as Map)['is_active'], true);

    // 6. Resident searches providers & creates subscription request
    final searchRes = await callApi('POST', '/api/resident/providers/search', body: {
      'resident_id': resUserId,
      'subservice_id': subServiceId,
    });
    expect(searchRes['status'], 200);
    final foundProviders = (searchRes['body'] as Map)['providers'] as List;
    expect(foundProviders.isNotEmpty, true);
    final foundSchedule = (foundProviders.first as Map)['schedule'] as List;
    expect(foundSchedule.isNotEmpty, true);

    final reqCreate = await callApi('POST', '/api/resident/requests', body: {
      'resident_id': resUserId,
      'provider_id': providerOfferingId,
      'sub_service_id': subServiceId,
      'start_date': '2026-04-13',
      'service_type': 'Monthly',
      'schedule': [
        {
          'day_title': 'Monday',
          'quantity': 2,
          'shifts': [
            {'title': 'Morning', 'start_time': '07:00', 'end_time': '08:00'}
          ],
        },
        {
          'day_title': 'Tuesday',
          'quantity': 2,
          'shifts': [
            {'title': 'Morning', 'start_time': '07:00', 'end_time': '08:00'}
          ],
        },
      ],
    });
    expect(reqCreate['status'], 201);
    final requestId = (reqCreate['body'] as Map)['request_id'] as int;

    // Provider accepts request
    final acceptRes = await callApi('POST', '/api/provider-requests/$requestId/accept', body: {
      'provider_user_id': provUserId,
    });
    expect(acceptRes['status'], 200);

    // Resident sees it in My Services
    final mySvcs = await callApi('GET', '/api/resident/my-services/$resUserId');
    expect(mySvcs['status'], 200);
    expect(((mySvcs['body'] as Map)['services'] as List).isNotEmpty, true);

    // 7. Provider Today Visits, Arrival, Chat
    final todayVisits = await callApi('GET', '/api/provider-visits/today/$provUserId');
    expect(todayVisits['status'], 200);
    expect(((todayVisits['body'] as Map)['visits'] as List).isNotEmpty, true);

    final startVisitRes = await callApi(
      'POST',
      '/api/provider-visits/requests/$requestId/dates/2026-04-13/status',
      body: {'provider_user_id': provUserId, 'status': 'In Progress'},
    );
    expect(startVisitRes['status'], 200);

    final arriveRes = await callApi(
      'POST',
      '/api/provider-visits/requests/$requestId/dates/2026-04-13/arrive',
      body: {'provider_user_id': provUserId},
    );
    expect(arriveRes['status'], 200);

    final msgPost = await callApi(
      'POST',
      '/api/provider-visits/requests/$requestId/dates/2026-04-13/messages',
      body: {'sender_user_id': provUserId, 'message': 'At your gate!'},
    );
    expect(msgPost['status'], 201);

    final msgGet = await callApi(
      'GET',
      '/api/provider-visits/requests/$requestId/dates/2026-04-13/messages',
    );
    expect(msgGet['status'], 200);
    expect(((msgGet['body'] as Map)['messages'] as List).length, 1);

    // 8. Attendance completion & confirmation + Payment generation
    final provComplete = await callApi('POST', '/api/attendance/provider-complete', body: {
      'request_id': requestId,
      'delivery_date': '2026-04-13',
      'provider_user_id': provUserId,
    });
    expect(provComplete['status'], 200);
    final attId = ((provComplete['body'] as Map)['attendance'] as Map)['attendance_id'] as int;

    final resConfirm = await callApi('POST', '/api/attendance/resident-confirm', body: {
      'request_id': requestId,
      'delivery_date': '2026-04-13',
      'resident_user_id': resUserId,
      'delivered': true,
    });
    expect(resConfirm['status'], 200);

    final resPayments = await callApi('GET', '/api/payments/resident/$resUserId');
    expect(resPayments['status'], 200);
    final payments = (resPayments['body'] as Map)['payments'] as List;
    expect(payments.isNotEmpty, true);
    expect((payments.first as Map)['amount'], 440.0); // 2 * 220

    // 9. Two-way rating
    final rateRes = await callApi(
      'POST',
      '/api/ratings',
      headers: {'x-user-id': resUserId.toString()},
      body: {'attendance_id': attId, 'stars': 5, 'comment': 'Fresh and on time!'},
    );
    expect(rateRes['status'], 201);

    final repRes = await callApi('GET', '/api/ratings/user/$provUserId');
    expect(repRes['status'], 200);
    expect(((repRes['body'] as Map)['reputation'] as Map)['average_rating'], 5.0);

    // 10. Friends & service sharing
    final friendSignup = await callApi('POST', '/api/auth/signup', body: {
      'user_name': 'Hina Neighbor',
      'email': 'hina@example.com',
      'password': 'password123',
      'phone_num': '03009998877',
      'role': 'Resident',
      'address': 'Lahore House 14',
      'latitude': '31.5212',
      'longitude': '74.3591',
    });
    expect(friendSignup['status'], 201);
    final friendUserId = ((friendSignup['body'] as Map)['user'] as Map)['user_id'] as int;

    final frReq = await callApi('POST', '/api/friends/request', body: {
      'user_id': resUserId,
      'friend_user_id': friendUserId,
    });
    expect(frReq['status'], 201);
    final friendId = (frReq['body'] as Map)['friend_id'] as int;

    final frResp = await callApi('POST', '/api/friends/respond', body: {
      'friend_id': friendId,
      'action': 'accept',
    });
    expect(frResp['status'], 200);

    final shareRes = await callApi('POST', '/api/friends/share-service', body: {
      'request_id': requestId,
      'owner_user_id': resUserId,
      'helper_friend_id': friendUserId,
      'service_date': '2026-04-14',
    });
    expect(shareRes['status'], 201);
    final arrangementId = (shareRes['body'] as Map)['arrangement_id'] as int;

    final shareResp = await callApi('POST', '/api/friends/respond-service', body: {
      'arrangement_id': arrangementId,
      'action': 'accept',
    });
    expect(shareResp['status'], 200);

    final arrReceived = await callApi('POST', '/api/friends/arrangement/$arrangementId/received');
    expect(arrReceived['status'], 200);

    // 11. Payments mark Paid & Attendance Calendar
    final paymentId = (payments.first as Map)['payment_id'] as int;
    final markPaid = await callApi('PUT', '/api/payments/$paymentId/status', body: {
      'status': 'Paid',
      'payment_method': 'Cash',
    });
    expect(markPaid['status'], 200);

    final calRes = await callApi(
      'GET',
      '/api/attendance/calendar',
      headers: {'x-user-id': resUserId.toString()},
      query: {'request_id': requestId.toString(), 'month': '2026-04'},
    );
    expect(calRes['status'], 200);

    // 12. Temporary Pause & Resume
    final pauseRes = await callApi(
      'POST',
      '/api/temporary-pause/resident/pause',
      headers: {'x-user-id': resUserId.toString()},
      body: {
        'user_id': resUserId,
        'request_id': requestId,
        'from_date': '2026-04-20',
        'to_date': '2026-04-22',
        'reason': 'Out of station',
      },
    );
    expect(pauseRes['status'], 201);

    // 13. Notifications fetch & mark read
    final notifRes = await callApi('GET', '/api/notifications/user/$resUserId');
    expect(notifRes['status'], 200);
    final notifsList = (notifRes['body'] as Map)['notifications'] as List;
    expect(notifsList.isNotEmpty, true);
    final firstNotifId = (notifsList.first as Map)['notification_id'] as int;
    final markRead = await callApi('POST', '/api/notifications/$firstNotifId/read', body: {
      'user_id': resUserId,
    });
    expect(markRead['status'], 200);

    // 14. Subscription Termination Request, Approve & Monthly History
    final termReq = await callApi(
      'POST',
      '/api/subscriptions/$requestId/terminate-request',
      headers: {'x-user-id': resUserId.toString()},
      body: {
        'user_id': resUserId,
        'reason': 'Moving to another sector',
        'comment': 'Thank you for the service',
      },
    );
    expect(termReq['status'], 201);
    final termBody = termReq['body'] as Map;
    final termId = (termBody['termination_id'] ??
        (termBody['termination_request'] as Map?)?['termination_id'] ??
        (termBody['termination'] as Map?)?['termination_id']) as int;

    final termResp = await callApi(
      'POST',
      '/api/subscriptions/termination-requests/$termId/respond',
      headers: {'x-user-id': provUserId.toString()},
      body: {'user_id': provUserId, 'action': 'approve'},
    );
    expect(termResp['status'], 200);

    final termHist = await callApi(
      'GET',
      '/api/subscriptions/$requestId/monthly-history',
      headers: {'x-user-id': resUserId.toString()},
      query: {'month': '2026-04'},
    );
    expect(termHist['status'], 200);

    // 15. Backup & Restore + SQLite Integrity & Foreign Key Check
    final backupJsonStr = LocalDatabaseManager.instance.exportBackupJson();
    expect(backupJsonStr.contains('daily_visitor_sqlite_backup'), true);
    final restoredDb = LocalDatabaseManager.instance.openInMemory();
    LocalDatabaseManager.instance.restoreBackupJson(backupJsonStr);
    expect(restoredDb.select('PRAGMA integrity_check;').first.values.first, 'ok');
    expect(restoredDb.select('PRAGMA foreign_key_check;').isEmpty, true);
    final tablesCount = restoredDb
        .select("SELECT COUNT(*) AS c FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%';")
        .first['c'] as int;
    expect(tablesCount, 23);
    final userCount = (restoredDb.select('SELECT COUNT(*) AS c FROM Users;').first['c'] as num).toInt();
    final reqCount = (restoredDb.select('SELECT COUNT(*) AS c FROM ServiceRequests;').first['c'] as num).toInt();
    final attCount = (restoredDb.select('SELECT COUNT(*) AS c FROM DeliveryAttendances;').first['c'] as num).toInt();
    final payCount = (restoredDb.select('SELECT COUNT(*) AS c FROM Payments;').first['c'] as num).toInt();
    expect(userCount >= 3, true);
    expect(reqCount >= 1, true);
    expect(attCount >= 1, true);
    expect(payCount >= 1, true);
  });

  test('Disk persistence across restart, file backup/restore, and ApiService offline flow', () async {
    final tempDir = Directory.systemTemp.createTempSync('dv_persistence_test_');
    try {
      final dbPath = p.join(tempDir.path, 'daily_visitor.db');
      final backupPath = p.join(tempDir.path, 'backup.json');
      LocalMediaHelper.setCustomRootDirForTest(tempDir.path);

      // 1. Open persistent DB on disk and run real workflow via ApiService
      LocalDatabaseManager.instance.openAtPath(dbPath);

      final cat = await ApiService.get('/api/resident/services') as Map<String, dynamic>;
      final catServices = (cat['services'] as List).cast<Map>();
      final subServiceId = catServices.first['id'] as int;

      final prov = await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Persist Provider',
        'email': 'persist_prov@example.com',
        'password': 'secret',
        'phone_num': '03001112233',
        'role': 'Provider',
        'address': 'Sector G-11',
        'latitude': '33.6689',
        'longitude': '72.9985',
      }) as Map<String, dynamic>;
      final provId = (prov['user'] as Map)['user_id'] as int;

      final res = await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Persist Resident',
        'email': 'persist_res@example.com',
        'password': 'secret',
        'phone_num': '03004445566',
        'role': 'Resident',
        'address': 'Street 4 G-11',
        'latitude': '33.6695',
        'longitude': '72.9990',
      }) as Map<String, dynamic>;
      final resId = (res['user'] as Map)['user_id'] as int;

      final svc = await ApiService.post('/api/provider/service', body: {
        'user_id': provId,
        'subservice_id': subServiceId,
        'service_radius_km': 10,
        'unit_price': 150,
        'day_shifts': [
          {'day_title': 'Monday', 'shift_id': 1},
          {'day_title': 'Wednesday', 'shift_id': 1},
        ],
      }) as Map<String, dynamic>;
      final offeringId = svc['provider_id'] as int;

      // 2. Simulate app restart (close DB & reopen same file)
      LocalDatabaseManager.instance.close();
      LocalDatabaseManager.instance.openAtPath(dbPath);

      final loginAfterRestart = await ApiService.post('/api/auth/login', body: {
        'email': 'persist_res@example.com',
        'password': 'secret',
      }) as Map<String, dynamic>;
      expect((loginAfterRestart['user'] as Map)['user_id'], resId);

      final provSvcsAfterRestart =
          await ApiService.get('/api/provider/$provId') as Map<String, dynamic>;
      expect((provSvcsAfterRestart['active_services'] as List).length, 1);
      expect(((provSvcsAfterRestart['active_services'] as List).first as Map)['provider_id'], offeringId);

      // Regression checks for all 7 phone-diagnosis fixes:
      // 1. /api/notifications/:userId/unread-count
      final unread = await ApiService.get('/api/notifications/$resId/unread-count') as Map<String, dynamic>;
      expect(unread['success'], true);

      // 2. /api/provider/visits/today
      final provVisits = await ApiService.get(
        '/api/provider/visits/today',
        queryParameters: {'user_id': provId.toString()},
      ) as Map<String, dynamic>;
      expect(provVisits['success'], true);

      // 3. /api/provider/:userId vs /api/provider/profile/:userId
      final provProfile = await ApiService.get('/api/provider/profile/$provId') as Map<String, dynamic>;
      expect((provProfile['provider'] as Map)['user_id'], provId);

      // 4. /api/provider/services/:userId returns SubService catalog + categories
      final provCatalog = await ApiService.get('/api/provider/services/$provId') as Map<String, dynamic>;
      expect(provCatalog['categories'], isA<List>());
      expect((provCatalog['services'] as List).isNotEmpty, true);
      expect(((provCatalog['services'] as List).first as Map).containsKey('id'), true);

      // 5. /api/location/search via ApiService.get (no local://scheme error)
      final locSearch = await ApiService.get(
        '/api/location/search',
        queryParameters: {'q': 'Lahore', 'limit': '5'},
      ) as Map<String, dynamic>;
      expect(locSearch['success'], true);

      // 6. /api/pause/* aliases used by OutOfStationScreen
      final reqRes = await ApiService.post('/api/resident/requests', body: {
        'resident_id': resId,
        'provider_id': offeringId,
        'sub_service_id': subServiceId,
        'start_date': '2026-12-21',
        'service_type': 'Monthly',
        'schedule': [
          {
            'day_title': 'Monday',
            'quantity': 1,
            'shifts': [{'title': 'Morning', 'start_time': '07:00', 'end_time': '08:00'}],
          }
        ],
      }) as Map<String, dynamic>;
      final newReqId = reqRes['request_id'] as int;
      await ApiService.post('/api/provider-requests/$newReqId/accept', body: {'provider_user_id': provId});

      final pauseResAlias = await ApiService.post(
        '/api/pause/resident',
        headers: {'x-user-id': resId.toString()},
        body: {
          'user_id': resId,
          'request_id': newReqId,
          'from_date': '2026-12-22',
          'to_date': '2026-12-23',
          'reason': 'Trip',
        },
      ) as Map<String, dynamic>;
      expect(pauseResAlias['success'], true);
      final pauseId = (pauseResAlias['pause'] as Map)['pause_id'] as int;

      final resumeAlias = await ApiService.post(
        '/api/pause/resident/$pauseId/resume',
        headers: {'x-user-id': resId.toString()},
        body: {'user_id': resId},
      ) as Map<String, dynamic>;
      expect(resumeAlias['success'], true);

      final pauseCustAlias = await ApiService.get(
        '/api/pause/provider/services/$subServiceId/customers',
        headers: {'x-user-id': provId.toString()},
      ) as Map<String, dynamic>;
      expect(pauseCustAlias['success'], true);

      // 7. POST /api/resident/requests/:id/extra-dates/:date/cancel alias
      final extraReq = await ApiService.post('/api/resident/requests', body: {
        'resident_id': resId,
        'provider_id': offeringId,
        'sub_service_id': subServiceId,
        'request_kind': 'Extra',
        'parent_request_id': newReqId,
        'selected_dates': [
          {
            'date': '2026-12-24',
            'quantity': 1,
            'shifts': [{'title': 'Morning', 'start_time': '07:00', 'end_time': '08:00'}],
          }
        ],
      }) as Map<String, dynamic>;
      final extraReqId = extraReq['request_id'] as int;
      final cancelExtra = await ApiService.post(
        '/api/resident/requests/$extraReqId/extra-dates/2026-12-24/cancel',
        headers: {'x-user-id': resId.toString()},
        body: {'resident_id': resId},
      ) as Map<String, dynamic>;
      expect(cancelExtra['success'], true);

      // 3. Export external JSON backup to file on disk
      final exportedPath = await LocalBackupService.instance.exportBackup(customFilePath: backupPath);
      expect(File(exportedPath).existsSync(), true);

      // 4. Simulate uninstall/reinstall (new empty DB file on disk) and restore from JSON backup
      final freshDbPath = p.join(tempDir.path, 'fresh_after_reinstall.db');
      LocalDatabaseManager.instance.openAtPath(freshDbPath);
      final counts = await LocalBackupService.instance.restoreBackup(exportedPath);
      expect((counts['Users'] ?? 0) >= 2, true);
      expect((counts['ServiceProviders'] ?? 0) >= 1, true);

      final loginAfterRestore = await ApiService.post('/api/auth/login', body: {
        'email': 'persist_prov@example.com',
        'password': 'secret',
      }) as Map<String, dynamic>;
      expect((loginAfterRestore['user'] as Map)['user_id'], provId);
    } finally {
      LocalDatabaseManager.instance.close();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });

  test('Multi-provider shift saving, SQLite ProviderShift verification, Resident Search & restart persistence', () async {
    final tempDir = Directory.systemTemp.createTempSync('dv_shifts_test_');
    try {
      final dbPath = p.join(tempDir.path, 'daily_visitor.db');
      LocalDatabaseManager.instance.openAtPath(dbPath);

      final cat = await ApiService.get('/api/resident/services') as Map<String, dynamic>;
      final catServices = (cat['services'] as List).cast<Map>();
      final subServiceId = catServices.first['id'] as int;
      final subServiceId2 = catServices[1]['id'] as int;

      // Signup Provider A, Provider B, and Resident
      final provA = await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Provider Alpha',
        'email': 'alpha@example.com',
        'password': 'pass',
        'phone_num': '03001000001',
        'role': 'Provider',
        'service_name': 'Milkman',
      }) as Map<String, dynamic>;
      final provAId = (provA['user'] as Map)['user_id'] as int;

      final provB = await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Provider Beta',
        'email': 'beta@example.com',
        'password': 'pass',
        'phone_num': '03001000002',
        'role': 'Provider',
        'service_name': 'Milkman',
      }) as Map<String, dynamic>;
      final provBId = (provB['user'] as Map)['user_id'] as int;

      final res = await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Search Resident',
        'email': 'search_res@example.com',
        'password': 'pass',
        'phone_num': '03001000003',
        'role': 'Resident',
      }) as Map<String, dynamic>;
      final resId = (res['user'] as Map)['user_id'] as int;

      // Load default shifts for Provider A and update Morning shift via {shift_id, from_time, to_time}
      final shiftsARes = await ApiService.get('/api/provider/shifts/$provAId') as Map<String, dynamic>;
      final shiftsA = (shiftsARes['shifts'] as List).cast<Map>();
      expect(shiftsA.length, 3);
      final morningAId = shiftsA.firstWhere((s) => s['title'] == 'Morning')['shift_id'] as int;

      await ApiService.post('/api/provider/shifts/$provAId', body: {
        'shifts': shiftsA.map((s) {
          if (s['shift_id'] == morningAId) {
            return {'shift_id': morningAId, 'from_time': '05:15', 'to_time': '09:15'};
          }
          return {
            'shift_id': s['shift_id'],
            'from_time': s['from_time'],
            'to_time': s['to_time'],
          };
        }).toList(),
      });

      // Load default shifts for Provider B and update Evening shift
      final shiftsBRes = await ApiService.get('/api/provider/shifts/$provBId') as Map<String, dynamic>;
      final shiftsB = (shiftsBRes['shifts'] as List).cast<Map>();
      final eveningBId = shiftsB.firstWhere((s) => s['title'] == 'Evening')['shift_id'] as int;

      await ApiService.post('/api/provider/shifts/$provBId', body: {
        'shifts': shiftsB.map((s) {
          if (s['shift_id'] == eveningBId) {
            return {'shift_id': eveningBId, 'from_time': '17:45', 'to_time': '21:45'};
          }
          return {
            'shift_id': s['shift_id'],
            'from_time': s['from_time'],
            'to_time': s['to_time'],
          };
        }).toList(),
      });

      // Both providers add the same subservice with distinct day_shifts (Alpha: Mon/Wed/Fri)
      final addAlpha1 = await ApiService.post('/api/provider/service', body: {
        'user_id': provAId,
        'subservice_id': subServiceId,
        'service_radius_km': 10,
        'unit_price': 200,
        'day_shifts': [
          {'day_title': 'Monday', 'shift_id': morningAId},
          {'day_title': 'Wednesday', 'shift_id': morningAId},
          {'day_title': 'Friday', 'shift_id': morningAId},
        ],
      }) as Map<String, dynamic>;
      expect((addAlpha1['schedule'] as List).length, 3);

      // Provider Alpha adds a SECOND service with DIFFERENT days/timings (Tue/Thu Evening)
      final eveningAId = shiftsA.firstWhere((s) => s['title'] == 'Evening')['shift_id'] as int;
      final addAlpha2 = await ApiService.post('/api/provider/service', body: {
        'user_id': provAId,
        'subservice_id': subServiceId2,
        'service_radius_km': 10,
        'unit_price': 350,
        'day_shifts': [
          {'day_title': 'Tuesday', 'shift_id': eveningAId},
          {'day_title': 'Thursday', 'shift_id': eveningAId},
        ],
      }) as Map<String, dynamic>;
      expect((addAlpha2['schedule'] as List).length, 2);

      await ApiService.post('/api/provider/service', body: {
        'user_id': provBId,
        'subservice_id': subServiceId,
        'service_radius_km': 10,
        'unit_price': 210,
        'day_shifts': [
          {'day_title': 'Friday', 'shift_id': eveningBId},
        ],
      });

      // Verify records directly in SQLite ProviderShift & ServiceProviderDetail
      final activeDb = LocalDatabaseManager.instance.database;
      final psRowA = activeDb.select(
        'SELECT from_time, to_time FROM ProviderShift WHERE provider_id = ? AND shift_id = ?;',
        [provAId, morningAId],
      ).first;
      expect(psRowA['from_time'], '05:15');
      expect(psRowA['to_time'], '09:15');

      final psRowB = activeDb.select(
        'SELECT from_time, to_time FROM ProviderShift WHERE provider_id = ? AND shift_id = ?;',
        [provBId, eveningBId],
      ).first;
      expect(psRowB['from_time'], '17:45');
      expect(psRowB['to_time'], '21:45');

      // Resident searches providers -> sees exact days and timings for both without mix-up
      final search1 = await ApiService.post('/api/resident/providers/search', body: {
        'resident_id': resId,
        'subservice_id': subServiceId,
      }) as Map<String, dynamic>;
      final provs1 = (search1['providers'] as List).cast<Map>();
      expect(provs1.length, 2);

      final resA = provs1.firstWhere((p) => p['user_id'] == provAId);
      final schedA = (resA['schedule'] as List).cast<Map>();
      expect(schedA.map((s) => s['day_title']).toSet(), {'Monday', 'Wednesday', 'Friday'});
      expect(schedA.first['from_time'], '05:15');
      expect(schedA.first['to_time'], '09:15');

      final resB = provs1.firstWhere((p) => p['user_id'] == provBId);
      final schedB = (resB['schedule'] as List).cast<Map>();
      expect(schedB.map((s) => s['day_title']).toSet(), {'Friday'});
      expect(schedB.first['from_time'], '17:45');
      expect(schedB.first['to_time'], '21:45');

      // Resident searches Alpha's SECOND service -> retains its own separate Tue/Thu Evening schedule
      final searchSvc2 = await ApiService.post('/api/resident/providers/search', body: {
        'resident_id': resId,
        'subservice_id': subServiceId2,
      }) as Map<String, dynamic>;
      final provsSvc2 = (searchSvc2['providers'] as List).cast<Map>();
      expect(provsSvc2.length, 1);
      final schedSvc2 = (provsSvc2.first['schedule'] as List).cast<Map>();
      expect(schedSvc2.map((s) => s['day_title']).toSet(), {'Tuesday', 'Thursday'});
      expect(schedSvc2.first['from_time'], '18:00');
      expect(schedSvc2.first['to_time'], '22:00');

      // Simulate app restart (close & reopen DB) and confirm Resident Search still shows exact shifts
      LocalDatabaseManager.instance.close();
      LocalDatabaseManager.instance.openAtPath(dbPath);

      final searchAfterRestart = await ApiService.post('/api/resident/providers/search', body: {
        'resident_id': resId,
        'subservice_id': subServiceId,
      }) as Map<String, dynamic>;
      final provs2 = (searchAfterRestart['providers'] as List).cast<Map>();
      final resAAfter = provs2.firstWhere((p) => p['user_id'] == provAId);
      final schedAAfter = (resAAfter['schedule'] as List).cast<Map>();
      expect(schedAAfter.first['from_time'], '05:15');
      expect(schedAAfter.first['to_time'], '09:15');

      // Resident subscribes with a specific 1-hour availability window (07:00 - 08:00 on Monday)
      final subWithWindow = await ApiService.post('/api/resident/requests', body: {
        'resident_id': resId,
        'provider_id': resAAfter['provider_id'],
        'subservice_id': subServiceId,
        'start_date': '2026-12-21',
        'availability_start_time': '07:00',
        'availability_end_time': '08:00',
        'schedule': [
          {
            'day_title': 'Monday',
            'quantity': 1,
            'shifts': ['Morning'],
          },
        ],
      }) as Map<String, dynamic>;
      expect(subWithWindow['success'], true);
      final reqId = subWithWindow['request_id'] as int;

      // Provider receives notification containing the resident's selected availability time
      final provNotifs = await ApiService.get('/api/notifications/$provAId?role=PROVIDER') as Map<String, dynamic>;
      final notifList = (provNotifs['notifications'] as List).cast<Map>();
      final reqNotif = notifList.firstWhere((n) => n['request_id'] == reqId);
      expect(reqNotif['message'].toString(), contains('07:00 - 08:00'));
      expect(reqNotif['availability_start_time'], '07:00');
      expect(reqNotif['availability_end_time'], '08:00');
      expect(reqNotif['time_window'], '07:00 - 08:00');

      // Provider accepts request, and Today's Visits for Monday 2026-12-21 shows resident's selected 07:00 - 08:00 time
      final acceptRes = await ApiService.post('/api/provider-requests/$reqId/accept', body: {
        'provider_user_id': provAId,
      }) as Map<String, dynamic>;
      expect(acceptRes['success'], true);

      final mondayVisits = await ApiService.get(
        '/api/provider/visits/today?provider_id=$provAId&date=2026-12-21',
      ) as Map<String, dynamic>;
      final visitList = (mondayVisits['visits'] as List).cast<Map>();
      final visit = visitList.firstWhere((v) => v['request_id'] == reqId);
      expect(visit['time'], '07:00');
      expect(visit['to_time'], '08:00');
      expect(visit['availability_start_time'], '07:00');
      expect(visit['availability_end_time'], '08:00');
      expect(visit['day_title'], 'Monday');
      expect(visit['scheduled_days'], contains('Monday'));

      // Resident edits subscription to add Wednesday -> Provider receives ServiceUpdated notification
      final editReq = await ApiService.put('/api/resident/requests/$reqId', body: {
        'resident_id': resId,
        'availability_start_time': '07:00',
        'availability_end_time': '08:00',
        'schedule': [
          {'day_title': 'Monday', 'quantity': 2, 'shifts': ['Morning']},
          {'day_title': 'Wednesday', 'quantity': 2, 'shifts': ['Morning']},
        ],
      }) as Map<String, dynamic>;
      expect(editReq['success'], true);

      final provNotifsAfterEdit =
          await ApiService.get('/api/notifications/$provAId?role=PROVIDER') as Map<String, dynamic>;
      final editNotif = (provNotifsAfterEdit['notifications'] as List)
          .cast<Map>()
          .firstWhere((n) => n['title'] == 'Service Schedule Updated' && n['request_id'] == reqId);
      expect(editNotif['message'].toString(), contains('Wednesday'));
      expect(editNotif['delivery_days'].toString(), contains('Wednesday'));
      expect(editNotif['time_window'], '07:00 - 08:00');

      // Provider Weekly View returns 'customers' with accepted service, days (Monday, Wednesday), time & quantity
      final weeklyRes = await ApiService.get(
        '/api/visits/provider/$provAId?view=weekly&start_date=2026-12-21',
      ) as Map<String, dynamic>;
      expect(weeklyRes['success'], true);
      final weeklyCustomers = (weeklyRes['customers'] as List).cast<Map>();
      expect(weeklyCustomers.isNotEmpty, true);
      final cust = weeklyCustomers.firstWhere((c) => c['resident_id'] == resId);
      final custSvcs = (cust['services'] as List).cast<Map>();
      final custSvc = custSvcs.firstWhere((s) => s['request_id'] == reqId);
      expect(custSvc['delivery_days'], containsAll(['Monday', 'Wednesday']));
      expect(custSvc['shift'].toString(), contains('07:00 - 08:00'));

      // Full Provider Dashboard delivery workflow:
      // 1) Set App Clock to Monday 2026-12-21, 07:15
      await ApiService.put(
        '/api/settings/app-datetime',
        headers: {'x-user-id': provAId.toString()},
        body: {'app_datetime': '2026-12-21T07:15:00'},
      );
      // 2) Cannot mark Arrived before Start Visit (must be In Progress)
      await expectLater(
        () => ApiService.post('/api/visits/requests/$reqId/dates/2026-12-21/arrive', body: {
          'provider_user_id': provAId,
        }),
        throwsException,
      );
      // 3) Start Visit (In Progress) -> Resident gets ServiceStarted notification & visit has is_in_progress=true, no duplicate, not Co-Service
      final startRes = await ApiService.post('/api/visits/requests/$reqId/dates/2026-12-21/status', body: {
        'provider_user_id': provAId,
        'status': 'In Progress',
      }) as Map<String, dynamic>;
      expect(startRes['status'], 'In Progress');

      final inProgressVisits = await ApiService.get(
        '/api/provider/visits/today?provider_id=$provAId&date=2026-12-21',
      ) as Map<String, dynamic>;
      final matchingVisits = (inProgressVisits['visits'] as List)
          .cast<Map>()
          .where((v) => v['request_id'] == reqId)
          .toList();
      expect(matchingVisits.length, 1);
      expect(matchingVisits.first['is_in_progress'], true);
      expect(matchingVisits.first['is_alternative_provider'], false);

      // 3b) Provider temporarily Stops delivery -> Resident receives ServicePaused with location, then Provider Resumes -> In Progress + ServiceResumed
      await ApiService.post('/api/provider/location-history', body: {
        'provider_user_id': provAId,
        'latitude': 33.5965,
        'longitude': 73.0530,
      });
      final stopRes = await ApiService.post('/api/visits/requests/$reqId/dates/2026-12-21/status', body: {
        'provider_user_id': provAId,
        'status': 'Stopped',
        'reason': 'Bike puncture for 20 mins',
      }) as Map<String, dynamic>;
      expect(stopRes['status'], 'Stopped');

      final pausedVisits = await ApiService.get(
        '/api/provider/visits/today?provider_id=$provAId&date=2026-12-21',
      ) as Map<String, dynamic>;
      final pausedVisit = (pausedVisits['visits'] as List)
          .cast<Map>()
          .firstWhere((v) => v['request_id'] == reqId);
      expect(pausedVisit['is_stopped'], true);
      expect(pausedVisit['reason'], 'Bike puncture for 20 mins');

      final resNotifsStopped =
          await ApiService.get('/api/notifications/$resId?role=RESIDENT') as Map<String, dynamic>;
      final pausedNotif = (resNotifsStopped['notifications'] as List)
          .cast<Map>()
          .firstWhere((n) => n['notification_type'] == 'ServicePaused' && n['request_id'] == reqId);
      expect(pausedNotif['message'].toString(), contains('Bike puncture for 20 mins'));
      expect(pausedNotif['provider_coordinates'], isNotNull);

      final resumeRes = await ApiService.post('/api/visits/requests/$reqId/dates/2026-12-21/status', body: {
        'provider_user_id': provAId,
        'status': 'In Progress',
      }) as Map<String, dynamic>;
      expect(resumeRes['status'], 'In Progress');

      // 4) I Am Arrived -> transitions to Arrived & Resident gets ServiceArrived notification
      final arriveRes = await ApiService.post('/api/visits/requests/$reqId/dates/2026-12-21/arrive', body: {
        'provider_user_id': provAId,
      }) as Map<String, dynamic>;
      expect(arriveRes['status'], 'Arrived');

      // 4b) Resident replies to Provider Arrived notification -> Provider gets notification AND Dashboard visit shows resident_message
      final replyRes = await ApiService.post('/api/visits/requests/$reqId/dates/2026-12-21/messages', body: {
        'sender_id': resId,
        'message': 'Gate is open, leave at main door',
      }) as Map<String, dynamic>;
      expect(replyRes['success'], true);

      final provMsgNotifs =
          await ApiService.get('/api/notifications/$provAId?role=PROVIDER') as Map<String, dynamic>;
      final resMsgNotif = (provMsgNotifs['notifications'] as List)
          .cast<Map>()
          .firstWhere((n) => n['notification_type'] == 'ResidentMessage' && n['request_id'] == reqId);
      expect(resMsgNotif['message'].toString(), contains('Gate is open, leave at main door'));

      final visitsWithMsg = await ApiService.get(
        '/api/provider/visits/today?provider_id=$provAId&date=2026-12-21',
      ) as Map<String, dynamic>;
      final visitWithMsg = (visitsWithMsg['visits'] as List)
          .cast<Map>()
          .firstWhere((v) => v['request_id'] == reqId);
      expect(visitWithMsg['resident_message'], 'Gate is open, leave at main door');

      // 5) Complete Delivery -> marks Completed & creates DeliveryAttendances record
      // Advance clock to 08:45 (45 mins past 07:00 - 08:00 window) to test Delayed auto-feedback & rating
      await ApiService.put(
        '/api/settings/app-datetime',
        headers: {'x-user-id': provAId.toString()},
        body: {'app_datetime': '2026-12-21T08:45:00'},
      );
      final completeRes = await ApiService.post('/api/visits/requests/$reqId/dates/2026-12-21/status', body: {
        'provider_user_id': provAId,
        'status': 'Completed',
      }) as Map<String, dynamic>;
      expect(completeRes['status'], 'Completed');
      final attMap = completeRes['attendance'] as Map;
      final attId = attMap['attendance_id'] as int;

      // Resident confirms delivery -> triggers Delayed auto-feedback & rating (3 stars), plus both sides can rate/edit later
      final confirmRes = await ApiService.post('/api/attendance/resident/confirm', body: {
        'request_id': reqId,
        'delivery_date': '2026-12-21',
        'resident_user_id': resId,
        'delivered': true,
      }) as Map<String, dynamic>;
      expect(confirmRes['success'], true);

      final provRatings = await ApiService.get('/api/ratings/user/$provAId') as Map<String, dynamic>;
      final autoRating = (provRatings['reviews'] as List)
          .cast<Map>()
          .firstWhere((r) => r['attendance_id'] == attId);
      expect(autoRating['stars'], 3);
      expect(autoRating['comment'].toString(), contains('delayed by 45 min(s)'));

      // Both Resident and Provider can update/submit ratings later
      final provRateRes = await ApiService.post(
        '/api/ratings',
        headers: {'x-user-id': provAId.toString()},
        body: {
          'attendance_id': attId,
          'stars': 5,
          'comment': 'Polite resident',
        },
      ) as Map<String, dynamic>;
      expect(provRateRes['success'], true);

      final resNotifsAfterVisit =
          await ApiService.get('/api/notifications/$resId?role=RESIDENT') as Map<String, dynamic>;
      final resTypes = (resNotifsAfterVisit['notifications'] as List)
          .cast<Map>()
          .map((n) => n['notification_type'])
          .toSet();
      expect(resTypes, containsAll(['ServiceStarted', 'ServiceArrived', 'ServiceCompleted']));

      // 6) Unable on Wednesday 2026-12-23 -> stores reason & sends ServiceUnable notification
      await ApiService.put(
        '/api/settings/app-datetime',
        headers: {'x-user-id': provAId.toString()},
        body: {'app_datetime': '2026-12-23T07:15:00'},
      );
      final unableRes = await ApiService.post('/api/visits/requests/$reqId/dates/2026-12-23/status', body: {
        'provider_user_id': provAId,
        'status': 'Unable',
        'reason': 'Bike puncture',
      }) as Map<String, dynamic>;
      expect(unableRes['status'], 'Unable');
      final wedVisits = await ApiService.get(
        '/api/provider/visits/today?provider_id=$provAId&date=2026-12-23',
      ) as Map<String, dynamic>;
      final wedVisit = (wedVisits['visits'] as List).cast<Map>().firstWhere((v) => v['request_id'] == reqId);
      expect(wedVisit['is_unable'], true);
      expect(wedVisit['reason'], 'Bike puncture');
    } finally {
      LocalDatabaseManager.instance.close();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });

  test(
      'DB strict init, salted password hashing + migration, multi-provider ID isolation, same-phone flow & startup auto-confirm',
      () async {
    LocalDatabaseManager.instance.close();
    // 1) Production getDatabase() must NOT silently fall back to :memory:
    await expectLater(
      () => LocalDatabaseManager.instance.getDatabase(),
      throwsA(anything),
    );

    final tempDir = Directory.systemTemp.createTempSync('dv_fyp_audit_');
    try {
      final dbPath = p.join(tempDir.path, 'daily_visitor.db');
      final db = LocalDatabaseManager.instance.openAtPath(dbPath);
      expect(LocalDatabaseManager.instance.dbPath, dbPath);

      // 2) Provider 1 (Milkman) adds multiple services so ServiceProviders.provider_id grows,
      //    then Provider 2 (Garbage Collector) signs up and gets a user_id that collides with provider_id
      final p1Signup = await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Milk Provider',
        'user_email': 'milk_p1@test.com',
        'user_password': 'Password123!',
        'role': 'PROVIDER',
        'service_name': 'Milkman',
      }) as Map<String, dynamic>;
      final p1Id = p1Signup['user_id'] as int;

      // Check password is stored as salted hash and omitted from login response
      final p1StoredPw = db
          .select('SELECT user_password FROM Users WHERE user_id = ?;', [p1Id])
          .first['user_password']
          .toString();
      expect(p1StoredPw.startsWith('pbkdf2_hmac_sha256\$'), true);

      final p1Login = await ApiService.get('/api/auth/login', queryParameters: {
        'user_email': 'milk_p1@test.com',
        'user_password': 'Password123!',
      }) as Map<String, dynamic>;
      expect((p1Login['user'] as Map).containsKey('user_password'), false);

      // Insert legacy plaintext user and verify login upgrades it safely to salted hash
      db.execute(
        '''
        INSERT INTO Users (user_name, user_email, user_password, role)
        VALUES ('Legacy User', 'legacy@test.com', 'LegacyPass99', 'RESIDENT');
        ''',
      );
      final legacyLogin = await ApiService.get('/api/auth/login', queryParameters: {
        'user_email': 'legacy@test.com',
        'user_password': 'LegacyPass99',
      }) as Map<String, dynamic>;
      expect((legacyLogin['user'] as Map).containsKey('user_password'), false);
      final upgradedPw = db
          .select("SELECT user_password FROM Users WHERE user_email = 'legacy@test.com';")
          .first['user_password']
          .toString();
      expect(upgradedPw.startsWith('pbkdf2_hmac_sha256\$'), true);

      // Provider 1 adds 3 offerings so ServiceProviders.provider_id reaches >= 3
      for (final subId in [1, 2, 3]) {
        await ApiService.post('/api/provider/service', body: {
          'user_id': p1Id,
          'subservice_id': subId,
          'service_radius_km': 10,
          'unit_price': 200,
        });
      }

      // Provider 2 (Garbage Collector) signs up -> user_id = 3 (collides with p1's provider_id = 3)
      final p2Signup = await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Garbage Provider',
        'user_email': 'garbage_p2@test.com',
        'user_password': 'Password123!',
        'role': 'PROVIDER',
        'service_name': 'Garbage Collector',
      }) as Map<String, dynamic>;
      final p2Id = p2Signup['user_id'] as int;

      await ApiService.post('/api/provider/location/$p2Id', body: {
        'user_id': p2Id,
        'latitude': 33.5950,
        'longitude': 73.0500,
        'area': 'Satellite Town',
        'city': 'Rawalpindi',
      });
      await ApiService.post('/api/provider/service', body: {
        'user_id': p2Id,
        'subservice_id': 4, // Daily Waste Collection
        'service_radius_km': 10,
        'unit_price': 500,
      });

      // Resident signs up on the same phone, sets location, searches Provider 2, requests Garbage service
      final resSignup = await ApiService.post('/api/auth/signup', body: {
        'user_name': 'SamePhone Resident',
        'user_email': 'res_sp@test.com',
        'user_password': 'Password123!',
        'role': 'RESIDENT',
      }) as Map<String, dynamic>;
      final resId = resSignup['user_id'] as int;

      await ApiService.post('/api/resident/location/$resId', body: {
        'user_id': resId,
        'latitude': 33.5960,
        'longitude': 73.0510,
        'area': 'Satellite Town',
        'city': 'Rawalpindi',
      });

      await ApiService.put(
        '/api/settings/app-datetime',
        headers: {'x-user-id': resId.toString()},
        body: {'app_datetime': '2026-12-21T07:00:00'},
      );

      final searchRes = await ApiService.get('/api/resident/search-providers', queryParameters: {
        'resident_id': '$resId',
        'subservice_id': '4',
        'schedule': jsonEncode([
          {'day_title': 'Monday', 'shifts': ['Morning'], 'quantity': 1},
        ]),
      }) as Map<String, dynamic>;
      final providers = (searchRes['providers'] as List).cast<Map>();
      expect(providers.any((p) => p['user_id'] == p2Id), true);
      final p2Card = providers.firstWhere((p) => p['user_id'] == p2Id);

      final reqRes = await ApiService.post('/api/resident/requests', body: {
        'resident_id': resId,
        'provider_id': p2Card['provider_id'],
        'sub_service_id': 4,
        'availability_start_time': '07:00',
        'availability_end_time': '08:00',
        'schedule': [
          {'day_title': 'Monday', 'quantity': 1, 'shifts': ['Morning']},
        ],
      }) as Map<String, dynamic>;
      final reqId = reqRes['request_id'] as int;

      // Duplicate subscription for same provider + subservice must be prevented (409)
      await expectLater(
        () => ApiService.post('/api/resident/requests', body: {
          'resident_id': resId,
          'provider_id': p2Card['provider_id'],
          'sub_service_id': 4,
          'availability_start_time': '07:00',
          'availability_end_time': '08:00',
          'schedule': [
            {'day_title': 'Monday', 'quantity': 1, 'shifts': ['Morning']},
          ],
        }),
        throwsException,
      );

      // Provider 2 accepts request -> Today & Weekly visits MUST show it (no ID hijacking by p1)
      await ApiService.post('/api/provider-requests/$reqId/accept', body: {
        'provider_user_id': p2Id,
      });

      final p2Today = await ApiService.get(
        '/api/provider/visits/today?provider_id=$p2Id&date=2026-12-21',
      ) as Map<String, dynamic>;
      expect((p2Today['visits'] as List).any((v) => v['request_id'] == reqId), true);

      final p2Weekly = await ApiService.get(
        '/api/visits/provider/$p2Id?view=weekly&start_date=2026-12-21',
      ) as Map<String, dynamic>;
      expect((p2Weekly['customers'] as List).any((c) => c['resident_id'] == resId), true);

      // Provider 2 completes delivery -> Resident closes app -> 25 hours pass -> startup auto-confirm runs without duplicates
      await ApiService.post('/api/visits/requests/$reqId/dates/2026-12-21/status', body: {
        'provider_user_id': p2Id,
        'status': 'In Progress',
      });
      await ApiService.post('/api/visits/requests/$reqId/dates/2026-12-21/arrive', body: {
        'provider_user_id': p2Id,
      });
      await ApiService.post('/api/visits/requests/$reqId/dates/2026-12-21/status', body: {
        'provider_user_id': p2Id,
        'status': 'Completed',
      });

      // Simulate app closed & reopened 25 hours later
      LocalDatabaseManager.instance.close();
      final reopenedDb = LocalDatabaseManager.instance.openAtPath(dbPath);
      await ApiService.put(
        '/api/settings/app-datetime',
        headers: {'x-user-id': resId.toString()},
        body: {'app_datetime': '2026-12-22T09:00:00'},
      );
      final processed = AttendanceService.processExpiredConfirmations(reopenedDb);
      expect(processed.length, greaterThanOrEqualTo(1));
      // Running again must be idempotent (0 duplicates)
      final processedAgain = AttendanceService.processExpiredConfirmations(reopenedDb);
      expect(processedAgain, isEmpty);

      final attRows = reopenedDb.select(
        'SELECT attendance_status FROM DeliveryAttendances WHERE request_id = ?;',
        [reqId],
      );
      expect(attRows.length, 1);
      expect(attRows.first['attendance_status'], 'Auto-confirmed');

      final payRows = reopenedDb.select(
        'SELECT payment_id, status FROM Payments WHERE request_id = ?;',
        [reqId],
      );
      expect(payRows.length, 1);
      expect(payRows.first['status'], 'Pending');

      // Verify backup/restore with accounts, services, requests, payments, profile images & v1->v2 DB upgrade
      LocalMediaHelper.setCustomRootDirForTest(tempDir.path);
      final fakePngBytes = Uint8List.fromList(
        [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4],
      );
      final savedImgUrl = await LocalMediaHelper.saveProfileImage(
        tag: '$p2Id',
        bytes: fakePngBytes,
        originalFilename: 'p2.png',
      );
      reopenedDb.execute(
        'UPDATE Users SET user_image = ? WHERE user_id = ?;',
        [savedImgUrl, p2Id],
      );
      final backupJson = LocalDatabaseManager.instance.exportBackupJson();
      final backupDecoded = jsonDecode(backupJson) as Map<String, dynamic>;
      expect(backupDecoded['media_files'], isA<Map>());

      // Simulate v1 DB upgrade: reset user_version=1 and insert a plaintext user, reopen via openAtPath
      reopenedDb.execute(
        "INSERT INTO Users (user_name, user_email, user_password, role) VALUES ('V1 User', 'v1@test.com', 'V1PlainPass', 'RESIDENT');",
      );
      reopenedDb.execute('PRAGMA user_version = 1;');
      LocalDatabaseManager.instance.close();

      final upgradedDb = LocalDatabaseManager.instance.openAtPath(dbPath);
      final v1Stored = upgradedDb
          .select("SELECT user_password FROM Users WHERE user_email = 'v1@test.com';")
          .first['user_password']
          .toString();
      expect(v1Stored.startsWith('pbkdf2_hmac_sha256\$'), true);
      final v1Login = await ApiService.get('/api/auth/login', queryParameters: {
        'user_email': 'v1@test.com',
        'user_password': 'V1PlainPass',
      }) as Map<String, dynamic>;
      expect(v1Login['message'], 'Login successful');

      // Delete DB & image file, then restore from backupJson and verify integrity + image bytes
      LocalDatabaseManager.instance.close();
      File(dbPath).deleteSync();
      final imgFile = File(LocalMediaHelper.resolveLocalPathSync(savedImgUrl)!);
      if (imgFile.existsSync()) imgFile.deleteSync();

      final freshDb = LocalDatabaseManager.instance.openAtPath(dbPath);
      LocalDatabaseManager.instance.restoreBackupJson(backupJson);
      expect(freshDb.select('PRAGMA integrity_check;').first['integrity_check'], 'ok');
      expect(freshDb.select('PRAGMA foreign_key_check;'), isEmpty);
      expect(
        freshDb.select('SELECT COUNT(*) AS c FROM Payments;').first['c'],
        greaterThanOrEqualTo(1),
      );
      expect(imgFile.existsSync(), true);
      expect(imgFile.readAsBytesSync(), fakePngBytes);
      LocalMediaHelper.setCustomRootDirForTest(null);
    } finally {
      LocalDatabaseManager.instance.close();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });

  test(
      'Cross-resident isolation: rejects missing resident_id and scopes single-date shared arrangements without leaking future unshared dates',
      () async {
    final tempDir = Directory.systemTemp.createTempSync('dv_cross_res_');
    try {
      LocalDatabaseManager.instance.openAtPath(
        p.join(tempDir.path, 'cross_res.db'),
      );

      // Missing resident_id on /api/resident/my-services must fail (400), never return all residents
      await expectLater(
        () => ApiService.get('/api/resident/my-services'),
        throwsException,
      );

      final p1 = (await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Prov1',
        'user_email': 'iso_p1@test.com',
        'user_password': 'Password123!',
        'role': 'PROVIDER',
        'service_name': 'Milkman',
      }) as Map<String, dynamic>)['user_id'] as int;
      final p2 = (await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Prov2',
        'user_email': 'iso_p2@test.com',
        'user_password': 'Password123!',
        'role': 'PROVIDER',
        'service_name': 'Newspaper',
      }) as Map<String, dynamic>)['user_id'] as int;

      await ApiService.post('/api/provider/location/$p1', body: {
        'user_id': p1,
        'latitude': 33.5950,
        'longitude': 73.0500,
        'area': 'Satellite Town',
        'city': 'Rawalpindi',
      });
      await ApiService.post('/api/provider/location/$p2', body: {
        'user_id': p2,
        'latitude': 33.5952,
        'longitude': 73.0502,
        'area': 'Satellite Town',
        'city': 'Rawalpindi',
      });
      final sp1 = (await ApiService.post('/api/provider/service', body: {
        'user_id': p1,
        'subservice_id': 1,
        'service_radius_km': 10,
        'unit_price': 200,
      }) as Map<String, dynamic>)['provider_id'] as int;
      final sp2 = (await ApiService.post('/api/provider/service', body: {
        'user_id': p2,
        'subservice_id': 7,
        'service_radius_km': 10,
        'unit_price': 50,
      }) as Map<String, dynamic>)['provider_id'] as int;

      final r1 = (await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Res1',
        'user_email': 'iso_r1@test.com',
        'user_password': 'Password123!',
        'role': 'RESIDENT',
      }) as Map<String, dynamic>)['user_id'] as int;
      final r2 = (await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Res2',
        'user_email': 'iso_r2@test.com',
        'user_password': 'Password123!',
        'role': 'RESIDENT',
      }) as Map<String, dynamic>)['user_id'] as int;
      final r3 = (await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Res3',
        'user_email': 'iso_r3@test.com',
        'user_password': 'Password123!',
        'role': 'RESIDENT',
      }) as Map<String, dynamic>)['user_id'] as int;

      for (final rid in [r1, r2, r3]) {
        await ApiService.post('/api/resident/location/$rid', body: {
          'user_id': rid,
          'latitude': 33.5960,
          'longitude': 73.0510,
          'area': 'Satellite Town',
          'city': 'Rawalpindi',
        });
      }

      await ApiService.put(
        '/api/settings/app-datetime',
        headers: {'x-user-id': '$r1'},
        body: {'app_datetime': '2026-12-21T07:00:00'},
      );

      final req1 = (await ApiService.post('/api/resident/requests', body: {
        'resident_id': r1,
        'provider_id': sp1,
        'sub_service_id': 1,
        'availability_start_time': '07:00',
        'availability_end_time': '08:00',
        'schedule': [
          {'day_title': 'Monday', 'quantity': 2, 'shifts': ['Morning']}
        ],
      }) as Map<String, dynamic>)['request_id'] as int;
      final req2 = (await ApiService.post('/api/resident/requests', body: {
        'resident_id': r2,
        'provider_id': sp2,
        'sub_service_id': 7,
        'availability_start_time': '07:00',
        'availability_end_time': '08:00',
        'schedule': [
          {'day_title': 'Monday', 'quantity': 1, 'shifts': ['Morning']}
        ],
      }) as Map<String, dynamic>)['request_id'] as int;
      final req3 = (await ApiService.post('/api/resident/requests', body: {
        'resident_id': r3,
        'provider_id': sp1,
        'sub_service_id': 1,
        'availability_start_time': '08:00',
        'availability_end_time': '09:00',
        'schedule': [
          {'day_title': 'Tuesday', 'quantity': 1, 'shifts': ['Morning']}
        ],
      }) as Map<String, dynamic>)['request_id'] as int;

      await ApiService.post('/api/provider-requests/$req1/accept',
          body: {'provider_user_id': p1});
      await ApiService.post('/api/provider-requests/$req2/accept',
          body: {'provider_user_id': p2});
      await ApiService.post('/api/provider-requests/$req3/accept',
          body: {'provider_user_id': p1});

      // r1 shares req1 with r2 ONLY for 2026-12-21
      final fr = await ApiService.post('/api/friends/request', body: {
        'user_id': r1,
        'recipient_user_id': r2,
      }) as Map<String, dynamic>;
      await ApiService.post('/api/friends/respond', body: {
        'user_id': r2,
        'friend_request_id': fr['friend_request_id'],
        'action': 'accept',
      });
      final share = await ApiService.post('/api/friends/share-service', body: {
        'user_id': r1,
        'service_request_id': req1,
        'friend_user_id': r2,
        'service_date': '2026-12-21',
        'shift_title': 'Morning',
        'selected_days': ['Monday'],
        'quantity': '2',
      }) as Map<String, dynamic>;
      await ApiService.post('/api/friends/respond-service', body: {
        'user_id': r2,
        'arrangement_id': share['arrangement_id'],
        'action': 'accept',
      });

      // On 2026-12-21 (shared date): r2 sees req2 (own) + req1 (shared), r3 sees only req3
      final r2Dec21 = await ApiService.get('/api/resident/services/$r2') as Map<String, dynamic>;
      final r2OccsDec21 = ServiceScheduleHelper.getTodayOccurrences(
        (r2Dec21['services'] as List).cast<Map>().map((e) => Map<String, dynamic>.from(e)).toList(),
        DateTime(2026, 12, 21, 7, 0),
      );
      expect(r2OccsDec21.map((o) => o['request_id']).toSet(), {req1, req2});

      final r3Svcs = await ApiService.get('/api/resident/services/$r3') as Map<String, dynamic>;
      final r3ReqIds = (r3Svcs['services'] as List).cast<Map>().map((s) => s['request_id']).toSet();
      expect(r3ReqIds, {req3});

      // Move to 2026-12-28 (next Monday, NOT shared): r2 must ONLY see req2, NOT req1!
      await ApiService.put(
        '/api/settings/app-datetime',
        headers: {'x-user-id': '$r2'},
        body: {'app_datetime': '2026-12-28T07:00:00'},
      );
      final r2Dec28 = await ApiService.get('/api/resident/services/$r2') as Map<String, dynamic>;
      final r2OccsDec28 = ServiceScheduleHelper.getTodayOccurrences(
        (r2Dec28['services'] as List).cast<Map>().map((e) => Map<String, dynamic>.from(e)).toList(),
        DateTime(2026, 12, 28, 7, 0),
      );
      expect(r2OccsDec28.map((o) => o['request_id']).toSet(), {req2});
    } finally {
      LocalDatabaseManager.instance.close();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });

  test(
      'Multi-date sharing (21, 23, 24 Dec 2026): shows once per selected date, never leaks 22/28/30/31 Dec, blocks pending/rejected & unauthorized cross-resident ID access',
      () async {
    final tempDir = Directory.systemTemp.createTempSync('dv_multi_share_');
    try {
      LocalDatabaseManager.instance.openAtPath(
        p.join(tempDir.path, 'multi_share.db'),
      );

      final p1 = (await ApiService.post('/api/auth/signup', body: {
        'user_name': 'MilkProv',
        'user_email': 'ms_p1@test.com',
        'user_password': 'Password123!',
        'role': 'PROVIDER',
        'service_name': 'Milkman',
      }) as Map<String, dynamic>)['user_id'] as int;
      await ApiService.post('/api/provider/location/$p1', body: {
        'user_id': p1,
        'latitude': 33.5950,
        'longitude': 73.0500,
        'area': 'Satellite Town',
        'city': 'Rawalpindi',
      });
      final sp1 = (await ApiService.post('/api/provider/service', body: {
        'user_id': p1,
        'subservice_id': 1,
        'service_radius_km': 10,
        'unit_price': 200,
      }) as Map<String, dynamic>)['provider_id'] as int;

      final r1 = (await ApiService.post('/api/auth/signup', body: {
        'user_name': 'R1',
        'user_email': 'ms_r1@test.com',
        'user_password': 'Password123!',
        'role': 'RESIDENT',
      }) as Map<String, dynamic>)['user_id'] as int;
      final r2 = (await ApiService.post('/api/auth/signup', body: {
        'user_name': 'R2',
        'user_email': 'ms_r2@test.com',
        'user_password': 'Password123!',
        'role': 'RESIDENT',
      }) as Map<String, dynamic>)['user_id'] as int;
      final r3 = (await ApiService.post('/api/auth/signup', body: {
        'user_name': 'R3',
        'user_email': 'ms_r3@test.com',
        'user_password': 'Password123!',
        'role': 'RESIDENT',
      }) as Map<String, dynamic>)['user_id'] as int;

      for (final rid in [r1, r2, r3]) {
        await ApiService.post('/api/resident/location/$rid', body: {
          'user_id': rid,
          'latitude': 33.5960,
          'longitude': 73.0510,
          'area': 'Satellite Town',
          'city': 'Rawalpindi',
        });
      }

      await ApiService.put(
        '/api/settings/app-datetime',
        headers: {'x-user-id': '$r1'},
        body: {'app_datetime': '2026-12-21T07:00:00'},
      );

      final req1 = (await ApiService.post('/api/resident/requests', body: {
        'resident_id': r1,
        'provider_id': sp1,
        'sub_service_id': 1,
        'availability_start_time': '07:00',
        'availability_end_time': '08:00',
        'schedule': [
          {'day_title': 'Monday', 'quantity': 2, 'shifts': ['Morning']},
          {'day_title': 'Tuesday', 'quantity': 2, 'shifts': ['Morning']},
          {'day_title': 'Wednesday', 'quantity': 2, 'shifts': ['Morning']},
          {'day_title': 'Thursday', 'quantity': 2, 'shifts': ['Morning']},
        ],
      }) as Map<String, dynamic>)['request_id'] as int;
      await ApiService.post('/api/provider-requests/$req1/accept',
          body: {'provider_user_id': p1});

      final fr = await ApiService.post('/api/friends/request', body: {
        'user_id': r1,
        'recipient_user_id': r2,
      }) as Map<String, dynamic>;
      await ApiService.post('/api/friends/respond', body: {
        'user_id': r2,
        'friend_request_id': fr['friend_request_id'],
        'action': 'accept',
      });

      // Share for 21, 23, 24 Dec 2026 (Accepted)
      final shareAcc = await ApiService.post('/api/friends/share-service', body: {
        'user_id': r1,
        'service_request_id': req1,
        'friend_user_id': r2,
        'service_date': '2026-12-21',
        'shift_title': 'Morning',
        'selected_days': ['Monday', 'Wednesday', 'Thursday'],
        'selected_dates': ['2026-12-21', '2026-12-23', '2026-12-24'],
        'quantity': '2',
      }) as Map<String, dynamic>;
      await ApiService.post('/api/friends/respond-service', body: {
        'user_id': r2,
        'arrangement_id': shareAcc['arrangement_id'],
        'action': 'accept',
      });

      // Also create a Pending share for 2026-12-22 and a Rejected share for 2026-12-25 -> neither may appear as active
      await ApiService.post('/api/friends/share-service', body: {
        'user_id': r1,
        'service_request_id': req1,
        'friend_user_id': r2,
        'service_date': '2026-12-22',
        'shift_title': 'Morning',
        'selected_dates': ['2026-12-22'],
        'quantity': '2',
      });
      final shareRej = await ApiService.post('/api/friends/share-service', body: {
        'user_id': r1,
        'service_request_id': req1,
        'friend_user_id': r2,
        'service_date': '2026-12-25',
        'shift_title': 'Morning',
        'selected_dates': ['2026-12-25'],
        'quantity': '2',
      }) as Map<String, dynamic>;
      await ApiService.post('/api/friends/respond-service', body: {
        'user_id': r2,
        'arrangement_id': shareRej['arrangement_id'],
        'action': 'reject',
      });

      // 8) Unauthorized cross-resident access check: R3 cannot read R2's valid ID
      await expectLater(
        () => ApiService.get(
          '/api/resident/services/$r2',
          headers: {'x-user-id': '$r3'},
        ),
        throwsException,
      );

      // 1 & 7) R2 Weekly view shows ONLY the 1 accepted multi-date shared service (not Weekly permanent, not Pending/Rejected)
      final r2Res = await ApiService.get(
        '/api/resident/services/$r2',
        headers: {'x-user-id': '$r2'},
      ) as Map<String, dynamic>;
      final r2Svcs = (r2Res['services'] as List)
          .cast<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      expect(r2Svcs.length, 1);
      expect(r2Svcs.first['is_shared_service'], true);
      expect(r2Svcs.first['repeat_type'], isNot('Weekly'));
      expect(
        r2Svcs.first['selected_dates'],
        ['2026-12-21', '2026-12-23', '2026-12-24'],
      );

      // 2) Selected dates (21, 23, 24 Dec) appear exactly once each
      for (final dt in [
        DateTime(2026, 12, 21, 7, 0),
        DateTime(2026, 12, 23, 7, 0),
        DateTime(2026, 12, 24, 7, 0),
      ]) {
        final occs = ServiceScheduleHelper.getTodayOccurrences(r2Svcs, dt);
        expect(occs.length, 1);
        expect(occs.first['request_id'], req1);
      }

      // 3 & 5) Unselected dates (22, 28, 30, 31 Dec) MUST NOT show, and attendance/visit status on 22 Dec must NOT attach to R2
      await ApiService.put(
        '/api/settings/app-datetime',
        headers: {'x-user-id': '$r1'},
        body: {'app_datetime': '2026-12-22T07:30:00'},
      );
      await ApiService.post('/api/visits/requests/$req1/dates/2026-12-22/status', body: {
        'provider_user_id': p1,
        'status': 'Completed',
      });
      final r2Dec22Res = await ApiService.get(
        '/api/resident/services/$r2',
        headers: {'x-user-id': '$r2'},
      ) as Map<String, dynamic>;
      final r2Dec22Svcs = (r2Dec22Res['services'] as List)
          .cast<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      expect(r2Dec22Svcs.first['today_attendance'], isNull);
      expect(r2Dec22Svcs.first['today_visit_status'], isNull);

      for (final dt in [
        DateTime(2026, 12, 22, 7, 0),
        DateTime(2026, 12, 28, 7, 0),
        DateTime(2026, 12, 30, 7, 0),
        DateTime(2026, 12, 31, 7, 0),
      ]) {
        expect(ServiceScheduleHelper.getTodayOccurrences(r2Dec22Svcs, dt), isEmpty);
      }

      // 6) After 24 Dec (e.g. 28 Dec), shared arrangement is marked Expired (not permanent active)
      await ApiService.put(
        '/api/settings/app-datetime',
        headers: {'x-user-id': '$r2'},
        body: {'app_datetime': '2026-12-28T07:00:00'},
      );
      final r2Dec28Res = await ApiService.get(
        '/api/resident/services/$r2',
        headers: {'x-user-id': '$r2'},
      ) as Map<String, dynamic>;
      final r2Dec28Svcs = (r2Dec28Res['services'] as List).cast<Map>();
      expect(r2Dec28Svcs.first['status'], 'Expired');
      expect(r2Dec28Svcs.first['is_expired'], true);

      // 4) R3 sees 0 services
      final r3Res = await ApiService.get(
        '/api/resident/services/$r3',
        headers: {'x-user-id': '$r3'},
      ) as Map<String, dynamic>;
      expect((r3Res['services'] as List), isEmpty);
    } finally {
      LocalDatabaseManager.instance.close();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });

  test(
      'Provider-to-provider co-service sharing: P2 sees single/multi selected dates (21, 23, 24 Dec) without repeating 22/28/30/31 Dec, blocks pending/rejected & unrelated P3, persists across restart',
      () async {
    final tempDir = Directory.systemTemp.createTempSync('dv_prov_share_');
    try {
      final dbPath = p.join(tempDir.path, 'prov_share.db');
      LocalDatabaseManager.instance.openAtPath(dbPath);

      Future<Map<String, int>> createProvider(String name, String email) async {
        final uid = (await ApiService.post('/api/auth/signup', body: {
          'user_name': name,
          'user_email': email,
          'user_password': 'Password123!',
          'role': 'PROVIDER',
          'service_name': 'Milkman',
        }) as Map<String, dynamic>)['user_id'] as int;
        await ApiService.post('/api/provider/location/$uid', body: {
          'user_id': uid,
          'latitude': 33.5950,
          'longitude': 73.0500,
          'area': 'Satellite Town',
          'city': 'Rawalpindi',
        });
        final spRes = await ApiService.post('/api/provider/service', body: {
          'user_id': uid,
          'subservice_id': 1,
          'service_radius_km': 10,
          'unit_price': 200,
        }) as Map<String, dynamic>;
        return {'user_id': uid, 'provider_id': spRes['provider_id'] as int};
      }

      final p1Map = await createProvider('Prov1', 'co_p1@test.com');
      final p1 = p1Map['user_id']!;
      final sp1 = p1Map['provider_id']!;
      final p2 = (await createProvider('Prov2', 'co_p2@test.com'))['user_id']!;
      final p3 = (await createProvider('Prov3', 'co_p3@test.com'))['user_id']!;

      final r1 = (await ApiService.post('/api/auth/signup', body: {
        'user_name': 'Res1',
        'user_email': 'co_r1@test.com',
        'user_password': 'Password123!',
        'role': 'RESIDENT',
      }) as Map<String, dynamic>)['user_id'] as int;
      await ApiService.post('/api/resident/location/$r1', body: {
        'user_id': r1,
        'latitude': 33.5960,
        'longitude': 73.0510,
        'area': 'Satellite Town',
        'city': 'Rawalpindi',
      });

      await ApiService.put(
        '/api/settings/app-datetime',
        headers: {'x-user-id': '$r1'},
        body: {'app_datetime': '2026-12-21T07:00:00'},
      );

      final req1 = (await ApiService.post('/api/resident/requests', body: {
        'resident_id': r1,
        'provider_id': sp1,
        'sub_service_id': 1,
        'availability_start_time': '07:00',
        'availability_end_time': '08:00',
        'schedule': [
          {'day_title': 'Monday', 'quantity': 2, 'shifts': ['Morning']},
          {'day_title': 'Tuesday', 'quantity': 2, 'shifts': ['Morning']},
          {'day_title': 'Wednesday', 'quantity': 2, 'shifts': ['Morning']},
          {'day_title': 'Thursday', 'quantity': 2, 'shifts': ['Morning']},
        ],
      }) as Map<String, dynamic>)['request_id'] as int;
      await ApiService.post('/api/provider-requests/$req1/accept',
          body: {'provider_user_id': p1});

      // P1 and P2 become friends
      final fr = await ApiService.post('/api/friends/request', body: {
        'user_id': p1,
        'recipient_user_id': p2,
      }) as Map<String, dynamic>;
      await ApiService.post('/api/friends/respond', body: {
        'user_id': p2,
        'friend_request_id': fr['friend_request_id'],
        'action': 'accept',
      });

      // Single-date Pending (2026-12-22) & Rejected (2026-12-25) must NOT show in P2 schedule
      await ApiService.post('/api/friends/share-service', body: {
        'user_id': p1,
        'service_request_id': req1,
        'friend_user_id': p2,
        'service_date': '2026-12-22',
        'shift_title': 'Morning',
        'selected_dates': ['2026-12-22'],
        'quantity': '2',
      });
      final shareRej = await ApiService.post('/api/friends/share-service', body: {
        'user_id': p1,
        'service_request_id': req1,
        'friend_user_id': p2,
        'service_date': '2026-12-25',
        'shift_title': 'Morning',
        'selected_dates': ['2026-12-25'],
        'quantity': '2',
      }) as Map<String, dynamic>;
      await ApiService.post('/api/friends/respond-service', body: {
        'user_id': p2,
        'arrangement_id': shareRej['arrangement_id'],
        'action': 'reject',
      });

      // Multi-date share: P1 shares req1 with P2 for 21, 23, 24 Dec 2026 -> P2 accepts
      final shareAcc = await ApiService.post('/api/friends/share-service', body: {
        'user_id': p1,
        'service_request_id': req1,
        'friend_user_id': p2,
        'service_date': '2026-12-21',
        'shift_title': 'Morning',
        'selected_days': ['Monday', 'Wednesday', 'Thursday'],
        'selected_dates': ['2026-12-21', '2026-12-23', '2026-12-24'],
        'quantity': '2',
      }) as Map<String, dynamic>;

      // P2 sees notification before accepting
      final p2Notifs = await ApiService.get('/api/notifications/$p2?role=PROVIDER')
          as Map<String, dynamic>;
      expect(
        (p2Notifs['notifications'] as List).any((n) =>
            n['notification_type'] == 'AlternativeProposed' &&
            n['related_notification_id'] == shareAcc['arrangement_id']),
        true,
      );

      await ApiService.post('/api/friends/respond-service', body: {
        'user_id': p2,
        'arrangement_id': shareAcc['arrangement_id'],
        'action': 'accept',
      });

      // Verify P2 sees exact 1 visit on 21, 23, 24 Dec (with is_alternative_provider = true)
      for (final dStr in ['2026-12-21', '2026-12-23', '2026-12-24']) {
        final vRes = await ApiService.get(
          '/api/provider/visits/today?provider_id=$p2&date=$dStr',
        ) as Map<String, dynamic>;
        final visits = (vRes['visits'] as List).cast<Map>();
        expect(visits.length, 1);
        expect(visits.first['request_id'], req1);
        expect(visits.first['is_alternative_provider'], true);
        expect(visits.first['is_original_provider'], false);
      }

      // Weekly view for 2026-12-21 shows the temporary shared assignment with exact 3 days
      final p2WeeklyDec21 = await ApiService.get(
        '/api/visits/provider/$p2?view=weekly&start_date=2026-12-21',
      ) as Map<String, dynamic>;
      final p2Custs = (p2WeeklyDec21['customers'] as List).cast<Map>();
      expect(p2Custs.length, 1);
      final p2Svc = (p2Custs.first['services'] as List).first as Map;
      expect(p2Svc['delivery_days'], ['Monday', 'Wednesday', 'Thursday']);
      expect(p2Svc['is_alternative_provider'], true);

      // Unselected dates (22, 28, 30, 31 Dec) MUST NOT show to P2 (no permanent recurring repeat)
      for (final dStr in ['2026-12-22', '2026-12-28', '2026-12-30', '2026-12-31']) {
        final vRes = await ApiService.get(
          '/api/provider/visits/today?provider_id=$p2&date=$dStr',
        ) as Map<String, dynamic>;
        expect((vRes['visits'] as List), isEmpty);
      }
      final p2WeeklyDec28 = await ApiService.get(
        '/api/visits/provider/$p2?view=weekly&start_date=2026-12-28',
      ) as Map<String, dynamic>;
      expect((p2WeeklyDec28['customers'] as List), isEmpty);

      // P1 keeps normal unshared dates (22, 28 Dec) while 21 Dec is delegated to P2
      final p1Dec22 = await ApiService.get(
        '/api/provider/visits/today?provider_id=$p1&date=2026-12-22',
      ) as Map<String, dynamic>;
      expect((p1Dec22['visits'] as List).length, 1);
      final p1Dec28 = await ApiService.get(
        '/api/provider/visits/today?provider_id=$p1&date=2026-12-28',
      ) as Map<String, dynamic>;
      expect((p1Dec28['visits'] as List).length, 1);

      // Unrelated P3 sees 0 visits on all dates
      final p3Dec21 = await ApiService.get(
        '/api/provider/visits/today?provider_id=$p3&date=2026-12-21',
      ) as Map<String, dynamic>;
      expect((p3Dec21['visits'] as List), isEmpty);

      // Close & reopen DB (simulating app restart + account switch) -> P2's assignment persists
      LocalDatabaseManager.instance.close();
      LocalDatabaseManager.instance.openAtPath(dbPath);
      final p2AfterRestart = await ApiService.get(
        '/api/provider/visits/today?provider_id=$p2&date=2026-12-23',
      ) as Map<String, dynamic>;
      expect((p2AfterRestart['visits'] as List).length, 1);
      expect((p2AfterRestart['visits'] as List).first['request_id'], req1);
    } finally {
      LocalDatabaseManager.instance.close();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  });
}
