import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/local_backend/helpers/app_helpers.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/admin/admin_dashboard.dart';
import 'package:frontend_application/services/ad_feature_config.dart';
import 'package:frontend_application/services/app_clock_service.dart';
import 'package:frontend_application/services/global.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('Admin Dashboard UI & Shared App Clock', () {
    late UserModel? prevUser;

    setUp(() {
      prevUser = currentUser;
      debugSetAdvertisementFeatureOverride(true);
      currentUser = UserModel(
        userId: 1,
        userName: 'Admin',
        userEmail: kFypDemoAdminEmail,
        userPassword: '',
        gender: 'Other',
        contactNo: '',
        role: 'ADMIN',
      );
    });

    tearDown(() {
      debugSetAdvertisementFeatureOverride(null);
      currentUser = prevUser;
    });

    Future<dynamic> mockGet(
      List<Map<String, dynamic>> requests,
      String endpoint, {
      Map<String, String>? queryParameters,
      Map<String, String>? headers,
    }) async {
      if (endpoint.contains('/api/ads/settings')) {
        return {
          'success': true,
          'settings': {
            'price_per_day': 100,
            'daily_display_limit': 2,
            'pricing_available': true,
          },
        };
      }
      if (endpoint.contains('/api/ads/requests')) {
        return {'success': true, 'requests': requests};
      }
      return {'success': true};
    }

    testWidgets(
        'Narrow phone width (320px) with long names and large text (1.5x) renders without overflow',
        (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final longRequest = {
        'ad_request_id': 42,
        'provider_name': 'Muhammad Tariq Mahmood Dairy & Fresh Farm Services',
        'subservice_name': 'Pure Organic Full-Cream Buffalo Milk Morning Supply',
        'service_name': 'Milkman',
        'duration_days': 15,
        'rate_per_day_snapshot': 100,
        'calculated_amount': 1500,
        'final_amount': 1500,
        'status': 'Payment Submitted — Waiting for Admin Approval',
        'admin_message': 'Please ensure morning delivery timings are accurate.',
        'activated_at': '2026-12-20T08:00:00.000Z',
        'expires_at': '2027-01-04T08:00:00.000Z',
      };

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 900),
              textScaler: TextScaler.linear(1.5),
            ),
            child: AdminDashboard(
              apiGet: (e, {queryParameters, headers}) => mockGet(
                [longRequest],
                e,
                queryParameters: queryParameters,
                headers: headers,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Clear settings labels
      expect(find.text('Price per day (Rs.)'), findsOneWidget);
      expect(find.text('Daily views per resident, per ad'), findsOneWidget);
      // Read-only shared app clock banner
      expect(find.textContaining('App Date & Time:'), findsOneWidget);

      // Scroll to request card
      await tester.scrollUntilVisible(
        find.text('Reject Payment'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Provider: Muhammad Tariq Mahmood Dairy & Fresh Farm Services'),
        findsOneWidget,
      );
      expect(
        find.text('Service: Pure Organic Full-Cream Buffalo Milk Morning Supply'),
        findsOneWidget,
      );
      expect(
        find.text('Status: Payment Submitted — Waiting for Admin Approval'),
        findsOneWidget,
      );
      expect(find.text('Duration: 15 days'), findsOneWidget);
      expect(find.text('Price per day: Rs. 100'), findsOneWidget);
      expect(find.text('Total amount: Rs. 1500'), findsOneWidget);
      expect(find.text("Admin's note:"), findsOneWidget);
      expect(
        find.text('Please ensure morning delivery timings are accurate.'),
        findsOneWidget,
      );
      expect(find.text('Approve & Activate'), findsOneWidget);
      expect(find.text('Reject Payment'), findsOneWidget);
    });

    testWidgets(
        'Admin Dashboard reflects shared AppClockService updates in real time',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: AdminDashboard(
            apiGet: (e, {queryParameters, headers}) => mockGet(
              const [],
              e,
              queryParameters: queryParameters,
              headers: headers,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      AppClockService.instance.setSimulatedNowForTest(
        DateTime(2027, 3, 15, 10, 30),
        version: 2,
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('15 Mar 2027'), findsOneWidget);
      expect(find.textContaining('10:30 AM'), findsOneWidget);

      // Restore current time
      AppClockService.instance.setSimulatedNowForTest(
        DateTime.now(),
        version: 3,
      );
    });

    test(
        'Backend ads use shared AppClock for daily view limits, expiry, backward clock safety, and preserved notification timestamps',
        () async {
      final Database db = LocalDatabaseManager.instance.openInMemory();
      addTearDown(db.close);
      final router = LocalBackendRouter.instance;

      // Set shared app clock to 2027-01-10 09:00:00Z
      AppClockHelper.updateAppDateTime(
        db,
        targetUtcMs: DateTime.utc(2027, 1, 10, 9, 0).millisecondsSinceEpoch,
        userId: 60,
        role: 'PROVIDER',
      );

      final adminId = db
          .select("SELECT user_id FROM Users WHERE UPPER(role) = 'ADMIN' LIMIT 1;")
          .first['user_id'] as int;

      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(60, 'Clock Provider', 'cp@test.local', 'pass', 'PROVIDER'),"
        "(61, 'Clock Resident', 'cr@test.local', 'pass', 'RESIDENT');",
      );
      db.execute(
        "INSERT INTO Addresses (user_id, latitude, longitude, area) VALUES "
        "(60, 31.5204, 74.3587, 'Gulberg'),"
        "(61, 31.5210, 74.3590, 'Gulberg');",
      );
      final subId = db.select("SELECT Id FROM SubService LIMIT 1;").first['Id'] as int;
      final offeringId = db
          .select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (60, ?, 10, 200, 1) RETURNING provider_id;",
            [subId],
          )
          .first['provider_id'] as int;

      await router.dispatchWithDb(
        db,
        'PUT',
        '/api/ads/settings',
        headers: {'x-user-id': '$adminId'},
        body: {'admin_user_id': adminId, 'price_per_day': 100, 'daily_display_limit': 1},
      );
      await router.dispatchWithDb(
        db,
        'POST',
        '/api/ads/wallet/add',
        headers: {'x-user-id': '60'},
        body: {'user_id': 60, 'amount': 500},
      );
      final reqRes = await router.dispatchWithDb(
        db,
        'POST',
        '/api/ads/requests',
        headers: {'x-user-id': '60'},
        body: {'provider_user_id': 60, 'provider_offering_id': offeringId, 'duration_days': 2},
      );
      final adReqId = reqRes.body['ad_request_id'] as int;
      final createdAt = db
          .select('SELECT created_at FROM AdvertisementRequests WHERE ad_request_id = ?;', [adReqId])
          .first['created_at']
          .toString();
      expect(createdAt, startsWith('2027-01-10'));

      await router.dispatchWithDb(
        db,
        'POST',
        '/api/ads/requests/$adReqId/review',
        headers: {'x-user-id': '$adminId'},
        body: {'admin_user_id': adminId, 'action': 'accept'},
      );
      await router.dispatchWithDb(
        db,
        'POST',
        '/api/ads/requests/$adReqId/pay',
        headers: {'x-user-id': '60'},
        body: {'provider_user_id': 60},
      );
      final appRes = await router.dispatchWithDb(
        db,
        'POST',
        '/api/ads/requests/$adReqId/payment-review',
        headers: {'x-user-id': '$adminId'},
        body: {'admin_user_id': adminId, 'action': 'approve'},
      );
      expect(appRes.body['activated_at'].toString(), startsWith('2027-01-10'));
      expect(appRes.body['expires_at'].toString(), startsWith('2027-01-12'));

      final activatedNotifBefore = db
          .select(
            "SELECT created_at FROM Notifications WHERE user_id = 60 AND notification_type = 'AdActivated' LIMIT 1;",
          )
          .first['created_at']
          .toString();

      // View 1 on Day 1 (2027-01-10) -> reaches limit of 1/day
      await router.dispatchWithDb(
        db,
        'POST',
        '/api/ads/requests/$adReqId/view',
        headers: {'x-user-id': '61'},
        body: {'resident_user_id': 61},
      );
      final day1After = await router.dispatchWithDb(
        db,
        'GET',
        '/api/ads/eligible',
        queryParameters: {'resident_id': '61'},
      );
      expect((day1After.body['ads'] as List).isEmpty, isTrue);

      // Advance shared clock to Day 2 (2027-01-11) -> daily view limit resets, ad still active!
      AppClockHelper.updateAppDateTime(
        db,
        targetUtcMs: DateTime.utc(2027, 1, 11, 9, 0).millisecondsSinceEpoch,
        userId: 60,
        role: 'PROVIDER',
      );
      final day2Ads = await router.dispatchWithDb(
        db,
        'GET',
        '/api/ads/eligible',
        queryParameters: {'resident_id': '61'},
      );
      expect((day2Ads.body['ads'] as List).length, 1);

      // Advance shared clock past expiry (2027-01-13) -> expires automatically
      AppClockHelper.updateAppDateTime(
        db,
        targetUtcMs: DateTime.utc(2027, 1, 13, 9, 0).millisecondsSinceEpoch,
        userId: 60,
        role: 'PROVIDER',
      );
      final expiredAds = await router.dispatchWithDb(
        db,
        'GET',
        '/api/ads/eligible',
        queryParameters: {'resident_id': '61'},
      );
      expect((expiredAds.body['ads'] as List).isEmpty, isTrue);
      expect(
        db
            .select('SELECT status FROM AdvertisementRequests WHERE ad_request_id = ?;', [adReqId])
            .first['status'],
        'Expired',
      );

      // Move shared clock BACKWARD to 2027-01-11 -> Expired ad does NOT reactivate, payment history untouched
      AppClockHelper.updateAppDateTime(
        db,
        targetUtcMs: DateTime.utc(2027, 1, 11, 9, 0).millisecondsSinceEpoch,
        userId: 61,
        role: 'RESIDENT',
      );
      final afterBack = await router.dispatchWithDb(
        db,
        'GET',
        '/api/ads/eligible',
        queryParameters: {'resident_id': '61'},
      );
      expect((afterBack.body['ads'] as List).isEmpty, isTrue);
      expect(
        db.select('SELECT COUNT(*) AS c FROM AdvertisementPayments;').first['c'],
        1,
      );

      // Original notification creation timestamp was NOT rewritten
      final activatedNotifAfter = db
          .select(
            "SELECT created_at FROM Notifications WHERE user_id = 60 AND notification_type = 'AdActivated' LIMIT 1;",
          )
          .first['created_at']
          .toString();
      expect(activatedNotifAfter, activatedNotifBefore);
    });
  });
}
