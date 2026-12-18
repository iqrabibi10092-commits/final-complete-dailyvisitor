import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/common/share_service_dialog.dart';
import 'package:frontend_application/screens/resident/resident_notifications.dart';
import 'package:frontend_application/screens/resident/resident_share_service_dialog.dart';
import 'package:frontend_application/screens/resident/resident_shift_deliveries.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  tearDown(() {
    currentUser = null;
  });

  group('Resident Alternative Service Sharing UI & Flows', () {
    testWidgets(
      'Switching Friend dynamically loads Friend B address and never displays Resident A address',
      (tester) async {
        final friends = [
          {'user_id': 2024, 'user_name': 'Amin'},
          {'user_id': 2025, 'user_name': 'Sara'},
        ];

        Future<dynamic> mockGet(
          String endpoint, {
          Map<String, String>? queryParameters,
        }) async {
          if (endpoint == '/api/resident/location/2024') {
            return {
              'success': true,
              'location': {
                'title': 'Amin Villa',
                'area': 'Satellite Town',
                'city': 'Rawalpindi',
                'province': 'Punjab',
              },
            };
          }
          if (endpoint == '/api/resident/location/2025') {
            return {
              'success': true,
              'location': {
                'title': 'Sara Home',
                'area': 'Bahria Phase 4',
                'city': 'Rawalpindi',
                'province': 'Punjab',
              },
            };
          }
          if (endpoint == '/api/friends/user-services') {
            return {
              'success': true,
              'services': [
                {
                  'request_id': 4048,
                  'service_name': 'Plastic Waste',
                  'provider_name': 'Ali Collector',
                  'address': 'Resident A Private Home, F-10, Islamabad',
                  'scheduled_days': ['Monday'],
                  'raw_quantity': '2',
                  'unit': 'bags',
                  'shift': 'Morning',
                },
              ],
            };
          }
          return {'success': true};
        }

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ResidentShareServiceDialog(
                friends: friends,
                initialFriend: friends.first,
                apiGet: mockGet,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Amin Villa, Satellite Town, Rawalpindi, Punjab'),
          findsOneWidget,
        );
        expect(find.textContaining('Resident A Private Home'), findsNothing);

        // Switch Friend dropdown from Amin to Sara
        await tester.tap(find.byKey(const Key('resident_share_friend_dropdown')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sara').last);
        await tester.pumpAndSettle();

        expect(
          find.text('Sara Home, Bahria Phase 4, Rawalpindi, Punjab'),
          findsOneWidget,
        );
        expect(
          find.text('Amin Villa, Satellite Town, Rawalpindi, Punjab'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Missing Friend saved delivery address shows warning and disables Share Service button',
      (tester) async {
        final friends = [
          {'user_id': 2099, 'user_name': 'Bilal'},
        ];

        Future<dynamic> mockGet(
          String endpoint, {
          Map<String, String>? queryParameters,
        }) async {
          if (endpoint == '/api/resident/location/2099') {
            return {'success': true, 'location': null};
          }
          if (endpoint == '/api/friends/user-services') {
            return {
              'success': true,
              'services': [
                {
                  'request_id': 4048,
                  'service_name': 'Plastic Waste',
                  'provider_name': 'Ali Collector',
                  'scheduled_days': ['Monday'],
                  'raw_quantity': '1',
                  'unit': 'bag',
                  'shift': 'Morning',
                },
              ],
            };
          }
          return {'success': true};
        }

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ResidentShareServiceDialog(
                friends: friends,
                initialFriend: friends.first,
                apiGet: mockGet,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.textContaining('no saved delivery address'),
          findsOneWidget,
        );

        final submitFinder =
            find.byKey(const Key('resident_share_submit_button'));
        final ElevatedButton submitBtn = tester.widget(submitFinder);
        expect(submitBtn.onPressed, isNull);
      },
    );

    testWidgets(
      'Multi-day selection sends Monday and Friday payload without Provider customer-day restriction',
      (tester) async {
        final friends = [
          {'user_id': 2024, 'user_name': 'Amin'},
        ];
        String? postedEndpoint;
        Map<String, dynamic>? postedBody;
        bool? poppedResult;

        Future<dynamic> mockGet(
          String endpoint, {
          Map<String, String>? queryParameters,
        }) async {
          if (endpoint == '/api/resident/location/2024') {
            return {
              'success': true,
              'location': {
                'title': '45B Oak St',
                'area': 'Clifton',
                'city': 'Karachi',
              },
            };
          }
          if (endpoint == '/api/friends/user-services') {
            return {
              'success': true,
              'services': [
                {
                  'request_id': 4048,
                  'service_name': 'Plastic Waste',
                  'provider_name': 'Ali Collector',
                  'scheduled_days': ['Monday'],
                  'raw_quantity': '2',
                  'unit': 'bags',
                  'shift': 'Morning',
                },
              ],
            };
          }
          return {'success': true};
        }

        Future<dynamic> mockPost(
          String endpoint, {
          Map<String, dynamic>? body,
        }) async {
          postedEndpoint = endpoint;
          postedBody = body;
          return {'success': true, 'arrangement_id': 99};
        }

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      poppedResult = await showDialog<bool>(
                        context: context,
                        builder: (_) => ResidentShareServiceDialog(
                          friends: friends,
                          initialFriend: friends.first,
                          apiGet: mockGet,
                          apiPost: mockPost,
                        ),
                      );
                    },
                    child: const Text('Open Share Dialog'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Share Dialog'));
        await tester.pumpAndSettle();

        // Friday was not on Resident A's service (only Monday was),
        // yet Resident sharing must allow selecting Friday too.
        final fridayTile = find.byKey(const Key('resident_share_day_Friday'));
        await tester.ensureVisible(fridayTile);
        await tester.tap(fridayTile);
        await tester.pumpAndSettle();

        final submitFinder =
            find.byKey(const Key('resident_share_submit_button'));
        await tester.ensureVisible(submitFinder);
        await tester.tap(submitFinder);
        await tester.pumpAndSettle();

        expect(postedEndpoint, '/api/friends/share-service');
        expect(postedBody?['service_request_id'], 4048);
        expect(postedBody?['friend_user_id'], 2024);
        expect(postedBody?['delivery_address'], '45B Oak St, Clifton, Karachi');
        expect(postedBody?['selected_days'], ['Monday', 'Friday']);
        expect(postedBody?['shift_title'], 'Morning');
        expect(poppedResult, isTrue);
      },
    );

    testWidgets(
      'Weekly Schedule displays accepted Shared Service with Friend B address, shift, qty, and Shared badge',
      (tester) async {
        currentUser = UserModel(
          userId: 2024,
          userName: 'Amin',
          userEmail: 'amin@test.com',
          userPassword: '',
          role: 'RESIDENT',
        );

        final sharedSub = {
          'request_id': 4048,
          'arrangement_id': 14,
          'is_shared_service': true,
          'request_kind': 'Shared',
          'shared_by_name': 'Iqra',
          'service_name': 'Garbage Collector',
          'subservice_name': 'Plastic Waste',
          'provider_name': 'Ali Collector',
          'status': 'Active',
          'delivery_days': ['Monday', 'Friday'],
          'shift': 'Morning',
          'quantity': '2 bags',
          'address': '45B Oak St, Clifton, Karachi',
          'schedule': [
            {
              'day_title': 'Monday',
              'shifts': [
                {'title': 'Morning'}
              ],
              'quantity': '2 bags',
            },
            {
              'day_title': 'Friday',
              'shifts': [
                {'title': 'Morning'}
              ],
              'quantity': '2 bags',
            },
          ],
        };

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentShiftDeliveriesScreen(
              shift: 'All',
              title: 'All Active Deliveries',
              initialView: 'weekly',
              services: [sharedSub],
              allTodayServices: const [],
              allServices: [sharedSub],
              apiGet: (endpoint, {queryParameters}) async {
                return {
                  'success': true,
                  'services': [sharedSub],
                  'accepted': [sharedSub],
                  'pending': [],
                  'rejected': [],
                };
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Plastic Waste'), findsOneWidget);
        expect(find.text('Shared by Iqra'), findsOneWidget);
        expect(find.text('Monday, Friday'), findsOneWidget);
        expect(find.text('Shift: Morning'), findsOneWidget);
        expect(find.text('Qty: 2 bags'), findsOneWidget);
        expect(find.text('45B Oak St, Clifton, Karachi'), findsOneWidget);
      },
    );

    testWidgets(
      'Resolved Alternative Service notification displays Status badge instead of Accept/Decline buttons',
      (tester) async {
        currentUser = UserModel(
          userId: 2024,
          userName: 'Amin',
          userEmail: 'amin@test.com',
          userPassword: '',
          role: 'RESIDENT',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentNotifications(
              apiGet: (endpoint) async {
                return {
                  'success': true,
                  'notifications': [
                    {
                      'notification_id': 77,
                      'notification_type': 'AlternativeProposed',
                      'type': 'alternative_service',
                      'title': 'New Shared Service Proposal',
                      'message': 'Iqra shared Plastic Waste with you.',
                      'is_read': true,
                      'created_at': 'Dec 1, 2026',
                      'sender_name': 'Iqra',
                      'service_name': 'Plastic Waste',
                      'quantity': '2 bags',
                      'delivery_days': 'Monday, Friday',
                      'delivery_address': '45B Oak St, Clifton, Karachi',
                      'related_notification_id': 14,
                      'arrangement_status': 'Accepted',
                    },
                  ],
                };
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Status: Accepted'), findsOneWidget);
        expect(find.text('Accept Service'), findsNothing);
        expect(find.text('Decline'), findsNothing);
      },
    );

    testWidgets(
      'Provider ShareServiceDialog regression check preserves Provider UI unchanged',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ShareServiceDialog(
                friend: {'user_id': 5, 'user_name': 'Kamran'},
                role: 'PROVIDER',
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Share Co-Service Provider'), findsOneWidget);
        expect(find.text('Sharing with Kamran (USER)'), findsOneWidget);
      },
    );
  });
}
