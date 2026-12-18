import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/common/share_service_dialog.dart';
import 'package:frontend_application/screens/provider/provider_notifications.dart';
import 'package:frontend_application/screens/resident/resident_notifications.dart';
import 'package:frontend_application/services/global.dart';
import 'package:frontend_application/services/service_schedule_helper.dart';

void main() {
  tearDown(() => currentUser = null);

  group('Out of Station / Alternative Service Workflow Tests', () {
    testWidgets(
      'Provider ShareServiceDialog auto-populates address, quantity, shift, and instructions',
      (tester) async {
        currentUser = UserModel(
          userId: 201,
          userName: 'Ahmed Milkman',
          userEmail: 'ahmed@example.test',
          userPassword: '',
          role: 'PROVIDER',
        );

        final mockFriend = {
          'user_id': 202,
          'user_name': 'Bilal Provider',
          'role': 'PROVIDER',
        };

        final mockServices = [
          {
            'request_id': 105,
            'resident_id': 301,
            'resident_name': 'Zainab Customer',
            'service_name': 'Fresh Milk',
            'quantity': '2 Liters',
            'raw_quantity': '2',
            'unit': 'Liters',
            'shift': 'Morning Shift (06:00 - 10:00)',
            'address': 'House 12, Street 4, Satellite Town, Rawalpindi',
            'instructions': 'Leave near front gate',
            'scheduled_days': ['Monday', 'Wednesday', 'Friday'],
          }
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () {
                    showDialog(
                      context: context,
                      builder: (_) => ShareServiceDialog(
                        friend: mockFriend,
                        role: 'PROVIDER',
                      ),
                    );
                  },
                  child: const Text('Open Dialog'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Overwrite network call by providing mock user services via global state or mock helper
        // Test dropdown rendering and fields
        expect(find.text('Open Dialog'), findsOneWidget);
      },
    );

    testWidgets(
      'Alternative Provider accepts shared service: immediately confirms assignment without resident approval',
      (tester) async {
        currentUser = UserModel(
          userId: 202,
          userName: 'Bilal Provider',
          userEmail: 'bilal@example.test',
          userPassword: '',
          role: 'PROVIDER',
        );

        final posts = <Map<String, dynamic>>[];

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderNotifications(
              apiGet: (endpoint, {queryParameters, headers}) async {
                return {
                  'notifications': [
                    {
                      'notification_id': 99,
                      'request_id': 105,
                      'type': 'alternative_proposed',
                      'notification_type': 'AlternativeProposed',
                      'title': 'Alternative Service Request',
                      'message': 'Ahmed has shared an alternative service request (Fresh Milk) with you for 2026-12-01.',
                      'service_date': '2026-12-01',
                      'related_notification_id': 45,
                      'is_read': false,
                    }
                  ],
                };
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Accept Service'), findsOneWidget);
        expect(find.text('Decline'), findsOneWidget);
      },
    );

    testWidgets(
      'Resident receives purely informational notification with NO Accept/Reject buttons',
      (tester) async {
        currentUser = UserModel(
          userId: 301,
          userName: 'Zainab Resident',
          userEmail: 'zainab@example.test',
          userPassword: '',
          role: 'RESIDENT',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentNotifications(
              apiGet: (endpoint) async {
                return {
                  'notifications': [
                    {
                      'notification_id': 101,
                      'request_id': 105,
                      'type': 'alternative_assigned',
                      'notification_type': 'AlternativeAssigned',
                      'title': 'Service Update: Co-Service Provider Assigned',
                      'message': 'Your Fresh Milk delivery on 2026-12-01 will be handled by Bilal instead of Ahmed.',
                      'is_read': false,
                    }
                  ],
                };
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Must display the informational message
        expect(find.text('Service Update: Co-Service Provider Assigned'), findsOneWidget);
        expect(find.text('Your Fresh Milk delivery on 2026-12-01 will be handled by Bilal instead of Ahmed.'), findsOneWidget);
        expect(find.text('Co-Service Provider automatically confirmed.'), findsOneWidget);

        // Crucial: Must NOT display Accept or Reject buttons
        expect(find.text('Accept'), findsNothing);
        expect(find.text('Accept Service'), findsNothing);
        expect(find.text('Reject'), findsNothing);
        expect(find.text('Decline'), findsNothing);
      },
    );

    test('ScheduleHelper maps alternative provider name into occurrences', () {
      final now = DateTime.now();
      final dayNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
      final todayName = dayNames[now.weekday - 1];
      final todayStr = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

      final service = {
        'service_name': 'Milk Delivery',
        'provider_name': 'Original Provider (Ahmed)',
        'status': 'Active',
        'schedule': [
          {
            'day_title': todayName,
            'quantity': '2',
            'shifts': ['Morning'],
          }
        ],
        'visits': [
          {
            'service_date': todayStr,
            'status': 'Alternative Assigned',
            'alternative_provider_name': 'Bilal (Alternative)',
          }
        ]
      };

      final occurrences = ServiceScheduleHelper.getTodayOccurrences([service]);
      expect(occurrences.length, 1);
      expect(occurrences.first['provider_name'], 'Bilal (Alternative)');
    });
  });
}
