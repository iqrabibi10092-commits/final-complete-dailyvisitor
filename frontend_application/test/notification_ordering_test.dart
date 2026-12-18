import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/local_backend/helpers/app_helpers.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_notifications.dart';
import 'package:frontend_application/screens/resident/resident_notifications.dart';
import 'package:frontend_application/services/global.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('Backend Notification Ordering (SQLite -> API)', () {
    late Database db;
    final router = LocalBackendRouter.instance;

    setUp(() {
      db = LocalDatabaseManager.instance.openInMemory();
      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(1, 'ProvOne', 'p1@test.local', 'pass', 'PROVIDER'),"
        "(2, 'ResOne', 'r1@test.local', 'pass', 'RESIDENT');",
      );
      db.execute(
        "INSERT INTO ServiceProviders (provider_id, user_id, subservice_id, service_radius_km, unit_price, is_active) VALUES "
        "(11, 1, 1, 10, 200, 1);",
      );
      db.execute(
        "INSERT INTO Addresses (address_id, user_id, latitude, longitude, area, city) VALUES "
        "(1, 1, 33.60, 73.05, 'Area P', 'Rawalpindi'),"
        "(2, 2, 33.61, 73.06, 'Area R', 'Rawalpindi');",
      );
    });

    tearDown(() => LocalDatabaseManager.instance.close());

    test('orders mixed SQLite space-format, ISO-UTC, and timezone offsets by actual instant DESC, then notification_id DESC', () async {
      // Notice in raw ASCII string order, '2026-12-18T10:00:00Z' ('T'=84) > '2026-12-18 22:00:00' (' '=32),
      // even though 22:00:00 UTC is 12 hours NEWER!
      // Also '2026-12-18T23:30:00+05:00' = 18:30:00Z (between 10:00Z and 22:00Z).
      db.execute(
        "INSERT INTO Notifications (notification_id, user_id, notification_type, title, message, is_read, created_at, service_date) VALUES "
        "(10, 2, 'ResidentMessage', 'Old ISO', 'm1', 0, '2026-12-18T10:00:00Z', '2027-01-15'),"
        "(11, 2, 'ResidentMessage', 'Newest Space', 'm2', 0, '2026-12-18 22:00:00', '2026-12-18'),"
        "(12, 2, 'ResidentMessage', 'Middle Offset', 'm3', 0, '2026-12-18T23:30:00+05:00', '2026-12-25'),"
        "(13, 2, 'ResidentMessage', 'Tie Older ID', 'm4', 0, '2026-12-18 22:00:00', '2026-12-18'),"
        "(14, 2, 'ResidentMessage', 'Tie Newer ID', 'm5', 0, '2026-12-18 22:00:00', '2026-12-18');",
      );

      final res = await router.dispatchWithDb(db, 'GET', '/api/notifications/2');
      expect(res.statusCode, 200);
      final notifs = (res.body['notifications'] as List).cast<Map>();
      expect(
        notifs.map((n) => n['notification_id']).toList(),
        [14, 13, 11, 12, 10],
      );

      // Marking 14 as read must NOT change its creation timestamp or order.
      await router.dispatchWithDb(
        db,
        'POST',
        '/api/notifications/14/read',
        body: {'user_id': 2},
      );
      final afterRead = await router.dispatchWithDb(db, 'GET', '/api/notifications/2');
      final notifsAfterRead = (afterRead.body['notifications'] as List).cast<Map>();
      expect(
        notifsAfterRead.map((n) => n['notification_id']).toList(),
        [14, 13, 11, 12, 10],
      );
      expect(notifsAfterRead.first['is_read'], isTrue);
    });

    test('new notifications created while App Clock is advanced appear at the top above older App Clock notifications', () async {
      // Advance App Clock to 2027-01-03T10:00:00Z
      final targetMs = DateTime.utc(2027, 1, 3, 10, 0, 0).millisecondsSinceEpoch;
      AppClockHelper.updateAppDateTime(db, targetUtcMs: targetMs);

      // Earlier App Clock notification at 09:00:00Z
      db.execute(
        "INSERT INTO Notifications (notification_id, user_id, notification_type, title, message, is_read, created_at) VALUES "
        "(1, 1, 'ResidentMessage', 'Earlier Today', 'old msg', 0, '2027-01-03T09:00:00Z');",
      );

      // Now create a brand-new resident service request (which creates a RequestPending notification for Provider 1)
      final reqRes = await router.dispatchWithDb(
        db,
        'POST',
        '/api/resident/requests',
        body: {
          'resident_id': 2,
          'provider_id': 11,
          'subservice_id': 1,
          'days': ['Monday'],
          'availability_start_time': '06:00',
          'availability_end_time': '08:00',
        },
      );
      expect(reqRes.statusCode, 201);

      final provNotifs = await router.dispatchWithDb(db, 'GET', '/api/notifications/1');
      final list = (provNotifs.body['notifications'] as List).cast<Map>();
      expect(list.first['notification_type'], 'RequestPending');
      expect(list.last['title'], 'Earlier Today');
    });
  });

  group('UI Notification Ordering & Refresh (Provider & Resident)', () {
    tearDown(() => currentUser = null);

    testWidgets('ProviderNotifications sorts newest first, breaks ties by notification_id DESC, and puts newly arrived item on top on refresh', (tester) async {
      currentUser = UserModel(
        userId: 1,
        userName: 'ProvOne',
        userEmail: 'p1@test.local',
        userPassword: '',
        role: 'PROVIDER',
      );

      var refreshCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderNotifications(
            apiGet: (endpoint, {queryParameters, headers}) async {
              refreshCount++;
              final list = <Map<String, dynamic>>[
                {
                  'notification_id': 10,
                  'type': 'general',
                  'notification_type': 'General',
                  'title': 'Oldest Notification',
                  'message': 'Oldest msg',
                  'is_read': true,
                  'created_at': 'Dec 18, 2026, 9:00 AM',
                  'created_at_ms': DateTime.utc(2026, 12, 18, 9, 0).millisecondsSinceEpoch,
                },
                {
                  'notification_id': 21,
                  'type': 'general',
                  'notification_type': 'General',
                  'title': 'Tie Newer ID',
                  'message': 'Tie 2',
                  'is_read': false,
                  'created_at': 'Dec 18, 2026, 12:00 PM',
                  'created_at_ms': DateTime.utc(2026, 12, 18, 12, 0).millisecondsSinceEpoch,
                },
                {
                  'notification_id': 20,
                  'type': 'general',
                  'notification_type': 'General',
                  'title': 'Tie Older ID',
                  'message': 'Tie 1',
                  'is_read': false,
                  'created_at': 'Dec 18, 2026, 12:00 PM',
                  'created_at_ms': DateTime.utc(2026, 12, 18, 12, 0).millisecondsSinceEpoch,
                },
              ];
              if (refreshCount > 1) {
                list.add({
                  'notification_id': 30,
                  'type': 'general',
                  'notification_type': 'General',
                  'title': 'Brand New After Refresh',
                  'message': 'Just arrived',
                  'is_read': false,
                  'created_at': 'Dec 18, 2026, 3:00 PM',
                  'created_at_ms': DateTime.utc(2026, 12, 18, 15, 0).millisecondsSinceEpoch,
                });
              }
              return {'success': true, 'notifications': list};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final topTieNewer = tester.getTopLeft(find.text('Tie Newer ID')).dy;
      final topTieOlder = tester.getTopLeft(find.text('Tie Older ID')).dy;
      final topOldest = tester.getTopLeft(find.text('Oldest Notification')).dy;
      expect(topTieNewer < topTieOlder, isTrue);
      expect(topTieOlder < topOldest, isTrue);

      // Tap Refresh -> newly arrived notification appears at the very top
      await tester.drag(find.byType(ListView), const Offset(0, 300));
      await tester.pumpAndSettle();

      final topBrandNew = tester.getTopLeft(find.text('Brand New After Refresh')).dy;
      final topTieNewerAfter = tester.getTopLeft(find.text('Tie Newer ID')).dy;
      expect(topBrandNew < topTieNewerAfter, isTrue);
    });

    testWidgets('ResidentNotifications sorts newest first even when API returns unsorted items and updates on refresh', (tester) async {
      currentUser = UserModel(
        userId: 2,
        userName: 'ResOne',
        userEmail: 'r1@test.local',
        userPassword: '',
        role: 'RESIDENT',
      );

      var refreshCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentNotifications(
            apiGet: (endpoint) async {
              refreshCount++;
              final list = <Map<String, dynamic>>[
                {
                  'notification_id': 1,
                  'type': 'general',
                  'notification_type': 'General',
                  'title': 'Old Resident Notice',
                  'message': 'Old msg',
                  'is_read': true,
                  'created_at': 'Dec 17, 2026, 8:00 AM',
                },
                {
                  'notification_id': 2,
                  'type': 'general',
                  'notification_type': 'General',
                  'title': 'Newer Resident Notice',
                  'message': 'Newer msg',
                  'is_read': false,
                  'created_at': 'Dec 18, 2026, 11:30 AM',
                },
              ];
              if (refreshCount > 1) {
                list.insert(0, {
                  'notification_id': 3,
                  'type': 'general',
                  'notification_type': 'General',
                  'title': 'Latest Resident Message',
                  'message': 'Arrived now',
                  'is_read': false,
                  'created_at': 'Dec 18, 2026, 3:45 PM',
                });
              }
              return {'success': true, 'notifications': list};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.getTopLeft(find.text('Newer Resident Notice')).dy <
            tester.getTopLeft(find.text('Old Resident Notice')).dy,
        isTrue,
      );

      await tester.drag(find.byType(ListView), const Offset(0, 300));
      await tester.pumpAndSettle();

      expect(
        tester.getTopLeft(find.text('Latest Resident Message')).dy <
            tester.getTopLeft(find.text('Newer Resident Notice')).dy,
        isTrue,
      );
    });
  });
}
