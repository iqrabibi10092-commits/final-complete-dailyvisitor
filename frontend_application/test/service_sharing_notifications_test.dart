import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/local_backend/helpers/date_and_sharing_helpers.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_notifications.dart';
import 'package:frontend_application/screens/resident/resident_notifications.dart';
import 'package:frontend_application/services/global.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('AlternateAssignmentHelper.formatCalendarDates', () {
    test('formats single, same-month, and cross-month dates cleanly', () {
      expect(
        AlternateAssignmentHelper.formatCalendarDates(['2026-12-20']),
        '20 Dec 2026',
      );
      expect(
        AlternateAssignmentHelper.formatCalendarDates([
          '2026-12-24',
          '2026-12-20',
          '2026-12-23',
        ]),
        '20, 23 and 24 Dec 2026',
      );
      expect(
        AlternateAssignmentHelper.formatCalendarDates(['2026-12-30', '2027-01-02']),
        '30 Dec 2026 and 2 Jan 2027',
      );
    });
  });

  group('Service-sharing notifications backend & legacy enrichment', () {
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
        "(1, 'Usman', 'usman@test.local', 'pass', 'PROVIDER'),"
        "(2, 'Bilal', 'bilal@test.local', 'pass', 'PROVIDER'),"
        "(3, 'Ayesha', 'ayesha@test.local', 'pass', 'RESIDENT'),"
        "(4, 'Sana', 'sana@test.local', 'pass', 'RESIDENT');",
      );
      db.execute(
        "INSERT INTO ServiceProviders (provider_id, user_id, subservice_id, service_radius_km, unit_price, is_active) VALUES "
        "(1, 1, 1, 10, 200, 1),"
        "(2, 2, 1, 10, 210, 1);",
      );
      db.execute(
        "INSERT INTO Addresses (address_id, user_id, title, area, city, latitude, longitude) VALUES "
        "(1, 3, 'House 14-B', 'Satellite Town', 'Rawalpindi', 33.62, 73.07),"
        "(2, 2, 'Shop 5', 'Commercial Market', 'Rawalpindi', 33.63, 73.08);",
      );
      db.execute(
        "INSERT INTO ResidentFriendRequests (requester_user_id, recipient_user_id, status) VALUES "
        "(1, 2, 'Accepted'),"
        "(3, 4, 'Accepted');",
      );
      db.execute(
        "INSERT INTO ServiceRequests (request_id, resident_id, provider_id, sub_service_id, status, selected_days, from_time, to_time, created_at) VALUES "
        "(10, 3, 1, 1, 'Accepted', ?, '06:00', '08:00', '2026-12-18T08:00:00Z');",
        [
          jsonEncode({
            'days': [
              {'day_title': 'Monday'},
            ],
            'availability_start_time': '06:00',
            'availability_end_time': '08:00',
          }),
        ],
      );
    });

    tearDown(() {
      LocalDatabaseManager.instance.close();
    });

    test('Provider-to-provider request, accepted, and rejected notifications use role-correct wording', () async {
      // 1. Usman shares with Bilal for 20, 23 and 24 Dec 2026
      final shareRes = await callApi('POST', '/api/friends/share-service', body: {
        'service_request_id': 10,
        'owner_user_id': 1,
        'friend_user_id': 2,
        'service_date': '2026-12-20',
        'selected_dates': ['2026-12-20', '2026-12-23', '2026-12-24'],
        'shift_title': 'Morning Shift',
        'delivery_address': 'House 14-B, Satellite Town, Rawalpindi',
      });
      expect(shareRes['status'], 201);
      final arrId = shareRes['body']['arrangement_id'] as int;

      final bilalNotifs = await callApi('GET', '/api/notifications/2');
      final reqNotif = (bilalNotifs['body']['notifications'] as List).first as Map;
      expect(reqNotif['title'], 'Service Sharing Request');
      expect(
        reqNotif['message'],
        'Usman has asked you to provide Milk for Ayesha on the selected date(s).',
      );
      expect(reqNotif['sharing_kind'], 'provider_sharing');
      expect(reqNotif['sharing_action'], 'request');
      expect(reqNotif['sharing_original_provider_name'], 'Usman');
      expect(reqNotif['sharing_resident_name'], 'Ayesha');
      expect(reqNotif['sharing_formatted_dates'], '20, 23 and 24 Dec 2026');
      expect(reqNotif['sharing_time'], 'Morning Shift (06:00 - 08:00)');
      expect(reqNotif['sharing_delivery_address'], 'House 14-B, Satellite Town, Rawalpindi');
      expect(reqNotif['delivery_days'], isNull);

      // 2. Bilal accepts
      final acceptRes = await callApi('POST', '/api/friends/respond-service', body: {
        'arrangement_id': arrId,
        'action': 'accept',
      });
      expect(acceptRes['status'], 200);

      final usmanNotifsAfterAccept = await callApi('GET', '/api/notifications/1');
      final accNotif = (usmanNotifsAfterAccept['body']['notifications'] as List).first as Map;
      expect(accNotif['title'], 'Shared Service Accepted');
      expect(accNotif['title'], isNot('Friend Agreed to Receive'));
      expect(
        accNotif['message'],
        'Bilal has accepted your request and will provide Milk for Ayesha on the selected date(s).',
      );
      expect(accNotif['sharing_alternative_provider_name'], 'Bilal');
      expect(accNotif['sharing_resident_name'], 'Ayesha');
      expect(accNotif['sharing_formatted_dates'], '20, 23 and 24 Dec 2026');

      // 3. Another sharing request on 2026-12-28 that Bilal declines
      final share2Res = await callApi('POST', '/api/friends/share-service', body: {
        'service_request_id': 10,
        'owner_user_id': 1,
        'friend_user_id': 2,
        'service_date': '2026-12-28',
        'shift_title': 'Morning Shift',
      });
      expect(share2Res['status'], 201);
      final arr2Id = share2Res['body']['arrangement_id'] as int;

      await callApi('POST', '/api/friends/respond-service', body: {
        'arrangement_id': arr2Id,
        'action': 'reject',
      });

      final usmanNotifsAfterReject = await callApi('GET', '/api/notifications/1');
      final rejNotif = (usmanNotifsAfterReject['body']['notifications'] as List).first as Map;
      expect(rejNotif['title'], 'Shared Service Declined');
      expect(
        rejNotif['message'],
        'Bilal has declined your request to provide Milk on the selected date(s).',
      );
      expect(rejNotif['service_name'], 'Milk');
      expect(rejNotif['sharing_formatted_dates'], '28 Dec 2026');
    });

    test('Resident-to-resident request, accepted, and rejected notifications use delivery-receiving wording', () async {
      // 1. Ayesha shares delivery with Sana WITHOUT specifying a delivery address
      final shareRes = await callApi('POST', '/api/friends/share-service', body: {
        'service_request_id': 10,
        'owner_user_id': 3,
        'friend_user_id': 4,
        'service_date': '2026-12-20',
        'selected_dates': ['2026-12-20', '2026-12-23'],
        'shift_title': 'Morning Shift',
      });
      expect(shareRes['status'], 201);
      final arrId = shareRes['body']['arrangement_id'] as int;

      final sanaNotifs = await callApi('GET', '/api/notifications/4');
      final reqNotif = (sanaNotifs['body']['notifications'] as List).first as Map;
      expect(reqNotif['title'], 'Delivery Sharing Request');
      expect(
        reqNotif['message'],
        'Ayesha wants you to receive their Milk delivery on 20 and 23 Dec 2026.',
      );
      expect(reqNotif['sharing_kind'], 'resident_sharing');
      expect(reqNotif['sharing_original_resident_name'], 'Ayesha');
      expect(reqNotif['sharing_formatted_dates'], '20 and 23 Dec 2026');
      // Must NOT guess Ayesha's address as Sana's delivery location
      expect(reqNotif['sharing_delivery_address'], isNull);
      expect(reqNotif['delivery_address'], isNull);

      // 2. Sana accepts
      await callApi('POST', '/api/friends/respond-service', body: {
        'arrangement_id': arrId,
        'action': 'accept',
      });

      final ayeshaNotifsAcc = await callApi('GET', '/api/notifications/3');
      final accNotif = (ayeshaNotifsAcc['body']['notifications'] as List).first as Map;
      expect(accNotif['title'], 'Delivery Sharing Accepted');
      expect(
        accNotif['message'],
        'Sana has agreed to receive your Milk delivery on the selected date(s).',
      );

      // 3. Another request declined
      final share2Res = await callApi('POST', '/api/friends/share-service', body: {
        'service_request_id': 10,
        'owner_user_id': 3,
        'friend_user_id': 4,
        'service_date': '2026-12-29',
      });
      final arr2Id = share2Res['body']['arrangement_id'] as int;
      await callApi('POST', '/api/friends/respond-service', body: {
        'arrangement_id': arr2Id,
        'action': 'reject',
      });

      final ayeshaNotifsRej = await callApi('GET', '/api/notifications/3');
      final rejNotif = (ayeshaNotifsRej['body']['notifications'] as List).first as Map;
      expect(rejNotif['title'], 'Delivery Sharing Declined');
      expect(
        rejNotif['message'],
        'Sana has declined your request to receive your Milk delivery on the selected date(s).',
      );
    });

    test('Existing legacy "Friend Agreed to Receive" DB row is enriched at read-time without DB edits', () async {
      db.execute(
        "INSERT INTO ResidentNeighbourArrangements (arrangement_id, requester_user_id, recipient_user_id, service_request_id, service_date, shift_title, status, created_at) VALUES "
        "(99, 1, 2, 10, '2026-12-25', 'Morning Shift', 'Accepted', '2026-12-17T10:00:00Z');",
      );
      db.execute(
        "INSERT INTO Notifications (notification_id, user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id) VALUES "
        "(501, 1, 10, 'RequestAccepted', 'Friend Agreed to Receive', 'Your friend accepted receiving your delivery on 2026-12-25.', 0, '2026-12-17T10:05:00Z', '2026-12-25', 2);",
      );

      final res = await callApi('GET', '/api/notifications/1');
      final notif = (res['body']['notifications'] as List).first as Map;
      expect(notif['title'], 'Shared Service Accepted');
      expect(
        notif['message'],
        'Bilal has accepted your request and will provide Milk for Ayesha on the selected date(s).',
      );
      expect(notif['sharing_formatted_dates'], '25 Dec 2026');

      // Verify raw DB row was NOT rewritten
      final rawRow = db.select(
        'SELECT title, message FROM Notifications WHERE notification_id = 501;',
      ).first;
      expect(rawRow['title'], 'Friend Agreed to Receive');
    });
  });

  group('Sharing Notification UI rendering', () {
    tearDown(() => currentUser = null);

    testWidgets('ProviderNotifications renders Service Sharing Request, Accepted, and Declined cleanly and hides missing fields', (tester) async {
      currentUser = UserModel(
        userId: 1,
        userName: 'Usman',
        userEmail: 'usman@test.local',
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
                    'notification_id': 1,
                    'request_id': 10,
                    'type': 'alternative_proposed',
                    'notification_type': 'AlternativeProposed',
                    'title': 'Service Sharing Request',
                    'message':
                        'Usman has asked you to provide Milk for Ayesha on the selected date(s).',
                    'sharing_kind': 'provider_sharing',
                    'sharing_action': 'request',
                    'sharing_original_provider_name': 'Usman',
                    'sharing_resident_name': 'Ayesha',
                    'service_name': 'Milk',
                    'sharing_formatted_dates': '20, 23 and 24 Dec 2026',
                    'sharing_time': 'Morning Shift (06:00 - 08:00)',
                    'is_read': false,
                    'created_at': 'Dec 18, 2026, 12:00 PM',
                    'related_notification_id': 11,
                  },
                  {
                    'notification_id': 2,
                    'request_id': 10,
                    'type': 'alternative_accepted',
                    'notification_type': 'AlternativeAccepted',
                    'title': 'Shared Service Accepted',
                    'message':
                        'Bilal has accepted your request and will provide Milk for Ayesha on the selected date(s).',
                    'sharing_kind': 'provider_sharing',
                    'sharing_action': 'accepted',
                    'sharing_alternative_provider_name': 'Bilal',
                    'sharing_resident_name': 'Ayesha',
                    'service_name': 'Milk',
                    'sharing_formatted_dates': '20, 23 and 24 Dec 2026',
                    'is_read': true,
                    'created_at': 'Dec 18, 2026, 12:05 PM',
                  },
                ],
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Service Sharing Request'), findsOneWidget);
      expect(find.text('Original Provider:'), findsOneWidget);
      expect(find.text('20, 23 and 24 Dec 2026'), findsNWidgets(2));
      expect(find.text('Accept Service'), findsOneWidget);
      expect(find.text('Decline'), findsOneWidget);
      // Missing delivery_address on card 1 must be hidden
      expect(find.text('Delivery Location:'), findsNothing);
      // Card 2
      expect(find.text('Shared Service Accepted'), findsOneWidget);
      expect(find.text('Alternative Provider:'), findsOneWidget);
      expect(find.text('Friend Agreed to Receive'), findsNothing);
    });

    testWidgets('ResidentNotifications renders Delivery Sharing Request and Accepted cleanly', (tester) async {
      currentUser = UserModel(
        userId: 4,
        userName: 'Sana',
        userEmail: 'sana@test.local',
        userPassword: '',
        role: 'RESIDENT',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentNotifications(
            apiGet: (endpoint) async {
              return {
                'success': true,
                'notifications': [
                  {
                    'notification_id': 10,
                    'request_id': 10,
                    'type': 'alternative_proposed',
                    'notification_type': 'AlternativeProposed',
                    'title': 'Delivery Sharing Request',
                    'message':
                        'Ayesha has asked you to receive their Milk delivery on the selected date(s).',
                    'sharing_kind': 'resident_sharing',
                    'sharing_action': 'request',
                    'sharing_original_resident_name': 'Ayesha',
                    'service_name': 'Milk',
                    'sharing_formatted_dates': '20 and 23 Dec 2026',
                    'is_read': false,
                    'created_at': 'Dec 18, 2026, 12:00 PM',
                    'related_notification_id': 21,
                  },
                  {
                    'notification_id': 11,
                    'request_id': 10,
                    'type': 'accepted',
                    'notification_type': 'RequestAccepted',
                    'title': 'Delivery Sharing Accepted',
                    'message':
                        'Sana has agreed to receive your Milk delivery on the selected date(s).',
                    'sharing_kind': 'resident_sharing',
                    'sharing_action': 'accepted',
                    'sharing_receiving_resident_name': 'Sana',
                    'service_name': 'Milk',
                    'sharing_formatted_dates': '20 and 23 Dec 2026',
                    'is_read': true,
                    'created_at': 'Dec 18, 2026, 12:05 PM',
                  },
                ],
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Delivery Sharing Request'), findsOneWidget);
      expect(find.text('Shared By:'), findsOneWidget);
      expect(find.text('20 and 23 Dec 2026'), findsNWidgets(2));
      expect(find.text('Delivery Location:'), findsNothing);
      expect(find.text('Delivery Sharing Accepted'), findsOneWidget);
      expect(find.text('Shared With:'), findsOneWidget);
    });
  });
}
