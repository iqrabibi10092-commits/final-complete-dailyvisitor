import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/resident/resident_notifications.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  setUp(() {
    currentUser = UserModel(
      userId: 501,
      userName: 'Ali Resident',
      userEmail: 'ali@example.com',
      userPassword: 'password123',
      role: 'RESIDENT',
      contactNo: '03001234567',
    );
  });

  tearDown(() {
    currentUser = null;
  });

  testWidgets(
    'Service Is Near card opens in-notification Map Preview with Home & Provider markers and live refresh',
    (WidgetTester tester) async {
      int fetchCount = 0;
      int markReadCount = 0;

      Future<dynamic> mockGet(String endpoint) async {
        fetchCount++;
        final provLat = fetchCount == 1 ? 33.6870 : 33.6852;
        final dist = fetchCount == 1 ? 320 : 110;
        return {
          'success': true,
          'notifications': [
            {
              'notification_id': 901,
              'user_id': 501,
              'request_id': 77,
              'notification_type': 'ProviderNear',
              'type': 'provider_near',
              'title': 'Service Is Near',
              'message':
                  'Your service provider is near your location. Currently $dist meters away.',
              'is_read': false,
              'created_at': 'Dec 4, 2026, 7:30 AM',
              'service_name': 'Fresh Milk',
              'sender_name': 'Bilal Milkman',
              'resident_coordinates': {
                'latitude': 33.6844,
                'longitude': 73.0479,
              },
              'provider_coordinates': {
                'latitude': provLat,
                'longitude': 73.0479,
              },
              'distance_meters': dist,
            },
          ],
        };
      }

      Future<dynamic> mockPost(
        String endpoint, {
        Map<String, dynamic>? body,
      }) async {
        if (endpoint.contains('/read')) {
          markReadCount++;
        }
        return {'success': true};
      }

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentNotifications(
            apiGet: mockGet,
            apiPost: mockPost,
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Card shows title, message, distance badge, and Map Preview cue
      expect(find.text('Service Is Near'), findsOneWidget);
      expect(find.textContaining('320 meters away'), findsWidgets);
      expect(find.text('View Map Preview'), findsOneWidget);

      // Tapping the notification opens in-notification bottom sheet (not a separate page)
      await tester.tap(find.text('Service Is Near'));
      await tester.pumpAndSettle();

      expect(markReadCount, 1);
      // Notification card stays in widget tree underneath modal sheet; Scaffold title still exists
      expect(find.text('Notifications'), findsOneWidget);
      // Map preview and Home/Provider markers are displayed in the sheet
      expect(find.byType(FlutterMap), findsOneWidget);
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Provider'), findsOneWidget);

      // Tap manual Refresh button inside the preview sheet to update provider location & distance
      await tester.tap(find.byTooltip('Refresh location'));
      await tester.pumpAndSettle();

      expect(fetchCount, greaterThanOrEqualTo(2));
      expect(find.textContaining('89 meters away'), findsWidgets);

      // Close sheet cleanly without leaving active timers throwing
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Service Is Near preview shows graceful fallback when coordinates are unavailable',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ResidentNotifications(
            apiGet: (_) async => {
              'success': true,
              'notifications': [
                {
                  'notification_id': 902,
                  'user_id': 501,
                  'notification_type': 'ProviderNear',
                  'type': 'provider_near',
                  'title': 'Service Is Near',
                  'message':
                      'Your service provider is near your location. Currently 240 meters away.',
                  'is_read': true,
                  'distance_meters': 240,
                },
              ],
            },
            apiPost: (_, {body}) async => {'success': true},
          ),
        ),
      );

      await tester.pumpAndSettle();
      await tester.tap(find.text('Service Is Near'));
      await tester.pumpAndSettle();

      expect(find.byType(FlutterMap), findsNothing);
      expect(
        find.text('Live map preview unavailable right now.'),
        findsOneWidget,
      );
      expect(find.text('240 meters away'), findsWidgets);

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
    },
  );
}
