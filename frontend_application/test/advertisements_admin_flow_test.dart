import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/screens/login_screen.dart';
import 'package:frontend_application/services/ad_feature_config.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('Provider Service Advertisement with Admin Role', () {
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

    late int adminUserId;
    late int providerUserId;
    late int residentNearId;
    late int residentFarId;
    late int residentNoCoordsId;
    late int offeringId;
    late int subserviceId;

    setUp(() {
      debugSetAdvertisementFeatureOverride(true);
      db = LocalDatabaseManager.instance.openInMemory();

      final adminRow = db.select(
        "SELECT user_id FROM Users WHERE UPPER(role) = 'ADMIN' LIMIT 1;",
      );
      adminUserId = adminRow.first['user_id'] as int;

      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(10, 'Ali Milk Provider', 'p_ad@test.local', 'pass', 'PROVIDER'),"
        "(11, 'Sara Near', 'r_near@test.local', 'pass', 'RESIDENT'),"
        "(12, 'Zain Far', 'r_far@test.local', 'pass', 'RESIDENT'),"
        "(13, 'No Coords', 'r_nocoord@test.local', 'pass', 'RESIDENT');",
      );
      providerUserId = 10;
      residentNearId = 11;
      residentFarId = 12;
      residentNoCoordsId = 13;

      // Lahore base location for provider & near resident (~1 km apart).
      // Far resident is ~100 km away.
      db.execute(
        "INSERT INTO Addresses (user_id, latitude, longitude, area) VALUES "
        "(10, 31.5204, 74.3587, 'Gulberg, Lahore'),"
        "(11, 31.5250, 74.3620, 'Liberty, Lahore'),"
        "(12, 32.1877, 74.1945, 'Gujranwala');",
      );

      final subRows = db.select("SELECT Id FROM SubService LIMIT 1;");
      subserviceId = subRows.first['Id'] as int;

      final spIns = db.select(
        "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
        "VALUES (?, ?, 10, 200, 1) RETURNING provider_id;",
        [providerUserId, subserviceId],
      );
      offeringId = spIns.first['provider_id'] as int;

      db.execute(
        "INSERT INTO ProviderShift (provider_id, title, from_time, to_time) "
        "VALUES (?, 'Morning', '06:00', '09:00');",
        [providerUserId],
      );
      final shiftId = db.select(
        'SELECT shift_id FROM ProviderShift WHERE provider_id = ? LIMIT 1;',
        [providerUserId],
      ).first['shift_id'] as int;
      db.execute(
        "INSERT INTO ServiceProviderDetail (provider_id, day_title, shift_id) "
        "VALUES (?, 'Monday', ?);",
        [offeringId, shiftId],
      );
    });

    tearDown(() {
      debugSetAdvertisementFeatureOverride(null);
      db.close();
    });

    test('Public signup blocks ADMIN role and demo Admin login succeeds', () async {
      final signupRes = await callApi(
        'POST',
        '/api/auth/signup',
        body: {
          'user_name': 'Fake Admin',
          'user_email': 'fakeadmin@test.local',
          'user_password': 'Password123',
          'role': 'ADMIN',
        },
      );
      expect(signupRes['status'], 403);

      final loginRes = await callApi(
        'GET',
        '/api/auth/login_user',
        query: {
          'user_email': kFypDemoAdminEmail,
          'user_password': kFypDemoAdminPassword,
        },
      );
      expect(loginRes['status'], 200);
      final body = loginRes['body'] as Map<String, dynamic>;
      final user = body['user'] as Map<String, dynamic>;
      expect(user['role'].toString().toUpperCase(), 'ADMIN');
      expect(user.containsKey('user_password'), isFalse);
    });

    test('Full advertisement lifecycle: unset price -> settings -> request -> reject payment -> resubmit -> approve -> area & view limits -> feature switch -> expiry', () async {
      // 1. Before price is set, provider sees exact message
      final earlyReq = await callApi(
        'POST',
        '/api/ads/requests',
        headers: {'x-user-id': '$providerUserId'},
        body: {
          'provider_user_id': providerUserId,
          'provider_offering_id': offeringId,
          'duration_days': 15,
        },
      );
      expect(earlyReq['status'], 400);
      expect(
        earlyReq['body']['message'],
        'Advertisement pricing is not available yet.',
      );

      // 2. Non-admin blocked from updating settings
      final forbiddenSettings = await callApi(
        'PUT',
        '/api/ads/settings',
        headers: {'x-user-id': '$providerUserId'},
        body: {'price_per_day': 100, 'daily_display_limit': 2},
      );
      expect(forbiddenSettings['status'], 403);

      // 3. Admin sets rate = 100/day, daily limit = 2
      final setRes = await callApi(
        'PUT',
        '/api/ads/settings',
        headers: {'x-user-id': '$adminUserId'},
        body: {
          'admin_user_id': adminUserId,
          'price_per_day': 100,
          'daily_display_limit': 2,
        },
      );
      expect(setRes['status'], 200);
      expect(setRes['body']['settings']['pricing_available'], isTrue);

      // 4. Provider requests 15-day ad -> calculated amount 1500
      final reqRes = await callApi(
        'POST',
        '/api/ads/requests',
        headers: {'x-user-id': '$providerUserId'},
        body: {
          'provider_user_id': providerUserId,
          'provider_offering_id': offeringId,
          'duration_days': 15,
        },
      );
      expect(reqRes['status'], 201);
      final adReqId = reqRes['body']['ad_request_id'] as int;
      expect(reqRes['body']['calculated_amount'], 1500.0);

      // Duplicate request blocked
      final dupRes = await callApi(
        'POST',
        '/api/ads/requests',
        headers: {'x-user-id': '$providerUserId'},
        body: {
          'provider_user_id': providerUserId,
          'provider_offering_id': offeringId,
          'duration_days': 5,
        },
      );
      expect(dupRes['status'], 409);

      // Admin notified
      final adminNotifs = db.select(
        "SELECT notification_type FROM Notifications WHERE user_id = ? AND notification_type = 'AdRequestSubmitted';",
        [adminUserId],
      );
      expect(adminNotifs.length, 1);

      // 5. Non-admin cannot review request
      final badReview = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/review',
        headers: {'x-user-id': '$providerUserId'},
        body: {'action': 'accept'},
      );
      expect(badReview['status'], 403);

      // Admin accepts & requests demo payment (amount stays fixed at 1500)
      final acceptRes = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/review',
        headers: {'x-user-id': '$adminUserId'},
        body: {
          'admin_user_id': adminUserId,
          'action': 'accept',
          'message': 'Please submit simulated demo payment.',
          'final_amount': 99999, // Must be ignored — fixed amount rule!
        },
      );
      expect(acceptRes['status'], 200);
      expect(acceptRes['body']['final_amount'], 1500.0);

      // Verify professional 'Payment Required' notification wording & verbatim Admin note
      final payReqNotif = db.select(
        "SELECT title, message FROM Notifications WHERE user_id = ? AND notification_type = 'AdPaymentRequested' ORDER BY notification_id DESC LIMIT 1;",
        [providerUserId],
      ).first;
      expect(payReqNotif['title'], 'Payment Required');
      final notifMsg = payReqNotif['message'].toString();
      expect(notifMsg, contains('has been accepted. Please submit your payment confirmation.'));
      expect(notifMsg, contains('Service: '));
      expect(notifMsg, contains('Duration: 15 days'));
      expect(notifMsg, contains('Amount: Rs. 1500'));
      expect(notifMsg, contains('Admin Note: Please submit simulated demo payment.'));
      expect(payReqNotif['title'].toString().toLowerCase(), isNot(contains('demo')));

      // 6. Provider adds virtual wallet balance and submits payment
      final topUpRes = await callApi(
        'POST',
        '/api/ads/wallet/add',
        headers: {'x-user-id': '$providerUserId'},
        body: {'user_id': providerUserId, 'amount': 5000},
      );
      expect(topUpRes['status'], 200);
      expect(topUpRes['body']['balance'], 5000.0);

      final pay1 = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/pay',
        headers: {'x-user-id': '$providerUserId'},
        body: {'provider_user_id': providerUserId},
      );
      expect(pay1['status'], 201);
      expect(pay1['body']['payment_mode'], 'SIMULATED');
      expect(pay1['body']['wallet_balance'], 3500.0);

      // 7. Admin rejects demo payment with reason
      final rejPay = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/payment-review',
        headers: {'x-user-id': '$adminUserId'},
        body: {
          'admin_user_id': adminUserId,
          'action': 'reject',
          'reason': 'Demo slip missing',
        },
      );
      expect(rejPay['status'], 200);
      expect(rejPay['body']['status'], 'Payment Rejected');

      // Ad is NOT active yet -> resident does not see it
      final notActiveYet = await callApi(
        'GET',
        '/api/ads/eligible',
        query: {'resident_id': '$residentNearId'},
      );
      expect((notActiveYet['body']['ads'] as List).isEmpty, isTrue);

      // 8. Provider resubmits demo payment on same request
      final pay2 = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/pay',
        headers: {'x-user-id': '$providerUserId'},
        body: {'provider_user_id': providerUserId},
      );
      expect(pay2['status'], 201);

      // 9. Admin approves demo payment -> Active
      final approvePay = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/payment-review',
        headers: {'x-user-id': '$adminUserId'},
        body: {
          'admin_user_id': adminUserId,
          'action': 'approve',
        },
      );
      expect(approvePay['status'], 200);
      expect(approvePay['body']['status'], 'Active');

      // 10. Area eligibility checks
      final nearAds = await callApi(
        'GET',
        '/api/ads/eligible',
        query: {'resident_id': '$residentNearId'},
      );
      expect((nearAds['body']['ads'] as List).length, 1);

      final farAds = await callApi(
        'GET',
        '/api/ads/eligible',
        query: {'resident_id': '$residentFarId'},
      );
      expect((farAds['body']['ads'] as List).isEmpty, isTrue);

      final noCoordAds = await callApi(
        'GET',
        '/api/ads/eligible',
        query: {'resident_id': '$residentNoCoordsId'},
      );
      expect((noCoordAds['body']['ads'] as List).isEmpty, isTrue);

      // 11. Feature switch OFF hides ads without deleting records
      debugSetAdvertisementFeatureOverride(false);
      final offAds = await callApi(
        'GET',
        '/api/ads/eligible',
        query: {'resident_id': '$residentNearId'},
      );
      expect(offAds['body']['feature_enabled'], isFalse);
      expect((offAds['body']['ads'] as List).isEmpty, isTrue);
      final savedCount = db.select(
        'SELECT COUNT(*) AS cnt FROM AdvertisementRequests;',
      ).first['cnt'] as int;
      expect(savedCount, 1);

      // Turn back ON -> still-active unexpired ad reappears
      debugSetAdvertisementFeatureOverride(true);
      final backOnAds = await callApi(
        'GET',
        '/api/ads/eligible',
        query: {'resident_id': '$residentNearId'},
      );
      expect((backOnAds['body']['ads'] as List).length, 1);

      // 12. Shared daily view limit (2 views/day)
      final v1 = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/view',
        headers: {'x-user-id': '$residentNearId'},
        body: {'resident_user_id': residentNearId},
      );
      expect(v1['body']['view_count'], 1);

      final afterOneView = await callApi(
        'GET',
        '/api/ads/eligible',
        query: {'resident_id': '$residentNearId'},
      );
      expect((afterOneView['body']['ads'] as List).length, 1);

      final v2 = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/view',
        headers: {'x-user-id': '$residentNearId'},
        body: {'resident_user_id': residentNearId},
      );
      expect(v2['body']['view_count'], 2);

      final afterTwoViews = await callApi(
        'GET',
        '/api/ads/eligible',
        query: {
          'resident_id': '$residentNearId',
          'subservice_id': '$subserviceId',
        },
      );
      expect((afterTwoViews['body']['ads'] as List).isEmpty, isTrue);

      // 13. Expiry moves ad to Expired without deleting records or provider service
      db.execute(
        "UPDATE AdvertisementRequests SET expires_at = '2020-01-01T00:00:00.000Z' WHERE ad_request_id = ?;",
        [adReqId],
      );
      final expiredCheck = await callApi(
        'GET',
        '/api/ads/eligible',
        query: {'resident_id': '$residentNearId'},
      );
      expect((expiredCheck['body']['ads'] as List).isEmpty, isTrue);
      final statusRow = db.select(
        'SELECT status FROM AdvertisementRequests WHERE ad_request_id = ?;',
        [adReqId],
      ).first['status'];
      expect(statusRow, 'Expired');
      final svcStillActive = db.select(
        'SELECT is_active FROM ServiceProviders WHERE provider_id = ?;',
        [offeringId],
      ).first['is_active'];
      expect(svcStillActive, 1);

      // Foreign key integrity check
      final fkIssues = db.select('PRAGMA foreign_key_check;');
      expect(fkIssues, isEmpty);
    });

    test('v2 -> v3 non-destructive file DB migration preserves existing users and passes foreign_key_check', () {
      final tmpDir = Directory.systemTemp.createTempSync('dv_v3_mig_test_');
      try {
        final dbPath = p.join(tmpDir.path, 'legacy_test.db');
        final opened = LocalDatabaseManager.instance.openAtPath(dbPath);
        opened.execute(
          "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
          "(50, 'Existing User', 'existing@test.local', 'pass', 'RESIDENT');",
        );
        opened.close();

        final reopened = LocalDatabaseManager.instance.openAtPath(dbPath);
        final ver = reopened.select('PRAGMA user_version;').first.values.first;
        expect(ver, 4);
        final existing = reopened.select(
          'SELECT user_name, role FROM Users WHERE user_id = 50;',
        );
        expect(existing.length, 1);
        expect(existing.first['user_name'], 'Existing User');
        final admin = reopened.select(
          "SELECT user_email FROM Users WHERE UPPER(role) = 'ADMIN';",
        );
        expect(admin.length, 1);
        expect(admin.first['user_email'], kFypDemoAdminEmail);
        expect(reopened.select('PRAGMA foreign_key_check;'), isEmpty);
        reopened.close();
      } finally {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      }
    });

    test('Feature switch OFF disables Admin login and all ad actions while keeping Resident/Provider unchanged and expiry active', () async {
      // Setup one active ad while feature is ON
      debugSetAdvertisementFeatureOverride(true);
      await callApi(
        'PUT',
        '/api/ads/settings',
        headers: {'x-user-id': '$adminUserId'},
        body: {
          'admin_user_id': adminUserId,
          'price_per_day': 100,
          'daily_display_limit': 2,
        },
      );
      final createRes = await callApi(
        'POST',
        '/api/ads/requests',
        headers: {'x-user-id': '$providerUserId'},
        body: {
          'provider_user_id': providerUserId,
          'provider_offering_id': offeringId,
          'duration_days': 5,
        },
      );
      final adReqId = createRes['body']['ad_request_id'] as int;
      await callApi(
        'POST',
        '/api/ads/requests/$adReqId/review',
        headers: {'x-user-id': '$adminUserId'},
        body: {'admin_user_id': adminUserId, 'action': 'accept'},
      );
      await callApi(
        'POST',
        '/api/ads/wallet/add',
        headers: {'x-user-id': '$providerUserId'},
        body: {'user_id': providerUserId, 'amount': 2000},
      );
      await callApi(
        'POST',
        '/api/ads/requests/$adReqId/pay',
        headers: {'x-user-id': '$providerUserId'},
        body: {'provider_user_id': providerUserId},
      );
      await callApi(
        'POST',
        '/api/ads/requests/$adReqId/payment-review',
        headers: {'x-user-id': '$adminUserId'},
        body: {'admin_user_id': adminUserId, 'action': 'approve'},
      );

      // Now turn feature OFF
      debugSetAdvertisementFeatureOverride(false);

      // Admin login blocked
      final adminLogin = await callApi(
        'GET',
        '/api/auth/login_user',
        query: {
          'user_email': kFypDemoAdminEmail,
          'user_password': kFypDemoAdminPassword,
        },
      );
      expect(adminLogin['status'], 403);

      // Resident & Provider login still work normally
      final resLogin = await callApi(
        'GET',
        '/api/auth/login_user',
        query: {'user_email': 'r_near@test.local', 'user_password': 'pass'},
      );
      expect(resLogin['status'], 200);
      final provLogin = await callApi(
        'GET',
        '/api/auth/login_user',
        query: {'user_email': 'p_ad@test.local', 'user_password': 'pass'},
      );
      expect(provLogin['status'], 200);

      // All Admin/Ad mutating & listing endpoints return 403
      expect(
        (await callApi('PUT', '/api/ads/settings',
                headers: {'x-user-id': '$adminUserId'},
                body: {'price_per_day': 50, 'daily_display_limit': 1}))['status'],
        403,
      );
      expect(
        (await callApi('GET', '/api/ads/requests',
                headers: {'x-user-id': '$adminUserId'}))['status'],
        403,
      );
      expect(
        (await callApi('POST', '/api/ads/requests',
                headers: {'x-user-id': '$providerUserId'},
                body: {
                  'provider_user_id': providerUserId,
                  'provider_offering_id': offeringId,
                  'duration_days': 3,
                }))['status'],
        403,
      );
      expect(
        (await callApi('POST', '/api/ads/requests/$adReqId/review',
                headers: {'x-user-id': '$adminUserId'},
                body: {'action': 'reject'}))['status'],
        403,
      );
      expect(
        (await callApi('POST', '/api/ads/requests/$adReqId/pay',
                headers: {'x-user-id': '$providerUserId'},
                body: {'provider_user_id': providerUserId}))['status'],
        403,
      );
      expect(
        (await callApi('POST', '/api/ads/requests/$adReqId/payment-review',
                headers: {'x-user-id': '$adminUserId'},
                body: {'action': 'approve'}))['status'],
        403,
      );
      expect(
        (await callApi('POST', '/api/ads/requests/$adReqId/view',
                headers: {'x-user-id': '$residentNearId'},
                body: {'resident_user_id': residentNearId}))['status'],
        403,
      );

      // Records preserved
      expect(
        db.select('SELECT COUNT(*) AS c FROM AdvertisementRequests;').first['c'],
        1,
      );
      expect(
        db.select('SELECT COUNT(*) AS c FROM AdvertisementPayments;').first['c'],
        1,
      );

      // Expiry continues even while OFF
      db.execute(
        "UPDATE AdvertisementRequests SET expires_at = '2020-01-01T00:00:00.000Z' WHERE ad_request_id = ?;",
        [adReqId],
      );
      final eligibleOff = await callApi(
        'GET',
        '/api/ads/eligible',
        query: {'resident_id': '$residentNearId'},
      );
      expect(eligibleOff['body']['feature_enabled'], isFalse);
      expect((eligibleOff['body']['ads'] as List).isEmpty, isTrue);

      // Turn back ON -> expired ad stays Expired and is NOT shown
      debugSetAdvertisementFeatureOverride(true);
      final eligibleOn = await callApi(
        'GET',
        '/api/ads/eligible',
        query: {'resident_id': '$residentNearId'},
      );
      expect((eligibleOn['body']['ads'] as List).isEmpty, isTrue);
      expect(
        db.select(
          'SELECT status FROM AdvertisementRequests WHERE ad_request_id = ?;',
          [adReqId],
        ).first['status'],
        'Expired',
      );
    });

    testWidgets('LoginScreen shows Admin Demo Login when true and hides it when false',
        (tester) async {
      debugSetAdvertisementFeatureOverride(true);
      await tester.pumpWidget(
        const MaterialApp(home: LoginScreen(enableTracking: false)),
      );
      expect(find.text('Admin Demo Login'), findsOneWidget);
      expect(find.textContaining(kFypDemoAdminEmail), findsOneWidget);

      debugSetAdvertisementFeatureOverride(false);
      await tester.pumpWidget(
        const MaterialApp(
          home: LoginScreen(key: ValueKey('login_off'), enableTracking: false),
        ),
      );
      expect(find.text('Admin Demo Login'), findsNothing);
      expect(find.textContaining(kFypDemoAdminEmail), findsNothing);
      // Normal login remains available
      expect(find.text('Login'), findsWidgets);
    });
  });
}
