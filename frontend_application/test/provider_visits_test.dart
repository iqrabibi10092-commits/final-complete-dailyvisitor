import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_visits.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  tearDown(() => currentUser = null);

  testWidgets('renders an accepted visit returned by the visits API', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 2022,
      userName: 'Provider',
      userEmail: 'provider@example.test',
      userPassword: '',
      role: 'PROVIDER',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderVisits(
          serviceType: 'Delivery',
          apiGet: (endpoint, {queryParameters}) async {
            expect(
              endpoint == '/api/visits/provider/2022' ||
                  endpoint == '/api/provider/visits/today',
              isTrue,
            );
            return {
              'success': true,
              'visits': [
                {
                  'request_id': 19,
                  'service_date': queryParameters?['date'] ?? '2026-10-26',
                  'client_name': 'amin',
                  'house_name': "amin's House",
                  'service': 'plastic waste',
                  'quantity': '2 Bag',
                  'time': '06:00',
                  'shift': 'Morning',
                  'status': 'Pending',
                  'is_alternative_provider': false,
                  'is_original_provider': true,
                },
              ],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('plastic waste'), findsOneWidget);
    expect(find.textContaining('2 Bag'), findsOneWidget);
    expect(find.text('06:00'), findsOneWidget);
    expect(find.text('Start Visit'), findsOneWidget);
    expect(find.text('Unable'), findsOneWidget);
  });

  testWidgets('renders "Start Visit" and starts visit without GPS coordinates or location permissions', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 2022,
      userName: 'Provider',
      userEmail: 'provider@example.test',
      userPassword: '',
      role: 'PROVIDER',
    );

    final nowStr = '${DateTime.now().year}-${DateTime.now().month.toString().padLeft(2, '0')}-${DateTime.now().day.toString().padLeft(2, '0')}';
    bool statusCalled = false;
    Map<String, dynamic>? statusBody;
    String? statusEndpoint;
    String currentStatus = 'Pending';
    bool locationGetterCalled = false;

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderVisits(
          serviceType: 'Delivery',
          currentLocationGetter: () async {
            locationGetterCalled = true;
            return {'latitude': 33.6, 'longitude': 73.0};
          },
          apiGet: (endpoint, {queryParameters}) async {
            return {
              'success': true,
              'visits': [
                {
                  'request_id': 19,
                  'service_date': nowStr,
                  'client_name': 'amin',
                  'house_name': "amin's House",
                  'service': 'plastic waste',
                  'quantity': '2 Bag',
                  'time': '06:00',
                  'shift': 'Morning',
                  'status': currentStatus,
                  'is_alternative_provider': false,
                  'is_original_provider': true,
                  'is_location_configured': false, // Location not configured, should still start!
                },
              ],
            };
          },
          apiPost: (endpoint, {body}) async {
            if (endpoint.contains('/status')) {
              statusCalled = true;
              statusEndpoint = endpoint;
              statusBody = body as Map<String, dynamic>?;
              currentStatus = 'In Progress';
              return {
                'success': true,
                'status': 'In Progress',
                'message': 'Visit marked as In Progress successfully.',
              };
            }
            return {'success': false};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Verify "Start Visit" button is visible and enabled
    final startButtonFinder = find.widgetWithText(ElevatedButton, 'Start Visit');
    expect(startButtonFinder, findsOneWidget);

    // Tap "Start Visit"
    await tester.ensureVisible(startButtonFinder);
    await tester.tap(startButtonFinder);
    await tester.pumpAndSettle();

    // Verify API called without GPS parameters and currentLocationGetter was NEVER called
    expect(statusCalled, isTrue);
    expect(statusEndpoint, '/api/visits/requests/19/dates/$nowStr/status');
    expect(statusBody?['provider_user_id'], 2022);
    expect(statusBody?['status'], 'In Progress');
    expect(statusBody?['latitude'], isNull);
    expect(statusBody?['longitude'], isNull);
    expect(locationGetterCalled, isFalse);

    // Verify UI updated immediately to show "I Am Arrived" button and "In Progress" badge
    expect(find.widgetWithText(ElevatedButton, 'I Am Arrived'), findsOneWidget);
    expect(find.text('In Progress'), findsWidgets);
  });

  testWidgets('renders "I Am Arrived" for In Progress visit and marks Arrived without GPS', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 2022,
      userName: 'Provider',
      userEmail: 'provider@example.test',
      userPassword: '',
      role: 'PROVIDER',
    );

    bool arriveCalled = false;
    Map<String, dynamic>? arriveBody;
    String? arriveEndpoint;
    String currentStatus = 'In Progress';

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderVisits(
          serviceType: 'Delivery',
          apiGet: (endpoint, {queryParameters}) async {
            return {
              'success': true,
              'visits': [
                {
                  'request_id': 19,
                  'service_date': '2026-11-03',
                  'client_name': 'amin',
                  'house_name': "amin's House",
                  'service': 'plastic waste',
                  'quantity': '2 Bag',
                  'time': '06:00',
                  'shift': 'Morning',
                  'status': currentStatus,
                  'is_alternative_provider': false,
                  'is_original_provider': true,
                },
              ],
            };
          },
          apiPost: (endpoint, {body}) async {
            if (endpoint.contains('/arrive')) {
              arriveCalled = true;
              arriveEndpoint = endpoint;
              arriveBody = body as Map<String, dynamic>?;
              currentStatus = 'Arrived';
              return {
                'success': true,
                'status': 'Arrived',
                'message': 'Arrival marked successfully.',
              };
            }
            return {'success': false};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Verify "I Am Arrived" button is displayed
    final arriveButtonFinder = find.widgetWithText(ElevatedButton, 'I Am Arrived');
    expect(arriveButtonFinder, findsOneWidget);
    expect(find.text('In Progress'), findsWidgets);

    // Tap "I Am Arrived"
    await tester.ensureVisible(arriveButtonFinder);
    await tester.tap(arriveButtonFinder);
    await tester.pumpAndSettle();

    // Verify API called directly without GPS parameters
    expect(arriveCalled, isTrue);
    expect(arriveEndpoint, '/api/visits/requests/19/dates/2026-11-03/arrive');
    expect(arriveBody?['provider_user_id'], 2022);
    expect(arriveBody?['latitude'], isNull);
    expect(arriveBody?['longitude'], isNull);

    // Verify UI updated immediately to show Complete Delivery and Arrived status
    expect(find.widgetWithText(ElevatedButton, 'Complete Delivery'), findsOneWidget);
    expect(find.text('Arrived'), findsWidgets);
  });

  testWidgets('displays shift-wise sections with actual customer counts and without old category filters', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 2022,
      userName: 'Provider',
      userEmail: 'provider@example.test',
      userPassword: '',
      role: 'PROVIDER',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderVisits(
          serviceType: 'Delivery',
          apiGet: (endpoint, {queryParameters}) async {
            return {
              'success': true,
              'service_date': '2026-11-26',
              'weekday': 'Thursday',
              'total_count': 3,
              'visits': [
                {
                  'request_id': 101,
                  'service_date': '2026-11-26',
                  'client_name': 'Ali Khan',
                  'house_name': "Ali's House",
                  'service': 'Milk',
                  'quantity': '2 Liters',
                  'time': '07:00',
                  'shift': 'Morning',
                  'status': 'Pending',
                  'is_original_provider': true,
                },
                {
                  'request_id': 102,
                  'service_date': '2026-11-26',
                  'client_name': 'Sara Ahmed',
                  'house_name': "Sara's House",
                  'service': 'Milk',
                  'quantity': '1 Liter',
                  'time': '13:00',
                  'shift': 'Afternoon',
                  'status': 'Pending',
                  'is_original_provider': true,
                },
                {
                  'request_id': 103,
                  'service_date': '2026-11-26',
                  'client_name': 'Hamza Tariq',
                  'house_name': "Hamza's House",
                  'service': 'Milk',
                  'quantity': '3 Liters',
                  'time': '18:00',
                  'shift': 'Evening',
                  'status': 'Pending',
                  'is_original_provider': true,
                },
              ],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Verify old category filters are NOT present
    expect(find.widgetWithText(ChoiceChip, 'All'), findsNothing);
    expect(find.widgetWithText(ChoiceChip, 'Upcoming'), findsNothing);
    expect(find.widgetWithText(ChoiceChip, 'In Progress'), findsNothing);
    expect(find.widgetWithText(ChoiceChip, 'Completed'), findsNothing);
    expect(find.widgetWithText(ChoiceChip, 'Unable'), findsNothing);

    // 2. Verify 3 shift sections with customer counts are displayed
    expect(find.text('Morning Deliveries — 1 Customer'), findsOneWidget);
    expect(find.text('Afternoon Deliveries — 1 Customer'), findsOneWidget);

    // 3. Verify customers appear under their respective shifts
    expect(find.text('Ali Khan'), findsOneWidget);
    expect(find.text('Sara Ahmed'), findsOneWidget);

    final eveningSectionFinder = find.text('Evening Deliveries — 1 Customer');
    await tester.scrollUntilVisible(eveningSectionFinder, 200);
    expect(eveningSectionFinder, findsOneWidget);

    final hamzaFinder = find.text('Hamza Tariq');
    await tester.scrollUntilVisible(hamzaFinder, 200);
    expect(hamzaFinder, findsOneWidget);

    // 4. Verify total deliveries count and date
    expect(find.text('3 Total Deliveries'), findsOneWidget);
    expect(find.text('Thursday, 2026-11-26'), findsOneWidget);
  });

  testWidgets('displays "This Week" overview with customer name, services, extra items, selected weekdays, shifts and no action buttons', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 2022,
      userName: 'Provider',
      userEmail: 'provider@example.test',
      userPassword: '',
      role: 'PROVIDER',
    );

    final mockWeeklyCustomers = [
      {
        'customer_name': 'Ahmed',
        'house_name': 'House 10',
        'area': 'Satellite Town',
        'services': [
          {
            'service_name': 'Milk',
            'delivery_days': ['Monday', 'Wednesday', 'Friday'],
            'shift': 'Morning',
            'quantity': '2 Liters',
          }
        ],
        'extra_items': [
          {
            'item_name': 'Extra Cheese',
            'delivery_days': ['Tuesday', 'Saturday'],
            'shift': 'Morning',
            'quantity': '500g',
          }
        ],
      },
      {
        'customer_name': 'Ali',
        'house_name': 'House 22',
        'area': 'Westridge',
        'services': [
          {
            'service_name': 'Garbage',
            'delivery_days': ['Tuesday', 'Saturday'],
            'shift': 'Morning',
            'quantity': '1 Bag',
          }
        ],
        'extra_items': [],
      },
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderVisits(
          serviceType: 'Delivery',
          apiGet: (endpoint, {queryParameters}) async {
            if (queryParameters?['view'] == 'weekly') {
              return {
                'success': true,
                'view': 'weekly',
                'customers': mockWeeklyCustomers,
              };
            }
            return {
              'success': true,
              'service_date': '2026-11-26',
              'weekday': 'Thursday',
              'total_count': 0,
              'visits': [],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Verify "This Week" tab button exists and tap it
    final thisWeekTabFinder = find.text('This Week');
    expect(thisWeekTabFinder, findsOneWidget);
    await tester.tap(thisWeekTabFinder);
    await tester.pumpAndSettle();

    // 2. Verify Customer Ahmed and their services + extra items
    expect(find.text('Customer: Ahmed'), findsOneWidget);
    expect(find.text('Milk:'), findsOneWidget);
    expect(find.text('Monday, Wednesday, Friday'), findsOneWidget);
    expect(find.text('Extra Cheese:'), findsOneWidget);
    expect(find.text('Tuesday, Saturday'), findsWidgets);

    // 3. Verify Customer Ali and their service
    expect(find.text('Customer: Ali'), findsOneWidget);
    expect(find.text('Garbage:'), findsOneWidget);

    // 4. Verify NO visit action buttons are present in This Week view
    expect(find.text('Start Visit'), findsNothing);
    expect(find.text('I Am Arrived'), findsNothing);
    expect(find.text('Complete Delivery'), findsNothing);
    expect(find.text('Unable'), findsNothing);

    // 5. Switch back to "Today's Schedule" and verify it switches back cleanly
    final todayTabFinder = find.text("Today's Schedule");
    await tester.tap(todayTabFinder);
    await tester.pumpAndSettle();

    expect(find.textContaining('No deliveries scheduled'), findsOneWidget);
  });

  test('resolveWeeklyServiceName prioritizes specific subservice and formats Garbage Collection subservices', () {
    expect(
      ProviderVisits.resolveWeeklyServiceName({
        'service_name': 'Milkman',
        'subservice_name': 'Milk',
      }),
      'Milk',
    );
    expect(
      ProviderVisits.resolveWeeklyServiceName({
        'service_name': 'Milkman',
        'subservice_name': 'Cow Milk',
      }),
      'Cow Milk',
    );
    expect(
      ProviderVisits.resolveWeeklyServiceName({
        'service_name': 'Garbage Collection',
        'subservice_name': 'Plastic',
      }),
      'Garbage Collection – Plastic',
    );
    expect(
      ProviderVisits.resolveWeeklyServiceName({
        'service_name': 'Garbage Collector',
        'subservice_name': 'plastic waste',
      }),
      'Garbage Collector – plastic waste',
    );
    expect(
      ProviderVisits.resolveWeeklyServiceName({
        'service_name': 'Service',
        'subservice_name': 'Butter',
      }),
      'Butter',
    );
    expect(
      ProviderVisits.resolveWeeklyServiceName({
        'service_name': null,
        'subservice_name': null,
      }),
      'Service',
    );
  });

  testWidgets('This Week screen displays specific Service names for Milk, Garbage Collection – Plastic, multiple services, and null fallbacks', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 3033,
      userName: 'Provider Multi',
      userEmail: 'multi@example.test',
      userPassword: '',
      role: 'PROVIDER',
    );

    final mockWeeklyCustomers = [
      {
        'customer_name': 'Sara',
        'house_name': 'House 5',
        'area': 'Model Town',
        'services': [
          {
            'request_id': 1,
            'service_name': 'Milkman',
            'subservice_name': 'Milk',
            'delivery_days': ['Monday'],
            'shift': 'Morning',
            'quantity': '2 Litres',
          },
          {
            'request_id': 2,
            'service_name': 'Garbage Collection',
            'subservice_name': 'Plastic',
            'delivery_days': ['Tuesday'],
            'shift': 'Evening',
            'quantity': '1',
          },
        ],
        'extra_items': [],
      },
      {
        'customer_name': 'Tariq',
        'house_name': 'House 9',
        'area': 'Johar Town',
        'services': [
          {
            'request_id': 3,
            'service_name': null,
            'subservice_name': null,
            'delivery_days': ['Wednesday'],
            'shift': 'Morning',
            'quantity': '1',
          },
        ],
        'extra_items': [],
      },
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderVisits(
          serviceType: 'Milkman',
          apiGet: (endpoint, {queryParameters}) async {
            if (queryParameters?['view'] == 'weekly') {
              return {
                'success': true,
                'view': 'weekly',
                'customers': mockWeeklyCustomers,
              };
            }
            return {
              'success': true,
              'service_date': '2026-12-07',
              'weekday': 'Monday',
              'total_count': 0,
              'visits': [],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('This Week'));
    await tester.pumpAndSettle();

    // Generic 'Milkman' must NOT appear in service entries instead of 'Milk'
    expect(find.text('Milkman:'), findsNothing);
    expect(find.text('Service: Milkman'), findsNothing);
    expect(find.text('Service: Milk'), findsOneWidget);
    expect(find.text('Milk:'), findsOneWidget);
    expect(find.text('Monday'), findsOneWidget);
    expect(find.text('Shift: Morning • Qty: 2 Litres'), findsOneWidget);

    // Garbage Collection – Plastic entry
    expect(find.text('Service: Garbage Collection – Plastic'), findsOneWidget);
    expect(find.text('Garbage Collection – Plastic:'), findsOneWidget);
    expect(find.text('Tuesday'), findsOneWidget);
    expect(find.text('Shift: Evening • Qty: 1'), findsOneWidget);

    // Null/missing service fallback safely shows 'Service'
    expect(find.text('Service: Service'), findsOneWidget);
    expect(find.text('Wednesday'), findsOneWidget);
  });
}
