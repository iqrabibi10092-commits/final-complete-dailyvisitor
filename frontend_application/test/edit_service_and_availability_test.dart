import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/resident/edit_service_screen.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  tearDown(() => currentUser = null);

  testWidgets('EditServiceScreen loads existing days from Map schedule, adds/removes days, and submits 1-hour availability', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 10,
      userName: 'Ayesha',
      userEmail: 'ayesha@test.com',
      userPassword: '123',
      gender: 'Female',
      contactNo: '03000000000',
      role: 'RESIDENT',
    );

    Map<String, dynamic>? putBody;

    await tester.pumpWidget(
      MaterialApp(
        home: EditServiceScreen(
          service: {
            'request_id': 99,
            'service_name': 'Milkman',
            'subservice_name': 'Milk',
            'service_type': 'Regular',
            'service_price': 150,
            'unit': 'Litre',
            'availability_start_time': '06:00',
            'availability_end_time': '07:00',
            'schedule': {
              'days': [
                {
                  'day_title': 'monday',
                  'shifts': [
                    {'title': 'Morning'}
                  ],
                  'quantity': '1',
                },
                {
                  'day_title': 'Wednesday',
                  'shifts': [
                    {'title': 'Morning'}
                  ],
                  'quantity': '1',
                },
              ],
            },
          },
          apiGet: (endpoint, {queryParameters, headers}) async => {'services': []},
          apiPut: (endpoint, {body, headers}) async {
            putBody = body;
            return {'success': true, 'message': 'Updated'};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    final listScrollable = find.byType(Scrollable).first;
    // Toggle Friday ON and Wednesday OFF
    await tester.scrollUntilVisible(find.text('Friday'), 200, scrollable: listScrollable);
    await tester.tap(find.text('Friday'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Wednesday'), -200, scrollable: listScrollable);
    await tester.ensureVisible(find.text('Wednesday'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Wednesday'));
    await tester.pumpAndSettle();

    // Existing availability 6:00 AM - 7:00 AM (1 hr) is loaded
    await tester.scrollUntilVisible(
      find.textContaining('6:00 AM – 7:00 AM (1 hr)'),
      200,
      scrollable: listScrollable,
    );
    expect(find.textContaining('6:00 AM – 7:00 AM (1 hr)'), findsOneWidget);

    // Save
    final saveBtn = find.text('Save Schedule Changes');
    await tester.scrollUntilVisible(saveBtn, 200, scrollable: listScrollable);
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    expect(putBody, isNotNull);
    expect(putBody!['availability_start_time'], '06:00');
    final savedDays = (putBody!['schedule'] as List)
        .map((d) => d['day_title'].toString())
        .toList();
    expect(savedDays, containsAll(['Monday', 'Friday']));
    expect(savedDays, isNot(contains('Wednesday')));
  });
}
