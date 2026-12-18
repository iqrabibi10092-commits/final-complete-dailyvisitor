import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/common/alternative_service_screen.dart';
import 'package:frontend_application/screens/provider/provider_dashboard.dart';
import 'package:frontend_application/screens/provider/provider_location.dart';
import 'package:frontend_application/screens/provider/provider_myservice.dart';
import 'package:frontend_application/screens/provider/provider_payment_calendar.dart';
import 'package:frontend_application/screens/provider/provider_visits.dart';
import 'package:frontend_application/screens/resident/resident_calendar_payment.dart';
import 'package:frontend_application/screens/resident/resident_dashboard.dart';
import 'package:frontend_application/screens/resident/resident_location.dart';
import 'package:frontend_application/screens/resident/resident_services.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  tearDown(() {
    currentUser = null;
  });

  group('Resident Navigation & Dashboard Duplication Cleanup Tests', () {
    testWidgets(
      'New resident without saved location does NOT see navigation bar and must select location first',
      (tester) async {
        currentUser = UserModel(
          userId: 101,
          userName: 'Resident Without Location',
          userEmail: 'resident101@test.com',
          userPassword: '',
          role: 'RESIDENT',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentDashboard(
              apiGet: (endpoint, {queryParameters}) async {
                if (endpoint.contains('/location/')) {
                  return {'success': true, 'location': null};
                }
                return {'success': true, 'services': []};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Location prompt must be visible
        expect(find.text('Add Your Location First'), findsOneWidget);
        expect(find.text('Select My Location'), findsOneWidget);

        // Navigation bar must NOT be available
        expect(find.byType(BottomNavigationBar), findsNothing);
      },
    );

    testWidgets(
      'Resident with saved location sees Home in navigation, duplicate shortcuts removed from body, and navigation opens screens',
      (tester) async {
        currentUser = UserModel(
          userId: 102,
          userName: 'Resident With Location',
          userEmail: 'resident102@test.com',
          userPassword: '',
          role: 'RESIDENT',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentDashboard(
              apiGet: (endpoint, {queryParameters}) async {
                if (endpoint.contains('/location/')) {
                  return {
                    'success': true,
                    'location': {
                      'address_id': 102,
                      'latitude': 33.6,
                      'longitude': 73.0,
                      'area': 'F-7',
                      'city': 'Islamabad',
                    },
                  };
                }
                return {'success': true, 'services': []};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Location prompt not shown, current saved location shown
        expect(find.text('Add Your Location First'), findsNothing);
        expect(find.text('Current Saved Location'), findsOneWidget);

        // 1. Navigation bar has "Home" instead of "Dashboard"
        final navFinder = find.byType(BottomNavigationBar);
        expect(navFinder, findsOneWidget);
        expect(find.descendant(of: navFinder, matching: find.text('Home')), findsOneWidget);
        expect(find.descendant(of: navFinder, matching: find.text('Dashboard')), findsNothing);
        expect(find.descendant(of: navFinder, matching: find.text('My Services')), findsOneWidget);
        expect(find.descendant(of: navFinder, matching: find.text('My Calendar')), findsOneWidget);
        expect(find.descendant(of: navFinder, matching: find.text('Alternative')), findsOneWidget);
        expect(find.descendant(of: navFinder, matching: find.text('Map')), findsOneWidget);

        // 2. Duplicate shortcut buttons are NOT visible on Dashboard body
        expect(find.widgetWithText(ElevatedButton, 'My Services'), findsNothing);
        expect(find.widgetWithText(ElevatedButton, 'My Calendar / Payment'), findsNothing);
        expect(find.widgetWithText(ElevatedButton, 'Alternative Service'), findsNothing);

        // 3. Tapping Home keeps user on the Dashboard
        await tester.tap(find.descendant(of: navFinder, matching: find.byIcon(Icons.home_rounded)));
        await tester.pumpAndSettle();
        expect(find.byType(ResidentDashboard), findsOneWidget);

        // 4. Tap My Services in bottom navigation bar -> opens ResidentServices
        await tester.tap(find.descendant(of: navFinder, matching: find.byIcon(Icons.miscellaneous_services_rounded)));
        await tester.pumpAndSettle();
        expect(find.byType(ResidentServices), findsOneWidget);

        // Pop back to Dashboard
        final NavigatorState navigator = tester.state(find.byType(Navigator));
        navigator.pop();
        await tester.pumpAndSettle();
        expect(find.byType(ResidentDashboard), findsOneWidget);

        // 5. Tap Map in bottom navigation bar -> opens ResidentLocation
        await tester.tap(find.descendant(of: navFinder, matching: find.byIcon(Icons.map_rounded)));
        await tester.pumpAndSettle();
        expect(find.byType(ResidentLocation), findsOneWidget);

        // Pop back to Dashboard
        final NavigatorState navigator2 = tester.state(find.byType(Navigator));
        navigator2.pop();
        await tester.pumpAndSettle();
        expect(find.byType(ResidentDashboard), findsOneWidget);

        // 6. Tap Alternative in bottom navigation bar -> opens AlternativeServiceScreen
        await tester.tap(find.descendant(of: navFinder, matching: find.byIcon(Icons.swap_horiz_rounded)));
        await tester.pumpAndSettle();
        expect(find.byType(AlternativeServiceScreen), findsOneWidget);

        // Pop back to Dashboard
        final NavigatorState navigator3 = tester.state(find.byType(Navigator));
        navigator3.pop();
        await tester.pumpAndSettle();
        expect(find.byType(ResidentDashboard), findsOneWidget);

        // 7. Tap My Calendar in bottom navigation bar -> opens ResidentCalendarPayment
        await tester.tap(find.descendant(of: navFinder, matching: find.byIcon(Icons.calendar_month_rounded)));
        await tester.pumpAndSettle();
        expect(find.byType(ResidentCalendarPayment), findsOneWidget);
      },
    );
  });

  group('Provider Navigation & Dashboard Duplication Cleanup Tests', () {
    testWidgets(
      'New provider without saved location does NOT see navigation bar and must select location first',
      (tester) async {
        currentUser = UserModel(
          userId: 201,
          userName: 'Provider Without Location',
          userEmail: 'provider201@test.com',
          userPassword: '',
          role: 'PROVIDER',
          serviceName: 'Milkman',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderDashboard(
              providerName: 'Provider Without Location',
              serviceType: 'Milkman',
              apiGet: (endpoint, {queryParameters}) async {
                if (endpoint.contains('/location/')) {
                  return {'success': true, 'location': null};
                }
                return {'success': true, 'visits': []};
              },
              visitsApiGet: (endpoint, {queryParameters}) async {
                return {'success': true, 'visits': []};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Location prompt must be visible
        expect(find.text('Add Your Location First'), findsOneWidget);
        expect(find.text('Select My Location'), findsOneWidget);

        // Navigation bar must NOT be available
        expect(find.byType(BottomNavigationBar), findsNothing);
      },
    );

    testWidgets(
      'Provider with saved location sees Home in navigation, duplicate shortcuts removed from body, and navigation opens screens',
      (tester) async {
        currentUser = UserModel(
          userId: 202,
          userName: 'Provider With Location',
          userEmail: 'provider202@test.com',
          userPassword: '',
          role: 'PROVIDER',
          serviceName: 'Milkman',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderDashboard(
              providerName: 'Provider With Location',
              serviceType: 'Milkman',
              apiGet: (endpoint, {queryParameters}) async {
                if (endpoint.contains('/location/')) {
                  return {
                    'success': true,
                    'location': {
                      'address_id': 202,
                      'latitude': 33.6,
                      'longitude': 73.0,
                      'area': 'G-9',
                      'city': 'Islamabad',
                    },
                  };
                }
                return {'success': true, 'visits': []};
              },
              visitsApiGet: (endpoint, {queryParameters}) async {
                return {'success': true, 'visits': []};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Location prompt not shown, current saved location shown
        expect(find.text('Add Your Location First'), findsNothing);
        expect(find.text('Current Saved Location'), findsOneWidget);

        // 1. Navigation bar has "Home" instead of "Dashboard"
        final navFinder = find.byType(BottomNavigationBar);
        expect(navFinder, findsOneWidget);
        expect(find.descendant(of: navFinder, matching: find.text('Home')), findsOneWidget);
        expect(find.descendant(of: navFinder, matching: find.text('Dashboard')), findsNothing);
        expect(find.descendant(of: navFinder, matching: find.text('Visits')), findsOneWidget);
        expect(find.descendant(of: navFinder, matching: find.text('My Service')), findsOneWidget);
        expect(find.descendant(of: navFinder, matching: find.text('Calendar')), findsOneWidget);
        expect(find.descendant(of: navFinder, matching: find.text('Location')), findsOneWidget);

        // 2. Duplicate shortcut cards (My Service & Payment & Calendar) are NOT visible on Dashboard body
        expect(find.widgetWithText(Card, 'My Service'), findsNothing);
        expect(find.widgetWithText(Card, 'Payment & Calendar'), findsNothing);

        // Non-duplicate quick options (My Shifts, My Customers) remain on Dashboard body
        expect(find.text('My Shifts'), findsOneWidget);
        expect(find.text('My Customers'), findsOneWidget);

        // 3. Tapping Home keeps user on the Dashboard
        await tester.tap(find.descendant(of: navFinder, matching: find.byIcon(Icons.home_rounded)));
        await tester.pumpAndSettle();
        expect(find.byType(ProviderDashboard), findsOneWidget);

        // 4. Tap Visits in bottom navigation bar -> opens ProviderVisits
        await tester.tap(find.descendant(of: navFinder, matching: find.byIcon(Icons.calendar_today_rounded)));
        await tester.pumpAndSettle();
        expect(find.byType(ProviderVisits), findsOneWidget);

        // Pop back to Dashboard
        final NavigatorState navigator = tester.state(find.byType(Navigator));
        navigator.pop();
        await tester.pumpAndSettle();
        expect(find.byType(ProviderDashboard), findsOneWidget);

        // 5. Tap My Service in bottom navigation bar -> opens ProviderServices
        await tester.tap(find.descendant(of: navFinder, matching: find.byIcon(Icons.miscellaneous_services_rounded)));
        await tester.pumpAndSettle();
        expect(find.byType(ProviderServices), findsOneWidget);

        // Pop back to Dashboard
        final NavigatorState navigator2 = tester.state(find.byType(Navigator));
        navigator2.pop();
        await tester.pumpAndSettle();
        expect(find.byType(ProviderDashboard), findsOneWidget);

        // 6. Tap Location in bottom navigation bar -> opens ProviderLocation
        await tester.tap(find.descendant(of: navFinder, matching: find.byIcon(Icons.location_on_rounded)));
        await tester.pumpAndSettle();
        expect(find.byType(ProviderLocation), findsOneWidget);

        // Pop back to Dashboard
        final NavigatorState navigator3 = tester.state(find.byType(Navigator));
        navigator3.pop();
        await tester.pumpAndSettle();
        expect(find.byType(ProviderDashboard), findsOneWidget);

        // 7. Tap Calendar in bottom navigation bar -> opens ProviderPayment
        await tester.tap(find.descendant(of: navFinder, matching: find.byIcon(Icons.calendar_month_rounded)));
        await tester.pumpAndSettle();
        expect(find.byType(ProviderPayment), findsOneWidget);
      },
    );
  });
}
