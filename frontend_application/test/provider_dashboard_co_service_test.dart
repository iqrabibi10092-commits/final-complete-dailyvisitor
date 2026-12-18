import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_dashboard.dart';
import 'package:frontend_application/screens/provider/provider_visits.dart';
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

  testWidgets("Provider dashboard does not have Alternative Service or My Visits cards, but Today's Schedule has View All", (tester) async {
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

    // 1. "Alternative Service" card is removed from Dashboard
    expect(find.widgetWithText(Card, 'Alternative Service'), findsNothing);

    // 2. "My Visits" card is removed from Dashboard quick options
    expect(find.widgetWithText(Card, 'My Visits'), findsNothing);

    // 3. Quick options remaining on Dashboard body are My Shifts (My Service & Payment/Calendar accessible via navigation)
    expect(find.text('My Shifts'), findsOneWidget);

    // 4. "Today's Schedule" card with "View All" is present
    expect(find.text("Today's Schedule"), findsOneWidget);
    expect(find.text("View All"), findsOneWidget);
  });

  testWidgets("ProviderVisits renders 'Co-Service Provider' button at the top", (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ProviderVisits(
          serviceType: 'Newspaper',
          apiGet: (endpoint, {queryParameters}) async {
            return {
              'success': true,
              'visits': [],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Verify "Co-Service Provider" button is shown at the top
    expect(find.text('Co-Service Provider'), findsOneWidget);
    // Verify old "Alternative Service" top button text is not shown
    expect(find.text('Alternative Service'), findsNothing);
  });
}

