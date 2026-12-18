import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_customers.dart';
import 'package:frontend_application/screens/provider/provider_dashboard.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  setUp(() {
    currentUser = UserModel(
      userId: 2022,
      userName: 'fahad',
      userEmail: 'fahad@gmail.com',
      userPassword: '',
      role: 'PROVIDER',
      serviceName: 'Garbage Collector',
    );
  });

  tearDown(() {
    currentUser = null;
  });

  testWidgets("Provider dashboard displays 'My Customers' replacing 'My Visits'",
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ProviderDashboard(
          providerName: 'fahad',
          serviceType: 'Garbage Collector',
          apiGet: (endpoint, {queryParameters}) async {
            return {'location': {'address_id': 2015}};
          },
          visitsApiGet: (endpoint, {queryParameters}) async {
            return {
              'success': true,
              'service_date': '2026-10-26',
              'visits_count': 0,
              'visits': [],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Verify "My Customers" card is present
    expect(find.text('My Customers'), findsOneWidget);

    // Verify old "My Visits" card is NOT in quick options
    expect(find.widgetWithText(Card, 'My Visits'), findsNothing);

    // Verify other options remain intact on Dashboard
    expect(find.text('My Shifts'), findsOneWidget);
    expect(find.text("Today's Schedule"), findsOneWidget);
  });

  testWidgets('ProviderCustomersScreen renders grouped customers and multiple services',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final mockApiResponse = {
      'success': true,
      'provider_id': 2022,
      'total_customers': 2,
      'total_subscriptions': 3,
      'customers': [
        {
          'resident_id': 2024,
          'resident_name': 'amin',
          'resident_email': 'amin@gmail.com',
          'resident_contact': '03456789012',
          'resident_gender': 'Female',
          'address': {
            'address_id': 2016,
            'house_name': "amin's House",
            'area': 'Satellite Town',
            'city': 'Rawalpindi',
            'province': 'Punjab',
            'latitude': 33.638,
            'longitude': 73.070,
            'location_type': 'Home',
            'formatted_address': "amin's House, Satellite Town, Rawalpindi",
          },
          'services': [
            {
              'request_id': 18,
              'service_name': 'plastic waste',
              'parent_service': 'Garbage Collector',
              'display_service': 'Garbage Collector • plastic waste',
              'subservice_unit': 'Bag',
              'status': 'Accepted',
              'start_date': '2026-10-10',
              'created_at': '2026-10-10T13:07:25.713Z',
              'service_price': 50,
              'price_unit': 'Bag',
              'request_kind': 'Regular',
              'shift': 'Morning',
              'from_time': '06:00',
              'to_time': '10:00',
            },
            {
              'request_id': 19,
              'service_name': 'plastic waste',
              'parent_service': 'Garbage Collector',
              'display_service': 'Garbage Collector • plastic waste',
              'subservice_unit': 'Bag',
              'status': 'Accepted',
              'start_date': '2026-10-12',
              'created_at': '2026-10-10T13:10:44.943Z',
              'service_price': 80,
              'price_unit': 'Bag',
              'request_kind': 'Extra',
              'shift': 'Morning',
              'from_time': '06:00',
              'to_time': '10:00',
            },
          ],
        },
        {
          'resident_id': 2021,
          'resident_name': 'zab',
          'resident_email': 'zab@gmail.com',
          'resident_contact': '03129876543',
          'resident_gender': 'Male',
          'address': {
            'address_id': 2013,
            'house_name': null,
            'area': 'Westridge',
            'city': 'Rawalpindi',
            'province': 'Punjab',
            'latitude': 33.600,
            'longitude': 73.040,
            'location_type': 'Home',
            'formatted_address': 'Westridge, Rawalpindi',
          },
          'services': [
            {
              'request_id': 9,
              'service_name': 'plastic waste',
              'parent_service': 'Garbage Collector',
              'display_service': 'Garbage Collector • plastic waste',
              'subservice_unit': 'Bag',
              'status': 'Accepted',
              'start_date': '2026-10-09',
              'created_at': '2026-10-09T12:31:43.173Z',
              'service_price': 70,
              'price_unit': 'Bag',
              'request_kind': 'Regular',
              'shift': 'Morning',
              'from_time': '06:00',
              'to_time': '10:00',
            },
          ],
        },
      ],
    };

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderCustomersScreen(
          serviceType: 'Garbage Collector',
          apiGet: (endpoint, {queryParameters, headers}) async {
            expect(endpoint, '/api/provider/customers/2022');
            return mockApiResponse;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Verify summary counts
    expect(find.text('Customers: 2'), findsOneWidget);
    expect(find.text('Active: 3'), findsOneWidget);

    // 2. Verify resident profiles
    expect(find.text('amin'), findsOneWidget);
    expect(find.text('03456789012'), findsOneWidget);
    expect(find.text("amin's House, Satellite Town, Rawalpindi"), findsOneWidget);
    expect(find.text('2 Services'), findsOneWidget);

    expect(find.text('zab'), findsOneWidget);
    expect(find.text('03129876543'), findsOneWidget);
    expect(find.text('Westridge, Rawalpindi'), findsOneWidget);
    expect(find.text('1 Service'), findsOneWidget);

    // 3. Verify multiple services under amin's card
    expect(find.text('Since: 2026-10-10'), findsOneWidget);
    expect(find.text('Since: 2026-10-12'), findsOneWidget);
    expect(find.text('Rs. 50 / Bag'), findsOneWidget);
    expect(find.text('Rs. 80 / Bag'), findsOneWidget);
    expect(find.text('Extra'), findsOneWidget);

    // 4. Test Search filter for 'zab'
    await tester.enterText(find.byType(TextField), 'zab');
    await tester.pumpAndSettle();

    // Card for zab should be displayed, amin should be filtered out
    expect(find.widgetWithText(Card, 'zab'), findsOneWidget);
    expect(find.widgetWithText(Card, 'amin'), findsNothing);

    // Search by address 'Satellite'
    await tester.enterText(find.byType(TextField), 'Satellite');
    await tester.pumpAndSettle();
    expect(find.widgetWithText(Card, 'amin'), findsOneWidget);
    expect(find.widgetWithText(Card, 'zab'), findsNothing);

    // Search nonexistent query
    await tester.enterText(find.byType(TextField), 'xyzunknown');
    await tester.pumpAndSettle();
    expect(find.text('No Matching Customers'), findsOneWidget);
  });

  testWidgets('ProviderCustomersScreen displays empty state when provider has 0 customers',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ProviderCustomersScreen(
          serviceType: 'Milkman',
          apiGet: (endpoint, {queryParameters, headers}) async {
            return {
              'success': true,
              'provider_id': 2022,
              'total_customers': 0,
              'total_subscriptions': 0,
              'customers': [],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('No Subscribed Customers'), findsOneWidget);
    expect(
      find.text('When residents subscribe to your services, they will appear here.'),
      findsOneWidget,
    );
  });

  testWidgets('ProviderCustomersScreen displays error state with retry button',
      (tester) async {
    int callCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ProviderCustomersScreen(
          serviceType: 'Milkman',
          apiGet: (endpoint, {queryParameters, headers}) async {
            callCount++;
            if (callCount == 1) {
              throw Exception('Network connection timed out');
            }
            return {
              'success': true,
              'provider_id': 2022,
              'total_customers': 0,
              'total_subscriptions': 0,
              'customers': [],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Could not load customers'), findsOneWidget);
    expect(find.text('Network connection timed out'), findsOneWidget);
    expect(find.text('Try Again'), findsOneWidget);

    // Click Try Again
    await tester.tap(find.text('Try Again'));
    await tester.pumpAndSettle();

    expect(callCount, 2);
    expect(find.text('No Subscribed Customers'), findsOneWidget);
  });
}
