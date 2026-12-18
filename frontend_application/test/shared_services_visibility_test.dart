import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/common/alternative_service_screen.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  testWidgets('Resident AlternativeServiceScreen displays Previously Shared Services and Share New Service button', (tester) async {
    currentUser = UserModel(
      userId: 101,
      userName: 'Ali',
      userEmail: 'ali@test.com',
      userPassword: '',
      role: 'RESIDENT',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: AlternativeServiceScreen(
          role: 'RESIDENT',
          apiGet: (endpoint, {queryParameters, headers}) async {
            if (endpoint == '/api/friends/accepted') {
              return {
                'success': true,
                'friends': [
                  {
                    'user_id': 202,
                    'user_name': 'Provider B',
                    'role': 'PROVIDER',
                    'area': 'Saddar',
                    'city': 'Rawalpindi',
                  },
                ],
              };
            }
            if (endpoint == '/api/friends/shared-services') {
              return {
                'success': true,
                'shared_services': [
                  {
                    'arrangement_id': 1,
                    'request_id': 50,
                    'service_name': 'Milk Service',
                    'subservice_name': 'Fresh Milk',
                    'service_date': '2026-12-20',
                    'original_provider_name': 'Provider A',
                    'alternative_provider_name': 'Provider B',
                    'status': 'Delivered',
                  },
                  {
                    'arrangement_id': 2,
                    'request_id': 51,
                    'service_name': 'Newspaper',
                    'subservice_name': '',
                    'service_date': '2026-12-23',
                    'original_provider_name': 'Provider A',
                    'alternative_provider_name': 'Provider C',
                    'status': 'Delivery Pending',
                  },
                ],
              };
            }
            return {'success': true, 'pauses': []};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Previously Shared Services'), findsOneWidget);
    expect(find.byKey(const Key('share_new_service_btn')), findsOneWidget);
    expect(find.text('Share New Service'), findsOneWidget);
    expect(find.text('Milk Service – Fresh Milk'), findsOneWidget);
    expect(find.text('Original Provider: Provider A'), findsNWidgets(2));
    expect(find.text('Shared With: Provider B'), findsOneWidget);
    expect(find.text('Delivered'), findsOneWidget);
    expect(find.text('Newspaper'), findsOneWidget);
    expect(find.text('Shared With: Provider C'), findsOneWidget);
    expect(find.text('Delivery Pending'), findsOneWidget);
  });

  testWidgets('Provider Co-Service Provider screen displays Previously Shared Services with Resident and Alt Provider', (tester) async {
    currentUser = UserModel(
      userId: 201,
      userName: 'Provider A',
      userEmail: 'pa@test.com',
      userPassword: '',
      role: 'PROVIDER',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: AlternativeServiceScreen(
          role: 'PROVIDER',
          apiGet: (endpoint, {queryParameters, headers}) async {
            if (endpoint == '/api/friends/accepted') {
              return {
                'success': true,
                'friends': [
                  {
                    'user_id': 202,
                    'user_name': 'Provider B',
                    'role': 'PROVIDER',
                  },
                ],
              };
            }
            if (endpoint == '/api/friends/shared-services') {
              return {
                'success': true,
                'shared_services': [
                  {
                    'arrangement_id': 11,
                    'request_id': 60,
                    'service_name': 'Milk Service',
                    'subservice_name': '',
                    'service_date': '2026-12-20',
                    'resident_name': 'Ali',
                    'alternative_provider_name': 'Provider B',
                    'status': 'Delivery Pending',
                  },
                  {
                    'arrangement_id': 12,
                    'request_id': 61,
                    'service_name': 'Newspaper',
                    'subservice_name': '',
                    'service_date': '2026-12-16',
                    'resident_name': 'Ahmed',
                    'alternative_provider_name': 'Provider C',
                    'status': 'Cancelled',
                  },
                ],
              };
            }
            return {'success': true, 'pauses': []};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Co-Service Provider'), findsOneWidget);
    expect(find.text('Previously Shared Services'), findsOneWidget);
    expect(find.text('Resident: Ali'), findsOneWidget);
    expect(find.text('Shared With: Provider B'), findsOneWidget);
    expect(find.text('Delivery Pending'), findsOneWidget);
    expect(find.text('Resident: Ahmed'), findsOneWidget);
    expect(find.text('Shared With: Provider C'), findsOneWidget);
    expect(find.text('Cancelled'), findsOneWidget);
  });
}
