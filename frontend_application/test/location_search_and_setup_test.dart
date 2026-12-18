import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/common/location_picker_view.dart';
import 'package:frontend_application/screens/provider/provider_dashboard.dart';
import 'package:frontend_application/screens/resident/resident_dashboard.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  tearDown(() {
    currentUser = null;
  });

  group('First-Login Location Setup & Dashboard Display Tests', () {
    testWidgets(
      'New resident without saved location sees Add Your Location First banner and Select My Location',
      (tester) async {
        currentUser = UserModel(
          userId: 501,
          userName: 'Ayesha',
          userEmail: 'ayesha@example.test',
          userPassword: '',
          role: 'RESIDENT',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentDashboard(
              apiGet: (endpoint, {queryParameters}) async {
                expect(endpoint, '/api/resident/location/501');
                return {'success': true, 'location': null};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Add Your Location First'), findsOneWidget);
        expect(find.text('Select My Location'), findsOneWidget);
        expect(find.text('Welcome, Ayesha!'), findsOneWidget);
      },
    );

    testWidgets(
      'Resident with saved location sees Current Saved Location and Change My Location',
      (tester) async {
        currentUser = UserModel(
          userId: 502,
          userName: 'Fatima',
          userEmail: 'fatima@example.test',
          userPassword: '',
          role: 'RESIDENT',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ResidentDashboard(
              apiGet: (endpoint, {queryParameters}) async {
                expect(endpoint, '/api/resident/location/502');
                return {
                  'success': true,
                  'location': {
                    'address_id': 10,
                    'latitude': 33.6407174,
                    'longitude': 73.0569783,
                    'area': 'Satellite Town',
                    'city': 'Rawalpindi',
                    'province': 'Punjab',
                    'country': 'Pakistan',
                    'title': 'Holy Family Area',
                  },
                };
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Current Saved Location'), findsOneWidget);
        expect(find.text('Satellite Town, Rawalpindi'), findsOneWidget);
        expect(find.text('Change My Location'), findsOneWidget);
        expect(find.text('Add Your Location First'), findsNothing);
      },
    );

    testWidgets(
      'New provider without saved location sees Add Your Location First banner and Select My Location',
      (tester) async {
        currentUser = UserModel(
          userId: 601,
          userName: 'Usman',
          userEmail: 'usman@example.test',
          userPassword: '',
          role: 'PROVIDER',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderDashboard(
              providerName: 'Usman',
              serviceType: 'Milkman',
              apiGet: (endpoint, {queryParameters}) async {
                if (endpoint.contains('/location/')) {
                  expect(endpoint, '/api/provider/location/601');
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

        expect(find.text('Add Your Location First'), findsOneWidget);
        expect(find.text('Select My Location'), findsOneWidget);
      },
    );

    testWidgets(
      'Provider with saved location sees Current Saved Location and Change My Location',
      (tester) async {
        currentUser = UserModel(
          userId: 602,
          userName: 'Tariq',
          userEmail: 'tariq@example.test',
          userPassword: '',
          role: 'PROVIDER',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderDashboard(
              providerName: 'Tariq',
              serviceType: 'Milkman',
              apiGet: (endpoint, {queryParameters}) async {
                if (endpoint.contains('/location/')) {
                  expect(endpoint, '/api/provider/location/602');
                  return {
                    'success': true,
                    'location': {
                      'address_id': 20,
                      'latitude': 33.5970,
                      'longitude': 73.0550,
                      'area': 'Saddar Bazaar',
                      'city': 'Rawalpindi',
                      'province': 'Punjab',
                      'country': 'Pakistan',
                      'title': 'Saddar Shop',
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

        expect(find.text('Current Saved Location'), findsOneWidget);
        expect(find.text('Saddar Bazaar, Rawalpindi'), findsOneWidget);
        expect(find.text('Change My Location'), findsOneWidget);
        expect(find.text('Add Your Location First'), findsNothing);
      },
    );
  });

  group('Location Search, Suggestions & Map Marker Tests', () {
    testWidgets(
      'Searches real places, renders suggestions, selects item and saves location',
      (tester) async {
        currentUser = UserModel(
          userId: 701,
          userName: 'Test User',
          userEmail: 'test@example.test',
          userPassword: '',
          role: 'RESIDENT',
        );

        final searchQueries = <String>[];
        Map<String, dynamic>? savedPayload;

        await tester.pumpWidget(
          MaterialApp(
            home: LocationPickerView(
              title: 'My Location',
              role: 'RESIDENT',
              locationApiEndpoint: '/api/resident/location/701',
              apiGet: (endpoint, {queryParameters}) async {
                return {'success': true, 'location': null};
              },
              apiPut: (endpoint, {body}) async {
                savedPayload = body;
                return {
                  'success': true,
                  'message': 'Location saved successfully.',
                };
              },
              searchPlaces: (query) async {
                searchQueries.add(query);
                return [
                  {
                    'place_id': '101',
                    'name': 'Holy Family Hospital',
                    'display_name':
                        'Holy Family Hospital, Satellite Town, Rawalpindi, Pakistan',
                    'latitude': 33.6407174,
                    'longitude': 73.0569783,
                    'address': {
                      'area': 'Satellite Town',
                      'city': 'Rawalpindi',
                      'province': 'Punjab',
                      'country': 'Pakistan',
                    },
                  },
                ];
              },
              reverseGeocode: (lat, lon) async => null,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Enter place search query
        final searchField = find.byType(TextField);
        expect(searchField, findsOneWidget);
        await tester.enterText(searchField, 'Holy Family');
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();

        // 2. Verify search was called
        expect(searchQueries, contains('Holy Family'));

        // 3. Verify search suggestion is displayed
        expect(find.text('Holy Family Hospital'), findsWidgets);
        expect(
          find.text(
            'Holy Family Hospital, Satellite Town, Rawalpindi, Pakistan',
          ),
          findsOneWidget,
        );

        // 4. Tap the suggestion to select place and move marker
        await tester.tap(
          find.text('Holy Family Hospital, Satellite Town, Rawalpindi, Pakistan'),
        );
        await tester.pumpAndSettle();

        // 5. Verify the selected place details are populated in card
        expect(find.text('Satellite Town, Rawalpindi, Punjab'), findsOneWidget);
        expect(
          find.text('Lat: 33.640717, Lon: 73.056978'),
          findsOneWidget,
        );

        // 6. Save location
        final saveButton = find.widgetWithText(ElevatedButton, 'Save Location');
        expect(saveButton, findsOneWidget);
        await tester.tap(saveButton);
        await tester.pumpAndSettle();

        // 7. Verify correct coordinates and address were sent
        expect(savedPayload, isNotNull);
        expect(savedPayload!['latitude'], 33.6407174);
        expect(savedPayload!['longitude'], 73.0569783);
        expect(savedPayload!['area'], 'Satellite Town');
        expect(savedPayload!['city'], 'Rawalpindi');
        expect(savedPayload!['province'], 'Punjab');
        expect(savedPayload!['country'], 'Pakistan');
      },
    );

    testWidgets(
      'Use Current Location button updates coordinates to center and displays confirmation',
      (tester) async {
        currentUser = UserModel(
          userId: 702,
          userName: 'GPS User',
          userEmail: 'gps@example.test',
          userPassword: '',
          role: 'PROVIDER',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: LocationPickerView(
              title: 'My Location',
              role: 'PROVIDER',
              locationApiEndpoint: '/api/provider/location/702',
              apiGet: (endpoint, {queryParameters}) async {
                return {'success': true, 'location': null};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final gpsChip = find.text('Use Current Location');
        expect(gpsChip, findsOneWidget);
        await tester.tap(gpsChip);
        await tester.pumpAndSettle();

        expect(find.text('Rawalpindi City Center'), findsWidgets);
        expect(find.text('Saddar / City Center, Rawalpindi, Punjab'), findsOneWidget);
      },
    );
  });
}
