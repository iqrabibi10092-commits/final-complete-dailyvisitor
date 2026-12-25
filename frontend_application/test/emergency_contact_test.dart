import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/widgets/emergency_contact_card.dart';
import 'package:sqlite3/sqlite3.dart';

void _seedUsersAndAssignment(Database db) {
  db.execute(
    "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
    "(10, 'AdminUser', 'admin@ec.local', 'pass', 'ADMIN'),"
    "(20, 'Ayesha', 'r1@ec.local', 'pass', 'RESIDENT'),"
    "(21, 'Fatima', 'r2@ec.local', 'pass', 'RESIDENT'),"
    "(30, 'AssignedProvider', 'p1@ec.local', 'pass', 'PROVIDER'),"
    "(31, 'UnassignedProvider', 'p2@ec.local', 'pass', 'PROVIDER');",
  );
  final subId =
      db.select('SELECT Id FROM SubService LIMIT 1;').first['Id'] as int;
  final offeringId =
      db.select(
            "INSERT INTO ServiceProviders (user_id, subservice_id, service_radius_km, unit_price, is_active) "
            "VALUES (30, ?, 10, 200, 1) RETURNING provider_id;",
            [subId],
          ).first['provider_id']
          as int;
  db.execute(
    "INSERT INTO ServiceRequests (resident_id, provider_id, sub_service_id, status, selected_days) "
    "VALUES (20, ?, ?, 'Accepted', '{}');",
    [offeringId, subId],
  );
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('dv_emergency_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('Emergency Contact Backend, Persistence & Strict Role Isolation', () {
    test('Full lifecycle: add, persist across restart, update, remove, and auth guards', () async {
      final dbPath = '${tempDir.path}/emergency_persist.db';
      var db = LocalDatabaseManager.instance.openAtPath(dbPath);
      final router = LocalBackendRouter.instance;
      _seedUsersAndAssignment(db);

      expect(db.select('PRAGMA user_version;').first['user_version'], 7);
      expect(db.select('PRAGMA foreign_key_check;'), isEmpty);

      // Initially empty
      final emptyRes = await router.dispatchWithDb(
        db,
        'GET',
        '/api/emergency-contacts/my',
        headers: {'x-user-id': '20'},
      );
      expect(emptyRes.statusCode, 200);
      expect(emptyRes.body['contact'], isNull);

      // Validation: missing name / invalid phone
      final noName = await router.dispatchWithDb(
        db,
        'POST',
        '/api/emergency-contacts/my',
        headers: {'x-user-id': '20'},
        body: {'contact_name': '  ', 'phone_number': '03001234567'},
      );
      expect(noName.statusCode, 400);

      final badPhone = await router.dispatchWithDb(
        db,
        'POST',
        '/api/emergency-contacts/my',
        headers: {'x-user-id': '20'},
        body: {'contact_name': 'Ahmed', 'phone_number': '123'},
      );
      expect(badPhone.statusCode, 400);

      // Resident 20 registers emergency contact
      final addRes = await router.dispatchWithDb(
        db,
        'POST',
        '/api/emergency-contacts/my',
        headers: {'x-user-id': '20'},
        body: {
          'contact_name': 'Ahmed Khan',
          'phone_number': '03001234567',
          'relationship': 'Brother',
        },
      );
      expect(addRes.statusCode, 201);
      expect((addRes.body['contact'] as Map)['contact_name'], 'Ahmed Khan');

      // Close and reopen DB to verify persistence
      LocalDatabaseManager.instance.close();
      db = LocalDatabaseManager.instance.openAtPath(dbPath);
      addTearDown(LocalDatabaseManager.instance.close);

      // Assigned Provider (30) CAN read Resident 20's contact
      final provOk = await router.dispatchWithDb(
        db,
        'GET',
        '/api/emergency-contacts/resident/20',
        headers: {'x-user-id': '30'},
      );
      expect(provOk.statusCode, 200);
      expect((provOk.body['contact'] as Map)['phone_number'], '03001234567');

      // Unassigned Provider (31) is BLOCKED (403)
      final provBlocked = await router.dispatchWithDb(
        db,
        'GET',
        '/api/emergency-contacts/resident/20',
        headers: {'x-user-id': '31'},
      );
      expect(provBlocked.statusCode, 403);

      // Another Resident (21) only sees their own (null) and cannot query Resident 20
      final r2My = await router.dispatchWithDb(
        db,
        'GET',
        '/api/emergency-contacts/my',
        headers: {'x-user-id': '21'},
      );
      expect(r2My.body['contact'], isNull);

      final r2Blocked = await router.dispatchWithDb(
        db,
        'GET',
        '/api/emergency-contacts/resident/20',
        headers: {'x-user-id': '21'},
      );
      expect(r2Blocked.statusCode, 403);

      // Admin (10) has ZERO access to emergency contacts (403)
      final adminBlocked1 = await router.dispatchWithDb(
        db,
        'GET',
        '/api/emergency-contacts/resident/20',
        headers: {'x-user-id': '10'},
      );
      expect(adminBlocked1.statusCode, 403);

      final adminBlocked2 = await router.dispatchWithDb(
        db,
        'GET',
        '/api/emergency-contacts/my',
        headers: {'x-user-id': '10'},
      );
      expect(adminBlocked2.statusCode, 403);

      // Resident updates contact
      final updRes = await router.dispatchWithDb(
        db,
        'PUT',
        '/api/emergency-contacts/my',
        headers: {'x-user-id': '20'},
        body: {
          'contact_name': 'Sara Khan',
          'phone_number': '03219876543',
          'relationship': 'Sister',
        },
      );
      expect(updRes.statusCode, 200);
      expect((updRes.body['contact'] as Map)['contact_name'], 'Sara Khan');

      // Resident removes contact
      final delRes = await router.dispatchWithDb(
        db,
        'DELETE',
        '/api/emergency-contacts/my',
        headers: {'x-user-id': '20'},
      );
      expect(delRes.statusCode, 200);

      final afterDel = await router.dispatchWithDb(
        db,
        'GET',
        '/api/emergency-contacts/resident/20',
        headers: {'x-user-id': '30'},
      );
      expect(afterDel.statusCode, 200);
      expect(afterDel.body['contact'], isNull);
    });
  });

  group('Emergency Contact Widget Tests', () {
    testWidgets(
      'ResidentEmergencyContactCard shows empty state when none registered',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ResidentEmergencyContactCard(
                apiGet: (endpoint, {queryParameters}) async => {
                  'success': true,
                  'contact': null,
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('No emergency contact registered'), findsOneWidget);
        expect(find.text('Add Emergency Contact'), findsOneWidget);
      },
    );

    testWidgets(
      'ProviderEmergencyContactCard displays contact and invokes native dialer',
      (tester) async {
        String? dialedPhone;
        const channel = MethodChannel('com.dailyvisitor/dialer');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'openDialer') {
                dialedPhone = (call.arguments as Map)['phoneNumber']
                    ?.toString();
                return true;
              }
              return null;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ProviderEmergencyContactCard(
                residentId: 20,
                serviceDate: '2026-12-22',
                apiGet: (endpoint, {queryParameters}) async => {
                  'success': true,
                  'contact': {
                    'contact_name': 'Ahmed Khan',
                    'phone_number': '03001234567',
                    'relationship': 'Brother',
                  },
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Ahmed Khan'), findsOneWidget);
        expect(find.text('03001234567'), findsOneWidget);
        expect(find.text('Relationship: Brother'), findsOneWidget);

        await tester.tap(find.text('Call'));
        await tester.pump();
        expect(dialedPhone, '03001234567');
      },
    );
  });
}
