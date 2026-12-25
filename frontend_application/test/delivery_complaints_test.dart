import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/local_backend/helpers/app_helpers.dart';
import 'package:frontend_application/screens/provider/provider_complaints_screen.dart';
import 'package:frontend_application/screens/resident/resident_complaints_screen.dart';
import 'package:sqlite3/sqlite3.dart';

final Uint8List _validPngBytes = Uint8List.fromList([
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x02,
  0x00,
  0x00,
  0x00,
  0x90,
  0x77,
  0x53,
  0xDE,
  0x00,
  0x00,
  0x00,
  0x0C,
  0x49,
  0x44,
  0x41,
  0x54,
  0x08,
  0xD7,
  0x63,
  0xF8,
  0xCF,
  0xC0,
  0x00,
  0x00,
  0x03,
  0x01,
  0x01,
  0x00,
  0x18,
  0xDD,
  0x8D,
  0xB0,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

Map<String, int> _seedSubscriptions(Database db) {
  db.execute(
    "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
    "(10, 'AdminUser', 'admin@cmp.local', 'pass', 'ADMIN'),"
    "(20, 'Ayesha', 'r1@cmp.local', 'pass', 'RESIDENT'),"
    "(21, 'NewResident', 'r2@cmp.local', 'pass', 'RESIDENT'),"
    "(30, 'MilkProvider', 'p1@cmp.local', 'pass', 'PROVIDER'),"
    "(31, 'PaperProvider', 'p2@cmp.local', 'pass', 'PROVIDER'),"
    "(32, 'OtherProvider', 'p3@cmp.local', 'pass', 'PROVIDER');",
  );
  final subs = db.select('SELECT Id, name FROM SubService LIMIT 2;');
  final subMilkId = subs[0]['Id'] as int;
  final subPaperId = subs[1]['Id'] as int;

  final offMilk =
      db.select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (30, ?, 10, 200, 1) RETURNING provider_id;",
            [subMilkId],
          ).first['provider_id']
          as int;
  final offPaper =
      db.select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (31, ?, 10, 50, 1) RETURNING provider_id;",
            [subPaperId],
          ).first['provider_id']
          as int;

  final reqMilk =
      db.select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, selected_days) "
            "VALUES (20, ?, ?, 'Accepted', '{}') RETURNING request_id;",
            [offMilk, subMilkId],
          ).first['request_id']
          as int;
  final reqPaper =
      db.select(
            "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, selected_days) "
            "VALUES (20, ?, ?, 'Accepted', '{}') RETURNING request_id;",
            [offPaper, subPaperId],
          ).first['request_id']
          as int;

  final attMilk =
      db.select(
            "INSERT INTO DeliveryAttendances (request_id, resident_id, provider_user_id, service_name, delivery_date, billable_quantity, unit_price, attendance_status) "
            "VALUES (?, 20, 30, 'Milk', '2026-12-22', 2, 200, 'Confirmed') RETURNING attendance_id;",
            [reqMilk],
          ).first['attendance_id']
          as int;

  return {'reqMilk': reqMilk, 'reqPaper': reqPaper, 'attMilk': attMilk};
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('dv_complaints_v6_test_');
    LocalMediaHelper.setCustomRootDirForTest(tempDir.path);
  });

  tearDown(() {
    LocalMediaHelper.setCustomRootDirForTest(null);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group(
    'Real Subscription-Based Complaint & Provider Workflow (Scenarios A-F)',
    () {
      test('Scenario A: New resident with no subscriptions sees empty list & is blocked', () async {
        final db = LocalDatabaseManager.instance.openInMemory();
        addTearDown(db.close);
        final router = LocalBackendRouter.instance;
        _seedSubscriptions(db);

        expect(db.select('PRAGMA user_version;').first['user_version'], 6);
        expect(db.select('PRAGMA foreign_key_check;'), isEmpty);

        final eligible = await router.dispatchWithDb(
          db,
          'GET',
          '/api/complaints/eligible-services',
          headers: {'x-user-id': '21'},
        );
        expect(eligible.statusCode, 200);
        expect(eligible.body['services'], isEmpty);

        final blocked = await router.dispatchWithDb(
          db,
          'POST',
          '/api/complaints',
          headers: {'x-user-id': '21'},
          body: {'description': 'Trying without subscription'},
          imageBytes: _validPngBytes,
          imageFilename: 'photo.png',
        );
        expect(blocked.statusCode, 400);
      });

      test('Scenarios B, C, D, E, F: Assignment, Provider Accept/In Progress/Resolved, Reject w/ reason & Auth', () async {
        final dbPath = '${tempDir.path}/complaints_v6_persist.db';
        var db = LocalDatabaseManager.instance.openAtPath(dbPath);
        final router = LocalBackendRouter.instance;
        final ids = _seedSubscriptions(db);

        // Scenario C: Resident A sees both active subscribed services with real providers
        final eligible = await router.dispatchWithDb(
          db,
          'GET',
          '/api/complaints/eligible-services',
          headers: {'x-user-id': '20'},
        );
        expect(eligible.statusCode, 200);
        final services = (eligible.body['services'] as List).cast<Map>();
        expect(services.length, 2);
        expect(services.map((s) => s['provider_id']).toSet(), {30, 31});

        // Scenario B: Submit complaint for Milk subscription -> assigned to Provider 30
        final c1Res = await router.dispatchWithDb(
          db,
          'POST',
          '/api/complaints',
          headers: {'x-user-id': '20'},
          body: {
            'subscription_id': ids['reqMilk'],
            'delivery_id': ids['attMilk'],
            'description': 'Milk curdled when boiled.',
          },
          imageBytes: _validPngBytes,
          imageFilename: 'milk.png',
        );
        expect(c1Res.statusCode, 201);
        final c1 = c1Res.body['complaint'] as Map;
        final c1Id = c1['complaint_id'] as int;
        expect(c1['provider_id'], 30);
        expect(c1['subscription_id'], ids['reqMilk']);
        expect(c1['status'], 'Submitted');

        // Real notifications created for Provider 30 and Resident 20
        expect(
          db
              .select(
                "SELECT title FROM Notifications WHERE user_id = 30 AND title = 'New Delivery Complaint';",
              )
              .length,
          1,
        );
        expect(
          db
              .select(
                "SELECT title FROM Notifications WHERE user_id = 20 AND title = 'Complaint Submitted';",
              )
              .length,
          1,
        );

        // Scenario F: Authorization guards
        final otherProvView = await router.dispatchWithDb(
          db,
          'GET',
          '/api/complaints/$c1Id',
          headers: {'x-user-id': '31'},
        );
        expect(otherProvView.statusCode, 403);

        final otherProvList = await router.dispatchWithDb(
          db,
          'GET',
          '/api/complaints/provider',
          headers: {'x-user-id': '31'},
        );
        expect(otherProvList.body['complaints'], isEmpty);

        final unassignedAccept = await router.dispatchWithDb(
          db,
          'PUT',
          '/api/complaints/$c1Id/provider-action',
          headers: {'x-user-id': '32'},
          body: {'action': 'accept'},
        );
        expect(unassignedAccept.statusCode, 403);

        final otherResView = await router.dispatchWithDb(
          db,
          'GET',
          '/api/complaints/$c1Id',
          headers: {'x-user-id': '21'},
        );
        expect(otherResView.statusCode, 403);

        final resCannotAccept = await router.dispatchWithDb(
          db,
          'PUT',
          '/api/complaints/$c1Id/provider-action',
          headers: {'x-user-id': '20'},
          body: {'action': 'accept'},
        );
        expect(resCannotAccept.statusCode, 403);

        // Admin has NO complaint management role or access
        final adminViewBlocked = await router.dispatchWithDb(
          db,
          'GET',
          '/api/complaints/$c1Id',
          headers: {'x-user-id': '10'},
        );
        expect(adminViewBlocked.statusCode, 403);

        final adminActionBlocked = await router.dispatchWithDb(
          db,
          'PUT',
          '/api/complaints/$c1Id/provider-action',
          headers: {'x-user-id': '10'},
          body: {'action': 'accept'},
        );
        expect(adminActionBlocked.statusCode, 403);

        final adminListRemoved = await router.dispatchWithDb(
          db,
          'GET',
          '/api/complaints',
          headers: {'x-user-id': '10'},
        );
        expect(adminListRemoved.statusCode, 404);

        final adminStatusRemoved = await router.dispatchWithDb(
          db,
          'PUT',
          '/api/complaints/$c1Id/status',
          headers: {'x-user-id': '10'},
          body: {'status': 'Resolved'},
        );
        expect(adminStatusRemoved.statusCode, 404);

        // Scenario D: Assigned Provider 30 accepts -> In Progress -> Resolved
        final acc = await router.dispatchWithDb(
          db,
          'PUT',
          '/api/complaints/$c1Id/provider-action',
          headers: {'x-user-id': '30'},
          body: {'action': 'accept'},
        );
        expect(acc.statusCode, 200);
        expect((acc.body['complaint'] as Map)['status'], 'Accepted');

        final prog = await router.dispatchWithDb(
          db,
          'PUT',
          '/api/complaints/$c1Id/provider-action',
          headers: {'x-user-id': '30'},
          body: {'action': 'in_progress', 'remarks': 'Sending fresh batch.'},
        );
        expect(prog.statusCode, 200);
        expect((prog.body['complaint'] as Map)['status'], 'In Progress');

        final resolved = await router.dispatchWithDb(
          db,
          'PUT',
          '/api/complaints/$c1Id/provider-action',
          headers: {'x-user-id': '30'},
          body: {'action': 'resolved', 'remarks': 'Replaced with fresh milk.'},
        );
        expect(resolved.statusCode, 200);
        expect((resolved.body['complaint'] as Map)['status'], 'Resolved');

        // Resident received real notifications for every lifecycle step
        final r1Titles = db
            .select('SELECT title FROM Notifications WHERE user_id = 20;')
            .map((r) => r['title'])
            .toSet();
        expect(
          r1Titles,
          containsAll([
            'Complaint Submitted',
            'Complaint Accepted',
            'Complaint In Progress',
            'Complaint Resolved',
          ]),
        );

        // Scenario E: Submit 2nd complaint (for Provider 31) -> Reject requires reason
        final c2Res = await router.dispatchWithDb(
          db,
          'POST',
          '/api/complaints',
          headers: {'x-user-id': '20'},
          body: {
            'subscription_id': ids['reqPaper'],
            'description': 'Torn pages.',
          },
          imageBytes: _validPngBytes,
          imageFilename: 'paper.png',
        );
        final c2Id = (c2Res.body['complaint'] as Map)['complaint_id'] as int;

        final rejNoReason = await router.dispatchWithDb(
          db,
          'PUT',
          '/api/complaints/$c2Id/provider-action',
          headers: {'x-user-id': '31'},
          body: {'action': 'reject', 'rejection_reason': '   '},
        );
        expect(rejNoReason.statusCode, 400);

        final rejOk = await router.dispatchWithDb(
          db,
          'PUT',
          '/api/complaints/$c2Id/provider-action',
          headers: {'x-user-id': '31'},
          body: {
            'action': 'reject',
            'rejection_reason':
                'Delivered dry; damage occurred after drop-off.',
          },
        );
        expect(rejOk.statusCode, 200);
        expect((rejOk.body['complaint'] as Map)['status'], 'Rejected');

        // Persistence check after close & reopen
        LocalDatabaseManager.instance.close();
        db = LocalDatabaseManager.instance.openAtPath(dbPath);
        addTearDown(LocalDatabaseManager.instance.close);

        final c1Details = await router.dispatchWithDb(
          db,
          'GET',
          '/api/complaints/$c1Id',
          headers: {'x-user-id': '20'},
        );
        final hist1 = (c1Details.body['history'] as List).cast<Map>();
        expect(hist1.map((h) => h['new_status']).toList(), [
          'Submitted',
          'Accepted',
          'In Progress',
          'Resolved',
        ]);

        final c2Details = await router.dispatchWithDb(
          db,
          'GET',
          '/api/complaints/$c2Id',
          headers: {'x-user-id': '20'},
        );
        expect(
          (c2Details.body['complaint'] as Map)['rejection_reason'],
          'Delivered dry; damage occurred after drop-off.',
        );
      });
    },
  );

  group('Complaint Screens Widget Tests', () {
    testWidgets(
      'RegisterComplaintScreen shows exact empty-subscription message and disables submit',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: RegisterComplaintScreen(
              apiGet: (endpoint, {queryParameters}) async => {
                'success': true,
                'services': [],
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(
            'You have no active subscribed services available for complaints.',
          ),
          findsOneWidget,
        );
        final btn = tester.widget<ElevatedButton>(
          find.ancestor(
            of: find.text('Submit Complaint'),
            matching: find.byType(ElevatedButton),
          ),
        );
        expect(btn.onPressed, isNull);
      },
    );

    testWidgets('ProviderComplaintsScreen renders assigned complaint cleanly', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ProviderComplaintsScreen(
            apiGet: (endpoint, {queryParameters}) async => {
              'success': true,
              'complaints': [
                {
                  'complaint_id': 1,
                  'complaint_code': 'CMP-0001',
                  'service_name': 'Milk',
                  'resident_name': 'Ayesha',
                  'description': 'Sour milk delivered',
                  'status': 'Submitted',
                  'created_at': '2026-12-22T10:00:00',
                },
              ],
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('CMP-0001 • Milk'), findsOneWidget);
      expect(find.text('Resident: Ayesha'), findsOneWidget);
      expect(find.text('Submitted'), findsOneWidget);
    });
  });
}
