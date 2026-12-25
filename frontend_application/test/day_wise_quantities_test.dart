import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_visits.dart';
import 'package:frontend_application/services/app_clock_service.dart';
import 'package:frontend_application/services/global.dart';
import 'package:sqlite3/sqlite3.dart';

Map<String, int> _seedProviderAndResident(Database db) {
  db.execute(
    "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
    "(20, 'Ayesha', 'r1@dw.local', 'pass', 'RESIDENT'),"
    "(30, 'MilkMan', 'p1@dw.local', 'pass', 'PROVIDER');",
  );
  final subId = db.select('SELECT Id FROM SubService LIMIT 1;').first['Id'] as int;
  final offeringId = db
      .select(
        "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
        "VALUES (30, ?, 10, 200, 1) RETURNING provider_id;",
        [subId],
      )
      .first['provider_id'] as int;
  return {'subId': subId, 'offeringId': offeringId};
}

void main() {
  setUp(() {
    AppClockService.instance.setSimulatedNowForTest(
      DateTime(2026, 12, 21, 9, 0), // Monday
      version: 50,
    );
  });

  group('Day-Wise Quantities Preservation (Storage -> Notification -> Weekly)', () {
    test('Test Cases 1, 2, 3: All 7 days with distinct quantities preserved end-to-end', () async {
      final db = LocalDatabaseManager.instance.openInMemory();
      addTearDown(db.close);
      final router = LocalBackendRouter.instance;
      final ids = _seedProviderAndResident(db);

      const expected = {
        'Monday': 2,
        'Tuesday': 4,
        'Wednesday': 3,
        'Thursday': 1,
        'Friday': 5,
        'Saturday': 2,
        'Sunday': 3,
      };

      final selectedDaysJson = jsonEncode({
        'availability_start_time': '07:00',
        'availability_end_time': '08:00',
        'days': expected.entries
            .map((e) => {
                  'day': e.key,
                  'day_title': e.key,
                  'quantity': e.value,
                  'shifts': [
                    {'title': 'Morning', 'from_time': '07:00', 'to_time': '08:00'}
                  ],
                })
            .toList(),
      });

      final reqId = db
          .select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, from_time, to_time, price_unit, selected_days) "
            "VALUES (20, ?, ?, 'Accepted', '07:00', '08:00', 'liter', ?) RETURNING request_id;",
            [ids['offeringId'], ids['subId'], selectedDaysJson],
          )
          .first['request_id'] as int;

      db.execute(
        "INSERT INTO Notifications (user_id, request_id, notification_type, title, message, is_read, created_at, sender_user_id) "
        "VALUES (30, ?, 'RequestPending', 'New service request', 'Ayesha requested milk.', 0, '2026-12-21T08:00:00', 20);",
        [reqId],
      );

      // 1. Provider Notification API preserves ALL 7 day quantities
      final notifRes = await router.dispatchWithDb(
        db,
        'GET',
        '/api/notifications/user/30',
        headers: {'x-user-id': '30'},
      );
      expect(notifRes.statusCode, 200);
      final notif = (notifRes.body['notifications'] as List).first as Map;
      expect(notif['has_varying_day_quantities'], isTrue);
      expect(notif['total_weekly_quantity'], 20);
      final nDayQtys = (notif['day_quantities'] as List).cast<Map>();
      expect(nDayQtys.length, 7);
      for (final e in expected.entries) {
        final match = nDayQtys.firstWhere((dq) => dq['day'] == e.key);
        expect(match['quantity'].toString(), e.value.toString());
      }

      // 2. Provider Weekly Schedule API preserves ALL 7 day quantities
      final weeklyRes = await router.dispatchWithDb(
        db,
        'GET',
        '/api/visits/provider/30',
        queryParameters: {'view': 'weekly', 'start_date': '2026-12-21'},
      );
      expect(weeklyRes.statusCode, 200);
      final customers = (weeklyRes.body['customers'] as List).cast<Map>();
      expect(customers.length, 1);
      final services = (customers.first['services'] as List).cast<Map>();
      expect(services.length, 1);
      final wDayQtys = (services.first['day_quantities'] as List).cast<Map>();
      expect(wDayQtys.length, 7);
      for (final e in expected.entries) {
        final match = wDayQtys.firstWhere((dq) => dq['day'] == e.key);
        expect(match['quantity'].toString(), startsWith('${e.value}'));
      }
    });

    test('Test Case 4: 3 selected days with different quantities show only those 3 days', () async {
      final db = LocalDatabaseManager.instance.openInMemory();
      addTearDown(db.close);
      final router = LocalBackendRouter.instance;
      final ids = _seedProviderAndResident(db);

      const expected = {
        'Monday': 2,
        'Wednesday': 5,
        'Friday': 1,
      };
      final selectedDaysJson = jsonEncode({
        'days': expected.entries
            .map((e) => {
                  'day': e.key,
                  'quantity': e.value,
                  'shifts': [
                    {'title': 'Morning', 'from_time': '07:00', 'to_time': '08:00'}
                  ],
                })
            .toList(),
      });

      final reqId = db
          .select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, price_unit, selected_days) "
            "VALUES (20, ?, ?, 'Accepted', 'liter', ?) RETURNING request_id;",
            [ids['offeringId'], ids['subId'], selectedDaysJson],
          )
          .first['request_id'] as int;

      db.execute(
        "INSERT INTO Notifications (user_id, request_id, notification_type, title, message, is_read, created_at, sender_user_id) "
        "VALUES (30, ?, 'RequestPending', 'New service request', 'Ayesha requested milk.', 0, '2026-12-21T08:00:00', 20);",
        [reqId],
      );

      final notifRes = await router.dispatchWithDb(
        db,
        'GET',
        '/api/notifications/user/30',
        headers: {'x-user-id': '30'},
      );
      final notif = (notifRes.body['notifications'] as List).first as Map;
      final nDayQtys = (notif['day_quantities'] as List).cast<Map>();
      expect(nDayQtys.length, 3);
      expect(nDayQtys.map((d) => d['day']).toList(), ['Monday', 'Wednesday', 'Friday']);
      expect(notif['total_weekly_quantity'], 8);
    });

    test('Test Case 5: Uniform existing request preserves single quantity format', () async {
      final db = LocalDatabaseManager.instance.openInMemory();
      addTearDown(db.close);
      final router = LocalBackendRouter.instance;
      final ids = _seedProviderAndResident(db);

      final reqId = db
          .select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, price_unit, selected_days) "
            "VALUES (20, ?, ?, 'Accepted', 'liter', ?) RETURNING request_id;",
            [
              ids['offeringId'],
              ids['subId'],
              jsonEncode({
                'days': [
                  {'day': 'Monday', 'quantity': 2},
                  {'day': 'Tuesday', 'quantity': 2},
                ],
              }),
            ],
          )
          .first['request_id'] as int;

      db.execute(
        "INSERT INTO Notifications (user_id, request_id, notification_type, title, message, is_read, created_at, sender_user_id) "
        "VALUES (30, ?, 'RequestPending', 'New service request', 'Uniform request.', 0, '2026-12-21T08:00:00', 20);",
        [reqId],
      );

      final notifRes = await router.dispatchWithDb(
        db,
        'GET',
        '/api/notifications/user/30',
        headers: {'x-user-id': '30'},
      );
      final notif = (notifRes.body['notifications'] as List).first as Map;
      expect(notif['has_varying_day_quantities'], isNot(true));
      expect(notif['quantity'], '2');
    });
  });

  testWidgets('Provider Weekly Schedule UI displays each day with its own quantity', (tester) async {
    final prevUser = currentUser;
    currentUser = UserModel(
      userId: 30,
      userName: 'MilkMan',
      userEmail: 'p1@dw.local',
      userPassword: '',
      role: 'PROVIDER',
    );
    addTearDown(() => currentUser = prevUser);

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderVisits(
          serviceType: 'Milkman',
          apiGet: (endpoint, {queryParameters}) async {
            if (endpoint.contains('weekly') || queryParameters?['view'] == 'weekly') {
              return {
                'success': true,
                'customers': [
                  {
                    'resident_id': 20,
                    'resident_name': 'Ayesha',
                    'services': [
                      {
                        'request_id': 1,
                        'service_name': 'Fresh Milk',
                        'delivery_days': ['Monday', 'Tuesday', 'Wednesday'],
                        'shift': 'Morning (07:00 - 08:00)',
                        'quantity': 'Monday: 2 liter, Tuesday: 4 liter, Wednesday: 3 liter',
                        'day_quantities': [
                          {'day': 'Monday', 'quantity': '2 liter'},
                          {'day': 'Tuesday', 'quantity': '4 liter'},
                          {'day': 'Wednesday', 'quantity': '3 liter'},
                        ],
                      }
                    ],
                    'extra_items': [],
                  }
                ],
                'days': [],
              };
            }
            return {'success': true, 'visits': []};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('This Week'));
    await tester.pumpAndSettle();

    expect(find.text('Monday → 2 liter'), findsOneWidget);
    expect(find.text('Tuesday → 4 liter'), findsOneWidget);
    expect(find.text('Wednesday → 3 liter'), findsOneWidget);
  });
}
