import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/resident/resident_google_map_screen.dart';
import 'package:frontend_application/screens/provider/provider_google_map_screen.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  tearDown(() {
    currentUser = null;
  });

  group('Google Maps Integration — Resident Side Tests', () {
    testWidgets('Resident Map loads saved location and displays available providers', (tester) async {
      currentUser = UserModel(
        userId: 101,
        userName: 'Ayesha Resident',
        userEmail: 'ayesha@test.com',
        userPassword: '',
        role: 'RESIDENT',
      );

      final mockProviders = [
        {
          'provider_id': 1,
          'user_id': 201,
          'name': 'Ali Milk Delivery',
          'contact_number': '03001234567',
          'service_name': 'Fresh Buffalo Milk',
          'subservice': 'Daily Morning',
          'unit': '/Liter',
          'price': 220.0,
          'area': 'Satellite Town',
          'city': 'Rawalpindi',
          'latitude': 33.6420,
          'longitude': 73.0760,
        },
        {
          'provider_id': 2,
          'user_id': 202,
          'name': 'Bilal Garbage Service',
          'contact_number': '03129876543',
          'service_name': 'Garbage Collection',
          'subservice': 'Alternate Days',
          'unit': '/Month',
          'price': 1500.0,
          'area': 'Chaklala Scheme 3',
          'city': 'Rawalpindi',
          'latitude': 33.5850,
          'longitude': 73.0900,
        },
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentGoogleMapScreen(
            apiGet: (endpoint, {queryParameters, headers}) async {
              if (endpoint.contains('/api/resident/location/')) {
                return {
                  'success': true,
                  'location': {
                    'latitude': 33.5970,
                    'longitude': 73.0550,
                    'area': 'Saddar',
                    'city': 'Rawalpindi',
                  },
                };
              }
              if (endpoint.contains('/api/resident/providers/map')) {
                return {
                  'success': true,
                  'providers': mockProviders,
                };
              }
              return {'success': true};
            },
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Verify screen title and UI elements
      expect(find.text('Google Maps — Resident'), findsOneWidget);
      expect(find.text('Google Map (Resident)\nTarget: 33.5970, 73.0550'), findsOneWidget);
      expect(find.text('Providers visible: 2'), findsOneWidget);

      // Verify filter chips exist
      expect(find.text('All'), findsOneWidget);
      expect(find.text('Milkman'), findsOneWidget);
      expect(find.text('Garbage'), findsOneWidget);
      expect(find.text('Newspaper'), findsOneWidget);

      // Verify GPS FAB exists
      expect(find.byType(FloatingActionButton), findsOneWidget);
    });

    testWidgets('Resident Map filters by category correctly', (tester) async {
      currentUser = UserModel(
        userId: 101,
        userName: 'Ayesha Resident',
        userEmail: 'ayesha@test.com',
        userPassword: '',
        role: 'RESIDENT',
      );

      String? requestedCategory;

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentGoogleMapScreen(
            apiGet: (endpoint, {queryParameters, headers}) async {
              if (endpoint.contains('/api/resident/providers/map')) {
                requestedCategory = queryParameters?['service_category'];
                if (requestedCategory == 'Milkman') {
                  return {
                    'success': true,
                    'providers': [
                      {
                        'provider_id': 1,
                        'name': 'Ali Milk Delivery',
                        'service_name': 'Fresh Buffalo Milk',
                        'latitude': 33.6420,
                        'longitude': 73.0760,
                      }
                    ],
                  };
                }
                return {
                  'success': true,
                  'providers': [],
                };
              }
              return {
                'success': true,
                'location': {'latitude': 33.5970, 'longitude': 73.0550},
              };
            },
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Tap Milkman filter chip
      await tester.tap(find.text('Milkman'));
      await tester.pumpAndSettle();

      expect(requestedCategory, 'Milkman');
      expect(find.text('Providers visible: 1'), findsOneWidget);
    });

    testWidgets('Resident tapping map updates coordinates and auto-saves', (tester) async {
      currentUser = UserModel(
        userId: 101,
        userName: 'Ayesha Resident',
        userEmail: 'ayesha@test.com',
        userPassword: '',
        role: 'RESIDENT',
      );

      Map<String, dynamic>? savedPayload;

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentGoogleMapScreen(
            apiGet: (endpoint, {queryParameters, headers}) async {
              return {
                'success': true,
                'location': {'latitude': 33.5970, 'longitude': 73.0550},
                'providers': [],
              };
            },
            apiPut: (endpoint, {body, headers}) async {
              if (endpoint.contains('/api/resident/location/101')) {
                savedPayload = body;
                return {'success': true, 'message': 'Location updated'};
              }
              return {'success': true};
            },
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Trigger map tap via State
      final state = tester.state<ResidentGoogleMapScreenState>(find.byType(ResidentGoogleMapScreen));
      state.handleMapTap(const LatLng(33.6100, 73.0700));

      await tester.pumpAndSettle();

      expect(savedPayload, isNotNull);
      expect(savedPayload!['latitude'], 33.6100);
      expect(savedPayload!['longitude'], 73.0700);
      expect(find.text('Location updated successfully!'), findsOneWidget);
    });
  });

  group('Google Maps Integration — Provider Side Tests', () {
    testWidgets('Provider Map loads latest saved location and active customers', (tester) async {
      currentUser = UserModel(
        userId: 201,
        userName: 'Ali Provider',
        userEmail: 'ali@test.com',
        userPassword: '',
        role: 'PROVIDER',
      );

      final mockCustomers = [
        {
          'resident_id': 301,
          'resident_name': 'Zainab Customer',
          'resident_contact': '03335551234',
          'address': {
            'house_name': 'House 12',
            'area': 'Satellite Town',
            'city': 'Rawalpindi',
            'formatted_address': 'House 12, Satellite Town, Rawalpindi',
            'latitude': 33.6450,
            'longitude': 73.0800,
          },
          'services': [
            {
              'request_id': 501,
              'service_name': 'Fresh Buffalo Milk',
              'display_service': 'Fresh Buffalo Milk',
              'parent_service': 'Milk',
              'subservice_unit': 'Liter',
              'status': 'Active',
              'shift': 'Morning',
            }
          ],
        },
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderGoogleMapScreen(
            apiGet: (endpoint, {queryParameters, headers}) async {
              if (endpoint.contains('/api/provider/location-history')) {
                return {
                  'success': true,
                  'history': [
                    {
                      'history_id': 10,
                      'latitude': 33.6000,
                      'longitude': 73.0600,
                      'recorded_at': '2026-11-27T10:00:00Z',
                    }
                  ],
                };
              }
              if (endpoint.contains('/api/provider/customers/201')) {
                return {
                  'success': true,
                  'customers': mockCustomers,
                };
              }
              return {'success': true};
            },
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Verify screen title and provider elements
      expect(find.text('Google Maps — Provider'), findsOneWidget);
      expect(find.text('1 Active Customer'), findsOneWidget);
      expect(find.text('Active customers visible: 1'), findsOneWidget);
      expect(find.text('Google Map (Provider)\nTarget: 33.6000, 73.0600'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsOneWidget);
    });

    testWidgets('Provider tapping map updates location and saves to location-history', (tester) async {
      currentUser = UserModel(
        userId: 201,
        userName: 'Ali Provider',
        userEmail: 'ali@test.com',
        userPassword: '',
        role: 'PROVIDER',
      );

      Map<String, dynamic>? savedHistoryPayload;

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderGoogleMapScreen(
            apiGet: (endpoint, {queryParameters, headers}) async {
              return {
                'success': true,
                'history': [],
                'customers': [],
              };
            },
            apiPost: (endpoint, {body, headers}) async {
              if (endpoint.contains('/api/provider/location-history')) {
                savedHistoryPayload = body;
                return {'success': true, 'message': 'Location history recorded'};
              }
              return {'success': true};
            },
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Tap on map to set provider position
      final state = tester.state<ProviderGoogleMapScreenState>(find.byType(ProviderGoogleMapScreen));
      state.handleMapTap(const LatLng(33.6200, 73.0750));

      await tester.pumpAndSettle();

      expect(savedHistoryPayload, isNotNull);
      expect(savedHistoryPayload!['provider_user_id'], 201);
      expect(savedHistoryPayload!['latitude'], 33.6200);
      expect(savedHistoryPayload!['longitude'], 73.0750);
      expect(find.text('Location saved successfully'), findsOneWidget);
    });
  });
}
