import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/common/app_datetime_settings_screen.dart';
import 'package:frontend_application/screens/provider/provider_dashboard.dart';
import 'package:frontend_application/screens/resident/resident_dashboard.dart';
import 'package:frontend_application/services/app_clock_service.dart';
import 'package:frontend_application/services/global.dart';
import 'package:frontend_application/services/service_schedule_helper.dart';
import 'package:frontend_application/widgets/app_clock_chip.dart';

void main() {
  tearDown(() {
    currentUser = null;
    AppClockService.instance.resetForTest();
  });

  test('AppClockService controls ServiceScheduleHelper.getNow and syncs via headers', () {
    AppClockService.instance.setSimulatedNowForTest(
      DateTime(2026, 12, 14, 9, 0, 0),
      version: 2,
    );

    final now = ServiceScheduleHelper.getNow();
    expect(now.year, 2026);
    expect(now.month, 12);
    expect(now.day, 14);
    expect(now.hour, 9);
    expect(now.minute, 0);

    // Simulate header update from another role changing the clock to 2026-12-17 14:00 PKT
    final targetUtcMs =
        DateTime.utc(2026, 12, 17, 14, 0, 0).millisecondsSinceEpoch -
        (5 * 3600 * 1000);
    AppClockService.instance.syncFromHeaders({
      'x-app-clock-version': '3',
      'x-app-utc-ms': targetUtcMs.toString(),
    });

    final synced = AppClockService.instance.now;
    expect(synced.year, 2026);
    expect(synced.month, 12);
    expect(synced.day, 17);
    expect(synced.hour, 14);
    expect(AppClockService.instance.clockVersionNotifier.value, 3);
  });

  testWidgets(
    'Resident and Provider dashboards share AppClockChip and open AppDateTimeSettingsScreen',
    (tester) async {
      AppClockService.instance.setSimulatedNowForTest(
        DateTime(2026, 12, 17, 14, 0, 0),
        version: 5,
      );

      currentUser = UserModel(
        userId: 1,
        userName: 'Test Resident',
        userEmail: 'res@test.com',
        gender: 'Female',
        contactNo: '03000000000',
        role: 'RESIDENT',
        userPassword: '',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentDashboard(
            apiGet: (endpoint, {queryParameters}) async {
              if (endpoint.contains('unread-count')) {
                return {'unread_count': 0};
              }
              if (endpoint.contains('location')) {
                return {
                  'location': {'latitude': 33.6, 'longitude': 73.0},
                };
              }
              if (endpoint.contains('attendance')) {
                return {'pending_confirmations': []};
              }
              return {'services': [], 'notifications': []};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AppClockChip), findsOneWidget);
      expect(find.textContaining('App Clock: 17 Dec'), findsOneWidget);
      expect(find.textContaining('2:00 PM'), findsOneWidget);

      // Tap the clock chip -> opens shared AppDateTimeSettingsScreen
      await tester.tap(find.byType(AppClockChip));
      await tester.pumpAndSettle();
      expect(find.byType(AppDateTimeSettingsScreen), findsOneWidget);
      expect(find.text('Current Shared App Clock'), findsOneWidget);

      // Now verify ProviderDashboard shows the exact same shared clock
      currentUser = UserModel(
        userId: 2,
        userName: 'Test Provider',
        userEmail: 'prov@test.com',
        gender: 'Male',
        contactNo: '03000000001',
        role: 'PROVIDER',
        serviceName: 'Milkman',
        userPassword: '',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderDashboard(
            providerName: 'Test Provider',
            serviceType: 'Milkman',
            apiGet: (endpoint, {queryParameters}) async => {
              'location': {'latitude': 33.6, 'longitude': 73.0},
            },
            visitsApiGet: (endpoint, {queryParameters}) async => {
              'visits': [],
              'shifts': {},
              'service_date': '2026-12-17',
              'weekday': 'Thursday',
            },
            notificationsApiGet: (endpoint, {queryParameters}) async => {
              'unread_count': 0,
              'notifications': [],
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AppClockChip), findsOneWidget);
      expect(find.textContaining('App Clock: 17 Dec'), findsOneWidget);
      expect(find.textContaining('2:00 PM'), findsOneWidget);
    },
  );
}
