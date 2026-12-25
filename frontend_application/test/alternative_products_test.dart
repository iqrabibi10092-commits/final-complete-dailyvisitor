import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/local_backend/features/attendance_tracking_feature.dart';
import 'package:frontend_application/local_backend/helpers/app_helpers.dart';
import 'package:frontend_application/widgets/suggest_alternative_product_dialog.dart';
import 'package:sqlite3/sqlite3.dart';

void _seedFixture(Database db) {
  db.execute(
    "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
    "(20, 'MilkProvider', 'mp@ap.local', 'pass', 'PROVIDER'),"
    "(21, 'OtherProvider', 'op@ap.local', 'pass', 'PROVIDER'),"
    "(22, 'ResidentA', 'ra@ap.local', 'pass', 'RESIDENT'),"
    "(23, 'ResidentB', 'rb@ap.local', 'pass', 'RESIDENT');",
  );
  // Seed category items for Milkman and Newspaper (plus an unrelated category)
  db.execute(
    "INSERT INTO SubService (Id, name, service_name, unit) VALUES "
    "(80, 'Beflo Milk', 'Milkman', 'liter'),"
    "(81, 'Go & Go Milk', 'Milkman', 'liter'),"
    "(82, 'Morning Daily News', 'Newspaper', 'copy'),"
    "(83, 'Evening Express News', 'Newspaper', 'copy'),"
    "(84, 'Bulk Garbage Pickup', 'Garbage Collector', 'visit'),"
    "(85, 'Other Provider Milk', 'Milkman', 'liter');",
  );
  db.execute(
    "INSERT INTO ServiceProviders (provider_id, user_id, subservice_id, unit_price, service_radius_km, is_active) VALUES "
    "(300, 20, 80, 1500.0, 5, 1),"
    "(301, 20, 82, 300.0, 5, 1),"
    "(302, 21, 80, 1400.0, 5, 1),"
    "(303, 20, 81, 1650.0, 5, 0)," // Provider 20's INACTIVE Milkman offering (MUST appear)
    "(304, 20, 83, 320.0, 5, 1)," // Provider 20's ACTIVE Newspaper offering (MUST appear)
    "(305, 21, 85, 1300.0, 5, 1);" // Provider 21's offering (MUST NOT appear for Provider 20)
    ,
  );
  db.execute(
    "INSERT INTO ServiceRequests (request_id, resident_id, provider_id, sub_service_id, status, service_price, price_unit, selected_days) VALUES "
    "(600, 22, 300, 80, 'Accepted', 1500.0, 'liter', '{\"days\":[{\"day_title\":\"Tuesday\",\"quantity\":2}]}'),"
    "(601, 22, 301, 82, 'Accepted', 300.0, 'copy', '{\"days\":[{\"day_title\":\"Tuesday\",\"quantity\":1}]}');",
  );
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('dv_alt_prod_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test(
    'Generic Alternative Product Approval: category check, auth, approval gate, attendance/payment price lock & original subscription preservation',
    () async {
      final db = LocalDatabaseManager.instance.openAtPath(
        '${tempDir.path}/alt_prod.db',
      );
      addTearDown(() {
        try {
          db.close();
        } catch (_) {}
      });
      final router = LocalBackendRouter.instance;
      _seedFixture(db);
      AppClockHelper.updateAppDateTime(
        db,
        targetUtcMs: DateTime.parse('2026-12-22T09:00:00+05:00')
            .toUtc()
            .millisecondsSinceEpoch,
      );

      expect(
        db.select('PRAGMA user_version;').first['user_version'],
        greaterThanOrEqualTo(10),
      );

      // Options API returns ONLY Provider 20's own same-category offerings (Active & Inactive),
      // excluding other providers (85) and other categories (82, 83, 84).
      final optsResp = await router.dispatchWithDb(
        db,
        'GET',
        '/api/alternative-products/options',
        headers: {'x-user-id': '20'},
        queryParameters: {'request_id': '600', 'delivery_date': '2026-12-22'},
      );
      expect(optsResp.statusCode, 200);
      final optIds = (optsResp.body['options'] as List)
          .map((o) => o['sub_service_id'])
          .toList();
      expect(optIds, [81]); // Includes Provider 20's INACTIVE Milkman offering, excludes 85/84/82/83.

      // Cross-category substitution is rejected (403 not owned / 400 wrong category)
      final crossCat = await router.dispatchWithDb(
        db,
        'POST',
        '/api/alternative-products',
        headers: {'x-user-id': '20'},
        body: {
          'request_id': 600,
          'delivery_date': '2026-12-22',
          'alternative_sub_service_id': 84,
          'alternative_product_name': 'Bulk Garbage Pickup',
          'alternative_price': 500,
        },
      );
      expect(crossCat.statusCode, anyOf(400, 403));

      // 4. Unauthorized Provider cannot suggest an alternative
      final unauthProv = await router.dispatchWithDb(
        db,
        'POST',
        '/api/alternative-products',
        headers: {'x-user-id': '21'},
        body: {
          'request_id': 600,
          'delivery_date': '2026-12-22',
          'alternative_sub_service_id': 81,
          'alternative_product_name': 'Go & Go Milk',
          'alternative_price': 1650,
        },
      );
      expect(unauthProv.statusCode, 403);

      // 1. Provider suggests same-category Milk alternative (Beflo -> Go & Go)
      final milkSugg = await router.dispatchWithDb(
        db,
        'POST',
        '/api/alternative-products',
        headers: {'x-user-id': '20'},
        body: {
          'request_id': 600,
          'delivery_date': '2026-12-22',
          'alternative_sub_service_id': 81,
          'alternative_product_name': 'Go & Go Milk',
          'alternative_price': 1650,
          'original_price': 1, // ignored: server resolves authoritative 1500
          'price_difference': -999, // ignored: server computes +150
          'explanation': 'Beflo stock finished today',
        },
      );
      expect(milkSugg.statusCode, 201);
      final sId = milkSugg.body['suggestion']['suggestion_id'] as int;
      expect(milkSugg.body['suggestion']['original_price'], 1500.0);
      expect(milkSugg.body['suggestion']['alternative_price'], 1650.0);
      expect(milkSugg.body['suggestion']['price_difference'], 150.0);
      expect(milkSugg.body['suggestion']['quantity'], 2.0);
      expect(milkSugg.body['suggestion']['status'], 'Pending');

      // 18. Duplicate active Pending suggestion is prevented (409)
      final dupSugg = await router.dispatchWithDb(
        db,
        'POST',
        '/api/alternative-products',
        headers: {'x-user-id': '20'},
        body: {
          'request_id': 600,
          'delivery_date': '2026-12-22',
          'alternative_sub_service_id': 81,
          'alternative_product_name': 'Go & Go Milk',
          'alternative_price': 1700,
        },
      );
      expect(dupSugg.statusCode, 409);

      // 5. Resident receives AlternativeProposed notification
      final notifRes = db.select(
        "SELECT notification_type, related_notification_id FROM Notifications WHERE user_id = 22 AND notification_type = 'AlternativeProposed';",
      );
      expect(notifRes.length, 1);
      expect(notifRes.first['related_notification_id'], sId);

      // 8. Another Resident (23) cannot approve/reject
      final wrongRes = await router.dispatchWithDb(
        db,
        'POST',
        '/api/alternative-products/$sId/respond',
        headers: {'x-user-id': '23'},
        body: {'action': 'approve'},
      );
      expect(wrongRes.statusCode, 403);

      // 9. Pending replacement CANNOT be delivered (409)
      final blockedPending = AttendanceService.markProviderCompleted(
        db,
        requestId: 600,
        deliveryDate: '2026-12-22',
        providerUserId: 20,
        deliverAsAlternative: true,
        alternativeSuggestionId: sId,
      );
      expect(blockedPending['ok'], isFalse);
      expect(blockedPending['statusCode'], 409);

      // 7. Resident REJECTS first suggestion
      final rejRes = await router.dispatchWithDb(
        db,
        'POST',
        '/api/alternative-products/$sId/respond',
        headers: {'x-user-id': '22'},
        body: {'action': 'reject'},
      );
      expect(rejRes.statusCode, 200);
      expect(rejRes.body['suggestion']['status'], 'Rejected');

      // Double-response is blocked (409)
      final doubleResp = await router.dispatchWithDb(
        db,
        'POST',
        '/api/alternative-products/$sId/respond',
        headers: {'x-user-id': '22'},
        body: {'action': 'approve'},
      );
      expect(doubleResp.statusCode, 409);

      // 10. Rejected replacement CANNOT be delivered (409)
      final blockedRejected = AttendanceService.markProviderCompleted(
        db,
        requestId: 600,
        deliveryDate: '2026-12-22',
        providerUserId: 20,
        deliverAsAlternative: true,
        alternativeSuggestionId: sId,
      );
      expect(blockedRejected['ok'], isFalse);
      expect(blockedRejected['statusCode'], 409);

      // 19. Rejected history is preserved AND Provider can submit a new suggestion
      final milkSugg2 = await router.dispatchWithDb(
        db,
        'POST',
        '/api/alternative-products',
        headers: {'x-user-id': '20'},
        body: {
          'request_id': 600,
          'delivery_date': '2026-12-22',
          'alternative_sub_service_id': 81,
          'alternative_product_name': 'Go & Go Milk Premium',
          'alternative_price': 1600,
        },
      );
      expect(milkSugg2.statusCode, 201);
      final sId2 = milkSugg2.body['suggestion']['suggestion_id'] as int;

      // 6. Resident APPROVES second suggestion
      final appRes = await router.dispatchWithDb(
        db,
        'POST',
        '/api/alternative-products/$sId2/respond',
        headers: {'x-user-id': '22'},
        body: {'action': 'approve'},
      );
      expect(appRes.statusCode, 200);
      expect(appRes.body['suggestion']['status'], 'Approved');

      // 12 & 13. Complete with approved alternative -> locks name & price into DeliveryAttendances
      final comp = AttendanceService.markProviderCompleted(
        db,
        requestId: 600,
        deliveryDate: '2026-12-22',
        providerUserId: 20,
        deliverAsAlternative: true,
        alternativeSuggestionId: sId2,
        deliveredProductName: 'Go & Go Milk Premium',
      );
      expect(comp['ok'], isTrue);
      final att = comp['attendance'] as Map<String, dynamic>;
      expect(att['service_name'], 'Go & Go Milk Premium');
      expect(att['unit_price'], 1600.0);
      expect(att['billable_quantity'], 2.0);

      // 14. Confirm delivery -> Payment uses locked alternative price (2 * 1600 = 3200)
      db.execute(
        "UPDATE DeliveryAttendances SET attendance_status = 'Confirmed' WHERE attendance_id = ?;",
        [att['attendance_id']],
      );
      final srRow = db.select(
        'SELECT * FROM ServiceRequests WHERE request_id = 600;',
      );
      final payId = AttendanceService.syncBillablePaymentInTransaction(
        db,
        Map<String, dynamic>.from(srRow.first),
        '2026-12-22',
      );
      expect(payId, isNotNull);
      final payRow = db.select(
        'SELECT amount, unit_price FROM Payments WHERE payment_id = ?;',
        [payId],
      );
      expect(payRow.first['amount'], 3200.0);

      // 15 & 16 & 17. Original subscription unchanged (still sub_service_id 80, price 1500, qty 2)
      expect(srRow.first['sub_service_id'], 80);
      expect(srRow.first['service_price'], 1500.0);
      expect(
        db
            .select(
              'SELECT COUNT(*) AS c FROM AlternativeProductSuggestions WHERE request_id = 600;',
            )
            .first['c'],
        2,
      );

      // 2. Newspaper category also works generically
      final newsSugg = await router.dispatchWithDb(
        db,
        'POST',
        '/api/alternative-products',
        headers: {'x-user-id': '20'},
        body: {
          'request_id': 601,
          'delivery_date': '2026-12-22',
          'alternative_sub_service_id': 83,
          'alternative_product_name': 'Evening Express News',
          'alternative_price': 320,
        },
      );
      expect(newsSugg.statusCode, 201);
      expect(newsSugg.body['suggestion']['service_category'], 'Newspaper');
      expect(newsSugg.body['suggestion']['price_difference'], 20.0);

      // 11. Original product can still be delivered when alternative is Pending
      final origComp = AttendanceService.markProviderCompleted(
        db,
        requestId: 601,
        deliveryDate: '2026-12-22',
        providerUserId: 20,
        deliverAsAlternative: false,
      );
      expect(origComp['ok'], isTrue);
      expect(origComp['attendance']['service_name'], 'Morning Daily News');
      expect(origComp['attendance']['unit_price'], 300.0);

      // Multi-day suggestion: Resident 22 has request 600 scheduled on Tuesday ONLY.
      // Selecting range 2026-12-28 (Mon) .. 2027-01-05 (Tue) must create records ONLY
      // for the scheduled Tuesdays (2026-12-29 & 2027-01-05), never Mon/Wed/Thu/etc.
      final rangeResp = await router.dispatchWithDb(
        db,
        'POST',
        '/api/alternative-products',
        headers: {'x-user-id': '20'},
        body: {
          'request_id': 600,
          'from_date': '2026-12-28',
          'to_date': '2027-01-05',
          'alternative_sub_service_id': 81,
          'alternative_product_name': 'Go & Go Milk',
          'alternative_price': 1650,
        },
      );
      expect(rangeResp.statusCode, 201);
      final createdDates = List<String>.from(rangeResp.body['created_dates'] as List);
      expect(createdDates, ['2026-12-29', '2027-01-05']);

      // Approving 2026-12-29 must NOT approve 2027-01-05!
      final rangeList = rangeResp.body['suggestions'] as List;
      final dec29Id = rangeList.first['suggestion_id'] as int;
      final jan05Id = rangeList.last['suggestion_id'] as int;
      final appDec29 = await router.dispatchWithDb(
        db,
        'POST',
        '/api/alternative-products/$dec29Id/respond',
        headers: {'x-user-id': '22'},
        body: {'action': 'approve'},
      );
      expect(appDec29.statusCode, 200);
      expect(
        db
            .select(
              'SELECT status FROM AlternativeProductSuggestions WHERE suggestion_id = ?;',
              [jan05Id],
            )
            .first['status'],
        'Pending',
      );
    },
  );

  testWidgets('SuggestAlternativeProductDialog shows live diff and submits', (
    tester,
  ) async {
    Map<String, dynamic>? sent;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SuggestAlternativeProductDialog(
            requestId: 600,
            deliveryDate: '2026-12-22',
            apiGet: (endpoint, {queryParameters, headers}) async => {
              'success': true,
              'service_category': 'Milkman',
              'original_product': {
                'sub_service_id': 80,
                'product_name': 'Beflo Milk',
                'quantity': 2,
                'price_unit': 'liter',
                'original_price': 1500,
              },
              'options': [
                {
                  'sub_service_id': 81,
                  'product_name': 'Go & Go Milk',
                  'provider_price': 1650,
                },
              ],
            },
            apiPost: (endpoint, {body, headers}) async {
              sent = body;
              return {'success': true, 'suggestion': body};
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('alt_product_name_field')),
      'Go & Go Milk',
    );
    await tester.enterText(
      find.byKey(const Key('alt_product_price_field')),
      '1650',
    );
    await tester.pump();
    expect(find.text('Price Difference: +Rs. 150'), findsOneWidget);
    await tester.tap(find.byKey(const Key('alt_product_submit_btn')));
    await tester.pumpAndSettle();
    expect(sent?['alternative_product_name'], 'Go & Go Milk');
    expect(sent?['alternative_price'], 1650.0);
  });
}
