import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_dashboard.dart';
import 'package:frontend_application/screens/provider/provider_visit_card.dart';
import 'package:frontend_application/screens/provider/provider_visits.dart';
import 'package:frontend_application/services/app_clock_service.dart';
import 'package:frontend_application/services/global.dart';
import 'package:sqlite3/sqlite3.dart';

Map<String, int> _seedRegularAndExtra(Database db, {String date = '2026-12-21'}) {
  db.execute(
    "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
    "(10, 'P1', 'p1@gv.local', 'pass', 'PROVIDER'),"
    "(11, 'P2', 'p2@gv.local', 'pass', 'PROVIDER'),"
    "(20, 'R1', 'r1@gv.local', 'pass', 'RESIDENT'),"
    "(21, 'R2', 'r2@gv.local', 'pass', 'RESIDENT');",
  );
  db.execute(
    "INSERT INTO Addresses (user_id, title, area, city, latitude, longitude) VALUES "
    "(20, 'House 12', 'Satellite Town', 'Rawalpindi', 33.6350, 73.0650),"
    "(21, 'House 99', 'Model Town', 'Rawalpindi', 33.6000, 73.0000);",
  );
  final subId = db.select('SELECT Id FROM SubService LIMIT 1;').first['Id'] as int;
  final offeringId = db
      .select(
        "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
        "VALUES (10, ?, 10, 200, 1) RETURNING provider_id;",
        [subId],
      )
      .first['provider_id'] as int;

  final regId = db
      .select(
        "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, from_time, to_time, service_price, price_unit, selected_days) "
        "VALUES (20, ?, ?, 'Accepted', '07:00', '08:00', 200, 'liter', ?) RETURNING request_id;",
        [
          offeringId,
          subId,
          jsonEncode({
            'availability_start_time': '07:00',
            'availability_end_time': '08:00',
            'days': [
              {
                'day': 'Monday',
                'quantity': 2,
                'shifts': [
                  {'title': 'Morning', 'from_time': '07:00', 'to_time': '08:00'}
                ],
              }
            ],
          }),
        ],
      )
      .first['request_id'] as int;

  final extraId = db
      .select(
        "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, from_time, to_time, service_price, price_unit, selected_days) "
        "VALUES (20, ?, ?, 'Accepted', '07:00', '08:00', 200, 'liter', ?) RETURNING request_id;",
        [
          offeringId,
          subId,
          jsonEncode({
            'request_kind': 'Extra',
            'parent_request_id': regId,
            'availability_start_time': '07:00',
            'availability_end_time': '08:00',
            'selected_dates': [
              {
                'date': date,
                'status': 'Accepted',
                'quantity': 3,
              }
            ],
          }),
        ],
      )
      .first['request_id'] as int;

  final otherResidentReqId = db
      .select(
        "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, from_time, to_time, service_price, price_unit, selected_days) "
        "VALUES (21, ?, ?, 'Accepted', '07:00', '08:00', 200, 'liter', ?) RETURNING request_id;",
        [
          offeringId,
          subId,
          jsonEncode({
            'availability_start_time': '07:00',
            'availability_end_time': '08:00',
            'days': [
              {'day': 'Monday', 'quantity': 1}
            ],
          }),
        ],
      )
      .first['request_id'] as int;

  return {
    'regId': regId,
    'extraId': extraId,
    'otherResidentReqId': otherResidentReqId,
  };
}

String _statusFor(Database db, int requestId, String date) {
  final raw = db
      .select(
        'SELECT selected_days FROM ServiceRequests WHERE request_id = ?;',
        [requestId],
      )
      .first['selected_days']
      .toString();
  final parsed = jsonDecode(raw) as Map<String, dynamic>;
  final vs = parsed['visit_statuses'] as Map<String, dynamic>?;
  final entry = vs?[date] as Map<String, dynamic>?;
  return (entry?['status'] ?? 'Pending').toString();
}

