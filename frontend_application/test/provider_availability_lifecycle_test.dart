import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/provider_service_settings_model.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/add_new_service.dart';
import 'package:frontend_application/screens/provider/provider_myservice.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  setUp(() {
    currentUser = UserModel(
      userId: 5112,
      userName: 'Test Provider',
      userEmail: 'provider@example.test',
      userPassword: '',
      role: 'PROVIDER',
      serviceName: 'Milkman',
    );
  });

  tearDown(() => currentUser = null);

  testWidgets(
    'AddNewService saves selected Friday + Morning + radius + price cleanly',
    (tester) async {
      Map<String, dynamic>? submittedBody;

      await tester.pumpWidget(
        MaterialApp(
          home: AddNewService(
            serviceType: 'Milkman',
            apiGet: (endpoint) async {
              if (endpoint.contains('/services/')) {
                return {
                  'success': true,
                  'service_name': 'Milkman',
                  'categories': ['Milkman'],
                  'services': [
                    {'id': 1004, 'name': 'Milk', 'unit': 'Kg', 'service_name': 'Milkman'},
                  ],
                };
              }
              return {
                'success': true,
                'shifts': [
                  {'shift_id': 2190, 'title': 'Morning', 'from_time': '06:00', 'to_time': '10:00'},
                  {'shift_id': 2191, 'title': 'Afternoon', 'from_time': '12:00', 'to_time': '16:00'},
                  {'shift_id': 2192, 'title': 'Evening', 'from_time': '18:00', 'to_time': '22:00'},
                ],
              };
            },
            apiPost: (endpoint, {body}) async {
              submittedBody = body;
              return {'success': true, 'provider_id': 9001, 'message': 'Service added successfully'};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Select subservice
      await tester.ensureVisible(find.byType(DropdownButtonFormField<int>));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<int>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Milk (Kg)').last);
      await tester.pumpAndSettle();

      // Enter price & radius
      await tester.enterText(find.widgetWithText(TextField, 'Enter unit price'), '220');
      await tester.enterText(find.widgetWithText(TextField, 'Enter service radius'), '10');

      // Scroll to Friday, select Friday + Morning
      await tester.ensureVisible(find.text('Friday'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Friday'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Morning'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Morning'));
      await tester.pumpAndSettle();

      // Save
      await tester.ensureVisible(find.text('Save Service'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save Service'));
      await tester.pumpAndSettle();

      expect(submittedBody, isNotNull);
      expect(submittedBody!['subservice_id'], 1004);
      expect(submittedBody!['service_radius_km'], 10);
      expect(submittedBody!['unit_price'], 220.0);
      expect(submittedBody!['day_shifts'], [
        {'day_title': 'Friday', 'shift_id': 2190, 'shift_title': 'Morning'},
      ]);
    },
  );

  testWidgets(
    'AddNewService restores case-mismatched day keys and matches shifts by label on reopen',
    (tester) async {
      final existing = ProviderServiceSettingsModel(
        providerId: 3001,
        subserviceId: 1004,
        subserviceName: 'Milk',
        unit: 'Kg',
        unitPrice: 240,
        serviceRadiusKm: 12,
        isActive: false,
        dayShifts: {
          'friday': [1], // lowercase day + old shift_id=1 mapped via shiftLabels
        },
        shiftLabels: {1: 'Morning'},
      );

      await tester.pumpWidget(
        MaterialApp(
          home: AddNewService(
            serviceType: 'Milkman',
            existingService: existing,
            apiGet: (endpoint) async {
              if (endpoint.contains('/services/')) {
                return {
                  'success': true,
                  'service_name': 'Milkman',
                  'categories': ['Milkman'],
                  'services': [
                    {'id': 1004, 'name': 'Milk', 'unit': 'Kg', 'service_name': 'Milkman'},
                  ],
                };
              }
              return {
                'success': true,
                'shifts': [
                  {'shift_id': 2190, 'title': 'Morning', 'from_time': '06:00', 'to_time': '10:00'},
                ],
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('240.0'), findsOneWidget);
      expect(find.text('12'), findsOneWidget);

      await tester.ensureVisible(find.text('Friday'));
      await tester.pumpAndSettle();
      final fridayCheckbox = tester.widget<CheckboxListTile>(
        find.widgetWithText(CheckboxListTile, 'Friday'),
      );
      expect(fridayCheckbox.value, isTrue);

      final morningCheckbox = tester.widget<CheckboxListTile>(
        find.widgetWithText(CheckboxListTile, 'Morning'),
      );
      expect(morningCheckbox.value, isTrue);
    },
  );

  testWidgets(
    'ProviderServices preserves and displays restored Friday availability after reactivation',
    (tester) async {
      bool isCurrentlyActive = true;

      Map<String, dynamic> buildMockResponse() {
        final svc = {
          'provider_id': 501,
          'subservice_id': 1004,
          'subservice_name': 'Milk',
          'service_name': 'Milkman',
          'unit': 'Kg',
          'unit_price': 220,
          'service_radius_km': 10,
          'is_active': isCurrentlyActive,
          'active_commitments': 0,
          'day_shifts': {
            'friday': [2190],
          },
          'shift_labels': {'2190': 'Morning'},
        };
        return {
          'success': true,
          'active_services': isCurrentlyActive ? [svc] : [],
          'inactive_services': isCurrentlyActive ? [] : [svc],
        };
      }

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderServices(
            serviceType: 'Milkman',
            providerName: 'Test Provider',
            apiGet: (_) async => buildMockResponse(),
            apiPatch: (endpoint, {body}) async {
              if (endpoint.contains('/deactivate')) {
                isCurrentlyActive = false;
                return {'success': true, 'is_active': false, 'message': 'Deactivated'};
              }
              if (endpoint.contains('/reactivate')) {
                isCurrentlyActive = true;
                return {'success': true, 'is_active': true, 'message': 'Reactivated'};
              }
              return {'success': false};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Friday: '), findsOneWidget);
      expect(find.text('Morning'), findsOneWidget);

      // Deactivate ("Unsubscribe service")
      await tester.scrollUntilVisible(find.text('Unsubscribe service'), 200);
      await tester.tap(find.text('Unsubscribe service'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ElevatedButton, 'Deactivate'));
      await tester.pumpAndSettle();

      // Moves to Inactive Services, Friday still preserved
      await tester.scrollUntilVisible(find.text('ReSubscribe'), 200);
      expect(find.text('ReSubscribe'), findsOneWidget);
      expect(find.text('Friday: '), findsOneWidget);

      // Reactivate ("ReSubscribe")
      await tester.tap(find.text('ReSubscribe'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ElevatedButton, 'Reactivate'));
      await tester.pumpAndSettle();

      // Restored to Active Services with Friday: Morning intact
      await tester.scrollUntilVisible(find.text('Unsubscribe service'), -200);
      expect(find.text('Unsubscribe service'), findsOneWidget);
      expect(find.text('Friday: '), findsOneWidget);
      expect(find.text('Morning'), findsOneWidget);
    },
  );
}
