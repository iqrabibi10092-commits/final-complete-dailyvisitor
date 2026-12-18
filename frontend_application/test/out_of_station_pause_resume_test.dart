import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/common/out_of_station_screen.dart';
import 'package:frontend_application/services/global.dart';
import 'package:frontend_application/services/service_schedule_helper.dart';
import 'package:frontend_application/widgets/monthly_attendance_calendar.dart';

void main() {
  tearDown(() {
    currentUser = null;
  });

  group('ServiceScheduleHelper temporary pause synchronization', () {
    test('skips paused dates during pause range and restores on resume', () {
      final today = DateTime(2026, 12, 8); // Tuesday
      final wednesday = DateTime(2026, 12, 9);
      final friday = DateTime(2026, 12, 11);

      final service = <String, dynamic>{
        'request_id': 10,
        'status': 'Accepted',
        'repeat_type': 'Weekly',
        'schedule': [
          {
            'day_title': 'Tuesday',
            'quantity': '1',
            'shifts': [
              {'title': 'Morning', 'from_time': '06:00', 'to_time': '10:00'}
            ],
          },
          {
            'day_title': 'Wednesday',
            'quantity': '1',
            'shifts': [
              {'title': 'Morning', 'from_time': '06:00', 'to_time': '10:00'}
            ],
          },
          {
            'day_title': 'Friday',
            'quantity': '1',
            'shifts': [
              {'title': 'Morning', 'from_time': '06:00', 'to_time': '10:00'}
            ],
          },
        ],
        'active_temporary_pause': {
          'pause_id': 5,
          'status': 'Active',
          'from_date': '2026-12-08',
          'to_date': '2026-12-09',
        },
        'temporary_pauses': [
          {
            'pause_id': 5,
            'status': 'Active',
            'from_date': '2026-12-08',
            'to_date': '2026-12-09',
          },
        ],
        'visits': [
          {'service_date': '2026-12-08', 'status': 'Paused'},
          {'service_date': '2026-12-09', 'status': 'Paused'},
        ],
      };

      expect(ServiceScheduleHelper.isDateTemporarilyPaused(service, today), isTrue);
      expect(ServiceScheduleHelper.isScheduledOnDate(service, today), isFalse);
      expect(ServiceScheduleHelper.isScheduledOnDate(service, wednesday), isFalse);
      // Friday outside pause window stays scheduled!
      expect(ServiceScheduleHelper.isScheduledOnDate(service, friday), isTrue);

      // Next occurrence jumps past paused Tue/Wed cleanly to Friday
      final nextOcc = ServiceScheduleHelper.getNextOccurrence(service, today);
      expect(nextOcc, equals(friday));

      // Early resume removes Active pause from today onward
      service['active_temporary_pause'] = null;
      service['temporary_pauses'] = [];
      service['visits'] = [];
      expect(ServiceScheduleHelper.isScheduledOnDate(service, today), isTrue);
      expect(ServiceScheduleHelper.getTodayOccurrences([service], today).length, 1);
    });
  });

  group('MonthlyAttendanceCalendar Paused status rendering', () {
    testWidgets('displays Paused legend chip and date status badge', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MonthlyAttendanceCalendar(
                month: DateTime(2026, 12),
                viewerRole: 'RESIDENT',
                datesMap: {
                  '2026-12-09': [
                    {
                      'request_id': 1,
                      'delivery_date': '2026-12-09',
                      'service_name': 'Milk Delivery',
                      'provider_name': 'Ali Dairy',
                      'attendance_status': 'Paused',
                      'billable_quantity': 0,
                      'unit_price': 100,
                      'price_unit': 'liter',
                      'applicable_charge': 0,
                      'projected_charge': 0,
                      'payment_status': 'Not Billable',
                    },
                  ],
                },
              ),
            ),
          ),
        ),
      );

      await tester.ensureVisible(find.text('9'));
      await tester.tap(find.text('9'));
      await tester.pumpAndSettle();

      expect(find.text('Paused'), findsWidgets);
      expect(find.text('Milk Delivery'), findsOneWidget);
    });
  });

  group('Resident OutOfStationScreen pause & early resume flows', () {
    testWidgets('displays choice options, submits temporary pause, and supports early resume', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      currentUser = UserModel(
        userId: 11,
        userName: 'Ayesha',
        userEmail: 'ayesha@test.com',
        userPassword: '',
        contactNo: '03001112233',
        role: 'RESIDENT',
      );

      final postedCalls = <Map<String, dynamic>>[];
      bool isPaused = false;

      Future<dynamic> mockGet(
        String endpoint, {
        Map<String, String>? queryParameters,
        Map<String, String>? headers,
      }) async {
        if (endpoint == '/api/pause/resident/services') {
          return {
            'success': true,
            'today_date': '2026-12-08',
            'services': [
              {
                'request_id': 101,
                'display_service': 'Milk • Fresh Cow Milk',
                'provider_name': 'Ali Dairy',
                'delivery_days': ['Monday', 'Wednesday', 'Friday'],
              },
              {
                'request_id': 102,
                'display_service': 'Garbage Collection',
                'provider_name': 'CleanCity',
                'delivery_days': ['Every day'],
              },
            ],
          };
        }
        if (endpoint == '/api/pause/resident/pauses') {
          return {
            'success': true,
            'today_date': '2026-12-08',
            'pauses': isPaused
                ? [
                    {
                      'pause_id': 501,
                      'request_id': 101,
                      'display_service': 'Milk • Fresh Cow Milk',
                      'provider_name': 'Ali Dairy',
                      'pause_source': 'Resident',
                      'from_date': '2026-12-08',
                      'to_date': '2026-12-08',
                      'duration_days': 1,
                      'is_paused_today': true,
                      'can_resume': true,
                    },
                  ]
                : [],
          };
        }
        return {'success': true};
      }

      Future<dynamic> mockPost(
        String endpoint, {
        Map<String, dynamic>? body,
        Map<String, String>? headers,
      }) async {
        postedCalls.add({'endpoint': endpoint, 'body': body});
        if (endpoint == '/api/pause/resident') {
          isPaused = true;
          return {
            'success': true,
            'message': 'Service paused!',
            'pause': {'pause_id': 501, 'request_id': body?['request_id']},
          };
        }
        if (endpoint == '/api/pause/resident/501/resume') {
          isPaused = false;
          return {
            'success': true,
            'message': 'Service resumed!',
            'pause': {'pause_id': 501, 'effective_resume_date': '2026-12-08'},
          };
        }
        return {'success': true};
      }

      await tester.pumpWidget(
        MaterialApp(
          home: OutOfStationScreen(
            role: 'RESIDENT',
            apiGet: mockGet,
            apiPost: mockPost,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Preserves both choices cleanly
      expect(find.text('Share Service with a Friend'), findsOneWidget);
      expect(find.text('Temporarily Pause My Service'), findsOneWidget);

      // Select service #101 from dropdown
      await tester.tap(find.byKey(const Key('resident_pause_service_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Fresh Cow Milk').last);
      await tester.pumpAndSettle();

      // Tap Pause Service -> opens confirmation dialog
      await tester.ensureVisible(find.byKey(const Key('resident_submit_pause_btn')));
      await tester.tap(find.byKey(const Key('resident_submit_pause_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Confirm Temporary Pause'), findsOneWidget);

      // Confirm pause
      await tester.tap(find.text('Confirm Pause'));
      await tester.pumpAndSettle();

      expect(postedCalls.any((c) => c['endpoint'] == '/api/pause/resident' && c['body']['request_id'] == 101), isTrue);
      // Automatically switches to Paused Services / Resume tab showing pause #501
      await tester.ensureVisible(find.byKey(const Key('resident_resume_btn_501')));
      expect(find.byKey(const Key('resident_resume_btn_501')), findsOneWidget);

      // Tap Resume Service -> confirm
      await tester.tap(find.byKey(const Key('resident_resume_btn_501')));
      await tester.pumpAndSettle();
      expect(find.text('Resume Service Early?'), findsOneWidget);
      await tester.tap(find.text('Resume Service').last);
      await tester.pumpAndSettle();

      expect(postedCalls.any((c) => c['endpoint'] == '/api/pause/resident/501/resume'), isTrue);
      expect(find.text('No services are currently paused or scheduled to pause.'), findsOneWidget);
    });
  });

  group('Provider OutOfStationScreen selective customer pause & independent resume', () {
    testWidgets('selects only chosen customers without pre-selection and resumes single customer', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      currentUser = UserModel(
        userId: 21,
        userName: 'Bilal Provider',
        userEmail: 'bilal@test.com',
        userPassword: '',
        contactNo: '03009998877',
        role: 'PROVIDER',
      );

      final postedCalls = <Map<String, dynamic>>[];
      List<Map<String, dynamic>> activePauses = [];

      Future<dynamic> mockGet(
        String endpoint, {
        Map<String, String>? queryParameters,
        Map<String, String>? headers,
      }) async {
        if (endpoint == '/api/pause/provider/services') {
          return {
            'success': true,
            'today_date': '2026-12-08',
            'services': [
              {
                'sub_service_id': 7,
                'display_service': 'Milk • Fresh Cow Milk',
                'active_customer_count': 3,
              },
            ],
          };
        }
        if (endpoint == '/api/pause/provider/services/7/customers') {
          return {
            'success': true,
            'today_date': '2026-12-08',
            'customers': [
              {'request_id': 201, 'resident_name': 'Zainab', 'area': 'DHA', 'city': 'Lahore'},
              {'request_id': 202, 'resident_name': 'Hamza', 'area': 'Gulberg', 'city': 'Lahore'},
              {'request_id': 203, 'resident_name': 'Sana', 'area': 'Johar', 'city': 'Lahore'},
            ],
          };
        }
        if (endpoint == '/api/pause/provider/pauses') {
          return {
            'success': true,
            'today_date': '2026-12-08',
            'pauses': activePauses,
          };
        }
        return {'success': true};
      }

      Future<dynamic> mockPost(
        String endpoint, {
        Map<String, dynamic>? body,
        Map<String, String>? headers,
      }) async {
        postedCalls.add({'endpoint': endpoint, 'body': body});
        if (endpoint == '/api/pause/provider') {
          activePauses = [
            {
              'pause_id': 901,
              'request_id': 201,
              'resident_name': 'Zainab',
              'display_service': 'Milk • Fresh Cow Milk',
              'pause_source': 'Provider',
              'from_date': '2026-12-08',
              'to_date': '2026-12-08',
              'duration_days': 1,
              'can_resume': true,
            },
            {
              'pause_id': 902,
              'request_id': 203,
              'resident_name': 'Sana',
              'display_service': 'Milk • Fresh Cow Milk',
              'pause_source': 'Provider',
              'from_date': '2026-12-08',
              'to_date': '2026-12-08',
              'duration_days': 1,
              'can_resume': true,
            },
          ];
          return {'success': true, 'message': '2 paused', 'pauses': activePauses};
        }
        if (endpoint == '/api/pause/provider/resume') {
          final ids = List<int>.from(body?['pause_ids'] ?? []);
          activePauses = activePauses.where((p) => !ids.contains(p['pause_id'])).toList();
          return {'success': true, 'message': 'Resumed!', 'pauses': []};
        }
        return {'success': true};
      }

      await tester.pumpWidget(
        MaterialApp(
          home: OutOfStationScreen(
            role: 'PROVIDER',
            apiGet: mockGet,
            apiPost: mockPost,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Arrange Co-Provider'), findsOneWidget);
      expect(find.text('Temporarily Pause Deliveries'), findsWidgets);
      // Customers are NOT pre-selected
      expect(find.text('Pause Selected Deliveries (0)'), findsOneWidget);

      // Select Zainab (#201) and Sana (#203), leaving Hamza (#202) unselected
      await tester.ensureVisible(find.byKey(const Key('provider_customer_checkbox_201')));
      await tester.tap(find.byKey(const Key('provider_customer_checkbox_201')));
      await tester.ensureVisible(find.byKey(const Key('provider_customer_checkbox_203')));
      await tester.tap(find.byKey(const Key('provider_customer_checkbox_203')));
      await tester.pumpAndSettle();
      expect(find.text('Pause Selected Deliveries (2)'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('provider_submit_pause_btn')));
      await tester.tap(find.byKey(const Key('provider_submit_pause_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Confirm Pause Deliveries'), findsOneWidget);
      expect(find.textContaining('Customers (2): Zainab, Sana'), findsOneWidget);

      await tester.tap(find.text('Confirm Pause'));
      await tester.pumpAndSettle();

      final pauseCall = postedCalls.firstWhere((c) => c['endpoint'] == '/api/pause/provider');
      expect(pauseCall['body']['request_ids'], containsAll([201, 203]));
      expect(pauseCall['body']['request_ids'], isNot(contains(202)));

      // Both paused items appear in Resume list; resume ONLY Zainab (#901)
      await tester.ensureVisible(find.byKey(const Key('provider_resume_single_btn_901')));
      expect(find.byKey(const Key('provider_resume_single_btn_901')), findsOneWidget);
      expect(find.byKey(const Key('provider_resume_single_btn_902')), findsOneWidget);

      await tester.tap(find.byKey(const Key('provider_resume_single_btn_901')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm Resume'));
      await tester.pumpAndSettle();

      final resumeCall = postedCalls.firstWhere((c) => c['endpoint'] == '/api/pause/provider/resume');
      expect(resumeCall['body']['pause_ids'], equals([901]));
      expect(find.byKey(const Key('provider_resume_single_btn_901')), findsNothing);
      expect(find.byKey(const Key('provider_resume_single_btn_902')), findsOneWidget);
    });
  });
}
