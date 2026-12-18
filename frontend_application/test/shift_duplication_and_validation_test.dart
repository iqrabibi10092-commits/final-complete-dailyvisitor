import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/resident_service_model.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_dashboard.dart';
import 'package:frontend_application/screens/resident/resident_dashboard.dart';
import 'package:frontend_application/screens/resident/resident_search_providers.dart';
import 'package:frontend_application/services/global.dart';
import 'package:frontend_application/services/service_schedule_helper.dart';

void main() {
  tearDown(() {
    currentUser = null;
  });

  group('Shift Duplication & Validation Fixes', () {
    test('ServiceScheduleHelper normalizes Morning Shift & deduplicates shifts on same day', () {
      expect(ServiceScheduleHelper.normalizeShiftName('Morning Shift'), 'Morning');
      expect(ServiceScheduleHelper.normalizeShiftName('afternoon shift'), 'Afternoon');
      expect(ServiceScheduleHelper.normalizeShiftName('EVENING SHIFT'), 'Evening');

      final thursday = DateTime(2026, 12, 3); // Thursday
      final occurrences = ServiceScheduleHelper.getTodayOccurrences([
        {
          'request_id': 4053,
          'service_name': 'Milkman',
          'subservice_name': 'Milk',
          'provider_name': 'zain',
          'status': 'Accepted',
          'unit': 'Kg',
          'schedule': [
            {
              'day_title': 'Thursday',
              'shifts': [
                {'title': 'Morning', 'from_time': '06:00', 'to_time': '10:00'},
                {'title': 'Morning Shift', 'from_time': '06:00', 'to_time': '10:00'},
              ],
              'quantity': '1',
            },
          ],
        },
        {
          'request_id': 4048,
          'service_name': 'Garbage Collector',
          'subservice_name': 'plastic waste',
          'provider_name': 'waqer',
          'status': 'Accepted',
          'unit': 'Bag',
          'schedule': [
            {
              'day_title': 'Monday',
              'shifts': [
                {'title': 'Evening', 'from_time': '17:00', 'to_time': '19:00'},
              ],
              'quantity': '5',
            },
            {
              'day_title': 'Friday',
              'shifts': [
                {'title': 'Evening', 'from_time': '17:00', 'to_time': '19:00'},
              ],
              'quantity': '5',
            },
          ],
        },
      ], thursday);

      expect(occurrences.length, 1);
      expect(occurrences.first['shift'], 'Morning');
      expect(occurrences.first['subservice_name'], 'Milk');
    });

    testWidgets(
      'ResidentSearchProviders blocks booking unoffered Afternoon/Evening shifts for Morning-only Milkman and allows Morning-only booking',
      (tester) async {
        currentUser = UserModel(
          userId: 3034,
          userName: 'iqra',
          userEmail: 'iqra@test.com',
          userPassword: '',
          role: 'RESIDENT',
        );

        bool requestCalled = false;

        // 1. Resident requests Afternoon on Thursday, provider only offers Morning -> blocked on client
        await tester.pumpWidget(
          MaterialApp(
            home: ResidentSearchProviders(
              service: ResidentServiceModel(
                serviceName: 'Milkman',
                providerName: '',
                subserviceId: 1004,
                subService: 'Milk',
                serviceType: 'Regular',
                repeatType: 'Weekly',
                schedule: [
                  {
                    'day_title': 'Thursday',
                    'shifts': ['Morning', 'Afternoon'],
                    'quantity': '1',
                  },
                ],
                days: [],
                extraServices: [],
                price: '220.00',
                status: 'Pending',
              ),
              apiPost: (endpoint, {body}) async {
                if (endpoint == '/api/resident/providers/search') {
                  return {
                    'providers': [
                      {
                        'provider_id': 27,
                        'user_id': 2023,
                        'provider_name': 'zain',
                        'service_name': 'Milkman',
                        'subservice_name': 'Milk',
                        'distance_km': 2.0,
                        'unit_price': 220,
                        'schedule': [
                          {
                            'day_title': 'Thursday',
                            'shift_title': 'Morning',
                            'from_time': '06:00',
                            'to_time': '10:00',
                          },
                        ],
                      },
                    ],
                  };
                }
                requestCalled = true;
                return {'success': true, 'message': 'Sent'};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Request This Provider'));
        await tester.pumpAndSettle();

        expect(requestCalled, isFalse);
        expect(
          find.textContaining('only offers Morning on Thursday'),
          findsOneWidget,
        );

        // 2. Resident requests Morning only -> succeeds
        await tester.pumpWidget(Container());
        await tester.pumpWidget(
          MaterialApp(
            home: ResidentSearchProviders(
              service: ResidentServiceModel(
                serviceName: 'Milkman',
                providerName: '',
                subserviceId: 1004,
                subService: 'Milk',
                serviceType: 'Regular',
                repeatType: 'Weekly',
                schedule: [
                  {
                    'day_title': 'Thursday',
                    'shifts': ['Morning'],
                    'quantity': '1',
                  },
                ],
                days: [],
                extraServices: [],
                price: '220.00',
                status: 'Pending',
              ),
              apiPost: (endpoint, {body}) async {
                if (endpoint == '/api/resident/providers/search') {
                  return {
                    'providers': [
                      {
                        'provider_id': 27,
                        'user_id': 2023,
                        'provider_name': 'zain',
                        'service_name': 'Milkman',
                        'subservice_name': 'Milk',
                        'distance_km': 2.0,
                        'unit_price': 220,
                        'schedule': [
                          {
                            'day_title': 'Thursday',
                            'shift_title': 'Morning',
                            'from_time': '06:00',
                            'to_time': '10:00',
                          },
                        ],
                      },
                    ],
                  };
                }
                requestCalled = true;
                return {'success': true, 'message': 'Service request sent.'};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Request This Provider'));
        await tester.pumpAndSettle();

        expect(requestCalled, isTrue);
      },
    );

    testWidgets(
      'ResidentDashboard shows Morning-only Milkman in Morning Deliveries only while preserving other weekday services in Weekly Deliveries',
      (tester) async {
        currentUser = UserModel(
          userId: 3034,
          userName: 'iqra',
          userEmail: 'iqra@test.com',
          userPassword: '',
          role: 'RESIDENT',
        );

        final todayName = ServiceScheduleHelper.dayNames[DateTime.now().weekday - 1];
        final otherDayName = ServiceScheduleHelper.dayNames[(DateTime.now().weekday) % 7];

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentDashboard(
              apiGet: (endpoint, {queryParameters}) async {
                if (endpoint.contains('/location/')) {
                  return {
                    'success': true,
                    'location': {
                      'address_id': 4059,
                      'latitude': 33.64,
                      'longitude': 73.07,
                      'area': 'Satellite Town',
                      'city': 'Rawalpindi',
                    },
                  };
                }
                if (endpoint.contains('/unread-count')) {
                  return {'unread_count': 0};
                }
                return {
                  'success': true,
                  'services': [
                    {
                      'request_id': 4053,
                      'service_name': 'Milkman',
                      'subservice_name': 'Milk',
                      'provider_name': 'zain',
                      'status': 'Accepted',
                      'unit': 'Kg',
                      'shift': 'Morning',
                      'delivery_days': [todayName],
                      'schedule': [
                        {
                          'day_title': todayName,
                          'shifts': [
                            {'title': 'Morning', 'from_time': '06:00', 'to_time': '10:00'},
                          ],
                          'quantity': '1',
                        },
                      ],
                    },
                    {
                      'request_id': 4048,
                      'service_name': 'Garbage Collector',
                      'subservice_name': 'plastic waste',
                      'provider_name': 'waqer',
                      'status': 'Accepted',
                      'unit': 'Bag',
                      'shift': 'Evening',
                      'delivery_days': [otherDayName],
                      'schedule': [
                        {
                          'day_title': otherDayName,
                          'shifts': [
                            {'title': 'Evening', 'from_time': '17:00', 'to_time': '19:00'},
                          ],
                          'quantity': '5',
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

        expect(find.text('Morning Deliveries — 1 Service'), findsOneWidget);
        expect(find.text('Afternoon Deliveries — 0 Services'), findsOneWidget);
        expect(find.text('Evening Deliveries — 0 Services'), findsOneWidget);
        expect(find.text('Milk'), findsOneWidget);
        expect(find.text('plastic waste'), findsNothing);

        // Switch to Weekly Deliveries -> both Milk and plastic waste are visible
        await tester.tap(find.text('Weekly Deliveries'));
        await tester.pumpAndSettle();

        expect(find.text('Milk'), findsOneWidget);
        expect(find.text('plastic waste'), findsOneWidget);
      },
    );

    testWidgets(
      'ProviderDashboard normalizes "Morning Shift" into Morning Deliveries and does not duplicate across shifts',
      (tester) async {
        currentUser = UserModel(
          userId: 2023,
          userName: 'zain',
          userEmail: 'zain@test.com',
          userPassword: '',
          role: 'PROVIDER',
          serviceName: 'Milkman',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderDashboard(
              providerName: 'zain',
              serviceType: 'Milkman',
              apiGet: (endpoint, {queryParameters}) async => {
                'location': {'address_id': 2015, 'area': 'Satellite Town', 'city': 'Rawalpindi'},
              },
              notificationsApiGet: (endpoint, {queryParameters}) async => {'unread_count': 0},
              visitsApiGet: (endpoint, {queryParameters}) async => {
                'success': true,
                'service_date': '2026-12-03',
                'weekday': 'Thursday',
                'visits_count': 1,
                'visits': [
                  {
                    'visit_id': 4053,
                    'request_id': 4053,
                    'resident_id': 3034,
                    'client_name': 'iqra',
                    'visitor_name': 'iqra',
                    'house_name': 'MIDWAY SHOPPING CENTRE',
                    'service': 'Milk',
                    'quantity': '1 Kg',
                    'service_date': '2026-12-03',
                    'time': '06:00',
                    'to_time': '10:00',
                    'shift': 'Morning Shift',
                    'status': 'Pending',
                  },
                ],
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Morning Deliveries — 1 Customer'), findsOneWidget);
        expect(find.text('Afternoon Deliveries — 0 Customers'), findsOneWidget);
        expect(find.text('Evening Deliveries — 0 Customers'), findsOneWidget);
        expect(find.text('iqra'), findsOneWidget);
      },
    );
  });
}
