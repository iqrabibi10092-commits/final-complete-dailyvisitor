import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_customers.dart';
import 'package:frontend_application/screens/provider/provider_payment_calendar.dart';
import 'package:frontend_application/screens/resident/resident_calendar_payment.dart';
import 'package:frontend_application/screens/resident/resident_dashboard.dart';
import 'package:frontend_application/services/global.dart';
import 'package:frontend_application/widgets/delivery_confirmation_card.dart';
import 'package:frontend_application/widgets/monthly_attendance_calendar.dart';

void main() {
  tearDown(() {
    currentUser = null;
  });

  group('Provider Multi-Service Independent Mark Complete', () {
    testWidgets(
      'Provider Customers shows separate Mark Complete per scheduled service and completing Milk leaves Butter Scheduled',
      (tester) async {
        currentUser = UserModel(
          userId: 501,
          userName: 'Ali Dairy',
          userEmail: 'ali@provider.test',
          userPassword: '',
          role: 'PROVIDER',
        );

        String milkAttStatus = 'Scheduled';
        String butterAttStatus = 'Scheduled';
        int? completedReqId;

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderCustomersScreen(
              serviceType: 'Milkman',
              apiGet: (endpoint, {queryParameters, headers}) async {
                return {
                  'success': true,
                  'total_subscriptions': 2,
                  'customers': [
                    {
                      'resident_id': 701,
                      'resident_name': 'Sana House',
                      'resident_contact': '03001112233',
                      'address': {'formatted_address': 'House 12, Bahria'},
                      'geofence_status': 'outside',
                      'services': [
                        {
                          'request_id': 9001,
                          'service_name': 'Fresh Milk',
                          'parent_service': 'Milkman',
                          'display_service': 'Milk',
                          'subservice_unit': 'liter',
                          'status': 'Accepted',
                          'quantity': '2 liter',
                          'today_date': '2026-12-05',
                          'today_attendance_status': milkAttStatus,
                        },
                        {
                          'request_id': 9002,
                          'service_name': 'Butter',
                          'parent_service': 'Milkman',
                          'display_service': 'Butter',
                          'subservice_unit': 'pack',
                          'status': 'Accepted',
                          'quantity': '1 pack',
                          'today_date': '2026-12-05',
                          'today_attendance_status': butterAttStatus,
                        },
                      ],
                    },
                  ],
                };
              },
              apiPost: (endpoint, {body, headers}) async {
                expect(endpoint, '/api/attendance/provider/complete');
                completedReqId = body?['request_id'] as int?;
                if (completedReqId == 9001) {
                  milkAttStatus = 'Awaiting Resident';
                }
                return {
                  'success': true,
                  'message': 'Marked complete. Awaiting resident confirmation.',
                };
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('mark_complete_service_9001')), findsOneWidget);
        expect(find.byKey(const Key('mark_complete_service_9002')), findsOneWidget);

        // Mark ONLY Milk (9001) Complete
        final milkBtn = find.byKey(const Key('mark_complete_service_9001'));
        await tester.ensureVisible(milkBtn);
        await tester.tap(milkBtn);
        await tester.pumpAndSettle();

        expect(completedReqId, 9001);
        expect(find.text('Awaiting Resident'), findsOneWidget);
        expect(find.byKey(const Key('mark_complete_service_9001')), findsNothing);
        // Butter stays independently Scheduled with its own Mark Complete button
        expect(find.byKey(const Key('mark_complete_service_9002')), findsOneWidget);
      },
    );
  });

  group('Resident Delivery Confirmation UI', () {
    testWidgets(
      'ResidentDashboard shows pending confirmation card and confirms Delivered / Not Delivered',
      (tester) async {
        currentUser = UserModel(
          userId: 701,
          userName: 'Sana Resident',
          userEmail: 'sana@resident.test',
          userPassword: '',
          role: 'RESIDENT',
        );

        bool hasPending = true;
        bool? confirmedDelivered;

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentDashboard(
              apiGet: (endpoint, {queryParameters}) async {
                if (endpoint.contains('/location/')) {
                  return {'location': {'latitude': 33.6, 'longitude': 73.0}};
                }
                if (endpoint.contains('/notifications/')) {
                  return {'unread_count': 0};
                }
                if (endpoint.contains('/attendance/resident/')) {
                  return {
                    'success': true,
                    'pending_confirmations': hasPending
                        ? [
                            {
                              'request_id': 9001,
                              'service_name': 'Fresh Milk',
                              'provider_name': 'Ali Dairy',
                              'provider_image': null,
                              'delivery_date': '2026-12-05',
                              'billable_quantity': 2,
                              'price_unit': 'liter',
                              'attendance_status': 'Awaiting Resident',
                              'seconds_remaining': 7200,
                            },
                          ]
                        : [],
                  };
                }
                return {'services': []};
              },
              apiPost: (endpoint, {body, headers}) async {
                expect(endpoint, '/api/attendance/resident/confirm');
                confirmedDelivered = body?['delivered'] as bool?;
                hasPending = false;
                return {'success': true, 'message': 'Delivery confirmed.'};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Pending Delivery Confirmations'), findsOneWidget);
        expect(find.text('Fresh Milk'), findsOneWidget);
        expect(find.text('Provider: Ali Dairy'), findsOneWidget);
        expect(find.text('2h 0m left to confirm'), findsOneWidget);

        final deliverBtn = find.byKey(const Key('confirm_delivered_9001_2026-12-05'));
        await tester.ensureVisible(deliverBtn);
        await tester.tap(deliverBtn);
        await tester.pumpAndSettle();

        expect(confirmedDelivered, isTrue);
        expect(find.text('Pending Delivery Confirmations'), findsNothing);
      },
    );

    testWidgets(
      'DeliveryConfirmationCard handles Not Delivered dispute dialog and read-only finalized state',
      (tester) async {
        String? capturedReason;
        bool? capturedDelivered;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DeliveryConfirmationCard(
                attendance: const {
                  'request_id': 9003,
                  'service_name': 'Eggs',
                  'provider_name': 'Poultry Shop',
                  'delivery_date': '2026-12-05',
                  'billable_quantity': 1,
                  'price_unit': 'dozen',
                  'attendance_status': 'Awaiting Resident',
                  'seconds_remaining': 3600,
                },
                onRespond: (delivered, {reason}) async {
                  capturedDelivered = delivered;
                  capturedReason = reason;
                },
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('confirm_not_delivered_9003_2026-12-05')));
        await tester.pumpAndSettle();

        expect(find.text('Report Not Delivered'), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'Nobody came today');
        await tester.tap(find.byKey(const Key('confirm_not_delivered_dialog_button')));
        await tester.pumpAndSettle();

        expect(capturedDelivered, isFalse);
        expect(capturedReason, 'Nobody came today');

        // Finalized Auto-confirmed card shows read-only status without action buttons
        await tester.pumpWidget(
          const MaterialApp(
            key: ValueKey('finalized_auto_card_app'),
            home: Scaffold(
              body: DeliveryConfirmationCard(
                attendance: {
                  'request_id': 9002,
                  'service_name': 'Butter',
                  'provider_name': 'Ali Dairy',
                  'delivery_date': '2026-12-05',
                  'billable_quantity': 1,
                  'price_unit': 'pack',
                  'attendance_status': 'Auto-confirmed',
                },
              ),
            ),
          ),
        );
        expect(find.text('Auto-confirmed'), findsOneWidget);
        expect(find.text('Delivered / Received'), findsNothing);
        expect(find.text('Not Delivered'), findsNothing);
      },
    );
  });

  group('Monthly Payment Calendar Integration', () {
    testWidgets(
      'MonthlyAttendanceCalendar shows multi-service details per selected date and separates attendance from payment status',
      (tester) async {
        currentUser = UserModel(
          userId: 701,
          userName: 'Sana Resident',
          userEmail: 'sana@resident.test',
          userPassword: '',
          role: 'RESIDENT',
        );

        final now = DateTime.now();
        final ym = '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}';
        final targetDate = '$ym-03';

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentCalendarPayment(
              apiGet: (endpoint, {queryParameters}) async {
                return {
                  'success': true,
                  'payments': [
                    {
                      'payment_id': 1,
                      'payment_type': 'Monthly',
                      'subservice_name': 'Fresh Milk',
                      'provider_name': 'Ali Dairy',
                      'quantity': 2,
                      'unit_price': 200,
                      'unit': 'liter',
                      'amount': 400,
                      'amount_paid': 0,
                      'status': 'Pending',
                    },
                  ],
                  'calendar': {
                    'dates': {
                      targetDate: [
                        {
                          'request_id': 9001,
                          'service_name': 'Fresh Milk',
                          'provider_name': 'Ali Dairy',
                          'delivery_date': targetDate,
                          'billable_quantity': 2,
                          'unit_price': 200,
                          'price_unit': 'liter',
                          'applicable_charge': 400,
                          'projected_charge': 400,
                          'attendance_status': 'Confirmed',
                          'confirmation_mode': 'Manual',
                          'is_billable': true,
                          'payment_status': 'Pending',
                        },
                        {
                          'request_id': 9002,
                          'service_name': 'Butter',
                          'provider_name': 'Ali Dairy',
                          'delivery_date': targetDate,
                          'billable_quantity': 1,
                          'unit_price': 500,
                          'price_unit': 'pack',
                          'applicable_charge': 500,
                          'projected_charge': 500,
                          'attendance_status': 'Auto-confirmed',
                          'confirmation_mode': 'Automatic',
                          'is_billable': true,
                          'payment_status': 'Pending',
                        },
                        {
                          'request_id': 9003,
                          'service_name': 'Eggs',
                          'provider_name': 'Poultry Shop',
                          'delivery_date': targetDate,
                          'billable_quantity': 1,
                          'unit_price': 150,
                          'price_unit': 'dozen',
                          'applicable_charge': 0,
                          'projected_charge': 150,
                          'attendance_status': 'Disputed',
                          'is_billable': false,
                          'payment_status': 'Not Billable',
                        },
                      ],
                    },
                  },
                };
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(MonthlyAttendanceCalendar), findsOneWidget);
        final dayCell = find.byKey(Key('attendance_calendar_day_$targetDate'));
        await tester.ensureVisible(dayCell);
        await tester.tap(dayCell);
        await tester.pumpAndSettle();

        expect(find.text('Deliveries on $targetDate'), findsOneWidget);
        expect(find.text('Manual (Resident)'), findsOneWidget);
        expect(find.text('Auto-confirmed (24h)'), findsOneWidget);
        expect(find.text('Charge: Rs. 0.00 (Disputed)'), findsOneWidget);
        expect(find.text('Payment: Pending'), findsNWidgets(2));
        expect(find.text('Payment: Not Billable'), findsOneWidget);
      },
    );

    testWidgets(
      'ProviderPayment preserves Mark Paid & Cancel Charge alongside MonthlyAttendanceCalendar',
      (tester) async {
        currentUser = UserModel(
          userId: 501,
          userName: 'Ali Dairy',
          userEmail: 'ali@provider.test',
          userPassword: '',
          role: 'PROVIDER',
        );

        String payStatus = 'Pending';

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderPayment(
              serviceType: 'Milkman',
              apiGet: (endpoint, {queryParameters}) async {
                return {
                  'success': true,
                  'payments': [
                    {
                      'payment_id': 10,
                      'payment_type': 'Monthly',
                      'service_name': 'Milkman',
                      'subservice_name': 'Fresh Milk',
                      'resident_name': 'Sana House',
                      'quantity': 2,
                      'unit_price': 200,
                      'unit': 'liter',
                      'amount': 400,
                      'amount_paid': payStatus == 'Paid' ? 400 : 0,
                      'status': payStatus,
                    },
                  ],
                  'calendar': {'dates': {}},
                };
              },
              apiPut: (endpoint, {body}) async {
                payStatus = body?['status']?.toString() ?? 'Paid';
                return {'success': true, 'message': 'Marked Paid'};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(MonthlyAttendanceCalendar), findsOneWidget);
        final markPaidBtn = find.widgetWithText(ElevatedButton, 'Mark paid');
        await tester.ensureVisible(markPaidBtn);
        expect(find.widgetWithText(OutlinedButton, 'Cancel charge'), findsOneWidget);

        await tester.tap(markPaidBtn);
        await tester.pumpAndSettle();
        expect(payStatus, 'Paid');
      },
    );
  });
}
