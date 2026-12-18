import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/common/add_new_friend_screen.dart';
import 'package:frontend_application/screens/common/alternative_service_screen.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  tearDown(() => currentUser = null);

  testWidgets('AddNewFriendScreen for Provider requests filtered nearby providers', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 2018,
      userName: 'wasi',
      userEmail: 'wasi@example.test',
      userPassword: '',
      role: 'PROVIDER',
    );

    String? queriedRole;
    String? queriedServiceName;
    String? queriedRadius;

    await tester.pumpWidget(
      MaterialApp(
        home: AddNewFriendScreen(
          role: 'PROVIDER',
          serviceName: 'Milkman',
          onRequestSentOrAccepted: () {},
          apiGet: (endpoint, {queryParameters, headers}) async {
            expect(endpoint, '/api/friends/nearby');
            queriedRole = queryParameters?['role'];
            queriedServiceName = queryParameters?['service_name'];
            queriedRadius = queryParameters?['radius'];
            return {
              'success': true,
              'users': [
                {
                  'user_id': 3026,
                  'user_name': 'Ajmal',
                  'role': 'PROVIDER',
                  'service_category': 'Milkman',
                  'distance_km': 0.4,
                  'area': 'Kamran Chowk',
                  'city': 'Rawalpindi',
                  'friend_status': 'None',
                },
              ],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(queriedRole, 'PROVIDER');
    expect(queriedServiceName, 'Milkman');
    expect(queriedRadius, '1');

    // Verify candidate rendered with matched category badge and distance
    expect(find.text('Ajmal'), findsOneWidget);
    expect(find.text('MILKMAN'), findsOneWidget);
    expect(find.text('0.4 km away'), findsOneWidget);
  });

  testWidgets('AlternativeServiceScreen for Resident queries resident neighbors', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 3034,
      userName: 'iqra',
      userEmail: 'iqra@example.test',
      userPassword: '',
      role: 'RESIDENT',
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: AlternativeServiceScreen(role: 'RESIDENT'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Alternative Service'), findsOneWidget);
    expect(find.text('My Friends'), findsOneWidget);
    expect(find.text('Add New Friend'), findsOneWidget);
  });
}

