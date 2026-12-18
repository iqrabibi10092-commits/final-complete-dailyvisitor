import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_dashboard.dart';
import 'package:frontend_application/screens/provider/provider_notifications.dart';
import 'package:frontend_application/screens/resident/resident_dashboard.dart';
import 'package:frontend_application/screens/resident/resident_notifications.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  tearDown(() => currentUser = null);

  group('Resident Notifications Screen', () {
    testWidgets(
      'displays all notification types cleanly, distinguishes read/unread, and marks read on tap',
      (tester) async {
        currentUser = UserModel(
          userId: 3034,
          userName: 'iqra',
          userEmail: 'iqra@example.test',
          userPassword: '',
          role: 'RESIDENT',
        );

        final readCalls = <String>[];

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentNotifications(
              apiGet: (endpoint) async {
                expect(endpoint, '/api/notifications/3034');
                return {
                  'success': true,
                  'notifications': [
                    {
                      'notification_id': 5152,
                      'request_id': 4047,
                      'type': 'alternative_assigned',
                      'notification_type': 'AlternativeAssigned',
                      'title': 'Service Update: Co-Service Provider Assigned',
                      'message':
                          'Your Milk delivery on 2026-11-30 (Morning) will be handled by Ahmed Milkman instead of zain.',
                      'is_read': false,
                      'created_at': 'Nov 28, 2026, 6:32 PM',
                      'service_name': 'Milk',
                      'sender_name': 'Ahmed Milkman',
                    },
                    {
                      'notification_id': 5138,
                      'request_id': 4047,
                      'type': 'provider_arrived',
                      'notification_type': 'ServiceArrived',
                      'title': 'Provider Arrived',
                      'message': 'Your Provider has arrived for your Milk delivery.',
                      'is_read': false,
                      'created_at': 'Nov 27, 2026, 4:48 PM',
                    },
                    {
                      'notification_id': 5144,
                      'request_id': 4047,
                      'type': 'provider_near',
                      'notification_type': 'ProviderNear',
                      'title': 'Provider Nearby (Milkman)',
                      'message':
                          'Your Milkman provider (zain) is currently within 1m of your delivery location.',
                      'is_read': true,
                      'created_at': 'Nov 27, 2026, 7:30 PM',
                      'service_name': 'Milk',
                      'sender_name': 'zain',
                    },
                    {
                      'notification_id': 5127,
                      'request_id': 4042,
                      'type': 'provider_left',
                      'notification_type': 'ProviderLeft',
                      'title': 'Provider Left (Newspaper)',
                      'message':
                          'Your Newspaper provider (kashif) has left your delivery area (currently 2181m away).',
                      'is_read': true,
                      'created_at': 'Nov 26, 2026, 8:00 AM',
                    },
                  ],
                };
              },
              apiPost: (endpoint, {body}) async {
                readCalls.add('$endpoint:${body?['user_id']}');
                return {'success': true};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Service Update: Co-Service Provider Assigned'), findsOneWidget);
        expect(find.text('Provider Arrived'), findsOneWidget);
        expect(find.text('Provider Nearby (Milkman)'), findsOneWidget);
        expect(find.text('NEW'), findsNWidgets(2));
        expect(find.text('Send Instructions (e.g. Gate / Directions)'), findsOneWidget);

        await tester.tap(find.text('Provider Arrived'));
        await tester.pumpAndSettle();

        expect(readCalls, ['/api/notifications/5138/read:3034']);
        expect(find.text('NEW'), findsOneWidget);
      },
    );

    testWidgets('shows error state with retry and reloads on Try Again', (tester) async {
      currentUser = UserModel(
        userId: 3034,
        userName: 'iqra',
        userEmail: 'iqra@example.test',
        userPassword: '',
        role: 'RESIDENT',
      );
      var attempts = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentNotifications(
            apiGet: (endpoint) async {
              attempts++;
              if (attempts == 1) {
                throw Exception('Network unreachable');
              }
              return {'success': true, 'notifications': []};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Failed to load notifications'), findsOneWidget);
      expect(find.text('Try Again'), findsOneWidget);

      await tester.tap(find.text('Try Again'));
      await tester.pumpAndSettle();

      expect(find.text('No notifications yet'), findsOneWidget);
    });
  });

  group('Provider Notifications Screen', () {
    testWidgets(
      'displays provider notifications (AlternativeProposed, ResidentMessage, RequestPending) and marks read on tap',
      (tester) async {
        currentUser = UserModel(
          userId: 2023,
          userName: 'zain',
          userEmail: 'zain@example.test',
          userPassword: '',
          role: 'PROVIDER',
        );

        final readCalls = <String>[];

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderNotifications(
              apiGet: (endpoint, {queryParameters, headers}) async {
                expect(endpoint, '/api/notifications/2023');
                return {
                  'success': true,
                  'notifications': [
                    {
                      'notification_id': 5153,
                      'request_id': 4047,
                      'type': 'alternative_proposed',
                      'notification_type': 'AlternativeProposed',
                      'title': 'Alternative Service Request',
                      'message':
                          'zain has shared an alternative delivery request for Milk (1) with you on 2026-11-29. [Days: Monday | Qty: 1 | Addr: Satellite Town | Notes: Ring bell]',
                      'is_read': false,
                      'created_at': 'Nov 29, 2026, 11:22 AM',
                      'service_name': 'Milk',
                      'sender_name': 'zain',
                      'service_date': '2026-11-29',
                      'related_notification_id': 12,
                    },
                    {
                      'notification_id': 5139,
                      'request_id': 4047,
                      'type': 'resident_instruction',
                      'notification_type': 'ResidentMessage',
                      'title': 'Delivery Instructions from iqra',
                      'message': 'Gate is open, leave at main door',
                      'is_read': false,
                      'created_at': 'Nov 27, 2026, 4:49 PM',
                      'service_name': 'Milk',
                      'sender_name': 'iqra',
                      'service_date': '2026-11-27',
                    },
                    {
                      'notification_id': 3067,
                      'request_id': 3040,
                      'type': 'request',
                      'notification_type': 'RequestPending',
                      'request_status': 'Pending',
                      'title': 'New service request',
                      'message': 'A resident requested Milk.',
                      'is_read': true,
                      'created_at': 'Oct 27, 2026, 3:46 PM',
                      'service_name': 'Milk',
                      'sender_name': 'munir',
                    },
                  ],
                };
              },
              apiPost: (endpoint, {body, headers}) async {
                readCalls.add('$endpoint:${body?['user_id']}');
                return {'success': true};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Alternative Service Request'), findsOneWidget);
        expect(find.text('Satellite Town'), findsOneWidget);
        expect(find.text('Ring bell'), findsOneWidget);
        expect(find.text('Accept Service'), findsOneWidget);
        expect(find.text('Decline'), findsOneWidget);

        expect(find.text('Delivery Instructions from iqra'), findsOneWidget);
        expect(find.text('Gate is open, leave at main door'), findsOneWidget);
        expect(find.text('NEW'), findsNWidgets(2));

        await tester.tap(find.text('Delivery Instructions from iqra'));
        await tester.pumpAndSettle();

        expect(readCalls, ['/api/notifications/5139/read:2023']);
        expect(find.text('NEW'), findsOneWidget);

        await tester.scrollUntilVisible(find.text('New service request'), 200);
        await tester.pumpAndSettle();

        expect(find.text('New service request'), findsOneWidget);
        expect(find.text('Accept Request'), findsOneWidget);
      },
    );

    testWidgets('shows error state with retry and reloads on Try Again', (tester) async {
      currentUser = UserModel(
        userId: 2023,
        userName: 'zain',
        userEmail: 'zain@example.test',
        userPassword: '',
        role: 'PROVIDER',
      );
      var attempts = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderNotifications(
            apiGet: (endpoint, {queryParameters, headers}) async {
              attempts++;
              if (attempts == 1) {
                throw Exception('Timeout');
              }
              return {'success': true, 'notifications': []};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Failed to load notifications'), findsOneWidget);
      expect(find.text('Try Again'), findsOneWidget);

      await tester.tap(find.text('Try Again'));
      await tester.pumpAndSettle();

      expect(find.text('No notifications yet'), findsOneWidget);
    });
  });

  group('Dashboard Unread Bell Badges', () {
    testWidgets('ResidentDashboard shows unread bell count and hides when zero', (tester) async {
      currentUser = UserModel(
        userId: 3034,
        userName: 'iqra',
        userEmail: 'iqra@example.test',
        userPassword: '',
        role: 'RESIDENT',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentDashboard(
            apiGet: (endpoint, {queryParameters}) async {
              if (endpoint == '/api/notifications/3034/unread-count') {
                return {'success': true, 'unread_count': 4};
              }
              if (endpoint == '/api/resident/location/3034') {
                return {'location': null};
              }
              return {'services': []};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('4'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentDashboard(
            key: UniqueKey(),
            apiGet: (endpoint, {queryParameters}) async {
              if (endpoint == '/api/notifications/3034/unread-count') {
                return {'success': true, 'unread_count': 0};
              }
              if (endpoint == '/api/resident/location/3034') {
                return {'location': null};
              }
              return {'services': []};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('4'), findsNothing);
      expect(find.text('0'), findsNothing);
    });

    testWidgets('ProviderDashboard shows unread bell count and hides when zero', (tester) async {
      currentUser = UserModel(
        userId: 2023,
        userName: 'zain',
        userEmail: 'zain@example.test',
        userPassword: '',
        role: 'PROVIDER',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderDashboard(
            providerName: 'zain',
            serviceType: 'Milkman',
            apiGet: (endpoint, {queryParameters}) async {
              return {'location': {'address_id': 1}};
            },
            visitsApiGet: (endpoint, {queryParameters}) async {
              return {'success': true, 'visits': []};
            },
            notificationsApiGet: (endpoint, {queryParameters}) async {
              expect(endpoint, '/api/notifications/2023/unread-count');
              return {'success': true, 'unread_count': 2};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('2'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderDashboard(
            key: UniqueKey(),
            providerName: 'zain',
            serviceType: 'Milkman',
            apiGet: (endpoint, {queryParameters}) async {
              return {'location': {'address_id': 1}};
            },
            visitsApiGet: (endpoint, {queryParameters}) async {
              return {'success': true, 'visits': []};
            },
            notificationsApiGet: (endpoint, {queryParameters}) async {
              return {'success': true, 'unread_count': 0};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('2'), findsNothing);
      expect(find.text('0'), findsNothing);
    });

    testWidgets('ProviderNotifications renders multi-date Extra request with independent Accept/Reject actions', (tester) async {
      currentUser = UserModel(
        userId: 2023,
        userName: 'zain',
        userEmail: 'zain@example.test',
        userPassword: '',
        role: 'PROVIDER',
      );

      String date1Status = 'Pending';
      String date2Status = 'Pending';
      String groupStatus = 'Pending';
      final postCalls = <Map<String, dynamic>>[];

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderNotifications(
            apiGet: (endpoint, {queryParameters, headers}) async {
              return {
                'success': true,
                'notifications': [
                  {
                    'notification_id': 9901,
                    'request_id': 701,
                    'notification_type': 'RequestPending',
                    'type': 'request',
                    'title': 'New Extra Service Request',
                    'message': 'Resident requested 2 extra Milk date(s):',
                    'is_read': false,
                    'request_status': 'Pending',
                    'request_kind': 'Extra',
                    'extra_group_status': groupStatus,
                    'service_name': 'Milk',
                    'sender_name': 'Ali',
                    'selected_dates': [
                      {
                        'date': '2026-12-20',
                        'day_name': 'Sunday',
                        'quantity': 2,
                        'status': date1Status,
                      },
                      {
                        'date': '2026-12-23',
                        'day_name': 'Wednesday',
                        'quantity': 1,
                        'status': date2Status,
                      },
                    ],
                  },
                ],
              };
            },
            apiPost: (endpoint, {body, headers}) async {
              postCalls.add({'endpoint': endpoint, 'body': body});
              if (endpoint.endsWith('/accept') && body?['date'] == '2026-12-20') {
                date1Status = 'Accepted';
                groupStatus = 'Partially Processed';
              } else if (endpoint.endsWith('/reject') && body?['date'] == '2026-12-23') {
                date2Status = 'Rejected';
                groupStatus = 'Fully Processed';
              }
              return {'success': true, 'message': 'Updated'};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Requested Extra Dates (2)'), findsOneWidget);
      expect(find.text('Sunday – 20 December 2026 • Qty: 2'), findsOneWidget);
      expect(find.text('Wednesday – 23 December 2026 • Qty: 1'), findsOneWidget);
      expect(find.text('Accept'), findsNWidgets(2));
      expect(find.text('Reject'), findsNWidgets(2));

      await tester.tap(find.text('Accept').first);
      await tester.pumpAndSettle();

      expect(postCalls.length, 1);
      expect(postCalls.first['endpoint'], '/api/resident/requests/701/accept');
      expect(postCalls.first['body']['date'], '2026-12-20');
      expect(find.text('Partially Processed'), findsOneWidget);
      expect(find.text('Accepted'), findsOneWidget);
      expect(find.text('Accept'), findsOneWidget);
      expect(find.text('Reject'), findsOneWidget);

      await tester.tap(find.text('Reject').first);
      await tester.pumpAndSettle();

      expect(postCalls.length, 2);
      expect(postCalls[1]['endpoint'], '/api/resident/requests/701/reject');
      expect(postCalls[1]['body']['date'], '2026-12-23');
      expect(find.text('Fully Processed'), findsOneWidget);
      expect(find.text('Rejected'), findsOneWidget);
      expect(find.text('Accept'), findsNothing);
      expect(find.text('Reject'), findsNothing);
    });
  });
}
