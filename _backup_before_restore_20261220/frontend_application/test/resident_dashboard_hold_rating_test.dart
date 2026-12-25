import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/resident/resident_dashboard.dart';
import 'package:frontend_application/services/app_clock_service.dart';
import 'package:frontend_application/services/global.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('Resident Dashboard Hold/Stop, Shared Rating & Overflow', () {
    late Database db;
    final router = LocalBackendRouter.instance;
    late int p1Id, p2Id, r1Id, r2Id, r3Id, subId, offeringId, requestId;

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
        "(11, 'P1 Milk', 'p1@t.local', 'pass', 'PROVIDER'),"
        "(12, 'P2 Milk', 'p2@t.local', 'pass', 'PROVIDER'),"
        "(13, 'R1 Owner', 'r1@t.local', 'pass', 'RESIDENT'),"
        "(14, 'R2 Neighbour', 'r2@t.local', 'pass', 'RESIDENT'),"
        "(15, 'R3 Unrelated', 'r3@t.local', 'pass', 'RESIDENT');",
      );
      p1Id = 11;
      p2Id = 12;
      r1Id = 13;
      r2Id = 14;
      r3Id = 15;

      db.execute(
        "INSERT INTO Addresses (user_id, latitude, longitude, area) VALUES "
        "(11, 31.5204, 74.3587, 'Gulberg'),"
        "(12, 31.5204, 74.3587, 'Gulberg'),"
        "(13, 31.5210, 74.3590, 'Gulberg'),"
        "(14, 31.5215, 74.3595, 'Gulberg');",
      );

      subId = db.select('SELECT Id FROM SubService LIMIT 1;').first['Id'] as int;
      offeringId = db
          .select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (11, ?, 10, 200, 1) RETURNING provider_id;",
            [subId],
          )
          .first['provider_id'] as int;
      db.execute(
        "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
        "VALUES (12, ?, 10, 220, 1);",
        [subId],
      );
      db.execute(
        "INSERT INTO ProviderShift (provider_id, title, from_time, to_time) VALUES (11, 'Morning', '06:00', '09:00');",
      );
      final shiftId = db.select('SELECT shift_id FROM ProviderShift LIMIT 1;').first['shift_id'] as int;
      db.execute(
        "INSERT INTO ServiceProviderDetail (provider_id, day_title, shift_id) VALUES (?, 'Monday', ?);",
        [offeringId, shiftId],
      );

      requestId = db
          .select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, selected_days) "
            "VALUES (?, ?, ?, 'Accepted', ?) RETURNING request_id;",
            [
              r1Id,
              offeringId,
              subId,
              '{"days":[{"day":"Monday","shift":"Morning","from_time":"06:00","to_time":"09:00","quantity":1}],"visit_statuses":{}}',
            ],
          )
          .first['request_id'] as int;
    });

    tearDown(() {
      db.close();
    });

    test('Backend blocks Hold/Stop on completed/final deliveries and allows unfinished', () async {
      // Unfinished delivery -> Hold allowed (200)
      final holdOk = await callApi(
        'POST',
        '/api/visits/requests/$requestId/dates/2026-12-21/status',
        body: {
          'resident_user_id': r1Id,
          'initiated_by': 'RESIDENT',
          'status': 'Stopped',
          'reason': 'Out for 1 hour',
        },
      );
      expect(holdOk['status'], 200);

      // Completed/Confirmed attendance -> Hold blocked (409)
      db.execute(
        "INSERT INTO DeliveryAttendances (request_id, resident_id, provider_user_id, service_name, delivery_date, billable_quantity, unit_price, attendance_status) "
        "VALUES (?, ?, ?, 'Milk', '2026-12-22', 1, 200, 'Confirmed');",
        [requestId, r1Id, p1Id],
      );
      final holdBlockedConfirmed = await callApi(
        'POST',
        '/api/visits/requests/$requestId/dates/2026-12-22/status',
        body: {
          'resident_user_id': r1Id,
          'initiated_by': 'RESIDENT',
          'status': 'Stopped',
          'reason': 'Too late',
        },
      );
      expect(holdBlockedConfirmed['status'], 409);

      // Awaiting Resident -> Hold blocked (409)
      db.execute(
        "INSERT INTO DeliveryAttendances (request_id, resident_id, provider_user_id, service_name, delivery_date, billable_quantity, unit_price, attendance_status) "
        "VALUES (?, ?, ?, 'Milk', '2026-12-23', 1, 200, 'Awaiting Resident');",
        [requestId, r1Id, p1Id],
      );
      final holdBlockedAwaiting = await callApi(
        'POST',
        '/api/visits/requests/$requestId/dates/2026-12-23/status',
        body: {
          'resident_user_id': r1Id,
          'initiated_by': 'RESIDENT',
          'status': 'Stopped',
          'reason': 'Too late',
        },
      );
      expect(holdBlockedAwaiting['status'], 409);
    });

    test('Shared delivery: R2 rates Accepted occurrence, R1 & unrelated blocked; normal date R1 rates; uncompleted/pending blocked', () async {
      // Accepted sharing for 2026-12-21 (R1 -> R2)
      db.execute(
        "INSERT INTO ResidentNeighbourArrangements (requester_user_id, recipient_user_id, service_request_id, service_date, status) "
        "VALUES (?, ?, ?, '2026-12-21', 'Accepted');",
        [r1Id, r2Id, requestId],
      );
      // Pending sharing for 2026-12-24 (R1 -> R2)
      db.execute(
        "INSERT INTO ResidentNeighbourArrangements (requester_user_id, recipient_user_id, service_request_id, service_date, status) "
        "VALUES (?, ?, ?, '2026-12-24', 'Pending');",
        [r1Id, r2Id, requestId],
      );

      final attSharedConfirmed = db
          .select(
            "INSERT INTO DeliveryAttendances (request_id, resident_id, provider_user_id, service_name, delivery_date, billable_quantity, unit_price, attendance_status) "
            "VALUES (?, ?, ?, 'Milk', '2026-12-21', 1, 200, 'Confirmed') RETURNING attendance_id;",
            [requestId, r1Id, p1Id],
          )
          .first['attendance_id'] as int;
      final attNormalConfirmed = db
          .select(
            "INSERT INTO DeliveryAttendances (request_id, resident_id, provider_user_id, service_name, delivery_date, billable_quantity, unit_price, attendance_status) "
            "VALUES (?, ?, ?, 'Milk', '2026-12-22', 1, 200, 'Confirmed') RETURNING attendance_id;",
            [requestId, r1Id, p1Id],
          )
          .first['attendance_id'] as int;
      final attPendingShare = db
          .select(
            "INSERT INTO DeliveryAttendances (request_id, resident_id, provider_user_id, service_name, delivery_date, billable_quantity, unit_price, attendance_status) "
            "VALUES (?, ?, ?, 'Milk', '2026-12-24', 1, 200, 'Confirmed') RETURNING attendance_id;",
            [requestId, r1Id, p1Id],
          )
          .first['attendance_id'] as int;
      final attUncompleted = db
          .select(
            "INSERT INTO DeliveryAttendances (request_id, resident_id, provider_user_id, service_name, delivery_date, billable_quantity, unit_price, attendance_status) "
            "VALUES (?, ?, ?, 'Milk', '2026-12-25', 1, 200, 'Awaiting Resident') RETURNING attendance_id;",
            [requestId, r1Id, p1Id],
          )
          .first['attendance_id'] as int;

      // Shared date (Accepted): R1 blocked (403), R3 blocked (403), R2 allowed (201)
      expect(
        (await callApi('POST', '/api/ratings',
                headers: {'x-user-id': '$r1Id'},
                body: {'attendance_id': attSharedConfirmed, 'rater_user_id': r1Id, 'stars': 5}))['status'],
        403,
      );
      expect(
        (await callApi('POST', '/api/ratings',
                headers: {'x-user-id': '$r3Id'},
                body: {'attendance_id': attSharedConfirmed, 'rater_user_id': r3Id, 'stars': 5}))['status'],
        403,
      );
      final r2Rate = await callApi(
        'POST',
        '/api/ratings',
        headers: {'x-user-id': '$r2Id'},
        body: {
          'attendance_id': attSharedConfirmed,
          'rater_user_id': r2Id,
          'stars': 4,
          'comment': 'Delivered on time to neighbour',
        },
      );
      expect(r2Rate['status'], 201);
      // Duplicate tap blocked (409)
      expect(
        (await callApi('POST', '/api/ratings',
                headers: {'x-user-id': '$r2Id'},
                body: {'attendance_id': attSharedConfirmed, 'rater_user_id': r2Id, 'stars': 5}))['status'],
        409,
      );

      // Normal date: R1 allowed (201), R2 blocked (403)
      expect(
        (await callApi('POST', '/api/ratings',
                headers: {'x-user-id': '$r2Id'},
                body: {'attendance_id': attNormalConfirmed, 'rater_user_id': r2Id, 'stars': 5}))['status'],
        403,
      );
      expect(
        (await callApi('POST', '/api/ratings',
                headers: {'x-user-id': '$r1Id'},
                body: {
                  'attendance_id': attNormalConfirmed,
                  'rater_user_id': r1Id,
                  'stars': 5,
                  'comment': 'Latest great delivery',
                }))['status'],
        201,
      );

      // Pending share: R2 blocked (403)
      expect(
        (await callApi('POST', '/api/ratings',
                headers: {'x-user-id': '$r2Id'},
                body: {'attendance_id': attPendingShare, 'rater_user_id': r2Id, 'stars': 5}))['status'],
        403,
      );

      // Uncompleted delivery: blocked (400)
      expect(
        (await callApi('POST', '/api/ratings',
                headers: {'x-user-id': '$r1Id'},
                body: {'attendance_id': attUncompleted, 'rater_user_id': r1Id, 'stars': 5}))['status'],
        400,
      );

      // Provider search returns exact saved ratings & latest comment for P1, and 0 for P2
      final searchRes = await callApi(
        'POST',
        '/api/resident/providers/search',
        body: {
          'resident_id': r1Id,
          'subservice_id': subId,
          'schedule': const [],
        },
      );
      expect(searchRes['status'], 200);
      final provs = (searchRes['body']['providers'] as List).cast<Map>();
      final p1 = provs.firstWhere((p) => p['user_id'] == p1Id);
      final p2 = provs.firstWhere((p) => p['user_id'] == p2Id);
      expect(p1['total_ratings'], 2);
      expect(p1['average_rating'], 4.5);
      expect(p1['latest_review_comment'], 'Latest great delivery');
      expect(p2['total_ratings'], 0);
      expect(p2['latest_review_comment'], '');
    });

    testWidgets(
        'ResidentDashboard hides Hold/Stop on Completed, hides Rating after rated, renders without overflow at 320px',
        (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      AppClockService.instance.setSimulatedNowForTest(
        DateTime(2026, 12, 21, 9, 0), // Monday
        version: 10,
      );
      final prevUser = currentUser;
      currentUser = UserModel(
        userId: 3,
        userName: 'R1 Owner',
        userEmail: 'r1@t.local',
        userPassword: '',
        gender: 'Female',
        contactNo: '0300',
        role: 'RESIDENT',
      );
      addTearDown(() => currentUser = prevUser);

      final completedRatedService = {
        'request_id': 1,
        'provider_name': 'P1 Milkman Service',
        'service_name': 'Milkman',
        'subservice_name': 'Pure Fresh Buffalo Milk Supply',
        'repeat_type': 'Weekly',
        'status': 'Accepted',
        'today_visit_status': 'Completed',
        'today_is_delayed': true,
        'today_delay_minutes': 25,
        'today_attendance_id': 10,
        'today_attendance_status': 'Confirmed',
        'today_can_rate': true,
        'today_my_rating': {'rating_id': 1, 'stars': 5, 'comment': 'Great'},
        'selected_days': {
          'days': [
            {
              'day': 'Monday',
              'day_title': 'Monday',
              'shift': 'Morning',
              'shift_title': 'Morning',
              'from_time': '06:00',
              'to_time': '09:00',
              'quantity': 2,
            }
          ],
        },
        'schedule': [
          {
            'day': 'Monday',
            'day_title': 'Monday',
            'shift': 'Morning',
            'shift_title': 'Morning',
            'from_time': '06:00',
            'to_time': '09:00',
            'quantity': 2,
          }
        ],
      };

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentDashboard(
            apiGet: (endpoint, {queryParameters}) async {
              if (endpoint.contains('/resident/services')) {
                return {'success': true, 'services': [completedRatedService]};
              }
              return {'success': true, 'notifications': [], 'attendances': []};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Badges wrap cleanly (no overflow), Hold/Stop hidden, Rating hidden after manual rating
      expect(find.text("Hold / Stop Today's Delivery"), findsNothing);
      expect(find.text('Rate Provider'), findsNothing);
      expect(find.textContaining('Update Rating'), findsNothing);
      expect(find.text('Delayed (+25m)'), findsOneWidget);
    });
  });
}