void main() {
  group('Atomic Grouped Visit Backend Flow', () {
    const today = '2026-12-20';

    setUp(() {
      AppClockService.instance.setSimulatedNowForTest(
        DateTime(2026, 12, 20, 9, 30),
        version: 30,
      );
    });

    test('Start Visit -> Arrived -> Stopped -> Resume -> Completed keeps separate records & no duplicates', () async {
      final db = LocalDatabaseManager.instance.openInMemory();
      addTearDown(db.close);
      final router = LocalBackendRouter.instance;
      final ids = _seedRegularAndExtra(db, date: today);
      final targets = [
        {'request_id': ids['regId'], 'date': today},
        {'request_id': ids['extraId'], 'date': today},
      ];

      // 1. Atomic Start Visit
      final start1 = await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/group/status',
        body: {'provider_user_id': 10, 'status': 'In Progress', 'targets': targets},
      );
      expect(start1.statusCode, 200);
      expect(_statusFor(db, ids['regId']!, today), 'In Progress');
      expect(_statusFor(db, ids['extraId']!, today), 'In Progress');

      // Repeated Start Visit tap is idempotent (no duplicate notifications)
      final start2 = await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/group/status',
        body: {'provider_user_id': 10, 'status': 'In Progress', 'targets': targets},
      );
      expect(start2.statusCode, 200);
      expect(start2.body['updated_count'], 0);
      final startNotifs = db.select(
        "SELECT COUNT(*) AS c FROM Notifications WHERE notification_type = 'ServiceStarted';",
      ).first['c'];
      expect(startNotifs, 2); // 1 for Regular + 1 for Extra, zero duplicates

      // 2. Atomic Arrived
      final arrived = await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/group/arrive',
        body: {'provider_user_id': 10, 'targets': targets},
      );
      expect(arrived.statusCode, 200);
      expect(_statusFor(db, ids['regId']!, today), 'Arrived');
      expect(_statusFor(db, ids['extraId']!, today), 'Arrived');

      // 3. Atomic Stop & Resume
      final stopped = await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/group/status',
        body: {
          'provider_user_id': 10,
          'status': 'Stopped',
          'reason': 'Traffic delay',
          'targets': targets,
        },
      );
      expect(stopped.statusCode, 200);
      expect(_statusFor(db, ids['regId']!, today), 'Stopped');
      expect(_statusFor(db, ids['extraId']!, today), 'Stopped');

      final resumed = await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/group/status',
        body: {'provider_user_id': 10, 'status': 'In Progress', 'targets': targets},
      );
      expect(resumed.statusCode, 200);
      expect(_statusFor(db, ids['regId']!, today), 'In Progress');
      expect(_statusFor(db, ids['extraId']!, today), 'In Progress');

      // 4. Atomic Completed -> separate DeliveryAttendances awaiting resident confirmation
      final completed = await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/group/status',
        body: {'provider_user_id': 10, 'status': 'Completed', 'targets': targets},
      );
      expect(completed.statusCode, 200);
      final attendances = db.select(
        'SELECT request_id, attendance_status, billable_quantity FROM DeliveryAttendances ORDER BY request_id;',
      );
      expect(attendances.length, 2);
      expect(attendances[0]['request_id'], ids['regId']);
      expect(attendances[0]['attendance_status'], 'Awaiting Resident');
      expect(attendances[1]['request_id'], ids['extraId']);
      expect(attendances[1]['attendance_status'], 'Awaiting Resident');
    });

    test('Partial failure rolls back completely so neither delivery is left out of sync', () async {
      final db = LocalDatabaseManager.instance.openInMemory();
      addTearDown(db.close);
      final router = LocalBackendRouter.instance;
      final ids = _seedRegularAndExtra(db, date: today);

      // Mark Extra as Completed already
      final raw = db
          .select('SELECT selected_days FROM ServiceRequests WHERE request_id = ?;', [ids['extraId']])
          .first['selected_days']
          .toString();
      final parsed = jsonDecode(raw) as Map<String, dynamic>;
      parsed['visit_statuses'] = {
        today: {'status': 'Completed'}
      };
      db.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(parsed), ids['extraId']],
      );

      // Attempt grouped Start Visit -> must fail & leave Regular untouched (Pending)
      final res = await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/group/status',
        body: {
          'provider_user_id': 10,
          'status': 'In Progress',
          'targets': [
            {'request_id': ids['regId'], 'date': today},
            {'request_id': ids['extraId'], 'date': today},
          ],
        },
      );
      expect(res.statusCode, 400);
      expect(_statusFor(db, ids['regId']!, today), 'Pending');
      expect(_statusFor(db, ids['extraId']!, today), 'Completed');

      // Wrong provider rejected (403)
      final wrongProv = await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/group/status',
        body: {
          'provider_user_id': 11,
          'status': 'In Progress',
          'targets': [
            {'request_id': ids['regId'], 'date': today},
          ],
        },
      );
      expect(wrongProv.statusCode, 403);

      // Different recipients rejected (400)
      final diffRecipient = await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/group/status',
        body: {
          'provider_user_id': 10,
          'status': 'In Progress',
          'targets': [
            {'request_id': ids['regId'], 'date': today},
            {'request_id': ids['otherResidentReqId'], 'date': today},
          ],
        },
      );
      expect(diffRecipient.statusCode, 400);
    });

    test('Grouped Unable updates both deliveries with separate notifications', () async {
      final db = LocalDatabaseManager.instance.openInMemory();
      addTearDown(db.close);
      final router = LocalBackendRouter.instance;
      final ids = _seedRegularAndExtra(db, date: today);

      final res = await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/group/status',
        body: {
          'provider_user_id': 10,
          'status': 'Unable',
          'reason': 'Bike puncture',
          'targets': [
            {'request_id': ids['regId'], 'date': today},
            {'request_id': ids['extraId'], 'date': today},
          ],
        },
      );
      expect(res.statusCode, 200);
      expect(_statusFor(db, ids['regId']!, today), 'Unable');
      expect(_statusFor(db, ids['extraId']!, today), 'Unable');
      final unableNotifs = db.select(
        "SELECT COUNT(*) AS c FROM Notifications WHERE notification_type = 'ServiceUnable';",
      ).first['c'];
      expect(unableNotifs, 2);
    });
  });

  group('Grouped Visit UI (Dashboard & My Visits at 320px)', () {
    setUp(() {
      AppClockService.instance.setSimulatedNowForTest(
        DateTime(2026, 12, 21, 9, 30),
        version: 31,
      );
      currentUser = UserModel(
        userId: 10,
        userName: 'P1',
        userEmail: 'p1@gv.local',
        userPassword: '',
        gender: 'Male',
        contactNo: '0300',
        role: 'PROVIDER',
      );
    });

    List<Map<String, dynamic>> mixedVisitsPayload() => [
          {
            'request_id': 101,
            'resident_id': 20,
            'resident_name': 'Ayesha Khan',
            'service': 'Fresh Milk',
            'request_kind': 'Regular',
            'quantity': '2 liter',
            'date': '2026-12-21',
            'shift': 'Morning',
            'time': '07:00',
            'to_time': '08:00',
            'status': 'Overdue',
            'is_overdue': true,
            'house_name': 'House 12',
            'area': 'Satellite Town',
            'city': 'Rawalpindi',
            'destination_address': 'House 12, Satellite Town, Rawalpindi',
          },
          {
            'request_id': 102,
            'resident_id': 20,
            'resident_name': 'Ayesha Khan',
            'service': 'Fresh Milk',
            'request_kind': 'Extra',
            'quantity': '3 liter',
            'date': '2026-12-21',
            'shift': 'Morning',
            'time': '07:00',
            'to_time': '08:00',
            'status': 'In Progress',
            'house_name': 'House 12',
            'area': 'Satellite Town',
            'city': 'Rawalpindi',
            'destination_address': 'House 12, Satellite Town, Rawalpindi',
          },
        ];

    testWidgets('ProviderDashboard shows ONE compact card with actual statuses & Include Regular action (no nested cards)', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderDashboard(
            providerName: 'P1',
            serviceType: 'Milkman',
            visitsApiGet: (endpoint, {queryParameters}) async => {
              'success': true,
              'today_date': '2026-12-21',
              'visits': mixedVisitsPayload(),
            },
            notificationsApiGet: (endpoint, {queryParameters}) async => {
              'success': true,
              'notifications': [],
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // Zero nested full ProviderVisitCard widgets!
      expect(find.byType(ProviderVisitCard), findsNothing);
      // Customer name shown once
      expect(find.text('Ayesha Khan'), findsOneWidget);
      // Real individual statuses shown honestly
      expect(find.text('Overdue'), findsWidgets);
      expect(find.text('In Progress'), findsWidgets);
      // Explicit Include Regular button available
      expect(find.text('Include Regular in This Visit'), findsOneWidget);
      expect(find.text('Open Map (I Am Here)'), findsOneWidget);
    });

    testWidgets('My Visits groups compatible Regular + Extra into ONE card and calls atomic group endpoint', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      String? lastEndpoint;
      Map<String, dynamic>? lastBody;

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderVisits(
            serviceType: 'Milkman',
            apiGet: (endpoint, {queryParameters}) async => {
              'success': true,
              'today_date': '2026-12-21',
              'visits': [
                {
                  ...mixedVisitsPayload()[0],
                  'status': 'Pending',
                  'is_overdue': false,
                },
                {
                  ...mixedVisitsPayload()[1],
                  'status': 'Pending',
                  'is_overdue': false,
                },
              ],
            },
            apiPost: (endpoint, {body}) async {
              lastEndpoint = endpoint;
              lastBody = body;
              return {'success': true, 'status': 'In Progress'};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(ProviderVisitCard), findsNothing);
      expect(find.text('Ayesha Khan'), findsOneWidget);
      expect(find.text('2 Deliveries'), findsOneWidget);
      expect(find.text('Morning Deliveries — 1 Customer'), findsOneWidget);

      await tester.tap(find.text('Start Visit'));
      await tester.pump();

      expect(lastEndpoint, '/api/visits/group/status');
      expect((lastBody?['targets'] as List).length, 2);
    });
  });
}
