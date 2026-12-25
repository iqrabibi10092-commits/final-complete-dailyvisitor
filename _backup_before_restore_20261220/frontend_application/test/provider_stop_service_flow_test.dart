import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/local_backend/helpers/app_helpers.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('Provider Stop / End Service Flow', () {
    late Database db;
    late Directory tmpDir;
    final router = LocalBackendRouter.instance;

    late int p1Id, p2Id, r1Id, r2Id, r3Id, rPendingId, rExtraId, subId, p1OfferingId, p2OfferingId;
    late int reqR1, reqR2, reqR3OtherProv, reqPendingRegular, reqAcceptedExtra;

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
      return {'status': res.statusCode, 'body': res.body};
    }

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('dv_stop_svc_');
      db = LocalDatabaseManager.instance.openAtPath(p.join(tmpDir.path, 'stop.db'));

      AppClockHelper.updateAppDateTime(
        db,
        targetUtcMs: DateTime.utc(2026, 12, 21, 9, 0).millisecondsSinceEpoch, // Monday
        userId: 10,
        role: 'PROVIDER',
      );

      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(10, 'P1 Milk', 'p1@s.local', 'pass', 'PROVIDER'),"
        "(11, 'P2 Milk', 'p2@s.local', 'pass', 'PROVIDER'),"
        "(20, 'R1 Ali', 'r1@s.local', 'pass', 'RESIDENT'),"
        "(21, 'R2 Sara', 'r2@s.local', 'pass', 'RESIDENT'),"
        "(22, 'R3 Other', 'r3@s.local', 'pass', 'RESIDENT'),"
        "(23, 'R4 Pending', 'r4@s.local', 'pass', 'RESIDENT'),"
        "(24, 'R5 Extra', 'r5@s.local', 'pass', 'RESIDENT');",
      );
      p1Id = 10;
      p2Id = 11;
      r1Id = 20;
      r2Id = 21;
      r3Id = 22;
      rPendingId = 23;
      rExtraId = 24;

      subId = db.select('SELECT Id FROM SubService LIMIT 1;').first['Id'] as int;
      p1OfferingId = db
          .select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (?, ?, 10, 200, 1) RETURNING provider_id;",
            [p1Id, subId],
          )
          .first['provider_id'] as int;
      p2OfferingId = db
          .select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (?, ?, 10, 220, 1) RETURNING provider_id;",
            [p2Id, subId],
          )
          .first['provider_id'] as int;

      db.execute(
        "INSERT INTO ProviderShift (provider_id, title, from_time, to_time) VALUES (?, 'Morning', '06:00', '09:00');",
        [p1Id],
      );
      final shiftId = db.select('SELECT shift_id FROM ProviderShift LIMIT 1;').first['shift_id'] as int;
      db.execute(
        "INSERT INTO ServiceProviderDetail (provider_id, day_title, shift_id) VALUES (?, 'Monday', ?);",
        [p1OfferingId, shiftId],
      );

      reqR1 = db
          .select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, selected_days) "
            "VALUES (?, ?, ?, 'Accepted', ?) RETURNING request_id;",
            [
              r1Id,
              p1OfferingId,
              subId,
              '{"days":[{"day":"Monday","shift":"Morning","from_time":"06:00","to_time":"09:00","quantity":2}],"visit_statuses":{}}',
            ],
          )
          .first['request_id'] as int;

      reqR2 = db
          .select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, selected_days) "
            "VALUES (?, ?, ?, 'Accepted', ?) RETURNING request_id;",
            [
              r2Id,
              p1OfferingId,
              subId,
              '{"days":[{"day":"Monday","shift":"Morning","from_time":"06:00","to_time":"09:00","quantity":1}],"visit_statuses":{"2026-12-21":{"status":"In Progress"}}}',
            ],
          )
          .first['request_id'] as int;

      reqR3OtherProv = db
          .select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, selected_days) "
            "VALUES (?, ?, ?, 'Accepted', ?) RETURNING request_id;",
            [
              r3Id,
              p2OfferingId,
              subId,
              '{"days":[{"day":"Monday","shift":"Morning","from_time":"06:00","to_time":"09:00","quantity":1}]}',
            ],
          )
          .first['request_id'] as int;

      reqPendingRegular = db
          .select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, selected_days) "
            "VALUES (?, ?, ?, 'Pending', ?) RETURNING request_id;",
            [
              rPendingId,
              p1OfferingId,
              subId,
              '{"days":[{"day":"Monday","shift":"Morning","quantity":1}]}',
            ],
          )
          .first['request_id'] as int;

      reqAcceptedExtra = db
          .select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, selected_days) "
            "VALUES (?, ?, ?, 'Accepted', ?) RETURNING request_id;",
            [
              rExtraId,
              p1OfferingId,
              subId,
              '{"request_kind":"Extra","selected_dates":[{"date":"2026-12-21","status":"Accepted","quantity":3,"shifts":[{"shift":"Morning","from_time":"06:00","to_time":"09:00"}]}]}',
            ],
          )
          .first['request_id'] as int;

      // Seed existing attendance history for R1 (must be preserved!)
      db.execute(
        "INSERT INTO DeliveryAttendances (request_id, resident_id, provider_user_id, service_name, delivery_date, billable_quantity, unit_price, attendance_status) "
        "VALUES (?, ?, ?, 'Milk', '2026-12-14', 2, 200, 'Confirmed');",
        [reqR1, r1Id, p1Id],
      );
    });

    tearDown(() {
      LocalDatabaseManager.instance.close();
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    test('End for one resident: notifies only R1, keeps offering & R2 active, prevents duplicate, preserves history', () async {
      final res = await callApi(
        'POST',
        '/api/provider/service/$p1OfferingId/end-resident',
        headers: {'x-user-id': '$p1Id'},
        body: {'request_id': reqR1, 'reason': 'Moving route'},
      );
      expect(res['status'], 200);
      expect(res['body']['scheduled_from_tomorrow'], isFalse);

      // R1 ended, offering & R2 & R3 untouched
      expect(db.select('SELECT status FROM ServiceRequests WHERE request_id = ?;', [reqR1]).first['status'], 'Terminated');
      expect(db.select('SELECT status FROM ServiceRequests WHERE request_id = ?;', [reqR2]).first['status'], 'Accepted');
      expect(db.select('SELECT status FROM ServiceRequests WHERE request_id = ?;', [reqR3OtherProv]).first['status'], 'Accepted');
      expect(db.select('SELECT is_active FROM ServiceProviders WHERE provider_id = ?;', [p1OfferingId]).first['is_active'], 1);

      // Only R1 notified
      final r1Notifs = db.select("SELECT title, message FROM Notifications WHERE user_id = ? AND title = 'Service Ended by Provider';", [r1Id]);
      expect(r1Notifs.length, 1);
      expect(r1Notifs.first['message'].toString(), contains('has stopped providing'));
      expect(r1Notifs.first['message'].toString(), contains('Moving route'));
      expect(db.select("SELECT COUNT(*) AS c FROM Notifications WHERE user_id = ?;", [r2Id]).first['c'], 0);
      expect(db.select("SELECT COUNT(*) AS c FROM Notifications WHERE user_id = ?;", [r3Id]).first['c'], 0);

      // Duplicate tap blocked (409) without second notification
      final dup = await callApi(
        'POST',
        '/api/provider/service/$p1OfferingId/end-resident',
        headers: {'x-user-id': '$p1Id'},
        body: {'request_id': reqR1, 'reason': 'Again'},
      );
      expect(dup['status'], 409);
      expect(db.select("SELECT COUNT(*) AS c FROM Notifications WHERE user_id = ?;", [r1Id]).first['c'], 1);

      // Attendance history preserved
      expect(db.select('SELECT COUNT(*) AS c FROM DeliveryAttendances WHERE request_id = ?;', [reqR1]).first['c'], 1);
    });

    test('Future accepted sharing blocks Stop for All with ZERO partial changes', () async {
      db.execute(
        "INSERT INTO ResidentNeighbourArrangements (requester_user_id, recipient_user_id, service_request_id, service_date, status) "
        "VALUES (?, ?, ?, '2026-12-25', 'Accepted');",
        [r1Id, r2Id, reqR1],
      );

      final stopRes = await callApi(
        'PATCH',
        '/api/provider/service/$p1OfferingId/deactivate',
        headers: {'x-user-id': '$p1Id'},
        body: {'user_id': p1Id, 'reason': 'Closing business'},
      );
      expect(stopRes['status'], 409);
      expect(stopRes['body']['conflict_type'], 'FUTURE_ACCEPTED_SHARING');

      // Zero partial changes!
      expect(db.select('SELECT is_active FROM ServiceProviders WHERE provider_id = ?;', [p1OfferingId]).first['is_active'], 1);
      expect(db.select('SELECT status FROM ServiceRequests WHERE request_id = ?;', [reqR1]).first['status'], 'Accepted');
      expect(db.select('SELECT status FROM ServiceRequests WHERE request_id = ?;', [reqR2]).first['status'], 'Accepted');
      expect(db.select('SELECT status FROM ServiceRequests WHERE request_id = ?;', [reqPendingRegular]).first['status'], 'Pending');
      expect(db.select('SELECT COUNT(*) AS c FROM Notifications;').first['c'], 0);
    });

    test('Stop for All: ends R1 now, schedules R2 (In Progress) from tomorrow, declines pending regular, preserves accepted extra & history', () async {
      final stopRes = await callApi(
        'PATCH',
        '/api/provider/service/$p1OfferingId/deactivate',
        headers: {'x-user-id': '$p1Id'},
        body: {'user_id': p1Id, 'reason': 'Going on leave'},
      );
      expect(stopRes['status'], 200);
      expect(stopRes['body']['ended_regular_count'], 1);
      expect(stopRes['body']['scheduled_end_count'], 1);
      expect(stopRes['body']['declined_pending_regular_count'], 1);
      expect(stopRes['body']['preserved_accepted_extra_count'], 1);

      // Offering inactive; R1 terminated immediately; R2 scheduled from tomorrow (still Accepted today!)
      expect(db.select('SELECT is_active FROM ServiceProviders WHERE provider_id = ?;', [p1OfferingId]).first['is_active'], 0);
      expect(db.select('SELECT status FROM ServiceRequests WHERE request_id = ?;', [reqR1]).first['status'], 'Terminated');
      expect(db.select('SELECT status FROM ServiceRequests WHERE request_id = ?;', [reqR2]).first['status'], 'Accepted');
      expect(db.select('SELECT status FROM ServiceRequests WHERE request_id = ?;', [reqPendingRegular]).first['status'], 'Rejected');
      // Accepted extra delivery preserved!
      expect(db.select('SELECT status FROM ServiceRequests WHERE request_id = ?;', [reqAcceptedExtra]).first['status'], 'Accepted');
      // Unrelated provider untouched
      expect(db.select('SELECT status FROM ServiceRequests WHERE request_id = ?;', [reqR3OtherProv]).first['status'], 'Accepted');

      // Notifications: R1 immediate, R2 future-tense from 2026-12-22, R4 pending declined, R3 untouched
      final r2Msg = db.select("SELECT message FROM Notifications WHERE user_id = ? LIMIT 1;", [r2Id]).first['message'].toString();
      expect(r2Msg, contains('will stop providing'));
      expect(r2Msg, contains('2026-12-22'));
      expect(db.select("SELECT COUNT(*) AS c FROM Notifications WHERE user_id = ?;", [rPendingId]).first['c'], 1);
      expect(db.select("SELECT COUNT(*) AS c FROM Notifications WHERE user_id = ?;", [r3Id]).first['c'], 0);

      // Accepted extra delivery still visible on provider schedule!
      final visitsToday = await callApi(
        'GET',
        '/api/visits/provider/$p1Id',
        query: {'date': '2026-12-21'},
      );
      expect(visitsToday['status'], 200);
      final visitsList = (visitsToday['body']['visits'] as List? ?? const []);
      expect(
        visitsList.any((v) => v is Map && v['request_id'] == reqAcceptedExtra),
        isTrue,
      );

      // Advance shared App Clock to tomorrow (2026-12-22) -> R2's scheduled ending finalizes lazily!
      AppClockHelper.updateAppDateTime(
        db,
        targetUtcMs: DateTime.utc(2026, 12, 22, 9, 0).millisecondsSinceEpoch,
        userId: p1Id,
        role: 'PROVIDER',
      );
      await callApi('GET', '/api/visits/provider/$p1Id', query: {'date': '2026-12-22'});
      expect(db.select('SELECT status FROM ServiceRequests WHERE request_id = ?;', [reqR2]).first['status'], 'Terminated');

      // Attendance history preserved across DB reopen
      final dbPath = p.join(tmpDir.path, 'stop.db');
      LocalDatabaseManager.instance.close();
      db = LocalDatabaseManager.instance.openAtPath(dbPath);
      expect(db.select('SELECT COUNT(*) AS c FROM DeliveryAttendances WHERE request_id = ?;', [reqR1]).first['c'], 1);
    });
  });
}
