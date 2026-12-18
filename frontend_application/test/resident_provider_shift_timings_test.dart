import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/resident_service_model.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/resident/resident_search_providers.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  tearDown(() => currentUser = null);

  testWidgets('provider shift times refresh with provider search results', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 2011,
      userName: 'Resident',
      userEmail: 'resident@example.test',
      userPassword: '',
      role: 'RESIDENT',
    );
    var loads = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: ResidentSearchProviders(
          service: ResidentServiceModel(
            serviceName: 'Delivery',
            providerName: '',
            subserviceId: 3,
            subService: 'Milk',
            serviceType: 'Regular',
            repeatType: 'Weekly',
            schedule: [
              {
                'day_title': 'Monday',
                'shifts': ['Morning'],
                'quantity': '1',
              },
            ],
            days: [],
            extraServices: [],
            price: '10.00',
            status: 'Pending',
          ),
          apiPost: (endpoint, {body}) async {
            expect(endpoint, '/api/resident/providers/search');
            loads++;
            return {
              'providers': [
                {
                  'provider_id': 16,
                  'user_id': 2022,
                  'provider_name': 'Provider',
                  'service_name': 'Delivery',
                  'subservice_name': 'Milk',
                  'distance_km': 1.2,
                  'unit_price': 10,
                  'schedule': [
                    {
                      'day_title': 'Monday',
                      'shift_title': 'Morning',
                      'from_time': loads == 1 ? '06:00' : '07:00',
                      'to_time': loads == 1 ? '10:00' : '11:00',
                    },
                  ],
                },
              ],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Monday'), findsOneWidget);
    expect(find.text('Morning'), findsOneWidget);
    expect(find.text('6:00 AM – 10:00 AM'), findsOneWidget);

    await tester.tap(find.byTooltip('Refresh provider availability'));
    await tester.pumpAndSettle();

    expect(loads, 2);
    expect(find.text('7:00 AM – 11:00 AM'), findsOneWidget);
    expect(find.text('6:00 AM – 10:00 AM'), findsNothing);
  });

  testWidgets('Resident Search Providers screen has clean search bar, card styling and live filtering', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 2011,
      userName: 'Resident',
      userEmail: 'resident@example.test',
      userPassword: '',
      role: 'RESIDENT',
    );

    final mockProviders = [
      {
        'provider_id': 101,
        'user_id': 301,
        'provider_name': 'Ali Khan Milkman',
        'service_name': 'Milkman',
        'subservice_name': 'Cow Milk',
        'distance_km': 1.5,
        'unit_price': 220,
        'schedule': [
          {
            'day_title': 'Monday',
            'shift_title': 'Morning',
            'from_time': '06:00',
            'to_time': '09:00',
          },
        ],
      },
      {
        'provider_id': 102,
        'user_id': 302,
        'provider_name': 'Zain Dairy',
        'service_name': 'Milkman',
        'subservice_name': 'Buffalo Milk',
        'distance_km': 3.2,
        'unit_price': 260,
        'schedule': [
          {
            'day_title': 'Tuesday',
            'shift_title': 'Evening',
            'from_time': '17:00',
            'to_time': '19:00',
          },
        ],
      },
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: ResidentSearchProviders(
          service: ResidentServiceModel(
            serviceName: 'Milkman',
            providerName: '',
            subserviceId: 3,
            subService: 'Cow Milk',
            serviceType: 'Regular',
            repeatType: 'Weekly',
            schedule: [
              {
                'day_title': 'Monday',
                'shifts': ['Morning'],
                'quantity': '2',
              },
            ],
            days: [],
            extraServices: [],
            price: '220.00',
            status: 'Pending',
          ),
          apiPost: (endpoint, {body}) async {
            return {'providers': mockProviders};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Verify Header info
    expect(find.text('Search Providers'), findsOneWidget);
    expect(find.text('Milkman • Cow Milk'), findsOneWidget);
    expect(find.text('2 Available'), findsOneWidget);

    // 2. Verify Prominent Search Bar
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Search by provider name, shift, or area...'), findsOneWidget);

    // 3. Verify Both Provider Cards Displayed with Required Fields
    expect(find.text('Ali Khan Milkman'), findsOneWidget);
    expect(find.text('Zain Dairy'), findsOneWidget);
    expect(find.text('Distance: 1.5 km'), findsOneWidget);
    expect(find.text('Distance: 3.2 km'), findsOneWidget);
    expect(find.text('Provider price: Rs. 220'), findsOneWidget);
    expect(find.text('Provider price: Rs. 260'), findsOneWidget);
    expect(find.text('Request This Provider'), findsNWidgets(2));

    // 4. Test Live Search Filtering
    await tester.enterText(find.byType(TextField), 'Ali');
    await tester.pumpAndSettle();

    expect(find.text('Ali Khan Milkman'), findsOneWidget);
    expect(find.text('Zain Dairy'), findsNothing);
    expect(find.text('1 Available'), findsOneWidget);

    // 5. Test Clear Button in Search Bar
    final clearBtn = find.byIcon(Icons.close_rounded);
    expect(clearBtn, findsOneWidget);
    await tester.tap(clearBtn);
    await tester.pumpAndSettle();

    expect(find.text('Ali Khan Milkman'), findsOneWidget);
    expect(find.text('Zain Dairy'), findsOneWidget);
    expect(find.text('2 Available'), findsOneWidget);

    // 6. Test Search Query With No Matches
    await tester.enterText(find.byType(TextField), 'Nonexistent Provider');
    await tester.pumpAndSettle();

    expect(find.text("No providers matching 'Nonexistent Provider'"), findsOneWidget);
    expect(find.text('Clear Search'), findsOneWidget);

    await tester.tap(find.text('Clear Search'));
    await tester.pumpAndSettle();

    expect(find.text('Ali Khan Milkman'), findsOneWidget);
    expect(find.text('Zain Dairy'), findsOneWidget);
  });

  test('formatTimeTo12Hour converts 24-hour times and handles invalid/edge values safely', () {
    expect(formatTimeTo12Hour('00:00'), '12:00 AM');
    expect(formatTimeTo12Hour('06:00'), '6:00 AM');
    expect(formatTimeTo12Hour('10:00'), '10:00 AM');
    expect(formatTimeTo12Hour('12:00'), '12:00 PM');
    expect(formatTimeTo12Hour('13:00'), '1:00 PM');
    expect(formatTimeTo12Hour('14:00'), '2:00 PM');
    expect(formatTimeTo12Hour('15:00'), '3:00 PM');
    expect(formatTimeTo12Hour('17:00'), '5:00 PM');
    expect(formatTimeTo12Hour('18:00'), '6:00 PM');
    expect(formatTimeTo12Hour('20:00'), '8:00 PM');
    expect(formatTimeTo12Hour('23:45:00'), '11:45 PM');
    expect(formatTimeTo12Hour(null), '');
    expect(formatTimeTo12Hour(''), '');
    expect(formatTimeTo12Hour('25:99'), '');
    expect(formatTimeTo12Hour('invalid'), '');
    expect(formatTimeRange12Hour('17:00', '20:00'), '5:00 PM – 8:00 PM');
    expect(formatTimeRange12Hour(null, ''), 'Timing unavailable');
  });

  test('groupAndSortProviderSchedule orders Monday->Sunday and preserves multiple same-day shifts', () {
    final groupedAll7 = groupAndSortProviderSchedule([
      {'day_title': 'Friday', 'shift_title': 'Evening', 'from_time': '17:00', 'to_time': '20:00'},
      {'day_title': 'Sunday', 'shift_title': 'Morning', 'from_time': '06:00', 'to_time': '09:00'},
      {'day_title': 'Wednesday', 'shift_title': 'Afternoon', 'from_time': '13:00', 'to_time': '15:00'},
      {'day_title': 'Monday', 'shift_title': 'Evening', 'from_time': '17:00', 'to_time': '19:00'},
      {'day_title': 'Monday', 'shift_title': 'Morning', 'from_time': '00:00', 'to_time': '12:00'},
      {'day_title': 'Saturday', 'shift_title': 'Afternoon', 'from_time': '14:00', 'to_time': '16:00'},
      {'day_title': 'Tuesday', 'shift_title': 'Morning', 'from_time': '08:00', 'to_time': '10:00'},
      {'day_title': 'Thursday', 'shift_title': 'Evening', 'from_time': '18:00', 'to_time': '20:00'},
    ]);

    expect(
      groupedAll7.map((d) => d.dayTitle).toList(),
      ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'],
    );
    expect(groupedAll7.first.shifts.map((s) => s.shiftTitle).toList(), ['Morning', 'Evening']);
    expect(groupedAll7.first.shifts.first.timeRange, '12:00 AM – 12:00 PM');
    expect(groupedAll7.first.shifts.last.timeRange, '5:00 PM – 7:00 PM');
  });

  testWidgets(
    'Available Shifts renders chronological weekdays, multiple same-day shifts, AM/PM times, and fits narrow mobile widths without overflow',
    (tester) async {
      currentUser = UserModel(
        userId: 2011,
        userName: 'Resident',
        userEmail: 'resident@example.test',
        userPassword: '',
        role: 'RESIDENT',
      );

      // 1. Test full ResidentSearchProviders card with unsorted schedule
      await tester.pumpWidget(
        MaterialApp(
          home: ResidentSearchProviders(
            service: ResidentServiceModel(
              serviceName: 'Milkman',
              providerName: '',
              subserviceId: 3,
              subService: 'Cow Milk',
              serviceType: 'Regular',
              repeatType: 'Weekly',
              schedule: [
                {'day_title': 'Monday', 'shifts': ['Morning'], 'quantity': '1'},
              ],
              days: [],
              extraServices: [],
              price: '220.00',
              status: 'Pending',
            ),
            apiPost: (endpoint, {body}) async => {
              'providers': [
                {
                  'provider_id': 501,
                  'user_id': 601,
                  'provider_name': 'Full Week Dairy',
                  'service_name': 'Milkman',
                  'subservice_name': 'Cow Milk',
                  'distance_km': 0.8,
                  'unit_price': 210,
                  'schedule': [
                    {'day_title': 'Friday', 'shift_title': 'Evening', 'from_time': '17:00', 'to_time': '20:00'},
                    {'day_title': 'Wednesday', 'shift_title': 'Afternoon', 'from_time': '13:00', 'to_time': '15:00'},
                    {'day_title': 'Monday', 'shift_title': 'Evening', 'from_time': '17:00', 'to_time': '19:00'},
                    {'day_title': 'Monday', 'shift_title': 'Morning', 'from_time': '00:00', 'to_time': '12:00'},
                  ],
                },
              ],
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Days appear strictly in Monday -> Wednesday -> Friday order (never unsorted Friday first)
      final mondayY = tester.getTopLeft(find.text('Monday')).dy;
      final wednesdayY = tester.getTopLeft(find.text('Wednesday')).dy;
      final fridayY = tester.getTopLeft(find.text('Friday')).dy;
      expect(mondayY < wednesdayY, isTrue);
      expect(wednesdayY < fridayY, isTrue);

      // Morning, Afternoon, Evening badges & 12-hour AM/PM times all render
      expect(find.text('Morning'), findsOneWidget);
      expect(find.text('Afternoon'), findsOneWidget);
      expect(find.text('Evening'), findsNWidgets(2));
      expect(find.text('12:00 AM – 12:00 PM'), findsOneWidget);
      expect(find.text('5:00 PM – 7:00 PM'), findsOneWidget);
      expect(find.text('1:00 PM – 3:00 PM'), findsOneWidget);
      expect(find.text('5:00 PM – 8:00 PM'), findsOneWidget);

      // Zero raw 24-hour times rendered
      expect(find.textContaining('17:00'), findsNothing);
      expect(find.textContaining('13:00'), findsNothing);
      expect(find.textContaining('20:00'), findsNothing);
      expect(find.textContaining('00:00'), findsNothing);

      // 2. Test AvailableShiftsScheduleCard on ultra-narrow 240px card width (all 7 days + multi-shift)
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Center(
                child: SizedBox(
                  width: 240,
                  child: AvailableShiftsScheduleCard(
                    schedule: [
                      {'day_title': 'Sunday', 'shift_title': 'Morning', 'from_time': '06:00', 'to_time': '09:00'},
                      {'day_title': 'Thursday', 'shift_title': 'Evening', 'from_time': '18:00', 'to_time': '20:00'},
                      {'day_title': 'Monday', 'shift_title': 'Evening', 'from_time': '17:00', 'to_time': '19:00'},
                      {'day_title': 'Monday', 'shift_title': 'Morning', 'from_time': '08:00', 'to_time': '10:00'},
                      {'day_title': 'Wednesday', 'shift_title': 'Afternoon', 'from_time': '14:00', 'to_time': '16:00'},
                      {'day_title': 'Tuesday', 'shift_title': 'Morning', 'from_time': '07:00', 'to_time': '09:00'},
                      {'day_title': 'Saturday', 'shift_title': 'Afternoon', 'from_time': '12:00', 'to_time': '14:00'},
                      {'day_title': 'Friday', 'shift_title': 'Evening', 'from_time': '17:00', 'to_time': '20:00'},
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final day in ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday']) {
        expect(find.text(day), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    },
  );
}
