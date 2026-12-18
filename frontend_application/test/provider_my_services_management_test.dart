import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_myservice.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  setUp(() {
    currentUser = UserModel(
      userId: 2020,
      userName: 'Test Provider',
      userEmail: 'provider2020@example.com',
      userPassword: '',
      role: 'PROVIDER',
    );
  });

  tearDown(() {
    currentUser = null;
  });

  testWidgets('renders Active Services and Inactive Services sections correctly', (
    WidgetTester tester,
  ) async {
    final mockData = {
      'success': true,
      'active_services': [
        {
          'provider_id': 101,
          'subservice_id': 1002,
          'subservice_name': 'Cow Milk',
          'service_name': 'Milk Delivery',
          'unit': 'Litre',
          'unit_price': 150,
          'service_radius_km': 15,
          'is_active': 1,
          'active_commitments': 2,
          'day_title': 'Monday',
          'shift_id': 1,
          'shift_title': 'Morning',
          'from_time': '06:00',
          'to_time': '09:00',
        },
      ],
      'inactive_services': [
        {
          'provider_id': 102,
          'subservice_id': 1003,
          'subservice_name': 'Buffalo Milk',
          'service_name': 'Milk Delivery',
          'unit': 'Litre',
          'unit_price': 180,
          'service_radius_km': 10,
          'is_active': 0,
          'active_commitments': 0,
          'day_title': 'Tuesday',
          'shift_id': 2,
          'shift_title': 'Evening',
          'from_time': '16:00',
          'to_time': '19:00',
        },
      ],
    };

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderServices(
          serviceType: 'Milk Delivery',
          providerName: 'Test Provider',
          apiGet: (endpoint) async => mockData,
        ),
      ),
    );

    // Pump and settle to finish loadServices
    await tester.pumpAndSettle();

    // Verify Active Services section header and items
    expect(find.text('Active Services'), findsOneWidget);
    expect(find.text('Cow Milk'), findsOneWidget);
    expect(find.text('Rs. 150 / Litre'), findsOneWidget);
    expect(find.text('Edit'), findsNWidgets(2)); // Both active and inactive cards have Edit
    expect(find.text('Deactivate'), findsOneWidget);

    // Verify Inactive Services section header and items
    expect(find.text('Inactive Services'), findsOneWidget);
    expect(find.text('Buffalo Milk'), findsOneWidget);
    expect(find.text('Rs. 180 / Litre'), findsOneWidget);
    expect(find.text('Reactivate'), findsOneWidget);
  });

  testWidgets('renders completely empty screen when no services exist at all', (
    WidgetTester tester,
  ) async {
    final emptyData = {
      'success': true,
      'active_services': [],
      'inactive_services': [],
    };

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderServices(
          serviceType: 'Milk Delivery',
          providerName: 'Test Provider',
          apiGet: (endpoint) async => emptyData,
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('No services offered yet'), findsOneWidget);
    expect(find.text('Add New Service'), findsOneWidget);
  });

  testWidgets('renders empty card when one category has no items', (
    WidgetTester tester,
  ) async {
    final data = {
      'success': true,
      'active_services': [
        {
          'provider_id': 101,
          'subservice_id': 1002,
          'subservice_name': 'Cow Milk',
          'service_name': 'Milk Delivery',
          'unit': 'Litre',
          'unit_price': 150,
          'service_radius_km': 15,
          'is_active': 1,
          'active_commitments': 0,
        },
      ],
      'inactive_services': [],
    };

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderServices(
          serviceType: 'Milk Delivery',
          providerName: 'Test Provider',
          apiGet: (endpoint) async => data,
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('Active Services'), findsOneWidget);
    expect(find.text('Inactive Services'), findsOneWidget);
    expect(find.text('No inactive services'), findsOneWidget);
  });

  testWidgets('renders error state with retry button on network error', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ProviderServices(
          serviceType: 'Milk Delivery',
          providerName: 'Test Provider',
          apiGet: (endpoint) async => throw Exception('Connection failed'),
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('Could not load services'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('deactivate dialog warns about active commitments', (
    WidgetTester tester,
  ) async {
    bool deactivationCalled = false;

    final mockData = {
      'success': true,
      'active_services': [
        {
          'provider_id': 101,
          'subservice_id': 1002,
          'subservice_name': 'Cow Milk',
          'service_name': 'Milk Delivery',
          'unit': 'Litre',
          'unit_price': 150,
          'service_radius_km': 15,
          'is_active': 1,
          'active_commitments': 3,
          'day_title': 'Monday',
          'shift_id': 1,
          'shift_title': 'Morning',
          'from_time': '06:00',
          'to_time': '09:00',
        },
      ],
      'inactive_services': [],
    };

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderServices(
          serviceType: 'Milk Delivery',
          providerName: 'Test Provider',
          apiGet: (endpoint) async => mockData,
          apiPatch: (endpoint, {body}) async {
            if (endpoint.contains('/deactivate')) {
              deactivationCalled = true;
              return {'success': true, 'message': 'Deactivated successfully'};
            }
            return {'success': false};
          },
        ),
      ),
    );

    await tester.pumpAndSettle();

    // Tap Deactivate
    await tester.tap(find.text('Deactivate'));
    await tester.pumpAndSettle();

    // Dialog should be shown with warning about commitments
    expect(find.text('Deactivate Service'), findsOneWidget);
    expect(
      find.textContaining('3 active or pending commitments'),
      findsOneWidget,
    );

    // Confirm deactivation by tapping dialog Deactivate button
    final dialogDeactivateBtn = find.widgetWithText(ElevatedButton, 'Deactivate');
    await tester.tap(dialogDeactivateBtn);
    await tester.pumpAndSettle();

    expect(deactivationCalled, isTrue);
  });
}
