import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/resident/resident_notifications.dart';
import 'package:frontend_application/services/global.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('Friend Request Notifications Flow & Safety', () {
    late Database db;
    late Directory tmpDir;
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
      tmpDir = Directory.systemTemp.createTempSync('dv_fr_notif_');
      db = LocalDatabaseManager.instance.openAtPath(p.join(tmpDir.path, 'fr.db'));
      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(10, 'R1 Ali', 'r1@f.local', 'pass', 'RESIDENT'),"
        "(11, 'R2 Sara', 'r2@f.local', 'pass', 'RESIDENT'),"
        "(12, 'R3 Other', 'r3@f.local', 'pass', 'RESIDENT');",
      );
    });

    tearDown(() {
      LocalDatabaseManager.instance.close();
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    test('Recipient-only response, idempotent against repeated taps, exact wording, persists across reopen', () async {
      // R1 sends friend request to R2
      final sendRes = await callApi(
        'POST',
        '/api/friends/request',
        headers: {'x-user-id': '10'},
        body: {'user_id': 10, 'friend_user_id': 11},
      );
      expect(sendRes['status'], anyOf(200, 201));
      final frId = db
          .select('SELECT friend_request_id FROM ResidentFriendRequests LIMIT 1;')
          .first['friend_request_id'] as int;

      // Sender (R1) and unrelated user (R3) cannot respond (403)
      expect(
        (await callApi('POST', '/api/friends/respond',
                headers: {'x-user-id': '10'},
                body: {'friend_request_id': frId, 'action': 'accept'}))['status'],
        403,
      );
      expect(
        (await callApi('POST', '/api/friends/respond',
                headers: {'x-user-id': '12'},
                body: {'friend_request_id': frId, 'action': 'accept'}))['status'],
        403,
      );

      // R2 accepts -> 200, exactly 1 notification to R1 with R2's name
      final acc1 = await callApi(
        'POST',
        '/api/friends/respond',
        headers: {'x-user-id': '11'},
        body: {'friend_request_id': frId, 'action': 'accept'},
      );
      expect(acc1['status'], 200);
      expect(acc1['body']['status'], 'Accepted');

      // Repeated Accept and Reject taps blocked (409) with ZERO extra notifications
      expect(
        (await callApi('POST', '/api/friends/respond',
                headers: {'x-user-id': '11'},
                body: {'friend_request_id': frId, 'action': 'accept'}))['status'],
        409,
      );
      expect(
        (await callApi('POST', '/api/friends/respond',
                headers: {'x-user-id': '11'},
                body: {'friend_request_id': frId, 'action': 'reject'}))['status'],
        409,
      );

      final r1Notifs = db.select(
        "SELECT notification_type, title, message FROM Notifications WHERE user_id = 10;",
      );
      expect(r1Notifs.length, 1);
      expect(r1Notifs.first['notification_type'], 'FriendAccepted');
      expect(r1Notifs.first['title'], 'Friend Request Accepted');
      expect(r1Notifs.first['message'], 'R2 Sara accepted your friend request.');

      // Reopen DB -> Accepted status preserved
      final dbPath = p.join(tmpDir.path, 'fr.db');
      LocalDatabaseManager.instance.close();
      db = LocalDatabaseManager.instance.openAtPath(dbPath);
      expect(
        db.select('SELECT status FROM ResidentFriendRequests WHERE friend_request_id = ?;', [frId]).first['status'],
        'Accepted',
      );
    });

    testWidgets('ResidentNotifications hides Accept/Reject on Accepted, Declined, resolved & unlinked legacy notifications', (tester) async {
      final prevUser = currentUser;
      currentUser = UserModel(
        userId: 10,
        userName: 'R1 Ali',
        userEmail: 'r1@f.local',
        userPassword: '',
        gender: 'Male',
        contactNo: '0300',
        role: 'RESIDENT',
      );
      addTearDown(() => currentUser = prevUser);

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentNotifications(
            apiGet: (endpoint) async => {
              'success': true,
              'notifications': [
                {
                  'notification_id': 1,
                  'notification_type': 'FriendAccepted',
                  'type': 'friend_accepted',
                  'title': 'Friend Request Accepted',
                  'message': 'R2 Sara accepted your friend request.',
                  'friend_request_id': 5,
                  'friend_request_status': 'Accepted',
                  'is_read': 0,
                  'created_at': '2026-12-20T12:00:00.000Z',
                },
                {
                  'notification_id': 2,
                  'notification_type': 'RequestRejected',
                  'type': 'request_rejected',
                  'title': 'Friend Request Declined',
                  'message': 'R3 Other declined your friend request.',
                  'friend_request_id': 6,
                  'friend_request_status': 'Rejected',
                  'is_read': 0,
                  'created_at': '2026-12-20T11:55:00.000Z',
                },
                {
                  'notification_id': 3,
                  'notification_type': 'FriendRequest',
                  'type': 'friend_request',
                  'title': 'New Friend Request',
                  'message': 'R4 sent you a friend request.',
                  'friend_request_id': null, // Legacy unlinked
                  'friend_request_status': 'Pending',
                  'is_read': 0,
                  'created_at': '2026-12-20T11:50:00.000Z',
                },
                {
                  'notification_id': 4,
                  'notification_type': 'FriendRequest',
                  'type': 'friend_request',
                  'title': 'New Friend Request',
                  'message': 'R5 sent you a friend request.',
                  'friend_request_id': 7,
                  'friend_request_status': 'Pending',
                  'is_read': 0,
                  'created_at': '2026-12-20T11:45:00.000Z',
                },
              ],
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Accepted and Declined show exact wording, NOT "sent you a friend request"
      expect(find.text('R2 Sara accepted your friend request.'), findsOneWidget);
      expect(find.text('R3 Other declined your friend request.'), findsOneWidget);
      // Scroll to make sure all cards are rendered
      await tester.scrollUntilVisible(
        find.text('Accept Friend'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      // ONLY notification #4 (pending with valid friend_request_id) has Accept Friend / Reject!
      expect(find.text('Accept Friend'), findsOneWidget);
      expect(find.text('Reject'), findsOneWidget);
    });
  });
}
