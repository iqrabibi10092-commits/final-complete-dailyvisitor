import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_dashboard.dart';
import 'package:frontend_application/screens/resident/resident_dashboard.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  tearDown(() => currentUser = null);

  testWidgets('resident sees location prompt and logged-in welcome name', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 42,
      userName: 'Iqra',
      userEmail: 'iqra@example.test',
      userPassword: '',
      role: 'RESIDENT',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: ResidentDashboard(
          apiGet: (endpoint, {queryParameters}) async {
            expect(endpoint, '/api/resident/location/42');
            return {'location': null};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Select My Location'), findsOneWidget);
    expect(find.text('Welcome, Iqra!'), findsOneWidget);
  });

  testWidgets('resident sees change location when an address exists', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 43,
      userName: 'Resident Name',
      userEmail: 'resident@example.test',
      userPassword: '',
      role: 'RESIDENT',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: ResidentDashboard(
          apiGet: (endpoint, {queryParameters}) async {
            expect(endpoint, '/api/resident/location/43');
            return {
              'location': {'address_id': 7},
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Change My Location'), findsOneWidget);
  });

  testWidgets('provider sees change location after a saved location is found', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 84,
      userName: 'Provider Name',
      userEmail: 'provider@example.test',
      userPassword: '',
      role: 'PROVIDER',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderDashboard(
          providerName: 'Provider Name',
          serviceType: 'Milkman',
          apiGet: (endpoint, {queryParameters}) async {
            expect(endpoint, '/api/provider/location/84');
            return {
              'location': {'address_id': 3},
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Change My Location'), findsOneWidget);
  });

  testWidgets('provider sees location prompt when no address exists', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 85,
      userName: 'Provider Name',
      userEmail: 'provider@example.test',
      userPassword: '',
      role: 'PROVIDER',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderDashboard(
          providerName: 'Provider Name',
          serviceType: 'Milkman',
          apiGet: (endpoint, {queryParameters}) async {
            expect(endpoint, '/api/provider/location/85');
            return {'location': null};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Select My Location'), findsOneWidget);
  });
}
