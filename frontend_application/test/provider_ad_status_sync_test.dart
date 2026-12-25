import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/local_backend/helpers/app_helpers.dart';
import 'package:frontend_application/models/provider_service_settings_model.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/add_new_service.dart';
import 'package:frontend_application/screens/provider/provider_notifications.dart';
import 'package:frontend_application/services/ad_feature_config.dart';
import 'package:frontend_application/services/global.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('Provider Advertisement Status Consistency', () {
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
      debugSetAdvertisementFeatureOverride(true);
      tmpDir = Directory.systemTemp.createTempSync('dv_ad_status_sync_');
      db = LocalDatabaseManager.instance.openAtPath(p.join(tmpDir.path, 'sync.db'));
    });

    tearDown(() {
      debugSetAdvertisementFeatureOverride(null);
      LocalDatabaseManager.instance.close();
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    test('Admin approval -> Provider & Admin see Active, wrong provider isolated, pending/rejected/expired accurate, persists across reopen', () async {
      final adminId = db
          .select("SELECT user_id FROM Users WHERE UPPER(role) = 'ADMIN' LIMIT 1;")
          .first['user_id'] as int;

      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(40, 'Owner Provider', 'op@test.local', 'pass', 'PROVIDER'),"
        "(41, 'Other Provider', 'other@test.local', 'pass', 'PROVIDER'),"
        "(42, 'Far Resident', 'fr@test.local', 'pass', 'RESIDENT');",
      );
      db.execute(
        "INSERT INTO Addresses (user_id, latitude, longitude, area) VALUES "
        "(40, 31.5204, 74.3587, 'Lahore'),"
        "(42, 32.1877, 74.1945, 'Gujranwala');",
      );
      final subId = db.select('SELECT Id FROM SubService LIMIT 1;').first['Id'] as int;
      final offeringId = db
          .select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (40, ?, 5, 200, 1) RETURNING provider_id;",
            [subId],
          )
          .first['provider_id'] as int;

      AppClockHelper.updateAppDateTime(
        db,
        targetUtcMs: DateTime.utc(2027, 2, 1, 9, 0).millisecondsSinceEpoch,
        userId: adminId,
        role: 'ADMIN',
      );
      await callApi(
        'PUT',
        '/api/ads/settings',
        headers: {'x-user-id': '$adminId'},
        body: {'admin_user_id': adminId, 'price_per_day': 100, 'daily_display_limit': 1},
      );
      await callApi(
        'POST',
        '/api/ads/wallet/add',
        headers: {'x-user-id': '40'},
        body: {'user_id': 40, 'amount': 2000},
      );

      final createRes = await callApi(
        'POST',
        '/api/ads/requests',
        headers: {'x-user-id': '40'},
        body: {'provider_user_id': 40, 'provider_offering_id': offeringId, 'duration_days': 3},
      );
      final adReqId = createRes['body']['ad_request_id'] as int;

      // Pending must NOT be Active
      var pView = await callApi('GET', '/api/ads/requests', query: {'user_id': '40'}, headers: {'x-user-id': '40'});
      expect((pView['body']['requests'] as List).first['status'], 'Pending Admin Review');

      await callApi(
        'POST',
        '/api/ads/requests/$adReqId/review',
        headers: {'x-user-id': '$adminId'},
        body: {'admin_user_id': adminId, 'action': 'accept'},
      );
      await callApi(
        'POST',
        '/api/ads/requests/$adReqId/pay',
        headers: {'x-user-id': '40'},
        body: {'provider_user_id': 40},
      );

      // Payment submitted is still NOT Active
      pView = await callApi('GET', '/api/ads/requests', query: {'user_id': '40'}, headers: {'x-user-id': '40'});
      expect((pView['body']['requests'] as List).first['status'], 'Payment Submitted — Waiting for Admin Approval');

      // Admin approves -> Active
      await callApi(
        'POST',
        '/api/ads/requests/$adReqId/payment-review',
        headers: {'x-user-id': '$adminId'},
        body: {'admin_user_id': adminId, 'action': 'approve'},
      );

      // Both Admin & correct Provider see Active
      final adminView = await callApi('GET', '/api/ads/requests', query: {'user_id': '$adminId'}, headers: {'x-user-id': '$adminId'});
      expect((adminView['body']['requests'] as List).first['status'], 'Active');
      pView = await callApi('GET', '/api/ads/requests', query: {'user_id': '40'}, headers: {'x-user-id': '40'});
      expect((pView['body']['requests'] as List).first['status'], 'Active');
      expect((pView['body']['requests'] as List).first['provider_offering_id'], offeringId);

      // Wrong provider sees nothing
      final otherView = await callApi('GET', '/api/ads/requests', query: {'user_id': '41'}, headers: {'x-user-id': '41'});
      expect((otherView['body']['requests'] as List).isEmpty, isTrue);

      // Out-of-radius resident does NOT affect Provider's Active campaign status
      final farAds = await callApi('GET', '/api/ads/eligible', query: {'resident_id': '42'});
      expect((farAds['body']['ads'] as List).isEmpty, isTrue);
      pView = await callApi('GET', '/api/ads/requests', query: {'user_id': '40'}, headers: {'x-user-id': '40'});
      expect((pView['body']['requests'] as List).first['status'], 'Active');

      // Activation notification exists for correct Provider
      final actNotifs = db.select(
        "SELECT title FROM Notifications WHERE user_id = 40 AND notification_type = 'AdActivated';",
      );
      expect(actNotifs.length, 1);

      // Reopen DB -> Active persists
      final dbPath = p.join(tmpDir.path, 'sync.db');
      LocalDatabaseManager.instance.close();
      db = LocalDatabaseManager.instance.openAtPath(dbPath);
      pView = await callApi('GET', '/api/ads/requests', query: {'user_id': '40'}, headers: {'x-user-id': '40'});
      expect((pView['body']['requests'] as List).first['status'], 'Active');

      // Advance past expiry -> Expired (not Active)
      AppClockHelper.updateAppDateTime(
        db,
        targetUtcMs: DateTime.utc(2027, 2, 10, 9, 0).millisecondsSinceEpoch,
        userId: adminId,
        role: 'ADMIN',
      );
      pView = await callApi('GET', '/api/ads/requests', query: {'user_id': '40'}, headers: {'x-user-id': '40'});
      expect((pView['body']['requests'] as List).first['status'], 'Expired');
    });

    testWidgets('Edit Service screen shows Active advertisement status from saved backend data', (tester) async {
      final prevUser = currentUser;
      currentUser = UserModel(
        userId: 40,
        userName: 'Owner Provider',
        userEmail: 'op@test.local',
        userPassword: '',
        gender: 'Male',
        contactNo: '0300',
        role: 'PROVIDER',
        serviceName: 'Milkman',
      );
      addTearDown(() => currentUser = prevUser);

      await tester.pumpWidget(
        MaterialApp(
          home: AddNewService(
            serviceType: 'Milkman',
            existingService: ProviderServiceSettingsModel(
              providerId: 77,
              subserviceId: 1,
              subserviceName: 'Fresh Milk',
              unit: 'liter',
              serviceRadiusKm: 10,
              unitPrice: 200,
              isActive: true,
              dayShifts: {'Monday': [1]},
              shiftLabels: {1: 'Morning'},
            ),
            apiGet: (endpoint) async {
              if (endpoint.contains('/api/ads/requests')) {
                return {
                  'success': true,
                  'requests': [
                    {
                      'ad_request_id': 5,
                      'provider_offering_id': 77,
                      'status': 'Active',
                      'duration_days': 15,
                      'calculated_amount': 1500,
                      'final_amount': 1500,
                      'activated_at': '2027-02-01T09:00:00.000Z',
                      'expires_at': '2027-02-16T09:00:00.000Z',
                    },
                  ],
                };
              }
              if (endpoint.contains('/shifts')) {
                return {
                  'success': true,
                  'shifts': [{'shift_id': 1, 'title': 'Morning', 'from_time': '06:00', 'to_time': '09:00'}],
                };
              }
              if (endpoint.contains('/services') || endpoint.contains('/subservices')) {
                return {
                  'success': true,
                  'subservices': [{'Id': 1, 'name': 'Fresh Milk', 'service_name': 'Milkman', 'unit': 'liter'}],
                };
              }
              return {'success': true};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Advertisement Status'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Advertisement Status'), findsOneWidget);
      expect(find.text('Active'), findsOneWidget);
      expect(find.text('Duration: 15 days'), findsOneWidget);
      expect(find.text('Total amount: Rs. 1500'), findsOneWidget);
      expect(find.text('Request Advertisement'), findsNothing);
    });

    testWidgets('ProviderNotifications shows Status: Active instead of stale Submit Payment Confirmation button', (tester) async {
      final prevUser = currentUser;
      currentUser = UserModel(
        userId: 40,
        userName: 'Owner Provider',
        userEmail: 'op@test.local',
        userPassword: '',
        gender: 'Male',
        contactNo: '0300',
        role: 'PROVIDER',
      );
      addTearDown(() => currentUser = prevUser);

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderNotifications(
            apiGet: (endpoint, {queryParameters, headers}) async {
              if (endpoint.contains('/api/ads/requests')) {
                return {
                  'success': true,
                  'requests': [
                    {'ad_request_id': 5, 'status': 'Active'},
                  ],
                };
              }
              return {
                'success': true,
                'notifications': [
                  {
                    'notification_id': 1,
                    'notification_type': 'AdPaymentRequested',
                    'title': 'Payment Required',
                    'message': 'Your advertisement request has been accepted.',
                    'related_notification_id': 5,
                    'is_read': 1,
                    'created_at': '2027-02-01T09:00:00.000Z',
                  },
                ],
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Status: Active'), findsOneWidget);
      expect(find.text('Submit Payment Confirmation'), findsNothing);
    });
  });
}
