import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/resident/resident_service_details.dart';
import 'package:frontend_application/services/global.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('Skip and Resume Specific Delivery Dates (Backend & Safety Rules)', () {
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
      return {'status': res.statusCode, 'body': res.body};
    }

    setUp(() {
      db = LocalDatabaseManager.instance.openInMemory();
      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(1, 'Tariq Provider', 'p1@test.local', 'pass', 'PROVIDER'),"
        "(2, 'Nadia Resident', 'r1@test.local', 'pass', 'RESIDENT'),"
        "(3, 'Hina Neighbour', 'r2@test.local', 'pass', 'RESIDENT');",
      );
      db.execute(
        "INSERT INTO ServiceProviders (provider_id, user_id, subservice_id, service_radius_km, unit_price, is_active) VALUES "
        "(11, 1, 1, 15, 220, 1);",
      );
      db.execute(
        "INSERT INTO Addresses (address_id, user_id, title, area, city, latitude, longitude) VALUES "
        "(1, 1, 'Shop 1', 'Commercial Market', 'Rawalpindi', 33.63, 73.08),"
        "(2, 2, 'House 10-A', 'Satellite Town', 'Rawalpindi', 33.62, 73.07),"
        "(3, 3, 'Flat 4-C', 'Chaklala Scheme 3', 'Rawalpindi', 33.59, 73.09);",
      );
      db.execute(
        "INSERT INTO ResidentFriendRequests (requester_user_id, recipient_user_id, status) VALUES (2, 3, 'Accepted');",
      );
      db.execute(
        "INSERT INTO ServiceRequests (request_id, resident_id, provider_id, sub_service_id, status, start_date, selected_days, from_time, to_time, service_price, price_unit, created_at) VALUES "
        "(10, 2, 11, 1, 'Accepted', '2026-12-01', ?, '06:00', '08:00', 220, 'liter', '2026-12-01T08:00:00Z');",
        [
          jsonEncode({
            'days': [
              {'day_title': 'Monday'},
              {'day_title': 'Wednesday'},
            ],
            'availability_start_time': '06:00',
            'availability_end_time': '08:00',
            'quantity': '2',
          }),
        ],
      );
    });

    tearDown(() => LocalDatabaseManager.instance.close());

    test('skips one/multiple dates, notifies P1, does not repeat next week, and resumes one while keeping another skipped', () async {
      // 1. Skip 21 and 23 Dec 2026
      final skipRes = await callApi(
        'POST',
        '/api/resident/requests/10/skip-dates',
        headers: {'x-user-id': '2'},
        body: {
          'resident_id': 2,
          'dates': ['2026-12-21', '2026-12-23'],
        },
      );
      expect(skipRes['status'], 200);
      expect(skipRes['body']['cancelled_dates'], ['2026-12-21', '2026-12-23']);

      // Provider receives "Delivery Skipped"
      final p1NotifsSkip = await callApi('GET', '/api/notifications/1');
      final skipNotif = (p1NotifsSkip['body']['notifications'] as List).first as Map;
      expect(skipNotif['title'], 'Delivery Skipped');
      expect(
        skipNotif['message'],
        'Nadia Resident has skipped Milk delivery on 21 and 23 Dec 2026.',
      );

      // P1 visits on 21 and 23 Dec are skipped; next week (28 and 30 Dec) remain scheduled!
      for (final d in ['2026-12-21', '2026-12-23']) {
        final v = await callApi('GET', '/api/visits/provider/1', query: {'date': d});
        expect((v['body']['visits'] as List), isEmpty);
      }
      for (final d in ['2026-12-28', '2026-12-30']) {
        final v = await callApi('GET', '/api/visits/provider/1', query: {'date': d});
        expect((v['body']['visits'] as List).length, 1);
      }

      // 2. Resume ONLY 21 Dec; 23 Dec must remain skipped
      final resumeRes = await callApi(
        'POST',
        '/api/resident/requests/10/resume-dates',
        headers: {'x-user-id': '2'},
        body: {
          'resident_id': 2,
          'dates': ['2026-12-21'],
        },
      );
      expect(resumeRes['status'], 200);
      expect(resumeRes['body']['cancelled_dates'], ['2026-12-23']);

      // Provider receives "Delivery Resumed"
      final p1NotifsRes = await callApi('GET', '/api/notifications/1');
      final resNotif = (p1NotifsRes['body']['notifications'] as List).first as Map;
      expect(resNotif['title'], 'Delivery Resumed');
      expect(
        resNotif['message'],
        'Nadia Resident has resumed Milk delivery on 21 Dec 2026.',
      );

      // 21 Dec returns as ONE visit (no duplicate), while 23 Dec stays skipped
      final v21 = await callApi('GET', '/api/visits/provider/1', query: {'date': '2026-12-21'});
      expect((v21['body']['visits'] as List).length, 1);
      final v23 = await callApi('GET', '/api/visits/provider/1', query: {'date': '2026-12-23'});
      expect((v23['body']['visits'] as List), isEmpty);
    });

    test('blocks skipping past, In Progress, Arrived, and Completed/attendance-recorded dates and preserves history', () async {
      // Past date blocked
      final pastRes = await callApi(
        'POST',
        '/api/resident/requests/10/skip-dates',
        headers: {'x-user-id': '2'},
        body: {'resident_id': 2, 'dates': ['2026-12-01']},
      );
      expect(pastRes['status'], 400);

      // Mark 2026-12-21 as In Progress
      final srRow = db.select('SELECT selected_days FROM ServiceRequests WHERE request_id = 10;').first;
      final parsed = jsonDecode(srRow['selected_days'] as String) as Map<String, dynamic>;
      parsed['visit_statuses'] = {
        '2026-12-21': {'status': 'In Progress'},
        '2026-12-23': {'status': 'Completed'},
      };
      db.execute('UPDATE ServiceRequests SET selected_days = ? WHERE request_id = 10;', [jsonEncode(parsed)]);
      db.execute(
        "INSERT INTO DeliveryAttendances (attendance_id, request_id, resident_id, provider_user_id, service_name, delivery_date, attendance_status, billable_quantity, unit_price, price_unit, created_at, updated_at) VALUES "
        "(1, 10, 2, 1, 'Milk', '2026-12-23', 'Confirmed', 2.0, 220.0, 'liter', '2026-12-23T08:00:00Z', '2026-12-23T08:00:00Z');",
      );

      final inProgRes = await callApi(
        'POST',
        '/api/resident/requests/10/skip-dates',
        headers: {'x-user-id': '2'},
        body: {'resident_id': 2, 'dates': ['2026-12-21']},
      );
      expect(inProgRes['status'], 400);
      expect(inProgRes['body']['message'], contains('In Progress'));

      final compRes = await callApi(
        'POST',
        '/api/resident/requests/10/skip-dates',
        headers: {'x-user-id': '2'},
        body: {'resident_id': 2, 'dates': ['2026-12-23']},
      );
      expect(compRes['status'], 400);
      expect(compRes['body']['message'], contains('Completed'));

      // Past/completed attendance row remains intact
      final attCheck = db.select('SELECT attendance_status FROM DeliveryAttendances WHERE attendance_id = 1;');
      expect(attCheck.first['attendance_status'], 'Confirmed');
    });

    test('Option A: blocks skipping a date with Pending or Accepted sharing arrangement and leaves sharing intact', () async {
      // Create Pending sharing arrangement on 2026-12-21
      final shareRes = await callApi('POST', '/api/friends/share-service', body: {
        'service_request_id': 10,
        'owner_user_id': 2,
        'friend_user_id': 3,
        'service_date': '2026-12-21',
        'selected_dates': ['2026-12-21'],
      });
      final arrId = shareRes['body']['arrangement_id'] as int;

      final skipPending = await callApi(
        'POST',
        '/api/resident/requests/10/skip-dates',
        headers: {'x-user-id': '2'},
        body: {'resident_id': 2, 'dates': ['2026-12-21']},
      );
      expect(skipPending['status'], 409);
      expect(skipPending['body']['message'], contains('Pending sharing arrangement'));

      // Accept sharing arrangement -> still blocked (Accepted), never silently cancelled
      await callApi('POST', '/api/friends/respond-service', body: {
        'arrangement_id': arrId,
        'action': 'accept',
      });
      final skipAccepted = await callApi(
        'POST',
        '/api/resident/requests/10/skip-dates',
        headers: {'x-user-id': '2'},
        body: {'resident_id': 2, 'dates': ['2026-12-21']},
      );
      expect(skipAccepted['status'], 409);
      expect(skipAccepted['body']['message'], contains('Accepted sharing arrangement'));

      final arrCheck = db.select(
        'SELECT status FROM ResidentNeighbourArrangements WHERE arrangement_id = ?;',
        [arrId],
      );
      expect(arrCheck.first['status'], 'Accepted');
    });
  });

  group('Persistence across DB close/reopen & UI', () {
    test('skipped dates and notifications persist across DB reopen', () async {
      final tempDir = await Directory.systemTemp.createTemp('dv_skip_persist_');
      final dbPath = p.join(tempDir.path, 'skip_persist.db');
      try {
        var db = LocalDatabaseManager.instance.openAtPath(dbPath);
        db.execute(
          "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
          "(1, 'Prov1', 'p@t.local', 'pass', 'PROVIDER'),"
          "(2, 'Res1', 'r1@t.local', 'pass', 'RESIDENT');",
        );
        db.execute(
          "INSERT INTO ServiceProviders (provider_id, user_id, subservice_id, service_radius_km, unit_price, is_active) VALUES (11, 1, 1, 10, 200, 1);",
        );
        db.execute(
          "INSERT INTO ServiceRequests (request_id, resident_id, provider_id, sub_service_id, status, start_date, selected_days, created_at) VALUES "
          "(10, 2, 11, 1, 'Accepted', '2026-12-01', ?, '2026-12-01T08:00:00Z');",
          [jsonEncode({'days': [{'day_title': 'Monday'}]})],
        );

        final router = LocalBackendRouter.instance;
        await router.dispatchWithDb(
          db,
          'POST',
          '/api/resident/requests/10/skip-dates',
          headers: {'x-user-id': '2'},
          body: {'resident_id': 2, 'dates': ['2026-12-21']},
        );
        LocalDatabaseManager.instance.close();

        db = LocalDatabaseManager.instance.openAtPath(dbPath);
        final visits = await router.dispatchWithDb(
          db,
          'GET',
          '/api/visits/provider/1',
          queryParameters: {'date': '2026-12-21'},
        );
        expect((visits.body['visits'] as List), isEmpty);
        final notifs = await router.dispatchWithDb(db, 'GET', '/api/notifications/1');
        expect((notifs.body['notifications'] as List).first['title'], 'Delivery Skipped');
        LocalDatabaseManager.instance.close();
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    testWidgets('ResidentServiceDetailsScreen shows Skip Specific Dates and Resume Skipped Dates buttons', (tester) async {
      currentUser = UserModel(
        userId: 2,
        userName: 'Nadia Resident',
        userEmail: 'r1@test.local',
        userPassword: '',
        role: 'RESIDENT',
      );
      String? postedEndpoint;

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentServiceDetails(
            serviceName: 'Milk',
            serviceData: {
              'request_id': 10,
              'service_name': 'Milk',
              'provider_name': 'Tariq Provider',
              'status': 'Active',
              'repeat_type': 'Weekly',
              'request_kind': 'Regular',
              'cancelled_dates': ['2026-12-21'],
              'scheduled_days': ['Monday'],
            },
            apiGet: (endpoint, {queryParameters, headers}) async {
              return {
                'success': true,
                'services': <dynamic>[],
                'attendances': <dynamic>[],
              };
            },
            apiPost: (endpoint, {body, headers}) async {
              postedEndpoint = endpoint;
              return {
                'success': true,
                'cancelled_dates': <String>[],
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(const Key('resident_skip_dates_button')),
        250,
      );
      expect(find.text('Skip Specific Dates'), findsOneWidget);
      expect(find.text('Resume Skipped Dates (1)'), findsOneWidget);

      await tester.tap(find.byKey(const Key('resident_resume_dates_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2026-12-21'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Resume Selected'));
      await tester.pumpAndSettle();

      expect(postedEndpoint, '/api/resident/requests/10/resume-dates');
      currentUser = null;
    });
  });
}
