import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/resident/resident_notifications.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  tearDown(() => currentUser = null);

  testWidgets('resident can accept or cancel a proposed alternative', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 2011,
      userName: 'Resident',
      userEmail: 'resident@example.test',
      userPassword: '',
      role: 'RESIDENT',
    );
    final posts = <Map<String, dynamic>>[];
    var notificationLoads = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: ResidentNotifications(
          apiGet: (endpoint) async {
            expect(endpoint, '/api/notifications/2011');
            notificationLoads++;
            return {
              'notifications': notificationLoads == 1
                  ? [
                      {
                        'notification_id': 54,
                        'request_id': 19,
                        'type': 'alternative_proposed',
                        'title': 'Alternative provider proposed for 2026-10-10',
                        'message':
                            'Sam is proposed as the alternative provider.',
                        'proposal_date': '2026-10-10',
                        'proposed_provider_id': 22,
                        'proposed_provider_name': 'Sam',
                        'is_read': false,
                      },
                    ]
                  : <Map<String, dynamic>>[],
            };
          },
          apiPost: (endpoint, {body}) async {
            posts.add({'endpoint': endpoint, ...?body});
            return {
              'success': true,
              'message': 'Alternative provider confirmed',
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Accept'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    await tester.tap(find.text('Accept'));
    await tester.pumpAndSettle();

    expect(posts, [
      {
        'endpoint':
            '/api/visits/requests/19/dates/2026-10-10/alternative/respond',
        'resident_id': 2011,
        'action': 'accept',
      },
    ]);
    expect(find.text('Alternative provider confirmed'), findsOneWidget);
    expect(find.text('No notifications'), findsOneWidget);
  });
}
