import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/models/provider_visit_model.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_notifications.dart';
import 'package:frontend_application/screens/provider/provider_visit_card.dart';
import 'package:frontend_application/services/global.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('Out-of-Station -> Share Delivery -> Provider Notification & Schedule', () {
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
        "(3, 'Hina Neighbour', 'r2@test.local', 'pass', 'RESIDENT'),"
        "(4, 'Unrelated Resident', 'r3@test.local', 'pass', 'RESIDENT'),"
        "(5, 'Unrelated Provider', 'p2@test.local', 'pass', 'PROVIDER');",
      );
      db.execute(
        "INSERT INTO ServiceProviders (provider_id, user_id, subservice_id, service_radius_km, unit_price, is_active) VALUES "
        "(11, 1, 1, 15, 220, 1),"
        "(12, 5, 1, 10, 200, 1);",
      );
      db.execute(
        "INSERT INTO Addresses (address_id, user_id, title, area, city, latitude, longitude) VALUES "
        "(1, 1, 'Shop 1', 'Commercial Market', 'Rawalpindi', 33.6300, 73.0800),"
        "(2, 2, 'House 10-A', 'Satellite Town', 'Rawalpindi', 33.6200, 73.0700),"
        "(3, 3, 'Flat 4-C', 'Chaklala Scheme 3', 'Rawalpindi', 33.5950, 73.0950),"
        "(4, 4, 'House 99', 'Bahria Town', 'Rawalpindi', 33.5500, 73.1200);",
      );
      db.execute(
        "INSERT INTO ResidentFriendRequests (requester_user_id, recipient_user_id, status) VALUES "
        "(2, 3, 'Accepted');",
      );
      // Nadia (R1) has an active regular daily Milk subscription with Tariq (P1)
      db.execute(
        "INSERT INTO ServiceRequests (request_id, resident_id, provider_id, sub_service_id, status, start_date, selected_days, from_time, to_time, service_price, price_unit, created_at) VALUES "
        "(10, 2, 11, 1, 'Accepted', '2026-12-01', ?, '06:00', '08:00', 220, 'liter', '2026-12-01T08:00:00Z');",
        [
          jsonEncode({
            'days': [
              {
                'day_title': 'Monday',
                'quantity': '2',
                'shifts': [
                  {'title': 'Morning'}
                ],
              },
              {
                'day_title': 'Tuesday',
                'quantity': '2',
                'shifts': [
                  {'title': 'Morning'}
                ],
              },
              {
                'day_title': 'Wednesday',
                'quantity': '2',
                'shifts': [
                  {'title': 'Morning'}
                ],
              },
              {
                'day_title': 'Thursday',
                'quantity': '2',
                'shifts': [
                  {'title': 'Morning'}
                ],
              },
            ],
            'availability_start_time': '06:00',
            'availability_end_time': '08:00',
            'quantity': '2',
          }),
        ],
      );
    });

    tearDown(() {
      LocalDatabaseManager.instance.close();
    });

    test('Full flow: Out-of-station -> share 21 & 23 Dec -> pending/declined ignored -> R2 accepts -> P1 notified & delivers to R2 on 21 & 23 Dec only', () async {
      // 1. R1 marks Out of Station for 2026-12-20 to 2026-12-24
      final pauseRes = await callApi(
        'POST',
        '/api/temporary-pause/resident',
        headers: {'x-user-id': '2'},
        body: {
          'user_id': 2,
          'request_id': 10,
          'from_date': '2026-12-20',
          'to_date': '2026-12-24',
          'reason': 'Out of city',
        },
      );
      expect(pauseRes['status'], 201);

      // P1 receives "Resident Out of Station" notification
      final p1NotifsAfterPause = await callApi('GET', '/api/notifications/1');
      final pauseNotif = (p1NotifsAfterPause['body']['notifications'] as List).first as Map;
      expect(pauseNotif['title'], 'Resident Out of Station');
      expect(
        pauseNotif['message'],
        'Nadia Resident will be out of station from 2026-12-20 to 2026-12-24.',
      );

      // 2. R1 shares 2026-12-21 and 2026-12-23 with R2 (Hina)
      final shareRes = await callApi('POST', '/api/friends/share-service', body: {
        'service_request_id': 10,
        'owner_user_id': 2,
        'friend_user_id': 3,
        'service_date': '2026-12-21',
        'selected_dates': ['2026-12-21', '2026-12-23'],
        'selected_days': ['Monday', 'Wednesday'],
        'shift_title': 'Morning',
        'quantity': '1',
        'delivery_address': 'Flat 4-C, Chaklala Scheme 3, Rawalpindi',
        'instructions': 'Ring flat 4-C bell',
      });
      expect(shareRes['status'], 201);
      final arrId = shareRes['body']['arrangement_id'] as int;

      // R2 receives Delivery Sharing Request
      final r2Notifs = await callApi('GET', '/api/notifications/3');
      final r2ReqNotif = (r2Notifs['body']['notifications'] as List).first as Map;
      expect(r2ReqNotif['title'], 'Delivery Sharing Request');
      expect(
        r2ReqNotif['message'],
        'Nadia Resident wants you to receive their Milk delivery on 21 and 23 Dec 2026.',
      );

      // While PENDING, P1 must NOT see a shared delivery on 2026-12-21 and must NOT have Shared Delivery Confirmed notification
      final p1VisitsPending = await callApi(
        'GET',
        '/api/visits/provider/1',
        query: {'date': '2026-12-21'},
      );
      expect((p1VisitsPending['body']['visits'] as List).length, 0);
      final p1NotifsPending = await callApi('GET', '/api/notifications/1');
      expect(
        (p1NotifsPending['body']['notifications'] as List)
            .any((n) => n['title'] == 'Shared Delivery Confirmed'),
        isFalse,
      );

      // 3. R2 accepts the sharing request
      final acceptRes = await callApi('POST', '/api/friends/respond-service', body: {
        'arrangement_id': arrId,
        'action': 'accept',
      });
      expect(acceptRes['status'], 200);

      // P1 gets unread "Shared Delivery Confirmed" notification with R2's address & coords
      final p1NotifsConfirmed = await callApi('GET', '/api/notifications/1');
      final confNotif = (p1NotifsConfirmed['body']['notifications'] as List).first as Map;
      expect(confNotif['title'], 'Shared Delivery Confirmed');
      expect(
        confNotif['message'],
        'Nadia Resident has shared their Milk delivery with Hina Neighbour for 21 and 23 Dec 2026.',
      );
      expect(confNotif['is_read'], isFalse);
      expect(confNotif['sharing_original_resident_name'], 'Nadia Resident');
      expect(confNotif['sharing_receiving_resident_name'], 'Hina Neighbour');
      expect(confNotif['sharing_formatted_dates'], '21 and 23 Dec 2026');
      expect(
        confNotif['sharing_delivery_address'],
        'Flat 4-C, Chaklala Scheme 3, Rawalpindi',
      );
      expect(confNotif['resident_coordinates']['latitude'], 33.5950);
      expect(confNotif['quantity'], '1');

      // 4. P1 schedule on 2026-12-21 and 2026-12-23 shows ONE card delivering to R2 with R2's coordinates
      for (final d in ['2026-12-21', '2026-12-23']) {
        final vRes = await callApi(
          'GET',
          '/api/visits/provider/1',
          query: {'date': d},
        );
        final visits = (vRes['body']['visits'] as List).cast<Map>();
        expect(visits.length, 1);
        final v = visits.first;
        expect(v['is_shared_delivery'], isTrue);
        expect(v['original_resident_name'], 'Nadia Resident');
        expect(v['deliver_to_name'], 'Hina Neighbour');
        expect(v['deliver_to_user_id'], 3);
        expect(v['resident_lat'], 33.5950);
        expect(v['resident_lon'], 73.0950);
        expect(v['destination_address'], 'Flat 4-C, Chaklala Scheme 3, Rawalpindi');
        expect(v['quantity'], '1');
        expect(v['shared_note'], 'Ring flat 4-C bell');
      }

      // 5. Unselected paused date (2026-12-22) stays paused (0 visits for P1)
      final vPaused = await callApi(
        'GET',
        '/api/visits/provider/1',
        query: {'date': '2026-12-22'},
      );
      expect((vPaused['body']['visits'] as List).length, 0);

      // 6. Next week same weekdays (2026-12-28, 2026-12-30) do NOT repeat sharing to R2
      final vNextWeek = await callApi(
        'GET',
        '/api/visits/provider/1',
        query: {'date': '2026-12-28'},
      );
      final nextWeekVisits = (vNextWeek['body']['visits'] as List).cast<Map>();
      expect(nextWeekVisits.length, 1);
      expect(nextWeekVisits.first['is_shared_delivery'], isFalse);
      expect(nextWeekVisits.first['resident_name'], 'Nadia Resident');
      expect(nextWeekVisits.first['resident_lat'], 33.6200);

      // 7. Cancelling R1's out-of-station pause keeps already-accepted 21 & 23 Dec deliveries for R2
      final pauseId = (pauseRes['body']['pause'] is Map)
          ? pauseRes['body']['pause']['pause_id']
          : (pauseRes['body']['pauses'] as List).first['pause_id'];
      final cancelRes = await callApi(
        'POST',
        '/api/temporary-pause/resident/$pauseId/resume',
        headers: {'x-user-id': '2'},
        body: {'user_id': 2},
      );
      expect(cancelRes['status'], 200);

      final vAfterCancel21 = await callApi(
        'GET',
        '/api/visits/provider/1',
        query: {'date': '2026-12-21'},
      );
      expect((vAfterCancel21['body']['visits'] as List).first['deliver_to_name'], 'Hina Neighbour');
      final vAfterCancel22 = await callApi(
        'GET',
        '/api/visits/provider/1',
        query: {'date': '2026-12-22'},
      );
      expect((vAfterCancel22['body']['visits'] as List).first['is_shared_delivery'], isFalse);
      expect((vAfterCancel22['body']['visits'] as List).first['resident_name'], 'Nadia Resident');

      // 8. Privacy: unrelated resident (4) and unrelated provider (5) see NO notifications or visits with R2's location
      final r3Notifs = await callApi('GET', '/api/notifications/4');
      expect((r3Notifs['body']['notifications'] as List), isEmpty);
      final p2Visits = await callApi(
        'GET',
        '/api/visits/provider/5',
        query: {'date': '2026-12-21'},
      );
      expect((p2Visits['body']['visits'] as List), isEmpty);
    });

    test('Declined sharing request does NOT notify P1 or appear as shared delivery', () async {
      final shareRes = await callApi('POST', '/api/friends/share-service', body: {
        'service_request_id': 10,
        'owner_user_id': 2,
        'friend_user_id': 3,
        'service_date': '2026-12-21',
        'selected_dates': ['2026-12-21'],
      });
      final arrId = shareRes['body']['arrangement_id'] as int;

      await callApi('POST', '/api/friends/respond-service', body: {
        'arrangement_id': arrId,
        'action': 'reject',
      });

      final p1Notifs = await callApi('GET', '/api/notifications/1');
      expect(
        (p1Notifs['body']['notifications'] as List)
            .any((n) => n['title'] == 'Shared Delivery Confirmed'),
        isFalse,
      );

      final vRes = await callApi(
        'GET',
        '/api/visits/provider/1',
        query: {'date': '2026-12-21'},
      );
      final v = (vRes['body']['visits'] as List).first as Map;
      expect(v['is_shared_delivery'], isFalse);
      expect(v['resident_name'], 'Nadia Resident');
    });

    test('Missing R2 address/coordinates never fall back to R1 private coordinates', () async {
      // Remove R2's saved address
      db.execute('DELETE FROM Addresses WHERE user_id = 3;');

      final shareRes = await callApi('POST', '/api/friends/share-service', body: {
        'service_request_id': 10,
        'owner_user_id': 2,
        'friend_user_id': 3,
        'service_date': '2026-12-21',
        'selected_dates': ['2026-12-21'],
      });
      final arrId = shareRes['body']['arrangement_id'] as int;
      await callApi('POST', '/api/friends/respond-service', body: {
        'arrangement_id': arrId,
        'action': 'accept',
      });

      final vRes = await callApi(
        'GET',
        '/api/visits/provider/1',
        query: {'date': '2026-12-21'},
      );
      final v = (vRes['body']['visits'] as List).first as Map;
      expect(v['is_shared_delivery'], isTrue);
      expect(v['deliver_to_name'], 'Hina Neighbour');
      expect(v['resident_lat'], isNull);
      expect(v['resident_lon'], isNull);
      expect(v['is_location_configured'], isFalse);
    });
  });

  group('Persistence across DB close and reopen', () {
    test('accepted shared delivery and P1 notification persist across DB reopen', () async {
      final tempDir = await Directory.systemTemp.createTemp('dv_oos_persist_');
      final dbPath = p.join(tempDir.path, 'test_persist.db');
      try {
        var db = LocalDatabaseManager.instance.openAtPath(dbPath);
        db.execute(
          "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
          "(1, 'Prov1', 'p@t.local', 'pass', 'PROVIDER'),"
          "(2, 'Res1', 'r1@t.local', 'pass', 'RESIDENT'),"
          "(3, 'Res2', 'r2@t.local', 'pass', 'RESIDENT');",
        );
        db.execute(
          "INSERT INTO ServiceProviders (provider_id, user_id, subservice_id, service_radius_km, unit_price, is_active) VALUES "
          "(11, 1, 1, 10, 200, 1);",
        );
        db.execute(
          "INSERT INTO Addresses (address_id, user_id, title, area, city, latitude, longitude) VALUES "
          "(2, 2, 'H1', 'A1', 'Rwp', 33.61, 73.05),"
          "(3, 3, 'H2', 'A2', 'Rwp', 33.62, 73.06);",
        );
        db.execute(
          "INSERT INTO ResidentFriendRequests (requester_user_id, recipient_user_id, status) VALUES (2, 3, 'Accepted');",
        );
        db.execute(
          "INSERT INTO ServiceRequests (request_id, resident_id, provider_id, sub_service_id, status, start_date, selected_days, created_at) VALUES "
          "(10, 2, 11, 1, 'Accepted', '2026-12-01', ?, '2026-12-01T08:00:00Z');",
          [jsonEncode({'days': [{'day_title': 'Monday'}]})],
        );

        final router = LocalBackendRouter.instance;
        final share = await router.dispatchWithDb(db, 'POST', '/api/friends/share-service', body: {
          'service_request_id': 10,
          'owner_user_id': 2,
          'friend_user_id': 3,
          'service_date': '2026-12-21',
          'selected_dates': ['2026-12-21'],
        });
        await router.dispatchWithDb(db, 'POST', '/api/friends/respond-service', body: {
          'arrangement_id': share.body['arrangement_id'],
          'action': 'accept',
        });

        LocalDatabaseManager.instance.close();

        db = LocalDatabaseManager.instance.openAtPath(dbPath);
        final p1Notifs = await router.dispatchWithDb(db, 'GET', '/api/notifications/1');
        expect((p1Notifs.body['notifications'] as List).first['title'], 'Shared Delivery Confirmed');
        final p1Visits = await router.dispatchWithDb(
          db,
          'GET',
          '/api/visits/provider/1',
          queryParameters: {'date': '2026-12-21'},
        );
        expect((p1Visits.body['visits'] as List).first['deliver_to_name'], 'Res2');
        LocalDatabaseManager.instance.close();
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('UI rendering for P1 Shared Delivery Card & Notification', () {
    tearDown(() => currentUser = null);

    testWidgets('ProviderVisitCard displays Original resident and Deliver to clearly', (tester) async {
      final visit = ProviderVisitModel.fromJson({
        'request_id': 10,
        'resident_id': 2,
        'resident_name': 'Nadia Resident',
        'original_resident_name': 'Nadia Resident',
        'is_shared_delivery': true,
        'deliver_to_user_id': 3,
        'deliver_to_name': 'Hina Neighbour',
        'shared_note': 'Ring flat 4-C bell',
        'service': 'Milk',
        'quantity': '1',
        'shift': 'Morning',
        'delivery_date': '2026-12-21',
        'time': '06:00',
        'to_time': '08:00',
        'status': 'Pending',
        'destination_address': 'Flat 4-C, Chaklala Scheme 3, Rawalpindi',
        'resident_lat': 33.5950,
        'resident_lon': 73.0950,
        'is_location_configured': true,
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProviderVisitCard(
              visit: visit,
              onTap: () {},
              onStartVisit: () {},
              onArrived: () {},
              onComplete: () {},
              onUnable: () {},
              onStop: () {},
              onResume: () {},
            ),
          ),
        ),
      );

      expect(find.text('Original resident: Nadia Resident'), findsOneWidget);
      expect(find.text('Deliver to: Hina Neighbour'), findsOneWidget);
      expect(find.text('Note: Ring flat 4-C bell'), findsOneWidget);
      expect(find.text('Start Visit'), findsOneWidget);
    });

    testWidgets('ProviderNotifications renders Shared Delivery Confirmed with View Delivery Details', (tester) async {
      currentUser = UserModel(
        userId: 1,
        userName: 'Tariq Provider',
        userEmail: 'p1@test.local',
        userPassword: '',
        role: 'PROVIDER',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderNotifications(
            apiGet: (endpoint, {queryParameters, headers}) async {
              return {
                'success': true,
                'notifications': [
                  {
                    'notification_id': 90,
                    'request_id': 10,
                    'type': 'alternative_assigned',
                    'notification_type': 'AlternativeAssigned',
                    'title': 'Shared Delivery Confirmed',
                    'message':
                        'Nadia Resident has shared their Milk delivery with Hina Neighbour for 21 and 23 Dec 2026.',
                    'sharing_kind': 'resident_sharing_confirmed',
                    'sharing_action': 'confirmed',
                    'sharing_original_resident_name': 'Nadia Resident',
                    'sharing_receiving_resident_name': 'Hina Neighbour',
                    'service_name': 'Milk',
                    'sharing_formatted_dates': '21 and 23 Dec 2026',
                    'sharing_delivery_address':
                        'Flat 4-C, Chaklala Scheme 3, Rawalpindi',
                    'sharing_time': 'Morning (06:00 - 08:00)',
                    'quantity': '1',
                    'notes': 'Ring flat 4-C bell',
                    'is_read': false,
                    'created_at': 'Dec 18, 2026, 4:00 PM',
                  },
                ],
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Shared Delivery Confirmed'), findsOneWidget);
      expect(find.text('Original Resident:'), findsOneWidget);
      expect(find.text('Deliver To:'), findsOneWidget);
      expect(find.text('21 and 23 Dec 2026'), findsOneWidget);
      expect(find.text('View Delivery Details'), findsOneWidget);
    });
  });

  group('Shared delivery attendance status interpretation', () {
    late Database db;
    final router = LocalBackendRouter.instance;

    setUp(() {
      db = LocalDatabaseManager.instance.openInMemory();
      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(1, 'Tariq Provider', 'p1@test.local', 'pass', 'PROVIDER'),"
        "(2, 'Nadia Resident', 'r1@test.local', 'pass', 'RESIDENT'),"
        "(3, 'Hina Neighbour', 'r2@test.local', 'pass', 'RESIDENT');",
      );
      db.execute(
        "INSERT INTO ServiceProviders (provider_id, user_id, subservice_id, service_radius_km, unit_price, is_active) VALUES (11, 1, 1, 15, 220, 1);",
      );
      db.execute(
        "INSERT INTO Addresses (address_id, user_id, title, area, city, latitude, longitude) VALUES "
        "(2, 2, 'H1', 'A1', 'Rwp', 33.62, 73.07),"
        "(3, 3, 'H2', 'A2', 'Rwp', 33.59, 73.09);",
      );
      db.execute(
        "INSERT INTO ResidentFriendRequests (requester_user_id, recipient_user_id, status) VALUES (2, 3, 'Accepted');",
      );
      db.execute(
        "INSERT INTO ServiceRequests (request_id, resident_id, provider_id, sub_service_id, status, start_date, selected_days, created_at) VALUES "
        "(10, 2, 11, 1, 'Accepted', '2026-12-01', ?, '2026-12-01T08:00:00Z');",
        [jsonEncode({'days': [{'day_title': 'Monday'}]})],
      );
    });

    tearDown(() => LocalDatabaseManager.instance.close());

    test('distinguishes non-completed attendance vs Awaiting Resident vs Confirmed vs Disputed', () async {
      final share = await router.dispatchWithDb(db, 'POST', '/api/friends/share-service', body: {
        'service_request_id': 10,
        'owner_user_id': 2,
        'friend_user_id': 3,
        'service_date': '2026-12-21',
        'selected_dates': ['2026-12-21'],
      });
      await router.dispatchWithDb(db, 'POST', '/api/friends/respond-service', body: {
        'arrangement_id': share.body['arrangement_id'],
        'action': 'accept',
      });

      // 1. Fresh accepted shared delivery is Pending (NOT Completed)
      final vFresh = await router.dispatchWithDb(
        db,
        'GET',
        '/api/visits/provider/1',
        queryParameters: {'date': '2026-12-21'},
      );
      expect((vFresh.body['visits'] as List).first['status'], 'Pending');
      expect((vFresh.body['visits'] as List).first['is_completed'], isFalse);

      // 2. Non-completed attendance row (e.g. 'Scheduled') must NOT mark visit Completed
      db.execute(
        "INSERT INTO DeliveryAttendances (attendance_id, request_id, resident_id, provider_user_id, service_name, delivery_date, attendance_status, billable_quantity, unit_price, price_unit, created_at, updated_at) VALUES "
        "(1, 10, 2, 1, 'Milk', '2026-12-21', 'Scheduled', 1.0, 220.0, 'liter', '2026-12-21T06:00:00Z', '2026-12-21T06:00:00Z');",
      );
      final vSched = await router.dispatchWithDb(
        db,
        'GET',
        '/api/visits/provider/1',
        queryParameters: {'date': '2026-12-21'},
      );
      expect((vSched.body['visits'] as List).first['status'], 'Pending');
      expect((vSched.body['visits'] as List).first['is_completed'], isFalse);

      // 3. 'Awaiting Resident' must display as 'Awaiting Resident' with is_completed = true (no re-starting)
      db.execute("UPDATE DeliveryAttendances SET attendance_status = 'Awaiting Resident' WHERE attendance_id = 1;");
      final vAwait = await router.dispatchWithDb(
        db,
        'GET',
        '/api/visits/provider/1',
        queryParameters: {'date': '2026-12-21'},
      );
      expect((vAwait.body['visits'] as List).first['status'], 'Awaiting Resident');
      expect((vAwait.body['visits'] as List).first['is_completed'], isTrue);

      // 4. 'Confirmed' -> 'Completed', 'Disputed' -> 'Disputed'
      db.execute("UPDATE DeliveryAttendances SET attendance_status = 'Confirmed' WHERE attendance_id = 1;");
      final vConf = await router.dispatchWithDb(
        db,
        'GET',
        '/api/visits/provider/1',
        queryParameters: {'date': '2026-12-21'},
      );
      expect((vConf.body['visits'] as List).first['status'], 'Completed');

      db.execute("UPDATE DeliveryAttendances SET attendance_status = 'Disputed' WHERE attendance_id = 1;");
      final vDisp = await router.dispatchWithDb(
        db,
        'GET',
        '/api/visits/provider/1',
        queryParameters: {'date': '2026-12-21'},
      );
      expect((vDisp.body['visits'] as List).first['status'], 'Disputed');
    });
  });
}
