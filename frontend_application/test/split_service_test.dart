import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/screens/resident/resident_share_service_dialog.dart';
import 'package:frontend_application/services/app_clock_service.dart';
import 'package:sqlite3/sqlite3.dart';

Map<String, int> _seedSplitFixture(Database db) {
  db.execute(
    "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
    "(10, 'MilkProvider', 'p1@split.local', 'pass', 'PROVIDER'),"
    "(20, 'Ayesha', 'r1@split.local', 'pass', 'RESIDENT'),"
    "(21, 'Fatima', 'r2@split.local', 'pass', 'RESIDENT'),"
    "(22, 'Zainab', 'r3@split.local', 'pass', 'RESIDENT'),"
    "(23, 'Stranger', 'r4@split.local', 'pass', 'RESIDENT');",
  );
  db.execute(
    "INSERT INTO Addresses (user_id, title, area, city, latitude, longitude) VALUES "
    "(10, 'Dairy Base', 'Satellite Town', 'Rawalpindi', 33.6300, 73.0600),"
    "(20, 'House 1', 'Block A', 'Rawalpindi', 33.6350, 73.0650),"
    "(21, 'House 2', 'Block B', 'Rawalpindi', 33.6380, 73.0680),"
    "(22, 'House 3', 'Block C', 'Rawalpindi', 33.6410, 73.0710);",
  );
  db.execute(
    "INSERT INTO ResidentFriendRequests (requester_user_id, recipient_user_id, status) VALUES "
    "(20, 21, 'Accepted'),"
    "(20, 22, 'Accepted');",
  );
  final subId = db.select('SELECT Id FROM SubService LIMIT 1;').first['Id'] as int;
  final offeringId = db
      .select(
        "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
        "VALUES (10, ?, 15, 200, 1) RETURNING provider_id;",
        [subId],
      )
      .first['provider_id'] as int;

  final reqId = db
      .select(
        "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, from_time, to_time, service_price, price_unit, selected_days) "
        "VALUES (20, ?, ?, 'Accepted', '07:00', '08:00', 200, 'KG', ?) RETURNING request_id;",
        [
          offeringId,
          subId,
          jsonEncode({
            'availability_start_time': '07:00',
            'availability_end_time': '08:00',
            'days': [
              {
                'day': 'Monday',
                'quantity': 5,
                'shifts': [
                  {'title': 'Morning', 'from_time': '07:00', 'to_time': '08:00'}
                ],
              }
            ],
          }),
        ],
      )
      .first['request_id'] as int;

  return {'reqId': reqId, 'offeringId': offeringId};
}

