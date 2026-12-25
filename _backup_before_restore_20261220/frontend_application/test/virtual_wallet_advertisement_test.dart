import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/advertisement_payment_screen.dart';
import 'package:frontend_application/services/ad_feature_config.dart';
import 'package:frontend_application/services/global.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('Offline Virtual Wallet & Advertisement Payment', () {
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

    late int adminId;
    late int p1Id;
    late int p2Id;
    late int p1OfferingId;
    late int subserviceId;

    setUp(() {
      debugSetAdvertisementFeatureOverride(true);
      db = LocalDatabaseManager.instance.openInMemory();
      adminId = db
          .select("SELECT user_id FROM Users WHERE UPPER(role) = 'ADMIN' LIMIT 1;")
          .first['user_id'] as int;

      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(20, 'Provider One', 'p1_w@test.local', 'pass', 'PROVIDER'),"
        "(21, 'Provider Two', 'p2_w@test.local', 'pass', 'PROVIDER');",
      );
      p1Id = 20;
      p2Id = 21;

      subserviceId = db.select("SELECT Id FROM SubService LIMIT 1;").first['Id'] as int;
      p1OfferingId = db
          .select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (?, ?, 10, 200, 1) RETURNING provider_id;",
            [p1Id, subserviceId],
          )
          .first['provider_id'] as int;
    });

    tearDown(() {
      debugSetAdvertisementFeatureOverride(null);
      db.close();
    });

    Future<int> createAcceptedAdRequest({int durationDays = 10}) async {
      await callApi(
        'PUT',
        '/api/ads/settings',
        headers: {'x-user-id': '$adminId'},
        body: {
          'admin_user_id': adminId,
          'price_per_day': 100,
          'daily_display_limit': 2,
        },
      );
      final reqRes = await callApi(
        'POST',
        '/api/ads/requests',
        headers: {'x-user-id': '$p1Id'},
        body: {
          'provider_user_id': p1Id,
          'provider_offering_id': p1OfferingId,
          'duration_days': durationDays,
        },
      );
      final adReqId = reqRes['body']['ad_request_id'] as int;
      await callApi(
        'POST',
        '/api/ads/requests/$adReqId/review',
        headers: {'x-user-id': '$adminId'},
        body: {
          'admin_user_id': adminId,
          'action': 'accept',
          'message': 'Accepted by Admin',
        },
      );
      return adReqId;
    }

    test('Add virtual balance validates positive amounts and isolates providers', () async {
      expect(
        (await callApi('POST', '/api/ads/wallet/add',
                headers: {'x-user-id': '$p1Id'},
                body: {'user_id': p1Id, 'amount': 0}))['status'],
        400,
      );
      expect(
        (await callApi('POST', '/api/ads/wallet/add',
                headers: {'x-user-id': '$p1Id'},
                body: {'user_id': p1Id, 'amount': -500}))['status'],
        400,
      );

      final addP1 = await callApi(
        'POST',
        '/api/ads/wallet/add',
        headers: {'x-user-id': '$p1Id'},
        body: {'user_id': p1Id, 'amount': 2500},
      );
      expect(addP1['status'], 200);
      expect(addP1['body']['balance'], 2500.0);

      final p2Wallet = await callApi(
        'GET',
        '/api/ads/wallet',
        headers: {'x-user-id': '$p2Id'},
        query: {'user_id': '$p2Id'},
      );
      expect(p2Wallet['body']['balance'], 0.0);
    });

    test('Insufficient balance blocks payment without creating payment row', () async {
      final adReqId = await createAcceptedAdRequest(durationDays: 10); // Rs. 1000
      await callApi(
        'POST',
        '/api/ads/wallet/add',
        headers: {'x-user-id': '$p1Id'},
        body: {'user_id': p1Id, 'amount': 400},
      );

      final payRes = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/pay',
        headers: {'x-user-id': '$p1Id'},
        body: {'provider_user_id': p1Id},
      );
      expect(payRes['status'], 400);
      expect(payRes['body']['insufficient_balance'], isTrue);
      expect(
        db.select('SELECT COUNT(*) AS c FROM AdvertisementPayments;').first['c'],
        0,
      );
      expect(
        db.select('SELECT balance FROM VirtualWallets WHERE user_id = ?;', [p1Id]).first['balance'],
        400.0,
      );
    });

    test('Atomic payment, duplicate guard, reject refunds exactly once, resubmit & approve activates ad', () async {
      final adReqId = await createAcceptedAdRequest(durationDays: 10); // Rs. 1000
      await callApi(
        'POST',
        '/api/ads/wallet/add',
        headers: {'x-user-id': '$p1Id'},
        body: {'user_id': p1Id, 'amount': 1500},
      );

      // Successful payment deducts 1000 -> remaining 500
      final pay1 = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/pay',
        headers: {'x-user-id': '$p1Id'},
        body: {'provider_user_id': p1Id},
      );
      expect(pay1['status'], 201);
      expect(pay1['body']['wallet_balance'], 500.0);
      expect(pay1['body']['message'], 'Payment submitted — waiting for Admin approval.');

      // Duplicate tap/retry blocked without second deduction
      final dupPay = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/pay',
        headers: {'x-user-id': '$p1Id'},
        body: {'provider_user_id': p1Id},
      );
      expect(dupPay['status'], 409);
      expect(
        db.select('SELECT balance FROM VirtualWallets WHERE user_id = ?;', [p1Id]).first['balance'],
        500.0,
      );

      // Admin rejects -> exact refund 1000 -> back to 1500
      final rej1 = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/payment-review',
        headers: {'x-user-id': '$adminId'},
        body: {
          'admin_user_id': adminId,
          'action': 'reject',
          'reason': 'Please verify details',
        },
      );
      expect(rej1['status'], 200);
      expect(rej1['body']['refunded'], isTrue);
      expect(rej1['body']['refunded_amount'], 1000.0);
      expect(rej1['body']['wallet_balance'], 1500.0);

      // Repeated reject blocked (409) and no double refund
      final rej2 = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/payment-review',
        headers: {'x-user-id': '$adminId'},
        body: {'admin_user_id': adminId, 'action': 'reject'},
      );
      expect(rej2['status'], 409);
      expect(
        db.select('SELECT balance FROM VirtualWallets WHERE user_id = ?;', [p1Id]).first['balance'],
        1500.0,
      );

      // Resubmit on same request -> deducts 1000 -> remaining 500
      final pay2 = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/pay',
        headers: {'x-user-id': '$p1Id'},
        body: {'provider_user_id': p1Id},
      );
      expect(pay2['status'], 201);
      expect(pay2['body']['wallet_balance'], 500.0);

      // Admin approves -> ad Active
      final approve = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/payment-review',
        headers: {'x-user-id': '$adminId'},
        body: {'admin_user_id': adminId, 'action': 'approve'},
      );
      expect(approve['status'], 200);
      expect(approve['body']['status'], 'Active');
      expect(db.select('PRAGMA foreign_key_check;'), isEmpty);
    });

    test('Older pre-wallet payment records are NOT silently charged or refunded', () async {
      final adReqId = await createAcceptedAdRequest(durationDays: 5); // Rs. 500
      // Simulate legacy pre-v4 payment row with NO AD_PAYMENT_HOLD ledger row
      db.execute(
        "INSERT INTO AdvertisementPayments (ad_request_id, provider_user_id, amount, payment_mode, status, submitted_at) "
        "VALUES (?, ?, 500, 'SIMULATED', 'Submitted', '2026-12-01T00:00:00.000Z');",
        [adReqId, p1Id],
      );
      db.execute(
        "UPDATE AdvertisementRequests SET status = 'Payment Submitted — Waiting for Admin Approval' WHERE ad_request_id = ?;",
        [adReqId],
      );
      await callApi(
        'POST',
        '/api/ads/wallet/add',
        headers: {'x-user-id': '$p1Id'},
        body: {'user_id': p1Id, 'amount': 1000},
      );

      final rejLegacy = await callApi(
        'POST',
        '/api/ads/requests/$adReqId/payment-review',
        headers: {'x-user-id': '$adminId'},
        body: {'admin_user_id': adminId, 'action': 'reject', 'reason': 'Legacy test'},
      );
      expect(rejLegacy['status'], 200);
      expect(rejLegacy['body']['refunded'], isFalse);
      // Balance must remain untouched at Rs. 1000 (no phantom refund!)
      expect(
        db.select('SELECT balance FROM VirtualWallets WHERE user_id = ?;', [p1Id]).first['balance'],
        1000.0,
      );
    });

    test('Virtual wallet balance persists across database close and reopen', () async {
      final tmpDir = Directory.systemTemp.createTempSync('dv_wallet_persist_');
      try {
        final dbPath = p.join(tmpDir.path, 'wallet_test.db');
        final opened = LocalDatabaseManager.instance.openAtPath(dbPath);
        opened.execute(
          "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
          "(30, 'Persist Provider', 'pp@test.local', 'pass', 'PROVIDER');",
        );
        await router.dispatchWithDb(
          opened,
          'POST',
          '/api/ads/wallet/add',
          headers: {'x-user-id': '30'},
          body: {'user_id': 30, 'amount': 3200},
        );
        opened.close();

        final reopened = LocalDatabaseManager.instance.openAtPath(dbPath);
        final res = await router.dispatchWithDb(
          reopened,
          'GET',
          '/api/ads/wallet',
          headers: {'x-user-id': '30'},
          queryParameters: {'user_id': '30'},
        );
        expect(res.body['balance'], 3200.0);
        expect((res.body['transactions'] as List).length, 1);
        expect(reopened.select('PRAGMA foreign_key_check;'), isEmpty);
        reopened.close();
      } finally {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      }
    });

    testWidgets('AdvertisementPaymentScreen shows balance, Add Balance works, prevents double tap',
        (tester) async {
      final prevUser = currentUser;
      currentUser = UserModel(
        userId: 20,
        userName: 'Provider One',
        userEmail: 'p1_w@test.local',
        userPassword: '',
        gender: 'Male',
        contactNo: '0300',
        role: 'PROVIDER',
      );
      addTearDown(() => currentUser = prevUser);

      final payCompleter = Completer<Map<String, dynamic>>();
      int payCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: AdvertisementPaymentScreen(
            adRequestId: 99,
            apiGet: (e, {queryParameters, headers}) async => {
              'success': true,
              'ad_request_id': 99,
              'service_name': 'Fresh Milk',
              'duration_days': 15,
              'amount': 1500.0,
              'wallet_balance': 500.0,
              'remaining_balance': -1000.0,
              'can_pay': true,
              'status': 'Waiting for Demo Payment',
            },
            apiPost: (e, {body, headers}) async {
              if (e.endsWith('/wallet/add')) {
                return {'success': true, 'balance': 2500.0};
              }
              payCalls++;
              return payCompleter.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Fresh Milk'), findsOneWidget);
      expect(find.text('15 days'), findsOneWidget);
      expect(find.text('Rs. 1500'), findsOneWidget);
      expect(find.text('Insufficient balance'), findsOneWidget);

      // Add Balance dialog updates wallet cleanly without controller disposal crash
      await tester.tap(find.text('Add Balance'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '2000');
      await tester.tap(find.text('Add Virtual Funds'));
      await tester.pumpAndSettle();

      expect(find.text('Rs. 2500'), findsOneWidget);
      expect(find.text('Rs. 1000'), findsOneWidget);

      // Tap Pay Rs. 1500 once -> shows Processing... and blocks duplicate tap
      await tester.tap(find.text('Pay Rs. 1500'));
      await tester.pump();
      expect(find.text('Processing...'), findsOneWidget);
      await tester.tap(find.text('Processing...'), warnIfMissed: false);
      await tester.pump();

      payCompleter.complete({
        'success': true,
        'wallet_balance': 1000.0,
        'message': 'Payment submitted — waiting for Admin approval.',
      });
      await tester.pumpAndSettle();
      expect(payCalls, 1);
    });
  });
}
