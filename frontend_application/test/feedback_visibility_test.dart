import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/widgets/rating_dialog.dart';
import 'package:frontend_application/widgets/user_reputation_sheet.dart';
import 'package:sqlite3/sqlite3.dart';

void _seedBaseFixture(Database db) {
  db.execute(
    "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
    "(20, 'ProviderOne', 'p1@fv.local', 'pass', 'PROVIDER'),"
    "(21, 'ResidentOne', 'r1@fv.local', 'pass', 'RESIDENT'),"
    "(22, 'UnrelatedUser', 'r2@fv.local', 'pass', 'RESIDENT');",
  );
  db.execute(
    "INSERT INTO Addresses (user_id, title, area, city, province, latitude, longitude) VALUES "
    "(20, 'Shop', 'Model Town', 'Lahore', 'Punjab', 31.48, 74.31),"
    "(21, 'Home', 'Model Town', 'Lahore', 'Punjab', 31.481, 74.311),"
    "(22, 'Other', 'Model Town', 'Lahore', 'Punjab', 31.482, 74.312);",
  );
  db.execute(
    "INSERT INTO SubService (Id, name, service_name, unit) VALUES (90, 'Fresh Milk Test', 'Milk', 'liter');",
  );
  db.execute(
    "INSERT INTO ServiceProviders (provider_id, user_id, subservice_id, unit_price, service_radius_km, is_active) "
    "VALUES (100, 20, 90, 200.0, 5, 1);",
  );
  db.execute(
    "INSERT INTO ProviderShift (shift_id, provider_id, title, from_time, to_time) "
    "VALUES (1, 20, 'Morning', '06:00', '10:00');",
  );
  db.execute(
    "INSERT INTO ServiceProviderDetail (provider_id, day_title, shift_id) "
    "VALUES (100, 'Monday', 1);",
  );
  db.execute(
    "INSERT INTO ServiceRequests (request_id, resident_id, provider_id, sub_service_id, status, service_price, selected_days) "
    "VALUES (500, 21, 100, 90, 'Accepted', 200.0, '{\"days\":[{\"day_title\":\"Monday\",\"quantity\":1}]}');",
  );
  db.execute(
    "INSERT INTO DeliveryAttendances (attendance_id, request_id, resident_id, provider_user_id, sub_service_id, service_name, delivery_date, billable_quantity, unit_price, attendance_status) VALUES "
    "(701, 500, 21, 20, 90, 'Fresh Milk Test', '2026-12-20', 1, 200, 'Confirmed'),"
    "(702, 500, 21, 20, 90, 'Fresh Milk Test', '2026-12-21', 1, 200, 'Confirmed'),"
    "(703, 500, 21, 20, 90, 'Fresh Milk Test', '2026-12-22', 1, 200, 'Confirmed');",
  );
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('dv_feedback_vis_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test(
    'Public/Private visibility enforced for DeliveryRatings, search, notifications, termination & aggregates',
    () async {
      final db = LocalDatabaseManager.instance.openAtPath(
        '${tempDir.path}/feedback_vis.db',
      );
      addTearDown(() {
        try {
          db.close();
        } catch (_) {}
      });
      final router = LocalBackendRouter.instance;
      _seedBaseFixture(db);

      expect(
        db.select('PRAGMA user_version;').first['user_version'],
        greaterThanOrEqualTo(9),
      );

      // 1. Resident submits PUBLIC feedback (5 stars) about Provider
      final rPub = await router.dispatchWithDb(
        db,
        'POST',
        '/api/ratings',
        headers: {'x-user-id': '21'},
        body: {
          'attendance_id': 701,
          'stars': 5,
          'comment': 'Great public milk delivery!',
          'is_public': true,
        },
      );
      expect(rPub.statusCode, 201);
      expect(rPub.body['rating']['is_public'], isTrue);

      // 13. Duplicate prevention still returns 409
      final dup = await router.dispatchWithDb(
        db,
        'POST',
        '/api/ratings',
        headers: {'x-user-id': '21'},
        body: {
          'attendance_id': 701,
          'stars': 4,
          'comment': 'Duplicate attempt',
          'is_public': true,
        },
      );
      expect(dup.statusCode, 409);

      // 2. Resident submits PRIVATE feedback (3 stars) about Provider
      final rPriv = await router.dispatchWithDb(
        db,
        'POST',
        '/api/ratings',
        headers: {'x-user-id': '21'},
        body: {
          'attendance_id': 702,
          'stars': 3,
          'comment': 'Private note: bottle cap was loose',
          'is_public': false,
        },
      );
      expect(rPriv.statusCode, 201);
      expect(rPriv.body['rating']['is_public'], isFalse);

      // 3 & 4. Provider submits PUBLIC (5) and PRIVATE (2) feedback about Resident
      final pPub = await router.dispatchWithDb(
        db,
        'POST',
        '/api/ratings',
        headers: {'x-user-id': '20'},
        body: {
          'attendance_id': 701,
          'stars': 5,
          'comment': 'Always responsive resident!',
          'is_public': true,
        },
      );
      expect(pPub.statusCode, 201);

      final pPriv = await router.dispatchWithDb(
        db,
        'POST',
        '/api/ratings',
        headers: {'x-user-id': '20'},
        body: {
          'attendance_id': 702,
          'stars': 2,
          'comment': 'Private: please leave gate unlocked',
          'is_public': false,
        },
      );
      expect(pPriv.statusCode, 201);

      // 14. Auto-feedback row can still be replaced by manual rating
      db.execute(
        "INSERT INTO DeliveryRatings (attendance_id, request_id, rater_user_id, ratee_user_id, rater_role, stars, comment, is_public) "
        "VALUES (703, 500, 21, 20, 'RESIDENT', 2, 'Auto-feedback: Delivery was delayed by 30 min(s).', 1);",
      );
      final replaced = await router.dispatchWithDb(
        db,
        'POST',
        '/api/ratings',
        headers: {'x-user-id': '21'},
        body: {
          'attendance_id': 703,
          'stars': 4,
          'comment': 'Resolved quickly, thank you',
          'is_public': true,
        },
      );
      expect(replaced.statusCode, 200);
      expect(replaced.body['rating']['stars'], 4);

      // 12. Numerical rating aggregates include ALL ratings (public + private)
      // Provider ratings: 5, 3, 4 => avg 4.0, total 3
      final provRepForUnrelated = await router.dispatchWithDb(
        db,
        'GET',
        '/api/ratings/user/20',
        headers: {'x-user-id': '22'},
      );
      expect(provRepForUnrelated.statusCode, 200);
      expect(provRepForUnrelated.body['reputation']['total_ratings'], 3);
      expect(provRepForUnrelated.body['reputation']['average_rating'], 4.0);
      // 8. Unrelated viewer sees ONLY the 2 public comments, NEVER the private comment
      final pubComments = (provRepForUnrelated.body['reviews'] as List)
          .map((r) => r['comment'])
          .toList();
      expect(pubComments, contains('Great public milk delivery!'));
      expect(pubComments, contains('Resolved quickly, thank you'));
      expect(pubComments, isNot(contains('Private note: bottle cap was loose')));

      // Intended recipient (Provider 20) sees ALL 3 comments including private
      final provRepForSelf = await router.dispatchWithDb(
        db,
        'GET',
        '/api/ratings/user/20',
        headers: {'x-user-id': '20'},
      );
      final selfComments = (provRepForSelf.body['reviews'] as List)
          .map((r) => r['comment'])
          .toList();
      expect(selfComments, contains('Private note: bottle cap was loose'));

      // 9. Public search preview NEVER exposes private comment
      final searchRes = await router.dispatchWithDb(
        db,
        'GET',
        '/api/resident/search-providers',
        queryParameters: {'subservice_id': '90', 'resident_id': '22'},
      );
      expect(searchRes.statusCode, 200);
      final found = (searchRes.body['providers'] as List).first;
      expect(found['total_ratings'], 3);
      expect(found['average_rating'], 4.0);
      expect(found['latest_review_comment'], 'Resolved quickly, thank you');
      expect(
        found['latest_review_comment'].toString(),
        isNot(contains('Private note')),
      );

      // 5 & 6 & 11. Termination feedback: public & private comments + private reason
      db.execute(
        "INSERT INTO SubscriptionTerminationRequests (request_id, initiator_user_id, initiator_role, recipient_user_id, recipient_role, reason, comment, is_public, status, paused_from_date, responded_at) VALUES "
        "(500, 21, 'RESIDENT', 20, 'PROVIDER', 'Confidential moving reason', 'Thanks for the service!', 1, 'Approved', '2026-12-22', '2026-12-22T10:00:00Z'),"
        "(500, 20, 'PROVIDER', 21, 'RESIDENT', 'Route operational issue', 'Private parting feedback', 0, 'Approved', '2026-12-22', '2026-12-22T10:00:00Z');",
      );

      // Unrelated viewer sees Provider's PUBLIC termination comment, NEVER operational reason
      final termForPublic = await router.dispatchWithDb(
        db,
        'GET',
        '/api/ratings/user/20',
        headers: {'x-user-id': '22'},
      );
      final pubTermList =
          termForPublic.body['discontinuation_feedback'] as List;
      expect(pubTermList.length, 1);
      expect(pubTermList.first['comment'], 'Thanks for the service!');
      expect(pubTermList.first['reason'], isNull);

      // Unrelated viewer does NOT see Resident's PRIVATE termination comment at all
      final resTermForPublic = await router.dispatchWithDb(
        db,
        'GET',
        '/api/ratings/user/21',
        headers: {'x-user-id': '22'},
      );
      expect(
        (resTermForPublic.body['discontinuation_feedback'] as List),
        isEmpty,
      );

      // Recipient (Resident 21) sees private termination comment AND reason
      final resTermForSelf = await router.dispatchWithDb(
        db,
        'GET',
        '/api/ratings/user/21',
        headers: {'x-user-id': '21'},
      );
      final selfTermList =
          resTermForSelf.body['discontinuation_feedback'] as List;
      expect(selfTermList.length, 1);
      expect(selfTermList.first['comment'], 'Private parting feedback');
      expect(selfTermList.first['reason'], 'Route operational issue');
    },
  );

  testWidgets('RatingDialog sends is_public = false when Private is selected', (
    tester,
  ) async {
    Map<String, dynamic>? sentBody;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RatingDialog(
            attendanceId: 701,
            targetName: 'Ali Dairy',
            targetRoleLabel: 'Provider',
            apiPost: (endpoint, {body, headers}) async {
              sentBody = body;
              return {'success': true, 'rating': body};
            },
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('rating_star_5')));
    await tester.enterText(
      find.byKey(const Key('rating_comment_field')),
      'Private test feedback',
    );
    await tester.tap(find.byKey(const Key('rating_visibility_private')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('submit_rating_button')));
    await tester.pumpAndSettle();
    expect(sentBody?['is_public'], isFalse);
  });

  testWidgets('UserReputationSheet renders Private badge for private reviews', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UserReputationSheet(
            userId: 20,
            userName: 'ProviderOne',
            roleLabel: 'Provider',
            apiGet: (endpoint, {queryParameters, headers}) async => {
              'success': true,
              'reputation': {
                'average_rating': 4.0,
                'total_ratings': 1,
                'distribution': {'5': 0, '4': 1, '3': 0, '2': 0, '1': 0},
              },
              'reviews': [
                {
                  'rater_name': 'ResidentOne',
                  'service_name': 'Fresh Milk',
                  'delivery_date': '2026-12-21',
                  'stars': 4,
                  'comment': 'Only you see this',
                  'is_public': false,
                },
              ],
              'discontinuation_feedback': [],
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Private'), findsOneWidget);
    expect(find.text('Only you see this'), findsOneWidget);
  });
}