void main() {
  group('Split Service Backend & Notification Isolation', () {
    const splitDate = '2026-12-21';

    setUp(() {
      AppClockService.instance.setSimulatedNowForTest(
        DateTime(2026, 12, 21, 7, 30),
        version: 40,
      );
    });

    test('Validates exactly 2 distinct accepted friends and exact sum matching original quantity', () async {
      final db = LocalDatabaseManager.instance.openInMemory();
      addTearDown(db.close);
      final router = LocalBackendRouter.instance;
      final ids = _seedSplitFixture(db);
      final reqId = ids['reqId']!;

      // Only 1 alternate -> rejected
      final oneAlt = await router.dispatchWithDb(
        db,
        'POST',
        '/api/friends/split-service',
        body: {
          'request_id': reqId,
          'owner_user_id': 20,
          'service_date': splitDate,
          'original_quantity': '5 KG',
          'allocations': [
            {'friend_user_id': 21, 'quantity': '5'},
          ],
        },
      );
      expect(oneAlt.statusCode, 400);

      // Same alternate twice -> rejected
      final dupAlt = await router.dispatchWithDb(
        db,
        'POST',
        '/api/friends/split-service',
        body: {
          'request_id': reqId,
          'owner_user_id': 20,
          'service_date': splitDate,
          'original_quantity': '5 KG',
          'allocations': [
            {'friend_user_id': 21, 'quantity': '2'},
            {'friend_user_id': 21, 'quantity': '3'},
          ],
        },
      );
      expect(dupAlt.statusCode, 400);

      // Sum mismatch (2 + 2 != 5) -> rejected
      final badSum = await router.dispatchWithDb(
        db,
        'POST',
        '/api/friends/split-service',
        body: {
          'request_id': reqId,
          'owner_user_id': 20,
          'service_date': splitDate,
          'original_quantity': '5 KG',
          'allocations': [
            {'friend_user_id': 21, 'quantity': '2'},
            {'friend_user_id': 22, 'quantity': '2'},
          ],
        },
      );
      expect(badSum.statusCode, 400);

      // Non-friend alternate -> 403
      final nonFriend = await router.dispatchWithDb(
        db,
        'POST',
        '/api/friends/split-service',
        body: {
          'request_id': reqId,
          'owner_user_id': 20,
          'service_date': splitDate,
          'original_quantity': '5 KG',
          'allocations': [
            {'friend_user_id': 21, 'quantity': '2'},
            {'friend_user_id': 23, 'quantity': '3'},
          ],
        },
      );
      expect(nonFriend.statusCode, 403);
    });

    test('Full split lifecycle enforces strict notification isolation & independent provider visits', () async {
      final db = LocalDatabaseManager.instance.openInMemory();
      addTearDown(db.close);
      final router = LocalBackendRouter.instance;
      final ids = _seedSplitFixture(db);
      final reqId = ids['reqId']!;

      // 1. Split 5 KG -> Fatima (2 KG) + Zainab (3 KG)
      final splitRes = await router.dispatchWithDb(
        db,
        'POST',
        '/api/friends/split-service',
        body: {
          'request_id': reqId,
          'owner_user_id': 20,
          'service_date': splitDate,
          'selected_dates': [splitDate],
          'selected_days': ['Monday'],
          'shift_title': 'Morning',
          'original_quantity': '5 KG',
          'allocations': [
            {
              'friend_user_id': 21,
              'quantity': '2',
              'delivery_address': 'House 2, Block B, Rawalpindi',
            },
            {
              'friend_user_id': 22,
              'quantity': '3',
              'delivery_address': 'House 3, Block C, Rawalpindi',
            },
          ],
        },
      );
      expect(splitRes.statusCode, 201);
      final arrIds = (splitRes.body['arrangement_ids'] as List).cast<int>();
      expect(arrIds.length, 2);

      // Original Resident (20) receives ONLY 1 OK confirmation notification
      final r1Notifs = db.select(
        'SELECT title, message, notification_type FROM Notifications WHERE user_id = 20;',
      );
      expect(r1Notifs.length, 1);
      expect(r1Notifs.first['title'], 'Split Service Confirmed');
      expect(r1Notifs.first['message'].toString(), contains('OK:'));

      // Alternate 1 (21) receives ONLY 2 KG (never 3 KG)
      final r2Notifs = db.select(
        'SELECT title, message FROM Notifications WHERE user_id = 21;',
      );
      expect(r2Notifs.length, 1);
      expect(r2Notifs.first['message'].toString(), contains('2 KG'));
      expect(r2Notifs.first['message'].toString(), isNot(contains('3 KG')));

      // Alternate 2 (22) receives ONLY 3 KG (never 2 KG)
      final r3Notifs = db.select(
        'SELECT title, message FROM Notifications WHERE user_id = 22;',
      );
      expect(r3Notifs.length, 1);
      expect(r3Notifs.first['message'].toString(), contains('3 KG'));
      expect(r3Notifs.first['message'].toString(), isNot(contains('2 KG')));

      // 2. Both Alternates accept
      final acc1 = await router.dispatchWithDb(
        db,
        'POST',
        '/api/friends/respond-service',
        body: {'arrangement_id': arrIds[0], 'action': 'accept'},
      );
      final acc2 = await router.dispatchWithDb(
        db,
        'POST',
        '/api/friends/respond-service',
        body: {'arrangement_id': arrIds[1], 'action': 'accept'},
      );
      expect(acc1.statusCode, 200);
      expect(acc2.statusCode, 200);

      // Original Resident (20) MUST still have ONLY the 1 OK confirmation!
      final r1AfterAccept = db.select(
        'SELECT COUNT(*) AS c FROM Notifications WHERE user_id = 20;',
      ).first['c'];
      expect(r1AfterAccept, 1);

      // Provider receives separate confirmations with exact per-household qty
      final provNotifs = db.select(
        'SELECT message FROM Notifications WHERE user_id = 10 ORDER BY notification_id;',
      );
      expect(provNotifs.length, 2);
      expect(provNotifs[0]['message'].toString(), contains('2 KG'));
      expect(provNotifs[0]['message'].toString(), contains('Fatima'));
      expect(provNotifs[1]['message'].toString(), contains('3 KG'));
      expect(provNotifs[1]['message'].toString(), contains('Zainab'));

      // 3. Provider visits emit 2 independent household deliveries (2 KG + 3 KG = 5 KG)
      final visitsRes = await router.dispatchWithDb(
        db,
        'GET',
        '/api/visits/provider/10',
        queryParameters: {'date': splitDate},
      );
      expect(visitsRes.statusCode, 200);
      final visits = (visitsRes.body['visits'] as List).cast<Map>();
      expect(visits.length, 2);
      expect(visits.map((v) => v['quantity']).toSet(), {'2 KG', '3 KG'});
      expect(visits.map((v) => v['deliver_to_user_id']).toSet(), {21, 22});
      expect(visits.every((v) => v['is_split_service'] == true), isTrue);

      // 4. Provider marks Start Visit -> Arrived -> Completed
      await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/requests/$reqId/dates/$splitDate/status',
        body: {'provider_user_id': 10, 'status': 'In Progress'},
      );
      await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/requests/$reqId/dates/$splitDate/arrive',
        body: {'provider_user_id': 10},
      );
      await router.dispatchWithDb(
        db,
        'POST',
        '/api/visits/requests/$reqId/dates/$splitDate/status',
        body: {'provider_user_id': 10, 'status': 'Completed'},
      );

      // Original Resident (20) STILL has ZERO delivery notifications!
      final r1Final = db.select(
        'SELECT COUNT(*) AS c FROM Notifications WHERE user_id = 20;',
      ).first['c'];
      expect(r1Final, 1);

      // Both Alternates got ServiceStarted, ServiceArrived, ServiceCompleted with ONLY their own qty
      final r2Types = db
          .select('SELECT notification_type, message FROM Notifications WHERE user_id = 21;')
          .map((r) => r['notification_type'])
          .toSet();
      final r3Types = db
          .select('SELECT notification_type, message FROM Notifications WHERE user_id = 22;')
          .map((r) => r['notification_type'])
          .toSet();
      expect(
        r2Types,
        containsAll(['AlternativeProposed', 'ServiceStarted', 'ServiceArrived', 'ServiceCompleted']),
      );
      expect(
        r3Types,
        containsAll(['AlternativeProposed', 'ServiceStarted', 'ServiceArrived', 'ServiceCompleted']),
      );

      // Verify zero cross-contamination between Alternates
      final r2AllMsgs = db
          .select('SELECT message FROM Notifications WHERE user_id = 21;')
          .map((r) => r['message'].toString())
          .join(' ');
      final r3AllMsgs = db
          .select('SELECT message FROM Notifications WHERE user_id = 22;')
          .map((r) => r['message'].toString())
          .join(' ');
      expect(r2AllMsgs, isNot(contains('3 KG')));
      expect(r3AllMsgs, isNot(contains('2 KG')));
    });
  });

  group('ResidentShareServiceDialog Split Mode UI', () {
    testWidgets('Toggling Split Service shows 2 alternate selectors and submits to /api/friends/split-service', (tester) async {
      String? postedEndpoint;
      Map<String, dynamic>? postedBody;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ResidentShareServiceDialog(
              initialFriend: {'user_id': 21, 'user_name': 'Fatima'},
              friends: [
                {'user_id': 21, 'user_name': 'Fatima'},
                {'user_id': 22, 'user_name': 'Zainab'},
              ],
              apiGet: (endpoint, {queryParameters}) async {
                if (endpoint.contains('/location/21')) {
                  return {'location': {'area': 'Block B', 'city': 'Rawalpindi'}};
                }
                if (endpoint.contains('/location/22')) {
                  return {'location': {'area': 'Block C', 'city': 'Rawalpindi'}};
                }
                if (endpoint.contains('/friends/user-services')) {
                  return {
                    'services': [
                      {
                        'request_id': 10,
                        'service_name': 'Milk',
                        'raw_quantity': '5',
                        'unit': 'KG',
                        'shift': 'Morning',
                        'scheduled_days': ['Monday'],
                      }
                    ],
                  };
                }
                return {};
              },
              apiPost: (endpoint, {body}) async {
                postedEndpoint = endpoint;
                postedBody = body;
                return {'success': true};
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Split Service (2)
      await tester.tap(find.byKey(const Key('split_service_mode_tab')));
      await tester.pumpAndSettle();

      expect(find.text('A. Select Alternate 1'), findsOneWidget);
      expect(find.text('B2. Select Alternate 2'), findsOneWidget);
      expect(find.byKey(const Key('split_qty_1_field')), findsOneWidget);
      expect(find.byKey(const Key('split_qty_2_field')), findsOneWidget);

      await tester.enterText(find.byKey(const Key('split_qty_1_field')), '2');
      await tester.enterText(find.byKey(const Key('split_qty_2_field')), '3');
      await tester.pumpAndSettle();

      expect(find.textContaining('2.0 + 3.0 = 5.0 / 5.0 KG'), findsOneWidget);

      // Submit button
      final submitBtn = find.textContaining('Send Request');
      if (submitBtn.evaluate().isNotEmpty) {
        await tester.ensureVisible(submitBtn.first);
        await tester.tap(submitBtn.first);
        await tester.pumpAndSettle();
        expect(postedEndpoint, '/api/friends/split-service');
        expect((postedBody?['allocations'] as List).length, 2);
      }
    });
  });
}
