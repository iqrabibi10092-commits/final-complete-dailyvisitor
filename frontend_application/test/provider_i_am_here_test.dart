import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_i_am_here.dart';
import 'package:frontend_application/services/global.dart';
import 'package:latlong2/latlong.dart';

void main() {
  tearDown(() {
    currentUser = null;
  });

  group('Provider I Am Here Screen Tests', () {
    testWidgets(
      'Simplified UI: History tables and manual save button are removed, map is main focus',
      (tester) async {
        currentUser = UserModel(
          userId: 501,
          userName: 'Asad Provider',
          userEmail: 'asad@test.com',
          userPassword: '',
          role: 'PROVIDER',
          serviceName: 'Milkman',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderIAmHereScreen(
              apiGet: (endpoint, {queryParameters, headers}) async {
                if (endpoint.contains('/location-history')) {
                  return {
                    'success': true,
                    'history': [
                      {
                        'id': 1,
                        'provider_user_id': 501,
                        'latitude': 33.5970,
                        'longitude': 73.0550,
                        'created_at': '2026-11-27T10:00:00Z',
                      }
                    ],
                  };
                }
                if (endpoint.contains('/customers/')) {
                  return {
                    'success': true,
                    'customers': [],
                  };
                }
                return {};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. History UI elements must NOT be present
        expect(find.byType(DataTable), findsNothing);
        expect(find.text('Location History'), findsNothing);
        expect(find.text('Date & Time'), findsNothing);
        expect(find.text('Save Location'), findsNothing);
        expect(find.text('Save Selected Location'), findsNothing);

        // 2. Map must be present as the main focus
        expect(find.byType(FlutterMap), findsOneWidget);
        expect(find.text('I Am Here'), findsOneWidget);

        // 3. Provider latest saved marker is displayed
        expect(find.text('You'), findsOneWidget);

        // 4. Empty-state for customers
        expect(find.text('No active customers with saved locations'), findsOneWidget);
      },
    );

    testWidgets(
      'Active customers appear as separate markers and tapping marker opens customer info card',
      (tester) async {
        currentUser = UserModel(
          userId: 502,
          userName: 'Kashif Provider',
          userEmail: 'kashif@test.com',
          userPassword: '',
          role: 'PROVIDER',
          serviceName: 'Garbage Collector',
        );

        final mockCustomers = [
          {
            'resident_id': 1001,
            'resident_name': 'Zainab Ahmed',
            'resident_contact': '03001234567',
            'address': {
              'address_id': 10,
              'house_name': 'House 12-B',
              'area': 'Satellite Town',
              'city': 'Rawalpindi',
              'latitude': 33.5975,
              'longitude': 73.0555,
              'formatted_address': 'House 12-B, Satellite Town, Rawalpindi',
            },
            'services': [
              {
                'request_id': 201,
                'service_name': 'Garbage Collector',
                'display_service': 'Garbage Collection',
                'status': 'Accepted',
                'subservice_unit': 'Monthly',
              }
            ],
          },
          {
            'resident_id': 1002,
            'resident_name': 'Farhan Tariq',
            'resident_contact': '03129876543',
            'address': {
              'address_id': 11,
              'house_name': 'Flat 4',
              'area': 'Westridge',
              'city': 'Rawalpindi',
              'latitude': 33.5965,
              'longitude': 73.0545,
              'formatted_address': 'Flat 4, Westridge, Rawalpindi',
            },
            'services': [
              {
                'request_id': 202,
                'service_name': 'Garbage Collector',
                'display_service': 'Special Disposal',
                'status': 'Accepted',
                'subservice_unit': 'Per Visit',
              }
            ],
          },
          {
            // Customer without coordinates should NOT appear on map
            'resident_id': 1003,
            'resident_name': 'Customer Without Location',
            'address': {
              'latitude': null,
              'longitude': null,
              'formatted_address': 'No address saved',
            },
            'services': [],
          }
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderIAmHereScreen(
              apiGet: (endpoint, {queryParameters, headers}) async {
                if (endpoint.contains('/location-history')) {
                  return {
                    'success': true,
                    'history': [
                      {
                        'id': 2,
                        'provider_user_id': 502,
                        'latitude': 33.5970,
                        'longitude': 73.0550,
                        'created_at': '2026-11-27T11:00:00Z',
                      }
                    ],
                  };
                }
                if (endpoint.contains('/customers/502')) {
                  return {
                    'success': true,
                    'customers': mockCustomers,
                  };
                }
                return {};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Check customer summary badge
        expect(find.text('2 Active Customers'), findsOneWidget);

        // 2. Both valid customers appear as markers (showing their first names)
        expect(find.text('Zainab'), findsOneWidget);
        expect(find.text('Farhan'), findsOneWidget);
        expect(find.text('Customer Without Location'), findsNothing);

        // 3. Provider marker "You" appears
        expect(find.text('You'), findsOneWidget);

        // 4. Tap on Zainab's marker
        await tester.tap(find.text('Zainab'));
        await tester.pumpAndSettle();

        // 5. Customer info card appears with details
        expect(find.text('Zainab Ahmed'), findsOneWidget);
        expect(find.text('Garbage Collection'), findsOneWidget);
        expect(find.text('House 12-B, Satellite Town, Rawalpindi'), findsOneWidget);

        // 6. Close the customer info card
        await tester.tap(find.byIcon(Icons.close));
        await tester.pumpAndSettle();

        // Card dismissed
        expect(find.text('Zainab Ahmed'), findsNothing);
      },
    );

    testWidgets(
      'Tapping on map automatically saves location to database and shows success message',
      (tester) async {
        currentUser = UserModel(
          userId: 503,
          userName: 'Bilal Provider',
          userEmail: 'bilal@test.com',
          userPassword: '',
          role: 'PROVIDER',
          serviceName: 'Milkman',
        );

        Map<String, dynamic>? savedPayload;

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderIAmHereScreen(
              apiGet: (endpoint, {queryParameters, headers}) async {
                if (endpoint.contains('/location-history')) {
                  return {'success': true, 'history': []};
                }
                if (endpoint.contains('/customers/')) {
                  return {'success': true, 'customers': []};
                }
                return {};
              },
              apiPost: (endpoint, {body, headers}) async {
                expect(endpoint, '/api/provider/location-history');
                savedPayload = body;
                return {
                  'success': true,
                  'message': 'Location saved successfully.',
                  'record': {
                    'id': 105,
                    'provider_user_id': 503,
                    'latitude': body?['latitude'] ?? 33.6200,
                    'longitude': body?['longitude'] ?? 73.0400,
                    'created_at': '2026-11-27T12:00:00Z',
                  },
                };
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initially no location set
        expect(find.text('Location Not Set'), findsOneWidget);
        expect(find.text('You'), findsNothing);

        // Trigger map tap to select a new location near center
        final state = tester.state<ProviderIAmHereScreenState>(find.byType(ProviderIAmHereScreen));
        state.handleMapTap(const LatLng(33.5972, 73.0552));
        await tester.pumpAndSettle();

        // Verify API was called automatically without needing a save button
        expect(savedPayload, isNotNull);
        expect(savedPayload!['provider_user_id'], 503);
        expect(savedPayload!['latitude'], isA<double>());
        expect(savedPayload!['longitude'], isA<double>());

        // Verify success message and Provider marker "You" appears
        expect(find.text('Location saved successfully.'), findsOneWidget);
        expect(find.text('You'), findsOneWidget);
        expect(find.text('Location Saved'), findsOneWidget);
      },
    );
  });
}
