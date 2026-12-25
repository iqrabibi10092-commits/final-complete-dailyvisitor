import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/resident/resident_dashboard.dart';
import 'package:frontend_application/services/app_clock_service.dart';
import 'package:frontend_application/services/global.dart';
import 'package:frontend_application/services/service_schedule_helper.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('Ordinary Extra Service End-to-End Grouping & Inheritance', () {
    test('Accepted Extra attaches to parent Regular occurrence on same date with inherited shift/time/address', () {
      final parentService = {
        'request_id': 10,
        'service_name': 'Milkman',
        'subservice_name': 'Fresh Milk',
        'provider_name': 'Tariq Milk',
        'status': 'Accepted',
        'repeat_type': 'Weekly',
        'price_unit': 'liter',
        'service_price': 200,
        'address': 'House 12, Model Town, Lahore',
        'delivery_days': ['Monday'],
        'schedule': [
          {
            'day': 'Monday',
            'quantity': 2,
            'shifts': [
              {'shift': 'Evening', 'from_time': '17:00', 'to_time': '19:00'},
            ],
          }
        ],
        'extra_requests': [
          {
            'request_id': 20,
            'status': 'Accepted',
            'selected_dates': [
              {'date': '2026-12-21', 'status': 'Accepted', 'quantity': 3},
            ],
          },
          {
            'request_id': 21,
            'status': 'Pending',
            'selected_dates': [
              {'date': '2026-12-21', 'status': 'Pending', 'quantity': 4},
            ],
          },
          {
            'request_id': 22,
            'status': 'Rejected',
            'selected_dates': [
              {'date': '2026-12-21', 'status': 'Rejected', 'quantity': 5},
            ],
          },
        ],
      };

      final occs = ServiceScheduleHelper.getTodayOccurrences(
        [parentService],
        DateTime(2026, 12, 21, 8, 0), // Monday
      );

      // ONE card, NOT two unrelated cards!
      expect(occs.length, 1);
      final occ = occs.first;
      expect(occ['is_extra'], isFalse);
      expect(occ['shift'], 'Evening');
      expect(occ['time_window'], '17:00 - 19:00');
      expect(occ['address'], 'House 12, Model Town, Lahore');

      // Only the Accepted extra (request_id 20) is attached; Pending/Rejected excluded
      final extras = (occ['extra_items'] as List).cast<Map<String, dynamic>>();
      expect(extras.length, 1);
      expect(extras.first['request_id'], 20);
      expect(extras.first['quantity'], '3 liter');
    });

    test('Accepted Extra on a non-regular day inherits parent address, shift, and actual status', () {
      final parentService = {
        'request_id': 10,
        'service_name': 'Milkman',
        'subservice_name': 'Fresh Milk',
        'provider_name': 'Tariq Milk',
        'status': 'Accepted',
        'repeat_type': 'Weekly',
        'price_unit': 'liter',
        'address': 'House 12, Model Town, Lahore',
        'delivery_days': ['Monday'],
        'schedule': [
          {
            'day': 'Monday',
            'quantity': 2,
            'shifts': [
              {'shift': 'Evening', 'from_time': '17:00', 'to_time': '19:00'},
            ],
          }
        ],
        'extra_requests': [
          {
            'request_id': 25,
            'status': 'Accepted',
            'selected_dates': [
              {'date': '2026-12-22', 'status': 'Accepted', 'quantity': 1},
            ],
          },
        ],
      };

      final occs = ServiceScheduleHelper.getTodayOccurrences(
        [parentService],
        DateTime(2026, 12, 22, 8, 0), // Tuesday (not a regular Monday)
      );
      expect(occs.length, 1);
      final occ = occs.first;
      expect(occ['is_extra'], isTrue);
      expect(occ['request_id'], 25);
      expect(occ['parent_request_id'], 10);
      expect(occ['address'], 'House 12, Model Town, Lahore');
      expect(occ['shift'], 'Evening');
    });

    test('Backend extra request inherits provider/subservice from parent_request_id and validates ownership', () async {
      final Database db = LocalDatabaseManager.instance.openInMemory();
      addTearDown(db.close);
      final router = LocalBackendRouter.instance;

      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(10, 'P1', 'p1@e.local', 'pass', 'PROVIDER'),"
        "(20, 'R1', 'r1@e.local', 'pass', 'RESIDENT'),"
        "(21, 'R2', 'r2@e.local', 'pass', 'RESIDENT');",
      );
      final subId = db.select('SELECT Id FROM SubService LIMIT 1;').first['Id'] as int;
      final offeringId = db
          .select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (10, ?, 10, 200, 1) RETURNING provider_id;",
            [subId],
          )
          .first['provider_id'] as int;

      final parentId = db
          .select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, selected_days) "
            "VALUES (20, ?, ?, 'Accepted', ?) RETURNING request_id;",
            [
              offeringId,
              subId,
              '{"days":[{"day":"Monday","shift":"Evening","from_time":"17:00","to_time":"19:00","quantity":2}]}',
            ],
          )
          .first['request_id'] as int;

      // Another resident cannot attach an extra request to R1's parent subscription
      final wrongOwner = await router.dispatchWithDb(
        db,
        'POST',
        '/api/resident/requests',
        body: {
          'resident_id': 21,
          'parent_request_id': parentId,
          'request_kind': 'Extra',
          'selected_dates': [
            {'date': '2026-12-21', 'quantity': 3},
          ],
        },
      );
      expect(wrongOwner.statusCode, 403);

      // R1 creates Extra using ONLY parent_request_id, date, and quantity
      final ok = await router.dispatchWithDb(
        db,
        'POST',
        '/api/resident/requests',
        body: {
          'resident_id': 20,
          'parent_request_id': parentId,
          'request_kind': 'Extra',
          'selected_dates': [
            {'date': '2026-12-21', 'quantity': 3},
          ],
        },
      );
      expect(ok.statusCode, 201);
      final extraRow = db.select(
        'SELECT provider_id, sub_service_id, status FROM ServiceRequests WHERE request_id = ?;',
        [ok.body['request_id']],
      ).first;
      expect(extraRow['provider_id'], offeringId);
      expect(extraRow['sub_service_id'], subId);
      expect(extraRow['status'], 'Pending');
    });

    test('Provider visits resolve accepted Extra to parent selected window (07:00-08:00) instead of broader shift (05:00-11:00)', () async {
      final Database db = LocalDatabaseManager.instance.openInMemory();
      addTearDown(db.close);
      final router = LocalBackendRouter.instance;

      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(10, 'P1', 'p1@tw.local', 'pass', 'PROVIDER'),"
        "(20, 'R1', 'r1@tw.local', 'pass', 'RESIDENT');",
      );
      final subId = db.select('SELECT Id FROM SubService LIMIT 1;').first['Id'] as int;
      final offeringId = db
          .select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (10, ?, 10, 200, 1) RETURNING provider_id;",
            [subId],
          )
          .first['provider_id'] as int;
      db.execute(
        "INSERT INTO ProviderShift (provider_id, title, from_time, to_time) VALUES (10, 'Morning', '05:00', '11:00');",
      );
      final shiftId = db.select('SELECT shift_id FROM ProviderShift LIMIT 1;').first['shift_id'] as int;
      db.execute(
        "INSERT INTO ServiceProviderDetail (provider_id, day_title, shift_id) VALUES (?, 'Monday', ?);",
        [offeringId, shiftId],
      );

      // Parent Regular has resident's selected delivery window 07:00-08:00
      final parentId = db
          .select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, from_time, to_time, selected_days) "
            "VALUES (20, ?, ?, 'Accepted', '07:00', '08:00', ?) RETURNING request_id;",
            [
              offeringId,
              subId,
              '{"days":[{"day":"Monday","quantity":2,"shifts":[{"title":"Morning","from_time":"05:00","to_time":"11:00"}]}],"availability_start_time":"07:00","availability_end_time":"08:00"}',
            ],
          )
          .first['request_id'] as int;

      // Historical Extra row stored broader shift 05:00-11:00 and NULL availability window
      final extraId = db
          .select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, selected_days) "
            "VALUES (20, ?, ?, 'Accepted', ?) RETURNING request_id;",
            [
              offeringId,
              subId,
              '{"request_kind":"Extra","parent_request_id":$parentId,"selected_dates":[{"date":"2026-12-21","status":"Accepted","quantity":3,"shifts":[{"title":"Morning","from_time":"05:00","to_time":"11:00"}]}]}',
            ],
          )
          .first['request_id'] as int;

      final visitsRes = await router.dispatchWithDb(
        db,
        'GET',
        '/api/visits/provider/10',
        queryParameters: {'date': '2026-12-21'},
      );
      expect(visitsRes.statusCode, 200);
      final visits = (visitsRes.body['visits'] as List).cast<Map>();
      final regVisit = visits.firstWhere((v) => v['request_id'] == parentId);
      final extVisit = visits.firstWhere((v) => v['request_id'] == extraId);

      // Both follow the resident's selected 07:00-08:00 window (NOT 05:00-11:00!)
      expect(regVisit['time'], '07:00');
      expect(regVisit['to_time'], '08:00');
      expect(extVisit['time'], '07:00');
      expect(extVisit['to_time'], '08:00');

      // New Extra created via API also inherits parent's 07:00-08:00 window
      final newExtraRes = await router.dispatchWithDb(
        db,
        'POST',
        '/api/resident/requests',
        body: {
          'resident_id': 20,
          'parent_request_id': parentId,
          'request_kind': 'Extra',
          'selected_dates': [
            {'date': '2026-12-28', 'quantity': 2},
          ],
        },
      );
      expect(newExtraRes.statusCode, 201);
      final savedJson = db
          .select('SELECT selected_days FROM ServiceRequests WHERE request_id = ?;', [newExtraRes.body['request_id']])
          .first['selected_days']
          .toString();
      expect(savedJson, contains('"availability_start_time":"07:00"'));
      expect(savedJson, contains('"availability_end_time":"08:00"'));
    });

    testWidgets('ResidentDashboard renders Regular and Extra together in one card', (tester) async {
      AppClockService.instance.setSimulatedNowForTest(
        DateTime(2026, 12, 21, 10, 0),
        version: 20,
      );
      final prevUser = currentUser;
      currentUser = UserModel(
        userId: 20,
        userName: 'R1',
        userEmail: 'r1@e.local',
        userPassword: '',
        gender: 'Female',
        contactNo: '0300',
        role: 'RESIDENT',
      );
      addTearDown(() => currentUser = prevUser);

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentDashboard(
            apiGet: (endpoint, {queryParameters}) async {
              if (endpoint.contains('/resident/services')) {
                return {
                  'success': true,
                  'services': [
                    {
                      'request_id': 10,
                      'service_name': 'Milkman',
                      'subservice_name': 'Fresh Milk',
                      'provider_name': 'Tariq Milk',
                      'status': 'Accepted',
                      'repeat_type': 'Weekly',
                      'price_unit': 'liter',
                      'quantity': 2,
                      'address': 'House 12, Model Town, Lahore',
                      'delivery_days': ['Monday'],
                      'schedule': [
                        {
                          'day': 'Monday',
                          'quantity': 2,
                          'shifts': [
                            {
                              'shift': 'Morning',
                              'from_time': '06:00',
                              'to_time': '09:00',
                            }
                          ],
                        }
                      ],
                      'extra_requests': [
                        {
                          'request_id': 20,
                          'status': 'Accepted',
                          'selected_dates': [
                            {'date': '2026-12-21', 'status': 'Accepted', 'quantity': 3},
                          ],
                        }
                      ],
                    }
                  ],
                };
              }
              return {'success': true, 'notifications': [], 'attendances': []};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Service name and provider appear once (no repetition in summary box)
      expect(find.text('Fresh Milk'), findsOneWidget);
      expect(find.text('Provider: Tariq Milk'), findsOneWidget);
      // Regular and Extra quantities shown once with clear labels
      expect(find.text('Regular:'), findsOneWidget);
      expect(find.text('2 liter'), findsOneWidget);
      expect(find.text('Extra:'), findsOneWidget);
      expect(find.text('3 liter'), findsOneWidget);
      // Delivery time and address shown
      expect(find.text('06:00 - 09:00'), findsOneWidget);
      expect(find.textContaining('House 12, Model Town, Lahore'), findsOneWidget);
      // Count badge uses clear label
      expect(find.text('1 Delivery'), findsOneWidget);
      expect(find.text('1 Scheduled'), findsNothing);
    });

    testWidgets('Grouped card handles narrow screen (320px), long address expand, and In Progress status cleanly', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      AppClockService.instance.setSimulatedNowForTest(
        DateTime(2026, 12, 21, 10, 0),
        version: 21,
      );
      final prevUser = currentUser;
      currentUser = UserModel(
        userId: 20,
        userName: 'R1',
        userEmail: 'r1@e.local',
        userPassword: '',
        gender: 'Female',
        contactNo: '0300',
        role: 'RESIDENT',
      );
      addTearDown(() => currentUser = prevUser);

      const longAddress =
          'House 45-B, Street 9, Satellite Town Block F, Near Central Park, Rawalpindi, Punjab';

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentDashboard(
            apiGet: (endpoint, {queryParameters}) async {
              if (endpoint.contains('/resident/services')) {
                return {
                  'success': true,
                  'services': [
                    {
                      'request_id': 10,
                      'service_name': 'Milkman',
                      'subservice_name': 'Fresh Cow Milk',
                      'provider_name': 'Tariq Dairy Services',
                      'status': 'Accepted',
                      'today_visit_status': 'In Progress',
                      'repeat_type': 'Weekly',
                      'price_unit': 'liter',
                      'quantity': 2,
                      'address': longAddress,
                      'delivery_days': ['Monday'],
                      'schedule': [
                        {
                          'day': 'Monday',
                          'quantity': 2,
                          'shifts': [
                            {
                              'shift': 'Morning',
                              'from_time': '07:00',
                              'to_time': '08:00',
                            }
                          ],
                        }
                      ],
                      'extra_requests': [
                        {
                          'request_id': 20,
                          'status': 'Accepted',
                          'selected_dates': [
                            {
                              'date': '2026-12-21',
                              'status': 'Accepted',
                              'delivery_status': 'In Progress',
                              'quantity': 3,
                            },
                          ],
                        }
                      ],
                    }
                  ],
                };
              }
              return {'success': true, 'notifications': [], 'attendances': []};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // No overflow or runtime exception on narrow 320px screen
      expect(tester.takeException(), isNull);

      // Header says "1 Delivery" (not misleading "1 Scheduled") while status stays "In Progress"
      expect(find.text('1 Delivery'), findsOneWidget);
      expect(find.text('1 Scheduled'), findsNothing);
      expect(find.text('In Progress'), findsWidgets);

      // Service name and provider appear once
      expect(find.text('Fresh Cow Milk'), findsOneWidget);
      expect(find.text('Provider: Tariq Dairy Services'), findsOneWidget);

      // Parent delivery time shown
      expect(find.text('07:00 - 08:00'), findsOneWidget);

      // Long address starts collapsed (maxLines: 1)
      final collapsedAddr = tester.widget<Text>(find.text(longAddress));
      expect(collapsedAddr.maxLines, 1);

      // Tap address row to expand and show full address
      await tester.tap(find.text(longAddress));
      await tester.pumpAndSettle();

      final expandedAddr = tester.widget<Text>(find.text(longAddress));
      expect(expandedAddr.maxLines, isNull);
      expect(tester.takeException(), isNull);
    });
  });
}
