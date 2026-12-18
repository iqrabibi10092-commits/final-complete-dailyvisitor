import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_dashboard.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  setUp(() {
    currentUser = UserModel(
      userId: 2025,
      userName: 'Munib',
      userEmail: 'munib@gmail.com',
      userPassword: '',
      role: 'PROVIDER',
      serviceName: 'Newspaper',
    );
  });

  tearDown(() {
    currentUser = null;
  });

  testWidgets("Provider dashboard displays today's prioritized visits", (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ProviderDashboard(
          providerName: 'Munib',
          serviceType: 'Newspaper',
          apiGet: (endpoint, {queryParameters}) async {
            return {'location': {'address_id': 2017}};
          },
          visitsApiGet: (endpoint, {queryParameters}) async {
            expect(endpoint, '/api/provider/visits/today');
            expect(queryParameters?['provider_id'], '2025');
            return {
              'success': true,
              'service_date': '2026-10-26',
              'visits_count': 2,
              'visits': [
                {
                  'visit_id': 2032,
                  'request_id': 2032,
                  'visitor_name': 'Ayesha Khan',
                  'client_name': 'Ayesha Khan',
                  'house_name': "Ayesha Khan's House (Satellite Town)",
                  'service': 'The Daily News',
                  'quantity': '5 Piece',
                  'service_date': '2026-10-26',
                  'time': '06:00',
                  'to_time': '10:00',
                  'status': 'In Progress',
                  'is_in_progress': true,
                  'distance_km': 2.3,
                  'distance_display': '2.3 km',
                  'priority_rank': 1,
                  'priority_reason': 'Visit currently in progress',
                },
                {
                  'visit_id': 2020,
                  'request_id': 2020,
                  'visitor_name': 'amin',
                  'client_name': 'amin',
                  'house_name': "amin's House",
                  'service': 'The Daily News',
                  'quantity': '2 Piece',
                  'service_date': '2026-10-26',
                  'time': '06:00',
                  'to_time': '10:00',
                  'status': 'Pending',
                  'is_due_now': true,
                  'distance_km': 11.7,
                  'distance_display': '11.7 km',
                  'priority_rank': 2,
                  'priority_reason': 'Active window: 06:00 - 10:00 (11.7 km away)',
                },
              ],
            };
          },
        ),
      ),
    );

    await tester.pumpAndSettle();

    // Verify header and date
    expect(find.text("Today's Schedule"), findsOneWidget);
    expect(find.text("2026-10-26"), findsWidgets);

    // Verify prioritized visits
    expect(find.text('#1 Next'), findsOneWidget);
    expect(find.text('Ayesha Khan'), findsOneWidget);
    expect(find.text('In Progress'), findsOneWidget);
    expect(find.text('2.3 km'), findsOneWidget);

    expect(find.text('#2'), findsOneWidget);
    expect(find.text('amin'), findsOneWidget);
    expect(find.text('Pending'), findsOneWidget);
    expect(find.text('11.7 km'), findsOneWidget);

    // Verify view all button
    expect(find.text('View All'), findsOneWidget);
  });

  testWidgets("Provider dashboard displays empty state when no visits scheduled", (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ProviderDashboard(
          providerName: 'Munib',
          serviceType: 'Newspaper',
          apiGet: (endpoint, {queryParameters}) async {
            return {'location': {'address_id': 2017}};
          },
          visitsApiGet: (endpoint, {queryParameters}) async {
            return {
              'success': true,
              'service_date': '2026-10-26',
              'visits_count': 0,
              'visits': [],
            };
          },
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('No visits scheduled for today'), findsOneWidget);
    expect(
      find.text('Accepted customer visits will appear here ranked by time and distance.'),
      findsOneWidget,
    );
  });

  testWidgets("Provider dashboard displays error state and retries successfully", (tester) async {
    int callCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ProviderDashboard(
          providerName: 'Munib',
          serviceType: 'Newspaper',
          apiGet: (endpoint, {queryParameters}) async {
            return {'location': null};
          },
          visitsApiGet: (endpoint, {queryParameters}) async {
            callCount++;
            if (callCount == 1) {
              throw Exception('Network timeout');
            }
            return {
              'success': true,
              'service_date': '2026-10-26',
              'visits_count': 0,
              'visits': [],
            };
          },
        ),
      ),
    );

    await tester.pumpAndSettle();

    // Verify error state
    expect(find.text('Network timeout'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    // Tap retry
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(callCount, 2);
    expect(find.text('No visits scheduled for today'), findsOneWidget);
  });

  testWidgets(
      'ProviderDashboard removes completed Alternate Provider delivery from active Today\'s Schedule',
      (WidgetTester tester) async {
    currentUser = UserModel(
      userId: 88,
      userName: 'AltProviderB',
      userEmail: 'altb@test.com',
      userPassword: 'password123',
      role: 'PROVIDER',
      serviceName: 'Milk',
      contactNo: '03000000000',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderDashboard(
          providerName: 'AltProviderB',
          serviceType: 'Milk',
          apiGet: (endpoint, {queryParameters}) async {
            return {'location': null};
          },
          visitsApiGet: (endpoint, {queryParameters}) async {
            return {
              'success': true,
              'service_date': '2026-12-13',
              'weekday': 'Sunday',
              'active_visits_count': 0,
              'visits': [
                {
                  'visit_id': 501,
                  'request_id': 501,
                  'resident_id': 12,
                  'client_name': 'Resident A',
                  'service': 'Fresh Milk',
                  'service_name': 'Milk',
                  'quantity': '2 Litre',
                  'service_date': '2026-12-13',
                  'date': '2026-12-13',
                  'time': '06:00',
                  'to_time': '10:00',
                  'shift': 'Morning',
                  'status': 'Completed',
                  'visit_status': 'Completed',
                  'is_completed': true,
                  'is_alternative_provider': true,
                },
              ],
            };
          },
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('No visits scheduled for today'), findsOneWidget);
    expect(find.text('Resident A'), findsNothing);
  });
}
