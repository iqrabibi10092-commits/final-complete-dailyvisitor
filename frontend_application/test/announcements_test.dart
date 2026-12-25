import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/services/ad_feature_config.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('dv_announcements_');
    debugSetAdvertisementFeatureOverride(null);
  });

  tearDown(() {
    debugSetAdvertisementFeatureOverride(null);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test(
    'Announcements respect existing feature flag (default FALSE), all 3 audience types, persistence & isolation',
    () async {
      // Confirm existing flag remains FALSE by default.
      expect(enableAdvertisementFeature, isFalse);

      final dbPath = '${tempDir.path}/announcements.db';
      var db = LocalDatabaseManager.instance.openAtPath(dbPath);
      final router = LocalBackendRouter.instance;

      expect(db.select('PRAGMA user_version;').first['user_version'], 11);

      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(10, 'AdminTest', 'adm@ann.local', 'pass', 'ADMIN'),"
        "(20, 'ResBlockA', 'ra@ann.local', 'pass', 'RESIDENT'),"
        "(21, 'ResBlockB', 'rb@ann.local', 'pass', 'RESIDENT'),"
        "(22, 'MilkProv', 'mp@ann.local', 'pass', 'PROVIDER');",
      );
      db.execute(
        "INSERT INTO Addresses (user_id, title, area, city, province, latitude, longitude) VALUES "
        "(20, 'Floor 2, Flat 5', 'Block A', 'Lahore', 'Punjab', 31.48, 74.31),"
        "(21, 'Ground Floor', 'Block B', 'Lahore', 'Punjab', 31.49, 74.32);",
      );
      db.execute(
        "INSERT INTO SubService (Id, name, service_name, unit) VALUES "
        "(95, 'Fresh Milk Ann', 'Milkman', 'liter'),"
        "(96, 'Daily News Ann', 'Newspaper', 'copy');",
      );
      db.execute(
        "INSERT INTO ServiceProviders (provider_id, user_id, subservice_id, unit_price, service_radius_km, is_active) VALUES "
        "(400, 22, 95, 200, 5, 1);",
      );
      db.execute(
        "INSERT INTO ServiceRequests (request_id, resident_id, provider_id, sub_service_id, status, service_price, selected_days) VALUES "
        "(700, 20, 400, 95, 'Accepted', 200, '{}');",
      );

      // When flag is FALSE (default), Admin endpoints MUST be blocked (403).
      final blocked = await router.dispatchWithDb(
        db,
        'POST',
        '/api/announcements',
        headers: {'x-user-id': '10'},
        body: {
          'title': 'Blocked',
          'description': 'Should not work when disabled',
          'audience_type': 'everyone',
          'target_role': 'RESIDENT',
        },
      );
      expect(blocked.statusCode, 403);

      // Temporarily enable existing flag for testing.
      debugSetAdvertisementFeatureOverride(true);

      // Non-admin cannot publish (403).
      final nonAdmin = await router.dispatchWithDb(
        db,
        'POST',
        '/api/announcements',
        headers: {'x-user-id': '20'},
        body: {
          'title': 'Unauthorized',
          'description': 'Resident cannot publish',
          'audience_type': 'everyone',
          'target_role': 'RESIDENT',
        },
      );
      expect(nonAdmin.statusCode, 403);

      // 1. Everyone (Residents only)
      final allRes = await router.dispatchWithDb(
        db,
        'POST',
        '/api/announcements',
        headers: {'x-user-id': '10'},
        body: {
          'title': 'Community Meeting',
          'description': 'Sunday at 5 PM',
          'audience_type': 'everyone',
          'target_role': 'RESIDENT',
        },
      );
      expect(allRes.statusCode, 201);

      // 2. Specific People (only ResBlockA / 20)
      final specRes = await router.dispatchWithDb(
        db,
        'POST',
        '/api/announcements',
        headers: {'x-user-id': '10'},
        body: {
          'title': 'Private Notice',
          'description': 'For Resident 20 only',
          'audience_type': 'specific_people',
          'target_role': 'RESIDENT',
          'target_user_ids': [20],
        },
      );
      expect(specRes.statusCode, 201);

      // 3a. Specific Group: Block A
      final grpBlock = await router.dispatchWithDb(
        db,
        'POST',
        '/api/announcements',
        headers: {'x-user-id': '10'},
        body: {
          'title': 'Water Tank Cleaning',
          'description': 'Block A maintenance',
          'audience_type': 'specific_group',
          'target_role': 'RESIDENT',
          'group_type': 'block',
          'group_value': 'Block A',
        },
      );
      expect(grpBlock.statusCode, 201);

      // 3b. Specific Group: Service Subscription (Milkman -> ALL)
      final grpSvc = await router.dispatchWithDb(
        db,
        'POST',
        '/api/announcements',
        headers: {'x-user-id': '10'},
        body: {
          'title': 'Milk Timing Update',
          'description': 'Earlier morning slot',
          'audience_type': 'specific_group',
          'target_role': 'ALL',
          'group_type': 'service',
          'group_value': 'Milkman',
        },
      );
      expect(grpSvc.statusCode, 201);

      // Persistence check: close and reopen SQLite.
      db.close();
      db = LocalDatabaseManager.instance.openAtPath(dbPath);

      // Resident 20 (Block A + Milkman + specific) sees all 4.
      final feed20 = await router.dispatchWithDb(
        db,
        'GET',
        '/api/announcements/feed',
        headers: {'x-user-id': '20'},
      );
      final titles20 = (feed20.body['announcements'] as List)
          .map((a) => a['title'])
          .toList();
      expect(titles20.length, 4);
      expect(titles20, contains('Private Notice'));
      expect(titles20, contains('Water Tank Cleaning'));
      expect(titles20, contains('Milk Timing Update'));

      // Resident 21 (Block B, no Milkman) sees ONLY 'Community Meeting'.
      final feed21 = await router.dispatchWithDb(
        db,
        'GET',
        '/api/announcements/feed',
        headers: {'x-user-id': '21'},
      );
      final titles21 = (feed21.body['announcements'] as List)
          .map((a) => a['title'])
          .toList();
      expect(titles21, ['Community Meeting']);

      // Provider 22 (offers Milkman) sees ONLY 'Milk Timing Update'.
      final feed22 = await router.dispatchWithDb(
        db,
        'GET',
        '/api/announcements/feed',
        headers: {'x-user-id': '22'},
      );
      final titles22 = (feed22.body['announcements'] as List)
          .map((a) => a['title'])
          .toList();
      expect(titles22, ['Milk Timing Update']);

      // --- Extended role-based creation & authorization checks ---

      // Resident 20 cannot publish to 'everyone' (403).
      final resEveryone = await router.dispatchWithDb(
        db,
        'POST',
        '/api/announcements',
        headers: {'x-user-id': '20'},
        body: {
          'title': 'Bad',
          'description': 'Should be forbidden',
          'audience_type': 'everyone',
        },
      );
      expect(resEveryone.statusCode, 403);

      // Resident 20 cannot target a service subscriber group (403).
      final resService = await router.dispatchWithDb(
        db,
        'POST',
        '/api/announcements',
        headers: {'x-user-id': '20'},
        body: {
          'title': 'Bad',
          'description': 'No service group for residents',
          'audience_type': 'specific_area',
          'group_type': 'service',
          'group_value': 'Milkman',
        },
      );
      expect(resService.statusCode, 403);

      // Resident 20 creates My Area announcement -> Block A sees it, Block B does not.
      final resMyArea = await router.dispatchWithDb(
        db,
        'POST',
        '/api/announcements',
        headers: {'x-user-id': '20'},
        body: {
          'title': 'Streetlight Out',
          'description': 'In Block A lane 2',
          'audience_type': 'my_area',
        },
      );
      expect(resMyArea.statusCode, 201);
      final resAnnId = resMyArea.body['announcement']['announcement_id'] as int;
      expect(resMyArea.body['announcement']['creator_role'], 'RESIDENT');

      // Resident 21 CANNOT edit or delete Resident 20's announcement (403).
      final badEdit = await router.dispatchWithDb(
        db,
        'PUT',
        '/api/announcements/$resAnnId',
        headers: {'x-user-id': '21'},
        body: {'title': 'Hacked', 'description': 'Nope'},
      );
      expect(badEdit.statusCode, 403);
      final badDel = await router.dispatchWithDb(
        db,
        'DELETE',
        '/api/announcements/$resAnnId',
        headers: {'x-user-id': '21'},
      );
      expect(badDel.statusCode, 403);

      // Owner (Resident 20) CAN edit their own announcement.
      final goodEdit = await router.dispatchWithDb(
        db,
        'PUT',
        '/api/announcements/$resAnnId',
        headers: {'x-user-id': '20'},
        body: {
          'title': 'Streetlight Fixed Soon',
          'description': 'Electrician notified',
        },
      );
      expect(goodEdit.statusCode, 200);
      expect(goodEdit.body['announcement']['title'], 'Streetlight Fixed Soon');

      // Provider 22 publishes to My Service Subscribers (only Resident 20 subscribes).
      final provSubs = await router.dispatchWithDb(
        db,
        'POST',
        '/api/announcements',
        headers: {'x-user-id': '22'},
        body: {
          'title': 'Milk Delay Notice',
          'description': '30 min delay tomorrow',
          'audience_type': 'my_subscribers',
          'provider_offering_id': 400,
        },
      );
      expect(provSubs.statusCode, 201);

      final feed21After = await router.dispatchWithDb(
        db,
        'GET',
        '/api/announcements/feed',
        headers: {'x-user-id': '21'},
      );
      final titles21After = (feed21After.body['announcements'] as List)
          .map((a) => a['title'])
          .toList();
      expect(titles21After, isNot(contains('Milk Delay Notice')));
      expect(titles21After, isNot(contains('Streetlight Fixed Soon')));

      // Owner (Resident 20) CAN delete their own announcement.
      final goodDel = await router.dispatchWithDb(
        db,
        'DELETE',
        '/api/announcements/$resAnnId',
        headers: {'x-user-id': '20'},
      );
      expect(goodDel.statusCode, 200);

      db.close();
    },
  );
}
