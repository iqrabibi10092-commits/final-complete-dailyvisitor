import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_customers.dart';
import 'package:frontend_application/screens/provider/provider_notifications.dart';
import 'package:frontend_application/screens/resident/resident_notifications.dart';
import 'package:frontend_application/screens/resident/resident_service_details.dart';
import 'package:frontend_application/screens/resident/resident_services.dart';
import 'package:frontend_application/services/global.dart';
import 'package:frontend_application/services/service_schedule_helper.dart';

void main() {
  tearDown(() {
    currentUser = null;
  });

  group('Phase 1 — Individual Subscription Termination, Pause & Approval', () {
    testWidgets(
      'Resident My Services removes Extra button, keeps Add New Service/Details/Edit, and shows Active/Paused/Ended statuses',
      (tester) async {
        currentUser = UserModel(
          userId: 3034,
          userName: 'Iqra',
          userEmail: 'iqra@test.com',
          userPassword: '',
          role: 'RESIDENT',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentServices(
              apiGet: (endpoint) async {
                return {
                  'success': true,
                  'services': [
                    {
                      'request_id': 4047,
                      'service_name': 'Milk Delivery',
                      'subservice_name': 'Fresh Milk',
                      'provider_name': 'Ali Dairy',
                      'status': 'Accepted',
                      'repeat_type': 'Weekly',
                      'service_type': 'Regular',
                      'service_price': 200,
                      'price_unit': 'liter',
                      'schedule': [
                        {
                          'day_title': 'Monday',
                          'shifts': ['Morning'],
                          'quantity': '2',
                        }
                      ],
                    },
                    {
                      'request_id': 4049,
                      'service_name': 'Newspaper',
                      'subservice_name': 'The Daily News',
                      'provider_name': 'Khan News',
                      'status': 'Paused',
                      'repeat_type': 'Weekly',
                      'service_type': 'Regular',
                      'service_price': 100,
                      'price_unit': 'copy',
                      'termination_request': {
                        'termination_id': 4,
                        'status': 'Pending',
                        'initiator_role': 'RESIDENT',
                        'reason': 'Switching to digital',
                      },
                      'schedule': [],
                    },
                    {
                      'request_id': 4050,
                      'service_name': 'Garbage Collector',
                      'subservice_name': 'Plastic Waste',
                      'provider_name': 'CleanCo',
                      'status': 'Ended',
                      'repeat_type': 'Weekly',
                      'service_type': 'Regular',
                      'service_price': 500,
                      'price_unit': 'month',
                      'termination_request': {
                        'termination_id': 5,
                        'status': 'Approved',
                        'initiator_role': 'PROVIDER',
                        'reason': 'Route discontinued',
                      },
                      'schedule': [],
                    },
                  ],
                };
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Add New Service'), findsOneWidget);
        expect(find.text('Active Services'), findsOneWidget);
        expect(find.text('Pending Unsubscribe Requests'), findsOneWidget);
        expect(find.text('Extra'), findsNothing);
        expect(find.text('Rs. 200 / liter'), findsNothing); // Detailed pricing moved to Details
        expect(find.text('Edit'), findsOneWidget); // Only on Active 4047
        expect(find.text('Active'), findsOneWidget);
        expect(find.text('Paused'), findsOneWidget);
        expect(
          find.textContaining('Switching to digital'),
          findsOneWidget,
        );

        await tester.scrollUntilVisible(
          find.text('Ended'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Ended / Unsubscribed Services'), findsOneWidget);
        expect(find.text('Ended'), findsOneWidget);
        expect(find.text('Extra'), findsNothing);
      },
    );

    testWidgets(
      'Resident Details submits Request Unsubscribe and pauses subscription immediately',
      (tester) async {
        currentUser = UserModel(
          userId: 3034,
          userName: 'Iqra',
          userEmail: 'iqra@test.com',
          userPassword: '',
          role: 'RESIDENT',
        );

        String? postedEndpoint;
        Map<String, dynamic>? postedBody;

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentServiceDetails(
              serviceName: 'Newspaper',
              serviceData: {
                'request_id': 4049,
                'service_name': 'Newspaper',
                'subservice_name': 'The Daily News',
                'provider_name': 'Khan News',
                'status': 'Accepted',
                'service_price': 100,
                'price_unit': 'copy',
                'schedule': [
                  {
                    'day_title': 'Friday',
                    'shifts': ['Morning'],
                    'quantity': '1',
                  }
                ],
              },
              apiGet: (endpoint, {headers, queryParameters}) async {
                return {'success': true, 'services': []};
              },
              apiPost: (endpoint, {body, headers}) async {
                postedEndpoint = endpoint;
                postedBody = body;
                return {
                  'success': true,
                  'subscription_state': 'Paused',
                  'termination_request': {
                    'termination_id': 11,
                    'request_id': 4049,
                    'initiator_role': 'RESIDENT',
                    'recipient_role': 'PROVIDER',
                    'reason': 'Moving out soon',
                    'status': 'Pending',
                    'paused_from_date': '2026-12-01',
                  },
                };
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final reqBtn = find.byKey(const Key('resident_request_unsubscribe_button'));
        await tester.ensureVisible(reqBtn);
        await tester.tap(reqBtn);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('termination_reason_field')),
          'Moving out soon',
        );
        await tester.tap(find.byKey(const Key('confirm_unsubscribe_button')));
        await tester.pumpAndSettle();

        expect(postedEndpoint, '/api/subscriptions/4049/terminate-request');
        expect(postedBody?['reason'], 'Moving out soon');
        expect(find.text('Paused'), findsOneWidget);
        expect(
          find.text('Unsubscribe Request Pending Provider Approval'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Provider My Customers opens selected Resident service details, submits Request Unsubscribe, and handles Resident termination response',
      (tester) async {
        currentUser = UserModel(
          userId: 2023,
          userName: 'Ali Dairy',
          userEmail: 'ali@test.com',
          userPassword: '',
          role: 'PROVIDER',
        );

        String? lastPostEndpoint;
        Map<String, dynamic>? lastPostBody;

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderCustomersScreen(
              serviceType: 'Milkman',
              apiGet: (endpoint, {headers, queryParameters}) async {
                if (endpoint.contains('/termination-status')) {
                  return {'success': false};
                }
                return {
                  'success': true,
                  'customers': [
                    {
                      'resident_id': 3034,
                      'resident_name': 'Iqra',
                      'address': {
                        'formatted_address': 'House 12, Satellite Town',
                      },
                      'services': [
                        {
                          'request_id': 4047,
                          'service_name': 'Fresh Milk',
                          'parent_service': 'Milk',
                          'display_service': 'Milk • Fresh Milk',
                          'status': 'Accepted',
                          'subscription_state': 'Active',
                          'delivery_days': ['Monday', 'Friday'],
                          'quantity': '2 liters',
                          'shift': 'Morning',
                          'service_price': 200,
                          'price_unit': 'liter',
                        },
                        {
                          'request_id': 4048,
                          'service_name': 'Plastic Waste',
                          'parent_service': 'Garbage',
                          'display_service': 'Garbage • Plastic Waste',
                          'status': 'Paused',
                          'subscription_state': 'Paused',
                          'termination_request': {
                            'termination_id': 22,
                            'initiator_role': 'RESIDENT',
                            'recipient_role': 'PROVIDER',
                            'reason': 'Not needed anymore',
                            'status': 'Pending',
                            'paused_from_date': '2026-12-01',
                          },
                        },
                      ],
                    },
                  ],
                };
              },
              apiPost: (endpoint, {body, headers}) async {
                lastPostEndpoint = endpoint;
                lastPostBody = body;
                if (endpoint.contains('terminate-request')) {
                  return {
                    'success': true,
                    'subscription_state': 'Paused',
                    'termination_request': {
                      'termination_id': 21,
                      'initiator_role': 'PROVIDER',
                      'recipient_role': 'RESIDENT',
                      'reason': 'Route discontinued',
                      'status': 'Pending',
                      'paused_from_date': '2026-12-01',
                    },
                  };
                }
                return {
                  'success': true,
                  'subscription_state': 'Ended',
                  'termination_request': {
                    'termination_id': 22,
                    'status': 'Approved',
                    'reason': 'Not needed anymore',
                  },
                };
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap active Milk subscription (4047) -> Request Unsubscribe
        final milkTile = find.byKey(const Key('provider_customer_service_4047'));
        await tester.ensureVisible(milkTile);
        await tester.tap(milkTile);
        await tester.pumpAndSettle();

        final provReqBtn =
            find.byKey(const Key('provider_request_unsubscribe_button'));
        await tester.scrollUntilVisible(
          provReqBtn,
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        await tester.tap(provReqBtn);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('provider_termination_reason_field')),
          'Route discontinued',
        );
        await tester.tap(
          find.byKey(const Key('provider_confirm_unsubscribe_button')),
        );
        await tester.pumpAndSettle();

        expect(lastPostEndpoint, '/api/subscriptions/4047/terminate-request');
        expect(lastPostBody?['reason'], 'Route discontinued');
        expect(find.text('Paused'), findsOneWidget);

        // Navigate back, dismiss snackbar, and tap Resident-initiated Paused subscription (4048) -> Accept & End
        await tester.pageBack();
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        final wasteTile = find.byKey(const Key('provider_customer_service_4048'));
        await tester.ensureVisible(wasteTile);
        await tester.tap(wasteTile);
        await tester.pumpAndSettle();

        final approveBtn =
            find.byKey(const Key('provider_approve_termination_button'));
        await tester.scrollUntilVisible(
          approveBtn,
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        await tester.tap(approveBtn);
        await tester.pumpAndSettle();

        expect(
          lastPostEndpoint,
          '/api/subscriptions/termination-requests/22/respond',
        );
        expect(lastPostBody?['action'], 'approve');
        expect(find.text('Ended'), findsOneWidget);
      },
    );

    testWidgets(
      'Provider Notifications displays Resident termination request and handles Accept action',
      (tester) async {
        currentUser = UserModel(
          userId: 3030,
          userName: 'Khan News',
          userEmail: 'khan@test.com',
          userPassword: '',
          role: 'PROVIDER',
        );
        String? provEndpoint;
        Map<String, dynamic>? provBody;

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderNotifications(
              apiGet: (endpoint, {headers, queryParameters}) async {
                return {
                  'success': true,
                  'notifications': [
                    {
                      'notification_id': 91,
                      'notification_type': 'TerminationRequested',
                      'type': 'termination_requested',
                      'title': 'Unsubscribe Request: The Daily News',
                      'message': 'Iqra requested to end The Daily News.',
                      'sender_name': 'Iqra',
                      'service_name': 'The Daily News',
                      'termination_id': 77,
                      'termination_status': 'Pending',
                      'termination_reason': 'Travelling abroad',
                      'termination_request_date': 'Dec 1, 2026',
                      'is_termination_recipient': true,
                      'is_read': false,
                    },
                  ],
                };
              },
              apiPost: (endpoint, {body, headers}) async {
                provEndpoint = endpoint;
                provBody = body;
                return {'success': true, 'message': 'Unsubscribe approved.'};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Travelling abroad'), findsOneWidget);
        expect(find.text('Pending'), findsOneWidget);
        await tester.tap(find.byKey(const Key('notif_accept_termination_77')));
        await tester.pumpAndSettle();

        expect(
          provEndpoint,
          '/api/subscriptions/termination-requests/77/respond',
        );
        expect(provBody?['action'], 'approve');
      },
    );

    testWidgets(
      'Resident Notifications displays Provider termination request and handles Reject action',
      (tester) async {
        currentUser = UserModel(
          userId: 3034,
          userName: 'Iqra',
          userEmail: 'iqra@test.com',
          userPassword: '',
          role: 'RESIDENT',
        );
        String? resEndpoint;
        Map<String, dynamic>? resBody;

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentNotifications(
              apiGet: (endpoint) async {
                return {
                  'success': true,
                  'notifications': [
                    {
                      'notification_id': 92,
                      'notification_type': 'TerminationRequested',
                      'type': 'termination_requested',
                      'title': 'Unsubscribe Request: Milk',
                      'message': 'Ali Dairy requested to end Milk.',
                      'sender_name': 'Ali Dairy',
                      'service_name': 'Milk',
                      'termination_id': 88,
                      'termination_status': 'Pending',
                      'termination_reason': 'Short supply',
                      'is_termination_recipient': true,
                      'is_read': false,
                    },
                  ],
                };
              },
              apiPost: (endpoint, {body}) async {
                resEndpoint = endpoint;
                resBody = body;
                return {'success': true, 'message': 'Subscription resumed.'};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Short supply'), findsOneWidget);
        await tester.tap(find.byKey(const Key('notif_reject_termination_88')));
        await tester.pumpAndSettle();

        expect(
          resEndpoint,
          '/api/subscriptions/termination-requests/88/respond',
        );
        expect(resBody?['action'], 'reject');
      },
    );

    test('ServiceScheduleHelper excludes Paused and Ended subscriptions from future delivery occurrences', () {
      final monday = DateTime(2026, 11, 30, 8, 0); // Monday
      final services = [
        {
          'request_id': 1,
          'service_name': 'Milk',
          'status': 'Accepted',
          'repeat_type': 'Weekly',
          'schedule': [
            {
              'day_title': 'Monday',
              'shifts': ['Morning'],
              'quantity': '1',
            },
          ],
        },
        {
          'request_id': 2,
          'service_name': 'Newspaper',
          'status': 'Paused',
          'repeat_type': 'Weekly',
          'schedule': [
            {
              'day_title': 'Monday',
              'shifts': ['Morning'],
              'quantity': '1',
            },
          ],
        },
        {
          'request_id': 3,
          'service_name': 'Garbage',
          'status': 'Ended',
          'repeat_type': 'Weekly',
          'schedule': [
            {
              'day_title': 'Monday',
              'shifts': ['Morning'],
              'quantity': '1',
            },
          ],
        },
      ];

      final todayOccurrences =
          ServiceScheduleHelper.getTodayOccurrences(services, monday);
      expect(todayOccurrences.length, 1);
      expect(todayOccurrences.first['service_name'], 'Milk');
    });

    testWidgets(
      'Resident Details opened from My Services hides Extra section, shows complete info + Request to Unsubscribe + Monthly Delivery History with previous month navigation',
      (tester) async {
        currentUser = UserModel(
          userId: 3034,
          userName: 'Iqra',
          userEmail: 'iqra@test.com',
          userPassword: '',
          role: 'RESIDENT',
        );

        final now = ServiceScheduleHelper.getNow();
        final prevDt = DateTime(now.year, now.month - 1, 1);
        final prevYm =
            '${prevDt.year.toString().padLeft(4, '0')}-${prevDt.month.toString().padLeft(2, '0')}';

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentServiceDetails(
              serviceName: 'Garbage Collector',
              showExtraSection: false,
              serviceData: {
                'request_id': 4048,
                'service_name': 'Garbage Collector',
                'subservice_name': 'Plastic Waste',
                'provider_name': 'CleanCo',
                'provider_contact': '03001234567',
                'status': 'Accepted',
                'repeat_type': 'Weekly',
                'service_type': 'Regular',
                'service_price': 500,
                'price_unit': 'month',
                'quantity': '2 bags',
                'address': 'House 12, Satellite Town, Rawalpindi, Punjab',
                'start_date': '2026-11-01',
                'schedule': [
                  {
                    'day_title': 'Monday',
                    'shifts': ['Evening'],
                    'quantity': '2',
                  },
                ],
              },
              apiGet: (endpoint, {headers, queryParameters}) async {
                if (endpoint.contains('/monthly-history')) {
                  final m = queryParameters?['month'];
                  if (m == prevYm) {
                    return {
                      'success': true,
                      'request_id': 4048,
                      'month': prevYm,
                      'summary': {
                        'month': prevYm,
                        'total_completed': 4,
                        'total_unable': 1,
                        'total_pending': 0,
                        'total_records': 5,
                      },
                      'records': [
                        {
                          'date': '$prevYm-10',
                          'status': 'Completed',
                        },
                        {
                          'date': '$prevYm-12',
                          'status': 'Unable',
                          'reason': 'Gate locked',
                        },
                      ],
                    };
                  }
                  return {
                    'success': true,
                    'request_id': 4048,
                    'month': m,
                    'summary': {
                      'month': m,
                      'total_completed': 2,
                      'total_unable': 0,
                      'total_pending': 1,
                      'total_records': 3,
                    },
                    'records': [
                      {'date': '$m-01', 'status': 'Completed'},
                      {'date': '$m-05', 'status': 'Pending'},
                    ],
                  };
                }
                return {'success': true, 'services': []};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Extra Service'), findsNothing);
        expect(find.text('Request Extra Service'), findsNothing);
        expect(
          find.text('House 12, Satellite Town, Rawalpindi, Punjab'),
          findsOneWidget,
        );
        expect(find.text('ID #4048 • Started 2026-11-01'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Monthly Delivery History'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(find.text('Monthly Delivery History'), findsOneWidget);
        expect(find.text('2'), findsWidgets); // total_completed in current month

        // Tap previous month button and verify historical month loads
        final prevBtn = find.byKey(const Key('history_prev_month_button'));
        await tester.ensureVisible(prevBtn);
        await tester.tap(prevBtn);
        await tester.pumpAndSettle();

        expect(find.text('4'), findsOneWidget); // total_completed in prev month
        expect(find.text('Reason: Gate locked'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.byKey(const Key('resident_request_unsubscribe_button')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Request to Unsubscribe'), findsOneWidget);
      },
    );
  });
}
