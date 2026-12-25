import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/provider_service_settings_model.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/add_new_service.dart';
import 'package:frontend_application/services/ad_feature_config.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  group('AddNewService Request Advertisement Dialog Lifecycle', () {
    late UserModel? prevUser;

    setUp(() {
      prevUser = currentUser;
      debugSetAdvertisementFeatureOverride(true);
      currentUser = UserModel(
        userId: 10,
        userName: 'Ali Provider',
        userEmail: 'ali@test.local',
        userPassword: '',
        gender: 'Male',
        contactNo: '03001234567',
        role: 'PROVIDER',
        serviceName: 'Milkman',
      );
    });

    tearDown(() {
      debugSetAdvertisementFeatureOverride(null);
      currentUser = prevUser;
    });

    ProviderServiceSettingsModel sampleService() => ProviderServiceSettingsModel(
          providerId: 77,
          subserviceId: 1,
          subserviceName: 'Fresh Milk',
          unit: 'liter',
          serviceRadiusKm: 10,
          unitPrice: 200,
          isActive: true,
          dayShifts: {
            'Monday': [1],
          },
          shiftLabels: {
            1: 'Morning (06:00 - 09:00)',
          },
        );

    Future<dynamic> mockGet(String endpoint) async {
      if (endpoint.contains('/api/ads/settings')) {
        return {
          'success': true,
          'settings': {
            'price_per_day': 100,
            'daily_display_limit': 2,
            'pricing_available': true,
          },
        };
      }
      if (endpoint.contains('/subservices') || endpoint.contains('/services')) {
        return {
          'success': true,
          'subservices': [
            {
              'Id': 1,
              'name': 'Fresh Milk',
              'service_name': 'Milkman',
              'unit': 'liter',
            },
          ],
        };
      }
      if (endpoint.contains('/shifts')) {
        return {
          'success': true,
          'shifts': [
            {
              'shift_id': 1,
              'title': 'Morning',
              'from_time': '06:00',
              'to_time': '09:00',
            },
          ],
        };
      }
      return {'success': true};
    }

    testWidgets('Repro/Verify: successful submit closes dialog cleanly without assertion errors',
        (tester) async {
      int postCalls = 0;
      Map<String, dynamic>? lastBody;

      await tester.pumpWidget(
        MaterialApp(
          home: AddNewService(
            serviceType: 'Milkman',
            existingService: sampleService(),
            apiGet: mockGet,
            apiPost: (endpoint, {body}) async {
              postCalls++;
              lastBody = body;
              return {
                'success': true,
                'ad_request_id': 1,
                'message': 'Advertisement request sent for admin review.',
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final reqAdBtn = find.text('Request Advertisement');
      expect(reqAdBtn, findsOneWidget);
      await tester.ensureVisible(reqAdBtn);
      await tester.tap(reqAdBtn);
      await tester.pumpAndSettle();

      // Update duration
      final durationField = find.byType(TextField).last;
      await tester.enterText(durationField, '10');
      await tester.pump();
      expect(find.text('Estimated Amount: Rs. 1000'), findsOneWidget);

      // Submit request
      await tester.tap(find.text('Submit Request'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      expect(postCalls, 1);
      expect(lastBody?['duration_days'], 10);
      expect(lastBody?['provider_offering_id'], 77);
      expect(find.text('Request Advertisement'), findsOneWidget); // Button on Edit screen
      expect(find.text('Submit Request'), findsNothing); // Dialog closed
      expect(find.text('Advertisement request sent for admin review.'), findsOneWidget);
    });

    testWidgets('Submission error shows message without red screen and allows retry',
        (tester) async {
      int attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: AddNewService(
            serviceType: 'Milkman',
            existingService: sampleService(),
            apiGet: mockGet,
            apiPost: (endpoint, {body}) async {
              attempts++;
              if (attempts == 1) {
                throw Exception('Advertisement pricing is not available yet.');
              }
              return {
                'success': true,
                'message': 'Advertisement request sent for admin review.',
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final reqAdBtn = find.text('Request Advertisement');
      await tester.ensureVisible(reqAdBtn);
      await tester.tap(reqAdBtn);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Submit Request'));
      await tester.pumpAndSettle();

      expect(attempts, 1);
      expect(find.text('Submit Request'), findsOneWidget); // Dialog stays open
      expect(find.text('Advertisement pricing is not available yet.'), findsOneWidget);

      // Retry succeeds and closes cleanly
      await tester.tap(find.text('Submit Request'));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.text('Submit Request'), findsNothing);
    });

    testWidgets('Repeated taps while submitting do not create duplicate requests',
        (tester) async {
      final completer = Completer<Map<String, dynamic>>();
      int postCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: AddNewService(
            serviceType: 'Milkman',
            existingService: sampleService(),
            apiGet: mockGet,
            apiPost: (endpoint, {body}) {
              postCalls++;
              return completer.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final reqAdBtn = find.text('Request Advertisement');
      await tester.ensureVisible(reqAdBtn);
      await tester.tap(reqAdBtn);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Submit Request'));
      await tester.pump();
      // Button is now disabled ("Sending...")
      expect(find.text('Sending...'), findsOneWidget);
      await tester.tap(find.text('Sending...'), warnIfMissed: false);
      await tester.pump();

      completer.complete({
        'success': true,
        'message': 'Advertisement request sent for admin review.',
      });
      await tester.pumpAndSettle();

      expect(postCalls, 1);
      expect(find.text('Sending...'), findsNothing);
    });

    testWidgets('Leaving screen while submission is in progress causes no crash',
        (tester) async {
      final completer = Completer<Map<String, dynamic>>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => Navigator.push(
                  ctx,
                  MaterialPageRoute(
                    builder: (_) => AddNewService(
                      serviceType: 'Milkman',
                      existingService: sampleService(),
                      apiGet: mockGet,
                      apiPost: (endpoint, {body}) => completer.future,
                    ),
                  ),
                ),
                child: const Text('Open Edit'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Edit'));
      await tester.pumpAndSettle();

      final reqAdBtn = find.text('Request Advertisement');
      await tester.ensureVisible(reqAdBtn);
      await tester.tap(reqAdBtn);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Submit Request'));
      await tester.pump();

      // Pop both dialog and AddNewService screen while request is still in flight
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      nav.pop(); // dialog
      nav.pop(); // AddNewService
      await tester.pumpAndSettle();

      // Complete async request after screen is disposed
      completer.complete({
        'success': true,
        'message': 'Advertisement request sent for admin review.',
      });
      await tester.pumpAndSettle();

      expect(find.text('Open Edit'), findsOneWidget);
    });
  });
}
