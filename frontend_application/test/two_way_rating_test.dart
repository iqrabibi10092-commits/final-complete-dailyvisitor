import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/provider_visit_model.dart';
import 'package:frontend_application/models/resident_service_model.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/common/profile_screen.dart';
import 'package:frontend_application/screens/provider/provider_notifications.dart';
import 'package:frontend_application/screens/provider/provider_visit_card.dart';
import 'package:frontend_application/screens/provider/provider_visit_details.dart';
import 'package:frontend_application/screens/resident/resident_search_providers.dart';
import 'package:frontend_application/services/global.dart';
import 'package:frontend_application/widgets/rating_dialog.dart';
import 'package:frontend_application/widgets/user_reputation_sheet.dart';

void main() {
  testWidgets('RatingDialog submits 1-5 stars with optional comment and supports editing', (
    tester,
  ) async {
    Map<String, dynamic>? postedBody;
    Map<String, dynamic>? putBody;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                ElevatedButton(
                  onPressed: () => showRatingDialog(
                    context,
                    attendanceId: 101,
                    targetName: 'Ali Milkman',
                    targetRoleLabel: 'Provider',
                    apiPost: (endpoint, {body, headers}) async {
                      postedBody = body;
                      return {
                        'success': true,
                        'rating': {
                          'rating_id': 9,
                          'attendance_id': 101,
                          'stars': body?['stars'],
                          'comment': body?['comment'],
                        },
                      };
                    },
                  ),
                  child: const Text('Open New'),
                ),
                ElevatedButton(
                  onPressed: () => showRatingDialog(
                    context,
                    attendanceId: 101,
                    targetName: 'Ali Milkman',
                    targetRoleLabel: 'Provider',
                    existingRating: const {
                      'rating_id': 9,
                      'stars': 4,
                      'comment': 'Good',
                    },
                    apiPut: (endpoint, {body, headers}) async {
                      putBody = body;
                      return {
                        'success': true,
                        'rating': {
                          'rating_id': 9,
                          'attendance_id': 101,
                          'stars': body?['stars'],
                          'comment': body?['comment'],
                        },
                      };
                    },
                  ),
                  child: const Text('Open Edit'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // 1. New rating without comment
    await tester.tap(find.text('Open New'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('rating_star_5')));
    await tester.tap(find.byKey(const Key('submit_rating_button')));
    await tester.pumpAndSettle();

    expect(postedBody?['attendance_id'], 101);
    expect(postedBody?['stars'], 5);
    expect(postedBody?['comment'], isNull);

    // 2. Edit existing rating
    await tester.tap(find.text('Open Edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('rating_star_3')));
    await tester.enterText(
      find.byKey(const Key('rating_comment_field')),
      'Slightly late today',
    );
    await tester.tap(find.byKey(const Key('submit_rating_button')));
    await tester.pumpAndSettle();

    expect(putBody?['stars'], 3);
    expect(putBody?['comment'], 'Slightly late today');
  });

  testWidgets('UserReputationSheet separates Star Reviews and Discontinuation Feedback', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UserReputationSheet(
            userId: 55,
            userName: 'Bilal Provider',
            roleLabel: 'Provider',
            apiGet: (endpoint, {queryParameters, headers}) async => {
              'success': true,
              'reputation': {
                'average_rating': 4.5,
                'total_ratings': 2,
                'distribution': {'5': 1, '4': 1, '3': 0, '2': 0, '1': 0},
              },
              'reviews': [
                {
                  'rating_id': 1,
                  'rater_name': 'Ayesha',
                  'service_name': 'Milk',
                  'delivery_date': '2026-12-01',
                  'stars': 5,
                  'comment': 'Always on time',
                },
              ],
              'discontinuation_feedback': [
                {
                  'termination_id': 10,
                  'initiator_name': 'Sara',
                  'initiator_role': 'RESIDENT',
                  'service_name': 'Milk',
                  'reason': 'Shifted house',
                  'comment': 'No complaints',
                },
              ],
            },
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('4.5'), findsOneWidget);
    expect(find.text('2 ratings'), findsOneWidget);
    expect(find.text('Always on time'), findsOneWidget);
    expect(find.text('Subscription Discontinuation Feedback'), findsOneWidget);
    expect(find.text('Reason: Shifted house'), findsOneWidget);
    expect(find.text('Comment: No complaints'), findsOneWidget);
  });

  testWidgets('ResidentSearchProviders displays real average rating and count', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 10,
      userName: 'Resident Test',
      userEmail: 'res@test.com',
      userPassword: '123456',
      gender: 'Female',
      contactNo: '03000000010',
      role: 'RESIDENT',
    );
    addTearDown(() => currentUser = null);

    await tester.pumpWidget(
      MaterialApp(
        home: ResidentSearchProviders(
          service: ResidentServiceModel(
            subserviceId: 1,
            serviceName: 'Milkman',
            providerName: '',
            subService: 'Buffalo Milk',
            serviceType: 'Regular',
            repeatType: 'Weekly',
            schedule: const [],
            days: const [],
            extraServices: const [],
            price: '220',
            status: 'Pending',
          ),
          apiPost: (endpoint, {body}) async => {
            'success': true,
            'providers': [
              {
                'provider_id': 7,
                'user_id': 77,
                'provider_name': 'Umar Dairy',
                'service_name': 'Milkman',
                'subservice_name': 'Buffalo Milk',
                'distance_km': 1.2,
                'unit_price': 220,
                'average_rating': 4.8,
                'total_ratings': 6,
                'schedule': [],
              },
            ],
          },
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('Umar Dairy'), findsOneWidget);
    expect(find.text('4.8 (6)'), findsOneWidget);
  });

  testWidgets('ProviderNotifications displays Resident reputation on RequestPending card', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 20,
      userName: 'Provider Test',
      userEmail: 'prov@test.com',
      userPassword: '123456',
      gender: 'Male',
      contactNo: '03000000020',
      role: 'PROVIDER',
      serviceName: 'Milkman',
    );
    addTearDown(() => currentUser = null);

    await tester.pumpWidget(
      MaterialApp(
        home: ProviderNotifications(
          apiGet: (endpoint, {queryParameters, headers}) async => {
            'success': true,
            'notifications': [
              {
                'notification_id': 500,
                'type': 'request',
                'raw_type': 'RequestPending',
                'title': 'New service request',
                'message': 'Resident requested Buffalo Milk.',
                'is_read': false,
                'request_id': 90,
                'request_status': 'Pending',
                'sender_user_id': 10,
                'sender_name': 'Ayesha',
                'sender_average_rating': 4.2,
                'sender_total_ratings': 5,
              },
            ],
          },
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('Resident Rating: 4.2 (5)'), findsOneWidget);
    expect(find.text('View Reputation'), findsOneWidget);
  });

  testWidgets('ProviderVisitCard and ProviderVisitDetails show Rate Resident / Edit Rating for Confirmed deliveries only', (
    tester,
  ) async {
    const confirmedVisit = ProviderVisitModel(
      requestId: 4134,
      attendanceId: 42,
      residentId: 5189,
      clientName: 'R4',
      houseName: 'House 4',
      service: 'Milk',
      quantity: '2',
      date: '2026-12-14',
      time: '07:00',
      status: 'Completed',
      attendanceStatus: 'Confirmed',
    );
    const awaitingVisit = ProviderVisitModel(
      requestId: 4135,
      attendanceId: 43,
      residentId: 5189,
      clientName: 'R4',
      houseName: 'House 4',
      service: 'Milk',
      quantity: '2',
      date: '2026-12-15',
      time: '07:00',
      status: 'Completed',
      attendanceStatus: 'Awaiting Resident',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: const [
              ProviderVisitCard(visit: confirmedVisit),
              ProviderVisitCard(visit: awaitingVisit),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('visit_rate_resident_btn_42')), findsOneWidget);
    expect(find.byKey(const Key('visit_rate_resident_btn_43')), findsNothing);

    await tester.pumpWidget(
      const MaterialApp(
        home: ProviderVisitDetails(
          clientName: 'R4',
          time: '07:00',
          quantity: '2',
          distance: '1.0 km',
          service: 'Milk',
          status: 'Completed',
          attendanceId: 42,
          attendanceStatus: 'Confirmed',
          residentId: 5189,
          myRating: {'rating_id': 8, 'stars': 4, 'comment': 'Cooperative'},
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('visit_details_rate_resident_42')), findsOneWidget);
    expect(find.text('Edit Resident Rating (★ 4)'), findsOneWidget);
  });

  testWidgets('ProfileScreen displays My Reputation & Feedback summary', (
    tester,
  ) async {
    currentUser = UserModel(
      userId: 5181,
      userName: 'p1',
      userEmail: 'p1@test.com',
      userPassword: '123',
      gender: 'Male',
      contactNo: '03000000000',
      role: 'PROVIDER',
    );
    addTearDown(() => currentUser = null);

    await tester.pumpWidget(
      MaterialApp(
        home: ProfileScreen(
          apiGet: (endpoint) async {
            if (endpoint.contains('/api/ratings/user/')) {
              return {
                'success': true,
                'reputation': {'average_rating': 4.7, 'total_ratings': 3},
                'reviews': [
                  {'comment': 'Always fresh milk'},
                ],
                'discontinuation_feedback': [],
              };
            }
            return {'success': true};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('My Reputation & Feedback'), findsOneWidget);
    expect(find.text('★ 4.7 (3)'), findsOneWidget);
    expect(find.text('Latest review: "Always fresh milk"'), findsOneWidget);
  });
}
