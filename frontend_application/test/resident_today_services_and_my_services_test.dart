import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/resident/resident_dashboard.dart';
import 'package:frontend_application/screens/resident/resident_service_details.dart';
import 'package:frontend_application/screens/resident/resident_services.dart';
import 'package:frontend_application/screens/resident/resident_shift_deliveries.dart';
import 'package:frontend_application/services/global.dart';
import 'package:frontend_application/services/service_schedule_helper.dart';

void main() {
  setUp(() {
    currentUser = UserModel(
      userId: 101,
      userName: 'Test Resident',
      userEmail: 'resident@test.com',
      userPassword: '',
      role: 'RESIDENT',
    );
  });

  tearDown(() {
    currentUser = null;
  });

  group('ServiceScheduleHelper tests', () {
    test('Correct status normalization', () {
      expect(ServiceScheduleHelper.normalizeStatus('ACCEPTED'), 'Active');
      expect(ServiceScheduleHelper.normalizeStatus('accepted'), 'Active');
      expect(ServiceScheduleHelper.normalizeStatus('Active'), 'Active');
      expect(ServiceScheduleHelper.normalizeStatus('pending'), 'Pending');
      expect(ServiceScheduleHelper.normalizeStatus('rejected'), 'Rejected');
      expect(ServiceScheduleHelper.normalizeStatus('Cancelled'), 'Cancelled');
    });

    test('Pending or Rejected services are not treated as active', () {
      expect(ServiceScheduleHelper.isSubscriptionActive('Pending'), isFalse);
      expect(ServiceScheduleHelper.isSubscriptionActive('Rejected'), isFalse);
      expect(ServiceScheduleHelper.isSubscriptionActive('Accepted'), isTrue);
      expect(ServiceScheduleHelper.isSubscriptionActive('Active'), isTrue);
    });

    test('Weekly service matches only selected weekdays', () {
      // 2026-10-31 is Saturday
      final saturday = DateTime(2026, 10, 31);
      final monday = DateTime(2026, 11, 2);

      final service = {
        'status': 'Accepted',
        'repeat_type': 'Weekly',
        'service_type': 'Regular',
        'schedule': [
          {
            'day_title': 'Saturday',
            'shifts': [
              {'title': 'Morning', 'from_time': '06:00', 'to_time': '10:00'}
            ],
            'quantity': '2'
          }
        ]
      };

      expect(ServiceScheduleHelper.isScheduledOnDate(service, saturday), isTrue);
      expect(ServiceScheduleHelper.isScheduledOnDate(service, monday), isFalse);
    });

    test('Daily service matches every day', () {
      final saturday = DateTime(2026, 10, 31);
      final sunday = DateTime(2026, 11, 1);

      final service = {
        'status': 'Accepted',
        'repeat_type': 'Daily',
        'service_type': 'Regular',
        'schedule': []
      };

      expect(ServiceScheduleHelper.isScheduledOnDate(service, saturday), isTrue);
      expect(ServiceScheduleHelper.isScheduledOnDate(service, sunday), isTrue);
    });

    test('One-Time service is scheduled only on selected date and expires afterwards', () {
      final monday = DateTime(2026, 12, 14);
      final tuesday = DateTime(2026, 12, 15);
      final nextMonday = DateTime(2026, 12, 21);

      final oneTimeService = {
        'status': 'Accepted',
        'service_type': 'One-Time',
        'repeat_type': 'One-Time',
        'start_date': '2026-12-14',
        'schedule': [
          {
            'day_title': 'Monday',
            'shifts': ['Morning'],
            'quantity': '1'
          }
        ],
      };

      expect(ServiceScheduleHelper.isScheduledOnDate(oneTimeService, monday), isTrue);
      expect(ServiceScheduleHelper.isScheduledOnDate(oneTimeService, tuesday), isFalse);
      expect(ServiceScheduleHelper.isScheduledOnDate(oneTimeService, nextMonday), isFalse);

      final expiredService = {
        ...oneTimeService,
        'status': 'Expired',
        'is_expired': true,
      };
      expect(ServiceScheduleHelper.isServiceEntryActive(expiredService), isFalse);
      expect(ServiceScheduleHelper.getTodayOccurrences([expiredService], tuesday), isEmpty);
    });

    test('Shared service stays visible on Original Resident Today Schedule with synchronized alternate status', () {
      final today = DateTime(2026, 12, 14);
      const todayStr = '2026-12-14';
      for (final label in [
        'Shared – Awaiting Acceptance',
        'Accepted by Alternate Provider',
        'Received by Alternate Provider',
        'Completed',
      ]) {
        final service = {
          'request_id': 901,
          'service_name': 'Milk',
          'subservice_name': 'Fresh Milk',
          'provider_name': 'Original Provider',
          'status': 'Accepted',
          'service_type': 'Regular',
          'repeat_type': 'Weekly',
          'shared_away_dates': [todayStr],
          'alternate_delivery_statuses': {
            todayStr: {
              'state': label,
              'label': label,
              'alternate_user_name': 'Alt Provider B',
            },
          },
          'schedule': [
            {
              'day_title': 'Monday',
              'shifts': ['Morning'],
              'quantity': '2',
            }
          ],
        };
        final occurrences = ServiceScheduleHelper.getTodayOccurrences([service], today);
        expect(occurrences.length, 1);
        expect(occurrences.first['delivery_status'], label);
      }
    });
  });

  group('Resident Dashboard & Today Services widget tests', () {
    testWidgets('Dashboard shows Today Services section with empty state when no services scheduled',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ResidentDashboard(
            apiGet: (endpoint, {queryParameters}) async {
              if (endpoint.contains('/location/')) {
                return {'location': {'area': 'Satellite Town', 'city': 'Rawalpindi'}};
              }
              if (endpoint.contains('/services/')) {
                return {'services': []};
              }
              return {};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text("Today's Services"), findsOneWidget);
      expect(find.text('View All'), findsOneWidget);
      expect(find.text('No services scheduled for today'), findsOneWidget);
      expect(find.text('0 Scheduled'), findsOneWidget);
    });

    testWidgets("Dashboard shows active service scheduled for today and hides pending service",
        (tester) async {
      final now = ServiceScheduleHelper.getNow();
      final todayDayName = ServiceScheduleHelper.dayNames[now.weekday - 1];

      final mockServices = [
        {
          'request_id': 101,
          'service_name': 'Milkman',
          'subservice_name': 'Cow Milk',
          'provider_name': 'Ali Khan',
          'status': 'Accepted', // Active
          'repeat_type': 'Weekly',
          'service_type': 'Regular',
          'service_price': 220,
          'price_unit': 'Litre',
          'schedule': [
            {
              'day_title': todayDayName,
              'shifts': [
                {'title': 'Morning', 'from_time': '07:00', 'to_time': '09:00'}
              ],
              'quantity': '2',
            }
          ],
        },
        {
          'request_id': 102,
          'service_name': 'Garbage Collector',
          'subservice_name': 'Daily Trash',
          'provider_name': 'Usman Waste',
          'status': 'Pending', // Should NOT appear in Today's confirmed deliveries
          'repeat_type': 'Weekly',
          'service_type': 'Regular',
          'schedule': [
            {
              'day_title': todayDayName,
              'shifts': [
                {'title': 'Morning', 'from_time': '06:00', 'to_time': '08:00'}
              ],
              'quantity': '1',
            }
          ],
        }
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentDashboard(
            apiGet: (endpoint, {queryParameters}) async {
              if (endpoint.contains('/location/')) {
                return {'location': {'area': 'Satellite Town', 'city': 'Rawalpindi'}};
              }
              if (endpoint.contains('/services/')) {
                return {'services': mockServices};
              }
              return {};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Cow Milk must appear
      expect(find.text('Cow Milk'), findsOneWidget);
      expect(find.text('Provider: Ali Khan'), findsOneWidget);
      expect(find.text('1 Scheduled'), findsOneWidget);
      // Pending Garbage Collector must NOT appear
      expect(find.text('Daily Trash'), findsNothing);

      // Verify Morning Deliveries section header and View All Morning
      expect(find.text('Morning Deliveries — 1 Service'), findsOneWidget);
      expect(find.text('View All Morning'), findsOneWidget);
      expect(find.text('View All Afternoon'), findsOneWidget);
      expect(find.text('View All Evening'), findsOneWidget);
    });

    testWidgets('My Services displays redesigned cards with frequency, price and next delivery',
        (tester) async {
      final now = ServiceScheduleHelper.getNow();
      final todayDayName = ServiceScheduleHelper.dayNames[now.weekday - 1];

      final mockServices = [
        {
          'request_id': 201,
          'service_name': 'Newspaper',
          'subservice_name': 'Daily Jang',
          'provider_name': 'Ibrar News',
          'status': 'Accepted',
          'repeat_type': 'Weekly',
          'service_type': 'Regular',
          'service_price': 50,
          'price_unit': 'Piece',
          'schedule': [
            {
              'day_title': todayDayName,
              'shifts': [
                {'title': 'Morning', 'from_time': '06:00', 'to_time': '08:00'}
              ],
              'quantity': '1',
            }
          ],
          'visits': [],
          'extra_requests': [],
        }
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentServices(
            apiGet: (endpoint) async {
              return {
                'success': true,
                'services': mockServices,
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Active Services'), findsOneWidget);
      expect(find.text('Ended / Unsubscribed Services'), findsOneWidget);
      expect(find.text('Pending Unsubscribe Requests'), findsNothing);
      expect(find.text('Newspaper'), findsOneWidget);
      expect(find.text('Daily Jang'), findsOneWidget);
      expect(find.text('Provider: Ibrar News'), findsOneWidget);
      expect(find.text('Active'), findsOneWidget);
      expect(find.text('Rs. 50 / Piece'), findsNothing);
      expect(find.text('Details'), findsOneWidget);
      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('Extra'), findsNothing);
    });

    testWidgets('View All Morning opens shift-specific delivery list screen with required fields and no provider actions',
        (tester) async {
      final now = ServiceScheduleHelper.getNow();
      final todayDayName = ServiceScheduleHelper.dayNames[now.weekday - 1];

      final mockServices = [
        {
          'request_id': 101,
          'service_name': 'Milkman',
          'subservice_name': 'Cow Milk',
          'provider_name': 'Ali Khan',
          'status': 'Accepted',
          'repeat_type': 'Weekly',
          'service_type': 'Regular',
          'service_price': 220,
          'price_unit': 'Litre',
          'address': 'Satellite Town, Rawalpindi',
          'schedule': [
            {
              'day_title': todayDayName,
              'shifts': [
                {'title': 'Morning', 'from_time': '07:00', 'to_time': '09:00'}
              ],
              'quantity': '2',
            }
          ],
          'visits': [
            {
              'service_date': '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}',
              'status': 'In Progress',
            }
          ],
        },
        {
          'request_id': 102,
          'service_name': 'Garbage Collector',
          'subservice_name': 'Evening Waste',
          'provider_name': 'Tariq Clean',
          'status': 'Accepted',
          'repeat_type': 'Weekly',
          'service_type': 'Regular',
          'service_price': 500,
          'price_unit': 'Month',
          'address': 'Satellite Town, Rawalpindi',
          'schedule': [
            {
              'day_title': todayDayName,
              'shifts': [
                {'title': 'Evening', 'from_time': '18:00', 'to_time': '20:00'}
              ],
              'quantity': '1',
            }
          ],
        },
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentDashboard(
            apiGet: (endpoint, {queryParameters}) async {
              if (endpoint.contains('/location/')) {
                return {'location': {'area': 'Satellite Town', 'city': 'Rawalpindi'}};
              }
              if (endpoint.contains('/services/')) {
                return {'services': mockServices};
              }
              return {};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Verify "View All Morning" is present
      final viewAllMorningFinder = find.text('View All Morning');
      expect(viewAllMorningFinder, findsOneWidget);

      // 2. Tap "View All Morning"
      await tester.tap(viewAllMorningFinder);
      await tester.pumpAndSettle();

      // 3. Verify it opened ResidentShiftDeliveriesScreen with Morning Deliveries title
      expect(find.byType(ResidentShiftDeliveriesScreen), findsOneWidget);
      expect(find.text('Morning Deliveries (1)'), findsOneWidget);
      // It should NOT be the general My Services screen
      expect(find.byType(ResidentServices), findsNothing);

      // 4. Verify Morning Deliveries screen displays required details:
      // Service name, Provider name, Quantity, Delivery time, Delivery status, Delivery address
      expect(find.text('Cow Milk'), findsOneWidget);
      expect(find.text('Provider: Ali Khan'), findsOneWidget);
      expect(find.text('2 Litre'), findsOneWidget);
      expect(find.text('07:00 - 09:00'), findsOneWidget);
      expect(find.text('In Progress'), findsOneWidget);
      expect(find.text('Satellite Town, Rawalpindi'), findsOneWidget);

      // Evening Waste should NOT be in the Morning view
      expect(find.text('Evening Waste'), findsNothing);

      // 5. Verify Provider actions are NOT present (No Start Visit, No I Am Arrived, etc.)
      expect(find.text('Start Visit'), findsNothing);
      expect(find.text('I Am Arrived'), findsNothing);
      expect(find.text('Complete Visit'), findsNothing);
      expect(find.text('Unable'), findsNothing);

      // 6. Test Service Card Interaction -> Tapping card opens ResidentServiceDetails
      await tester.tap(find.text('Cow Milk'));
      await tester.pumpAndSettle();

      expect(find.byType(ResidentServiceDetails), findsOneWidget);
      expect(find.text('Milkman'), findsWidgets);

      // 7. Test Back navigation from Details back to Deliveries
      final backButtonFinder = find.byType(BackButton);
      if (backButtonFinder.evaluate().isNotEmpty) {
        await tester.tap(backButtonFinder.first);
      } else {
        await tester.tap(find.byTooltip('Back'));
      }
      await tester.pumpAndSettle();

      expect(find.byType(ResidentShiftDeliveriesScreen), findsOneWidget);

      // 8. Test Back navigation from Deliveries back to Dashboard
      final deliveriesBackFinder = find.byType(BackButton);
      if (deliveriesBackFinder.evaluate().isNotEmpty) {
        await tester.tap(deliveriesBackFinder.first);
      } else {
        await tester.tap(find.byTooltip('Back'));
      }
      await tester.pumpAndSettle();

      expect(find.byType(ResidentDashboard), findsOneWidget);
    });

    testWidgets('Dashboard My Services button independently opens ResidentServices',
        (tester) async {
      final mockServices = [
        {
          'request_id': 301,
          'service_name': 'Milkman',
          'subservice_name': 'Cow Milk',
          'provider_name': 'Ali Khan',
          'status': 'Accepted',
          'repeat_type': 'Daily',
          'service_type': 'Regular',
          'service_price': 220,
          'price_unit': 'Litre',
          'schedule': [],
        }
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentDashboard(
            apiGet: (endpoint, {queryParameters}) async {
              if (endpoint.contains('/location/')) {
                return {'location': {'area': 'Satellite Town', 'city': 'Rawalpindi'}};
              }
              if (endpoint.contains('/services/')) {
                return {'services': mockServices};
              }
              return {};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap My Services in navigation
      final myServicesNav = find.descendant(
        of: find.byType(BottomNavigationBar),
        matching: find.byIcon(Icons.miscellaneous_services_rounded),
      );
      await tester.tap(myServicesNav);
      await tester.pumpAndSettle();

      expect(find.byType(ResidentServices), findsOneWidget);
    });

    testWidgets('Weekly Deliveries view displays active weekly subscriptions with days, shifts, quantities, and extras without provider actions',
        (tester) async {
      final mockServices = [
        {
          'request_id': 501,
          'service_name': 'Milkman',
          'subservice_name': 'Cow Milk',
          'provider_name': 'Ali Khan',
          'status': 'Accepted',
          'repeat_type': 'Weekly',
          'service_type': 'Regular',
          'service_price': 220,
          'price_unit': 'Litre',
          'schedule': [
            {
              'day_title': 'Monday',
              'shifts': [
                {'title': 'Morning', 'from_time': '07:00', 'to_time': '09:00'}
              ],
              'quantity': '2',
            },
            {
              'day_title': 'Wednesday',
              'shifts': [
                {'title': 'Morning', 'from_time': '07:00', 'to_time': '09:00'}
              ],
              'quantity': '2',
            },
            {
              'day_title': 'Friday',
              'shifts': [
                {'title': 'Morning', 'from_time': '07:00', 'to_time': '09:00'}
              ],
              'quantity': '2',
            },
          ],
          'extra_requests': [
            {
              'extra_details': 'Extra Cheese',
              // 2026-11-24 is Tuesday, 2026-11-28 is Saturday
              'selected_dates': ['2026-11-24', '2026-11-28'],
              'quantity': '1 kg',
              'status': 'Accepted',
            }
          ],
        },
        {
          'request_id': 502,
          'service_name': 'Newspaper',
          'subservice_name': 'Daily Jang',
          'provider_name': 'Ibrar News',
          'status': 'Accepted',
          'repeat_type': 'Daily',
          'service_type': 'Regular',
          'service_price': 50,
          'price_unit': 'Piece',
          'schedule': [],
          'extra_requests': [],
        },
        {
          'request_id': 503,
          'service_name': 'Garbage Collector',
          'subservice_name': 'Daily Trash',
          'provider_name': 'Usman Waste',
          'status': 'Pending', // Pending must be excluded from active weekly plan
          'repeat_type': 'Weekly',
          'service_type': 'Regular',
          'schedule': [],
        },
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentDashboard(
            apiGet: (endpoint, {queryParameters}) async {
              if (endpoint.contains('/location/')) {
                return {'location': {'area': 'Satellite Town', 'city': 'Rawalpindi'}};
              }
              if (endpoint.contains('/services/')) {
                return {'services': mockServices};
              }
              return {};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Verify View Switcher is present
      final weeklyTabFinder = find.text('Weekly Deliveries');
      expect(weeklyTabFinder, findsOneWidget);
      final todayTabFinder = find.text("Today's Schedule");
      expect(todayTabFinder, findsOneWidget);

      // 2. Switch to Weekly Deliveries
      await tester.tap(weeklyTabFinder);
      await tester.pumpAndSettle();

      // 3. Verify Weekly Plan header and active count
      expect(find.text('Weekly Delivery Plan'), findsOneWidget);
      expect(find.text('2 Active'), findsOneWidget);

      // 4. Verify Milkman / Cow Milk subscription details
      expect(find.text('Cow Milk'), findsOneWidget);
      expect(find.text('Provider: Ali Khan'), findsOneWidget);
      expect(find.text('Monday, Wednesday, Friday'), findsOneWidget);
      expect(find.text('Shift: Morning'), findsOneWidget);
      expect(find.text('Qty: 2 Litre'), findsOneWidget);

      // 5. Verify Extra item: Extra Cheese with Tuesday, Saturday
      expect(find.text('Extra Items / Services'), findsOneWidget);
      expect(find.textContaining('Extra Cheese'), findsOneWidget);
      expect(find.textContaining('Tuesday, Saturday'), findsOneWidget);
      expect(find.textContaining('1 kg'), findsOneWidget);

      // 6. Verify Daily Newspaper subscription details
      expect(find.text('Daily Jang'), findsOneWidget);
      expect(find.text('Provider: Ibrar News'), findsOneWidget);
      expect(find.text('Every day (Monday - Sunday)'), findsOneWidget);

      // 7. Verify Pending subscription is NOT displayed
      expect(find.text('Usman Waste'), findsNothing);

      // 8. Verify Provider action buttons are NOT present
      expect(find.text('Start Visit'), findsNothing);
      expect(find.text('I Am Arrived'), findsNothing);
      expect(find.text('Complete Visit'), findsNothing);
      expect(find.text('Unable'), findsNothing);

      // 9. Verify Service Card interaction: tapping card opens ResidentServiceDetails
      await tester.tap(find.text('Cow Milk'));
      await tester.pumpAndSettle();

      expect(find.byType(ResidentServiceDetails), findsOneWidget);
      expect(find.text('Milkman'), findsWidgets);

      // Navigate back to Dashboard
      final backButton = find.byType(BackButton);
      if (backButton.evaluate().isNotEmpty) {
        await tester.tap(backButton.first);
      } else {
        await tester.tap(find.byTooltip('Back'));
      }
      await tester.pumpAndSettle();

      expect(find.byType(ResidentDashboard), findsOneWidget);

      // 10. Switch back to Today's Schedule
      await tester.tap(todayTabFinder);
      await tester.pumpAndSettle();

      // In Today's Schedule, the Weekly Delivery Plan header is hidden
      expect(find.text('Weekly Delivery Plan'), findsNothing);
    });

    testWidgets('Resident Shift Deliveries Screen displays Weekly view with all selected weekdays for Garbage (Tuesday+Saturday) and Milk',
        (tester) async {
      final mockServices = [
        {
          'request_id': 601,
          'service_name': 'Garbage Collector',
          'subservice_name': 'Trash Collection',
          'provider_name': 'Clean City',
          'status': 'Accepted',
          'repeat_type': 'Weekly',
          'service_type': 'Regular',
          'service_price': 300,
          'price_unit': 'Month',
          'schedule': [
            {
              'day_title': 'Tuesday',
              'shifts': ['Morning'],
              'quantity': '1',
            },
            {
              'day_title': 'Saturday',
              'shifts': ['Morning'],
              'quantity': '1',
            },
          ],
          'extra_requests': [
            {
              'extra_details': 'Extra Bag',
              'selected_dates': ['2026-11-24', '2026-11-28'], // Tuesday, Saturday
              'quantity': '2 Bag',
              'status': 'Accepted',
            }
          ],
        },
        {
          'request_id': 602,
          'service_name': 'Milkman',
          'subservice_name': 'Fresh Milk',
          'provider_name': 'Dairy Best',
          'status': 'Accepted',
          'repeat_type': 'Weekly',
          'service_type': 'Regular',
          'service_price': 200,
          'price_unit': 'Litre',
          'schedule': [
            {
              'day_title': 'Monday',
              'shifts': ['Morning'],
              'quantity': '2',
            },
            {
              'day_title': 'Wednesday',
              'shifts': ['Morning'],
              'quantity': '2',
            },
            {
              'day_title': 'Friday',
              'shifts': ['Morning'],
              'quantity': '2',
            },
          ],
        },
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentShiftDeliveriesScreen(
            shift: 'All',
            title: "Today's Deliveries",
            services: const [],
            allServices: mockServices,
            initialView: 'today',
            apiGet: (endpoint, {queryParameters}) async {
              return {'services': mockServices};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // In Today's Schedule view initially
      expect(find.text("Today's Schedule"), findsOneWidget);
      expect(find.text("Weekly Deliveries"), findsOneWidget);

      // Tap Weekly Deliveries
      await tester.tap(find.text("Weekly Deliveries"));
      await tester.pumpAndSettle();

      // Verify Garbage Collection displays both Tuesday and Saturday!
      expect(find.text('Trash Collection'), findsOneWidget);
      expect(find.text('Provider: Clean City'), findsOneWidget);
      expect(find.text('Tuesday, Saturday'), findsOneWidget);

      // Verify Milk displays Monday, Wednesday, Friday!
      expect(find.text('Fresh Milk'), findsOneWidget);
      expect(find.text('Provider: Dairy Best'), findsOneWidget);
      expect(find.text('Monday, Wednesday, Friday'), findsOneWidget);

      // Verify Extra Bag displays Tuesday, Saturday
      expect(find.textContaining('Extra Bag'), findsOneWidget);
      expect(find.textContaining('Tuesday, Saturday'), findsWidgets);

      // Verify no provider actions
      expect(find.text('Start Visit'), findsNothing);
      expect(find.text('Unable'), findsNothing);

      // Switch back to Today's Schedule
      await tester.tap(find.text("Today's Schedule"));
      await tester.pumpAndSettle();

      // Weekday text Tuesday, Saturday should not be in the today list header
      expect(find.text('Weekly Deliveries (2)'), findsNothing);
    });
  });
}

