import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/resident/resident_service_details.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  setUp(() {
    currentUser = UserModel(
      userId: 3033,
      userName: 'andleeb',
      userEmail: 'andleeb@gmail.com',
      userPassword: '',
      role: 'RESIDENT',
    );
  });

  tearDown(() {
    currentUser = null;
  });

  final sampleServiceDataWithExtras = {
    'request_id': 4042,
    'resident_id': 3033,
    'provider_id': 2054,
    'provider_name': 'kashif',
    'provider_contact': '03001234567',
    'service_name': 'Newspaper',
    'subservice_name': 'Magsine',
    'unit': 'unit',
    'price_unit': 'unit',
    'service_price': 150,
    'status': 'Accepted',
    'repeat_type': 'One-Time',
    'service_type': 'One-Time',
    'schedule': [
      {
        'day_title': 'Wednesday',
        'shifts': [
          {'title': 'Morning', 'from_time': '05:00', 'to_time': '10:00'}
        ],
        'quantity': '2'
      }
    ],
    'extra_requests': [
      {
        'request_id': 4044,
        'parent_request_id': 4042,
        'status': 'Pending',
        'extra_details': 'Special weekend edition delivery',
        'selected_dates': [
          {'date': '2026-11-18', 'quantity': 1},
          {'date': '2026-11-19', 'quantity': 1},
          {'date': '2026-11-20', 'quantity': 1}
        ],
        'cancelled_dates': [],
        'visits': []
      }
    ]
  };

  testWidgets(
      'ResidentServiceDetails restores and displays saved Extra Service requests on screen load',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(
      MaterialApp(
        home: ResidentServiceDetails(
          serviceName: 'Newspaper',
          serviceData: sampleServiceDataWithExtras,
          apiGet: (endpoint, {headers, queryParameters}) async {
            return {
              'success': true,
              'services': [sampleServiceDataWithExtras]
            };
          },
        ),
      ),
    );

    await tester.pumpAndSettle();

    // 1. Verify parent service details
    expect(find.text('Magsine'), findsOneWidget);
    expect(find.text('Newspaper'), findsOneWidget);
    expect(find.text('kashif'), findsOneWidget);

    // 2. Verify that existing Extra Service is restored on load
    expect(find.text('1 Saved Request'), findsOneWidget);
    expect(find.text('Extra Request #4044'), findsOneWidget);
    expect(find.text('Pending'), findsWidgets);
    expect(find.text('Notes: Special weekend edition delivery'), findsOneWidget);
    expect(find.text('Requested Delivery Dates:'), findsOneWidget);
    expect(find.text('2026-11-18 (1 unit)'), findsOneWidget);
    expect(find.text('2026-11-19 (1 unit)'), findsOneWidget);
    expect(find.text('2026-11-20 (1 unit)'), findsOneWidget);

    // 3. Verify cancel icon exists on pending dates
    expect(find.byIcon(Icons.close_rounded), findsNWidgets(3));
  });

  testWidgets(
      'ResidentServiceDetails preserves saved Extra Service after screen reopening without creating duplicates',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    int apiCallCount = 0;

    // Simulate navigating to screen first time
    await tester.pumpWidget(
      MaterialApp(
        home: ResidentServiceDetails(
          serviceName: 'Newspaper',
          serviceData: sampleServiceDataWithExtras,
          apiGet: (endpoint, {headers, queryParameters}) async {
            apiCallCount++;
            return {
              'success': true,
              'services': [sampleServiceDataWithExtras]
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Extra Request #4044'), findsOneWidget);

    // Simulate navigating back (disposing) and reopening the screen with same saved data
    await tester.pumpWidget(
      MaterialApp(
        home: ResidentServiceDetails(
          serviceName: 'Newspaper',
          serviceData: sampleServiceDataWithExtras,
          apiGet: (endpoint, {headers, queryParameters}) async {
            apiCallCount++;
            return {
              'success': true,
              'services': [sampleServiceDataWithExtras]
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Verify still visible on reopening
    expect(find.text('Extra Request #4044'), findsOneWidget);
    expect(find.text('2026-11-18 (1 unit)'), findsOneWidget);
  });
}
