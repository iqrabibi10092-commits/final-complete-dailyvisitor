import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/resident/resident_extra_service.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  setUp(() {
    currentUser = UserModel(
      userId: 2021,
      userName: 'zab',
      userEmail: 'zab@gmail.com',
      userPassword: '',
      role: 'RESIDENT',
    );
  });

  tearDown(() {
    currentUser = null;
  });

  testWidgets(
      'ResidentExtraServiceScreen extracts provider & subservice details and submits successfully',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    // Service map returned by GET /api/resident/services/:resident_id
    final serviceData = {
      'request_id': 9,
      'resident_id': 2021,
      'provider_id': 16,
      'provider_user_id': 2022,
      'provider_name': 'fahad',
      'provider_contact': '1234567898765',
      'subservice_id': 7,
      'sub_service_id': 7,
      'subservice_name': 'plastic waste',
      'service_name': 'Garbage Collector',
      'unit': 'Bag',
      'request_kind': 'Regular',
      'service_type': 'One-Time',
      'repeat_type': 'Weekly',
      'status': 'Accepted',
      'start_date': '2026-10-09T00:00:00.000Z',
      'service_price': 70.0,
      'schedule': [
        {
          'day_title': 'Monday',
          'shifts': ['Morning'],
          'quantity': '4',
        }
      ],
    };

    Map<String, dynamic>? submittedBody;

    await tester.pumpWidget(
      MaterialApp(
        home: ResidentExtraServiceScreen(
          service: serviceData,
          serviceName: 'Garbage Collector',
          apiPost: (endpoint, {body, headers}) async {
            expect(endpoint, '/api/resident/requests');
            submittedBody = body;
            return {
              'success': true,
              'message': 'Extra service request sent to provider.',
              'request_id': 4050,
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Title renders correctly
    expect(find.text('Extra Service - plastic waste'), findsOneWidget);

    // 2. Select a date on the calendar: e.g. future date day 25
    final futureDayFinder = find.widgetWithText(Container, '25').first;
    await tester.tap(futureDayFinder);
    await tester.pumpAndSettle();

    // Verify date is added to selected dates
    expect(find.textContaining('-25'), findsOneWidget);

    // 3. Add special instructions
    await tester.enterText(
      find.byType(TextField),
      'Please collect extra 2 bags of plastic waste.',
    );
    await tester.pumpAndSettle();

    // 4. Click Send Extra Service Request
    final submitButtonFinder = find.widgetWithText(
      ElevatedButton,
      'Send Extra Service Request',
    );
    await tester.ensureVisible(submitButtonFinder);
    await tester.tap(submitButtonFinder);
    await tester.pumpAndSettle();

    // 5. Verify the error message is NOT shown
    expect(
      find.text('This subscription is missing provider details.'),
      findsNothing,
    );

    // 6. Verify submitted payload to API
    expect(submittedBody, isNotNull);
    expect(submittedBody!['resident_id'], 2021);
    expect(submittedBody!['provider_id'], 16);
    expect(submittedBody!['provider_user_id'], 2022);
    expect(submittedBody!['subservice_id'], 7);
    expect(submittedBody!['parent_request_id'], 9);
    expect(submittedBody!['request_kind'], 'Extra');
    expect(submittedBody!['price'], 70.0);
    expect(
      submittedBody!['extra_details'],
      'Please collect extra 2 bags of plastic waste.',
    );
    expect((submittedBody!['selected_dates'] as List).length, 1);
  });

  testWidgets(
      'ResidentExtraServiceScreen resolves missing details dynamically from API',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    // Partial service data missing provider_id and subservice_id
    final partialServiceData = {
      'request_id': 9,
      'service_name': 'Garbage Collector',
    };

    Map<String, dynamic>? submittedBody;

    await tester.pumpWidget(
      MaterialApp(
        home: ResidentExtraServiceScreen(
          service: partialServiceData,
          serviceName: 'Garbage Collector',
          apiGet: (endpoint, {queryParameters, headers}) async {
            expect(endpoint, '/api/resident/services/2021');
            return {
              'success': true,
              'services': [
                {
                  'request_id': 9,
                  'resident_id': 2021,
                  'provider_id': 16,
                  'provider_user_id': 2022,
                  'subservice_id': 7,
                  'subservice_name': 'plastic waste',
                  'service_price': 70.0,
                  'schedule': [
                    {
                      'day_title': 'Monday',
                      'shifts': ['Morning'],
                      'quantity': '2',
                    }
                  ],
                }
              ],
            };
          },
          apiPost: (endpoint, {body, headers}) async {
            submittedBody = body;
            return {
              'success': true,
              'message': 'Extra service request sent.',
              'request_id': 4051,
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Select date 26
    final futureDayFinder = find.widgetWithText(Container, '26').first;
    await tester.tap(futureDayFinder);
    await tester.pumpAndSettle();

    // Submit
    final submitButtonFinder = find.widgetWithText(
      ElevatedButton,
      'Send Extra Service Request',
    );
    await tester.ensureVisible(submitButtonFinder);
    await tester.tap(submitButtonFinder);
    await tester.pumpAndSettle();

    // Verify error was NOT shown and dynamically resolved provider was submitted
    expect(find.text('This subscription is missing provider details.'), findsNothing);
    expect(submittedBody, isNotNull);
    expect(submittedBody!['provider_id'], 16);
    expect(submittedBody!['provider_user_id'], 2022);
    expect(submittedBody!['subservice_id'], 7);
    expect(submittedBody!['parent_request_id'], 9);
  });

  testWidgets(
      'ResidentExtraServiceScreen validates that at least one date must be selected',
      (tester) async {
    final serviceData = {
      'request_id': 9,
      'resident_id': 2021,
      'provider_id': 16,
      'provider_user_id': 2022,
      'subservice_id': 7,
      'service_price': 70.0,
    };

    await tester.pumpWidget(
      MaterialApp(
        home: ResidentExtraServiceScreen(
          service: serviceData,
          serviceName: 'Garbage Collector',
        ),
      ),
    );
    await tester.pumpAndSettle();

    final submitButtonFinder = find.widgetWithText(
      ElevatedButton,
      'Send Extra Service Request',
    );
    await tester.ensureVisible(submitButtonFinder);
    await tester.tap(submitButtonFinder);
    await tester.pumpAndSettle();

    // Verify validation message
    expect(find.text('Select at least one date on the calendar.'), findsOneWidget);
  });
}
