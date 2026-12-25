import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/local_backend/features/attendance_tracking_feature.dart';
import 'package:frontend_application/local_backend/features/price_revisions_feature.dart';
import 'package:frontend_application/local_backend/features/resident_my_services_feature.dart';
import 'package:frontend_application/local_backend/features/resident_requests_feature.dart';
import 'package:frontend_application/local_backend/helpers/app_helpers.dart';
import 'package:frontend_application/screens/provider/provider_price_revisions_screen.dart';
import 'package:frontend_application/screens/resident/resident_price_revisions_screen.dart';
import 'package:sqlite3/sqlite3.dart';

Map<String, int> _seedPriceFixture(Database db) {
  db.execute(
    "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
    "(10, 'AdminUser', 'admin@pr.local', 'pass', 'ADMIN'),"
    "(20, 'Ayesha', 'r1@pr.local', 'pass', 'RESIDENT'),"
    "(21, 'Fatima', 'r2@pr.local', 'pass', 'RESIDENT'),"
    "(22, 'Unrelated', 'r3@pr.local', 'pass', 'RESIDENT'),"
    "(30, 'ProviderOne', 'p1@pr.local', 'pass', 'PROVIDER'),"
    "(31, 'ProviderTwo', 'p2@pr.local', 'pass', 'PROVIDER');",
  );
  final subs = db.select('SELECT Id, name FROM SubService LIMIT 2;');
  final sub1 = subs[0]['Id'] as int;
  final sub2 = subs[1]['Id'] as int;

  final off1 =
      db.select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (30, ?, 10, 1500, 1) RETURNING provider_id;",
            [sub1],
          ).first['provider_id']
          as int;
  final off2 =
      db.select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (31, ?, 10, 800, 1) RETURNING provider_id;",
            [sub2],
          ).first['provider_id']
          as int;

  // Resident 20 subscribed actively to Provider 30 (sub1)
  final req1 =
      db.select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, service_price, selected_days) "
            "VALUES (20, ?, ?, 'Accepted', 1500, '{}') RETURNING request_id;",
            [off1, sub1],
          ).first['request_id']
          as int;

  // Resident 21 has an INACTIVE/Cancelled subscription to Provider 30 (must NOT be notified)
  db.execute(
    "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, service_price, selected_days) "
    "VALUES (21, ?, ?, 'Rejected', 1500, '{}');",
    [off1, sub1],
  );

  // Resident 22 subscribed to Provider 31 (different provider, must NOT be notified by P30)
  db.execute(
    "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, service_price, selected_days) "
    "VALUES (22, ?, ?, 'Accepted', 800, '{}');",
    [off2, sub2],
  );

  // Historical confirmed delivery with original price 1500
  db.execute(
    "INSERT INTO DeliveryAttendances (request_id, resident_id, provider_user_id, service_name, delivery_date, billable_quantity, unit_price, attendance_status) "
    "VALUES (?, 20, 30, 'Service', '2026-12-20', 1, 1500, 'Confirmed');",
    [req1],
  );

  return {'off1': off1, 'off2': off2, 'req1': req1};
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('dv_price_rev_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('Service Price Revisions Backend, Notifications & Effective Dates', () {
    test('Complete lifecycle: validation, auth, advance Rs. notifications, multiple revisions, restart & historical protection', () async {
      final dbPath = '${tempDir.path}/price_rev.db';
      var db = LocalDatabaseManager.instance.openAtPath(dbPath);
      final router = LocalBackendRouter.instance;
      final ids = _seedPriceFixture(db);
      final off1 = ids['off1']!;
      final off2 = ids['off2']!;

      // Pin shared App Clock to 2026-12-22
      AppClockHelper.updateAppDateTime(
        db,
        targetUtcMs: DateTime.parse('2026-12-22T09:00:00+05:00').toUtc().millisecondsSinceEpoch,
      );
      expect(
        db.select('PRAGMA user_version;').first['user_version'],
        greaterThanOrEqualTo(8),
      );
      expect(db.select('PRAGMA foreign_key_check;'), isEmpty);

      // Admin has ZERO access (403)
      final adminBlocked = await router.dispatchWithDb(
        db,
        'GET',
        '/api/price-revisions/provider',
        headers: {'x-user-id': '10'},
      );
      expect(adminBlocked.statusCode, 403);

      // Provider 30 cannot revise Provider 31's service (403)
      final wrongProv = await router.dispatchWithDb(
        db,
        'POST',
        '/api/price-revisions',
        headers: {'x-user-id': '30'},
        body: {
          'provider_offering_id': off2,
          'new_price': 1000,
          'effective_date': '2027-01-01',
        },
      );
      expect(wrongProv.statusCode, 403);

      // Invalid price / past date rejected (400)
      final badPrice = await router.dispatchWithDb(
        db,
        'POST',
        '/api/price-revisions',
        headers: {'x-user-id': '30'},
        body: {
          'provider_offering_id': off1,
          'new_price': 0,
          'effective_date': '2027-01-01',
        },
      );
      expect(badPrice.statusCode, 400);

      final pastDate = await router.dispatchWithDb(
        db,
        'POST',
        '/api/price-revisions',
        headers: {'x-user-id': '30'},
        body: {
          'provider_offering_id': off1,
          'new_price': 1700,
          'effective_date': '2026-12-22',
        },
      );
      expect(pastDate.statusCode, 400);

      // First revision: Rs. 1,500 -> Rs. 1,700 effective 2027-01-01
      final rev1 = await router.dispatchWithDb(
        db,
        'POST',
        '/api/price-revisions',
        headers: {'x-user-id': '30'},
        body: {
          'provider_offering_id': off1,
          'new_price': 1700,
          'effective_date': '2027-01-01',
        },
      );
      expect(rev1.statusCode, 201);
      expect(rev1.body['notified_count'], 1);

      // Duplicate on same date rejected (409)
      final dup = await router.dispatchWithDb(
        db,
        'POST',
        '/api/price-revisions',
        headers: {'x-user-id': '30'},
        body: {
          'provider_offering_id': off1,
          'new_price': 1750,
          'effective_date': '2027-01-01',
        },
      );
      expect(dup.statusCode, 409);

      // Second future revision: Rs. 1,900 effective 2027-02-01
      final rev2 = await router.dispatchWithDb(
        db,
        'POST',
        '/api/price-revisions',
        headers: {'x-user-id': '30'},
        body: {
          'provider_offering_id': off1,
          'new_price': 1900,
          'effective_date': '2027-02-01',
        },
      );
      expect(rev2.statusCode, 201);

      // Notification isolation: ONLY active subscriber (20) notified with Rs. wording
      final r1Notifs = db.select(
        'SELECT title, message FROM Notifications WHERE user_id = 20;',
      );
      expect(r1Notifs.length, 2);
      expect(r1Notifs.first['message'].toString(), contains('Rs. 1,500'));
      expect(r1Notifs.first['message'].toString(), contains('Rs. 1,700'));
      expect(r1Notifs.first['message'].toString(), contains('1 January 2027'));

      expect(
        db
            .select(
              'SELECT COUNT(*) AS c FROM Notifications WHERE user_id = 21;',
            )
            .first['c'],
        0,
      );
      expect(
        db
            .select(
              'SELECT COUNT(*) AS c FROM Notifications WHERE user_id = 22;',
            )
            .first['c'],
        0,
      );

      // Before effective date: current offering price MUST remain 1500
      expect(
        db.select(
          'SELECT unit_price FROM ServiceProviders WHERE provider_id = ?;',
          [off1],
        ).first['unit_price'],
        1500,
      );
      expect(
        PriceRevisionsHandler.resolveEffectivePriceForDate(
          db,
          providerOfferingId: off1,
          dateStr: '2026-12-31',
        ),
        isNull,
      );
      expect(
        PriceRevisionsHandler.resolveEffectivePriceForDate(
          db,
          providerOfferingId: off1,
          dateStr: '2027-01-15',
        ),
        1700,
      );
      expect(
        PriceRevisionsHandler.resolveEffectivePriceForDate(
          db,
          providerOfferingId: off1,
          dateStr: '2027-02-05',
        ),
        1900,
      );

      // Simulate app closed on 2027-01-01 and reopened later
      AppClockHelper.updateAppDateTime(
        db,
        targetUtcMs: DateTime.parse('2027-01-02T10:00:00+05:00').toUtc().millisecondsSinceEpoch,
      );
      LocalDatabaseManager.instance.close();
      db = LocalDatabaseManager.instance.openAtPath(dbPath);
      addTearDown(LocalDatabaseManager.instance.close);

      // Opening DB automatically applied rev1 (1700) without affecting rev2 (1900)
      expect(
        db.select(
          'SELECT unit_price FROM ServiceProviders WHERE provider_id = ?;',
          [off1],
        ).first['unit_price'],
        1700,
      );
      // Historical DeliveryAttendances row retained original 1500 price!
      expect(
        db
            .select('SELECT unit_price FROM DeliveryAttendances LIMIT 1;')
            .first['unit_price'],
        1500,
      );

      // Second revision applies automatically on 2027-02-01
      PriceRevisionsHandler.applyDuePriceRevisions(db, asOfDate: '2027-02-01');
      expect(
        db.select(
          'SELECT unit_price FROM ServiceProviders WHERE provider_id = ?;',
          [off1],
        ).first['unit_price'],
        1900,
      );
    });
  });

  group('Price Revision UI Widget Tests', () {
    testWidgets(
      'ProviderPriceRevisionsScreen displays offerings and Rs. history',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ProviderPriceRevisionsScreen(
              apiGet: (endpoint, {queryParameters}) async {
                if (endpoint.contains('/offerings')) {
                  return {
                    'success': true,
                    'offerings': [
                      {
                        'provider_offering_id': 1,
                        'service_name': 'Milk',
                        'category_name': 'Milkman',
                        'unit_price': 1500,
                      },
                    ],
                  };
                }
                return {
                  'success': true,
                  'revisions': [
                    {
                      'service_name': 'Milk',
                      'previous_price': 1500,
                      'new_price': 1800,
                      'effective_date': '2027-01-01',
                      'status': 'Scheduled',
                    },
                  ],
                };
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Current Price: Rs. 1,500'), findsOneWidget);
        final revFinder = find.textContaining('Rs. 1,500 → Rs. 1,800');
        await tester.scrollUntilVisible(
          revFinder,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(revFinder, findsOneWidget);
        expect(find.text('Scheduled'), findsOneWidget);
      },
    );

    testWidgets(
      'ResidentPriceRevisionsScreen displays upcoming revision with Rs. format',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ResidentPriceRevisionsScreen(
              apiGet: (endpoint, {queryParameters}) async => {
                'success': true,
                'revisions': [
                  {
                    'service_name': 'Milk Delivery',
                    'provider_name': 'Ali Dairy',
                    'previous_price': 1500,
                    'new_price': 1800,
                    'effective_date': '2027-01-01',
                    'status': 'Scheduled',
                  },
                ],
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Milk Delivery'), findsOneWidget);
        expect(find.text('Previous Price: Rs. 1,500'), findsOneWidget);
        expect(find.text('Upcoming Price: Rs. 1,800'), findsOneWidget);
        expect(find.text('Upcoming'), findsOneWidget);
      },
    );
  });

  group('Authoritative Price Mapping Regressions', () {
    test(
      'resolveOfferingId, extractDeliveryQuantityAndRate fallback, client price rejection, and effective pricing work',
      () {
        final dbPath = '${tempDir.path}/price_map.db';
        final db = LocalDatabaseManager.instance.openAtPath(dbPath);
        addTearDown(() {
          try {
            db.close();
          } catch (_) {}
        });

        db.execute(
          "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
          "(20, 'Dairy P', 'dp@test.local', 'hash', 'PROVIDER'), "
          "(21, 'Sub R', 'sr@test.local', 'hash', 'RESIDENT');",
        );
        db.execute(
          "INSERT INTO SubService (Id, name, service_name, unit) VALUES (50, 'Fresh Milk', 'Milk', 'liter');",
        );
        db.execute(
          "INSERT INTO ServiceProviders (provider_id, user_id, subservice_id, unit_price, service_radius_km, is_active) "
          "VALUES (200, 20, 50, 1500.0, 5, 1);",
        );
        db.execute(
          "INSERT INTO ProviderShift (shift_id, provider_id, title, from_time, to_time) "
          "VALUES (1, 20, 'Morning', '06:00', '10:00');",
        );
        db.execute(
          "INSERT INTO ServiceProviderDetail (provider_id, day_title, shift_id) "
          "VALUES (200, 'Monday', 1);",
        );

        // resolveOfferingId works whether sr.provider_id is offering_id OR user_id.
        expect(
          PriceRevisionsHandler.resolveOfferingId(
            db,
            providerIdOrUserId: 200,
            subServiceId: 50,
          ),
          200,
        );
        expect(
          PriceRevisionsHandler.resolveOfferingId(
            db,
            providerIdOrUserId: 20,
            subServiceId: 50,
          ),
          200,
        );

        // Creating a subscription with a client-formatted string 'Rs. 9999' must
        // ignore the client string and store authoritative ServiceProviders.unit_price (1500.0).
        final reqResp = ResidentRequestsHandler.createServiceRequest(
          db,
          body: {
            'resident_id': 21,
            'provider_id': 200,
            'subservice_id': 50,
            'service_type': 'Regular',
            'repeat_type': 'Weekly',
            'price': 'Rs. 9999',
            'schedule': [
              {
                'day_title': 'Monday',
                'quantity': 2,
                'shifts': [
                  {'title': 'Morning', 'from_time': '06:00', 'to_time': '10:00'},
                ],
              },
            ],
          },
        );
        expect(reqResp.statusCode, 201);
        final savedSr = db.select(
          'SELECT request_id, service_price FROM ServiceRequests ORDER BY request_id DESC LIMIT 1;',
        );
        expect(savedSr.first['service_price'], 1500.0);

        // Accept subscription and verify resident_my_services returns authoritative price.
        db.execute(
          "UPDATE ServiceRequests SET status = 'Accepted' WHERE request_id = ?;",
          [savedSr.first['request_id']],
        );
        final mySvcResp = ResidentMyServicesHandler.getResidentServices(
          db,
          paramResidentId: 21,
          authUserId: 21,
          query: const {},
        );
        expect(mySvcResp.statusCode, 200);
        final servicesList = mySvcResp.body['services'] as List;
        expect(servicesList.first['service_price'], 1500.0);
        expect(servicesList.first['provider_current_price'], 1500.0);

        // Legacy subscription with service_price = 0.0 (from old "Rs. 1500" parse bug)
        // must fall back to authoritative ServiceProviders.unit_price (1500.0).
        final rateInfo = AttendanceService.extractDeliveryQuantityAndRate(
          {
            'service_price': 0.0,
            'unit_price': 1500.0,
            'price_unit': 'liter',
            'selected_days': '{"days":[{"day_title":"Monday","quantity":2}]}',
          },
          '2026-12-28',
        );
        expect(rateInfo['unitPrice'], 1500.0);
        expect(rateInfo['quantity'], 2.0);
      },
    );
  });
}
