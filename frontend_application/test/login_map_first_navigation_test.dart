import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/common/location_picker_view.dart';
import 'package:frontend_application/screens/login_screen.dart';
import 'package:frontend_application/screens/provider/provider_dashboard.dart';
import 'package:frontend_application/screens/provider/provider_location.dart';
import 'package:frontend_application/screens/resident/resident_dashboard.dart';
import 'package:frontend_application/screens/resident/resident_location.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  tearDown(() {
    currentUser = null;
  });

  Future<void> submitLogin(
    WidgetTester tester, {
    required String email,
    required String password,
  }) async {
    await tester.enterText(find.byType(TextField).at(0), email);
    await tester.enterText(find.byType(TextField).at(1), password);
    final loginBtn = find.byType(ElevatedButton).first;
    await tester.ensureVisible(loginBtn);
    await tester.tap(loginBtn);
    await tester.pumpAndSettle();
  }

  group('First-Time Location Selection Only (Resident & Provider)', () {
    testWidgets(
      '1. New resident without saved location -> opens ResidentLocation map first -> saves location -> navigates to ResidentDashboard',
      (tester) async {
        Map<String, dynamic>? savedLocation;
        String? savedEndpoint;

        Future<dynamic> fakeApiGet(
          String endpoint, {
          Map<String, String>? queryParameters,
        }) async {
          if (endpoint == '/api/auth/login_user') {
            return {
              'has_saved_location': savedLocation != null,
              'user': {
                'user_id': 901,
                'user_name': 'New Resident',
                'user_email': 'newresident@test.com',
                'user_password': '',
                'role': 'RESIDENT',
                'has_saved_location': savedLocation != null,
              },
            };
          }
          if (endpoint == '/api/resident/location/901') {
            return {'success': true, 'location': savedLocation};
          }
          if (endpoint.contains('/unread-count')) {
            return {'unread_count': 0};
          }
          return {'success': true, 'services': []};
        }

        Future<dynamic> fakeApiPut(
          String endpoint, {
          Map<String, dynamic>? body,
        }) async {
          savedEndpoint = endpoint;
          savedLocation = {
            'address_id': 1,
            ...?body,
          };
          return {
            'success': true,
            'message': 'Location saved successfully.',
          };
        }

        await tester.pumpWidget(
          MaterialApp(
            home: LoginScreen(
              enableTracking: false,
              apiGet: fakeApiGet,
              apiPut: fakeApiPut,
              searchPlaces: (query) async => [
                {
                  'place_id': 'p1',
                  'name': 'F-7 Markaz',
                  'display_name': 'F-7 Markaz, Islamabad, Pakistan',
                  'latitude': 33.7215,
                  'longitude': 73.0561,
                  'address': {
                    'area': 'F-7 Markaz',
                    'city': 'Islamabad',
                    'province': 'Islamabad Capital Territory',
                    'country': 'Pakistan',
                  },
                },
              ],
              reverseGeocode: (lat, lon) async => null,
            ),
          ),
        );

        await submitLogin(
          tester,
          email: 'newresident@test.com',
          password: 'secret123',
        );

        // First login opens Map first
        expect(find.byType(LoginScreen), findsNothing);
        expect(find.byType(ResidentDashboard), findsNothing);
        expect(find.byType(ResidentLocation), findsOneWidget);
        expect(find.byType(LocationPickerView), findsOneWidget);

        // Cannot bypass Map via Back button
        final mapContext = tester.element(find.byType(LocationPickerView));
        expect(Navigator.of(mapContext).canPop(), isFalse);

        // Search and pick location
        await tester.enterText(find.byType(TextField), 'F-7 Markaz');
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        await tester.tap(find.text('F-7 Markaz, Islamabad, Pakistan'));
        await tester.pumpAndSettle();

        // Save -> navigates to ResidentDashboard
        await tester.tap(find.widgetWithText(ElevatedButton, 'Save Location'));
        await tester.pumpAndSettle();

        expect(savedEndpoint, '/api/resident/location/901');
        expect(currentUser?.hasSavedLocation, isTrue);
        expect(find.byType(LocationPickerView), findsNothing);
        expect(find.byType(ResidentDashboard), findsOneWidget);
        expect(find.text('Current Saved Location'), findsOneWidget);
        expect(find.text('F-7 Markaz, Islamabad'), findsOneWidget);

        final dashContext = tester.element(find.byType(ResidentDashboard));
        expect(Navigator.of(dashContext).canPop(), isFalse);
      },
    );

    testWidgets(
      '2. New provider without saved location -> opens ProviderLocation map first -> saves location -> navigates to ProviderDashboard',
      (tester) async {
        Map<String, dynamic>? savedLocation;
        String? savedEndpoint;

        await tester.pumpWidget(
          MaterialApp(
            home: LoginScreen(
              enableTracking: false,
              apiGet: (endpoint, {queryParameters}) async {
                if (endpoint == '/api/auth/login_user') {
                  return {
                    'has_saved_location': savedLocation != null,
                    'user': {
                      'user_id': 903,
                      'user_name': 'Milk Provider',
                      'user_email': 'provider@test.com',
                      'user_password': '',
                      'role': 'PROVIDER',
                      'service_name': 'Milk Delivery',
                      'has_saved_location': savedLocation != null,
                    },
                  };
                }
                if (endpoint == '/api/provider/location/903') {
                  return {'success': true, 'location': savedLocation};
                }
                if (endpoint.contains('/visits/today')) {
                  return {
                    'success': true,
                    'today_date': '2026-12-01',
                    'today_weekday': 'Tuesday',
                    'shifts': {'Morning': [], 'Afternoon': [], 'Evening': []},
                  };
                }
                if (endpoint.contains('/unread-count')) {
                  return {'unread_count': 0};
                }
                return {'success': true};
              },
              apiPut: (endpoint, {body}) async {
                savedEndpoint = endpoint;
                savedLocation = {
                  'address_id': 21,
                  ...?body,
                };
                return {'success': true, 'message': 'Provider location saved.'};
              },
              searchPlaces: (query) async => [
                {
                  'place_id': 'p2',
                  'name': 'Chaklala Scheme III',
                  'display_name': 'Chaklala Scheme III, Rawalpindi, Pakistan',
                  'latitude': 33.5880,
                  'longitude': 73.0810,
                  'address': {
                    'area': 'Chaklala Scheme III',
                    'city': 'Rawalpindi',
                    'province': 'Punjab',
                    'country': 'Pakistan',
                  },
                },
              ],
              reverseGeocode: (lat, lon) async => null,
            ),
          ),
        );

        await submitLogin(
          tester,
          email: 'provider@test.com',
          password: 'secret123',
        );

        expect(find.byType(LoginScreen), findsNothing);
        expect(find.byType(ProviderDashboard), findsNothing);
        expect(find.byType(ProviderLocation), findsOneWidget);
        expect(find.byType(LocationPickerView), findsOneWidget);

        final mapContext = tester.element(find.byType(LocationPickerView));
        expect(Navigator.of(mapContext).canPop(), isFalse);

        await tester.enterText(find.byType(TextField), 'Chaklala');
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Chaklala Scheme III, Rawalpindi, Pakistan'));
        await tester.pumpAndSettle();

        await tester.tap(find.widgetWithText(ElevatedButton, 'Save Location'));
        await tester.pumpAndSettle();

        expect(savedEndpoint, '/api/provider/location/903');
        expect(currentUser?.hasSavedLocation, isTrue);
        expect(find.byType(LocationPickerView), findsNothing);
        expect(find.byType(ProviderDashboard), findsOneWidget);
        expect(find.text('Current Saved Location'), findsOneWidget);
        expect(find.text('Chaklala Scheme III, Rawalpindi'), findsOneWidget);

        final dashContext = tester.element(find.byType(ProviderDashboard));
        expect(Navigator.of(dashContext).canPop(), isFalse);
      },
    );

    testWidgets(
      '3. Already registered resident with saved location -> skips Map and goes directly to ResidentDashboard',
      (tester) async {
        final existingLocation = {
          'address_id': 11,
          'latitude': 33.6407,
          'longitude': 73.0570,
          'area': 'Satellite Town',
          'city': 'Rawalpindi',
          'province': 'Punjab',
          'country': 'Pakistan',
          'title': 'Satellite Town',
        };

        await tester.pumpWidget(
          MaterialApp(
            home: LoginScreen(
              enableTracking: false,
              apiGet: (endpoint, {queryParameters}) async {
                if (endpoint == '/api/auth/login_user') {
                  return {
                    'has_saved_location': true,
                    'user': {
                      'user_id': 902,
                      'user_name': 'Existing Resident',
                      'user_email': 'existingres@test.com',
                      'user_password': '',
                      'role': 'RESIDENT',
                      'has_saved_location': true,
                    },
                  };
                }
                if (endpoint == '/api/resident/location/902') {
                  return {'success': true, 'location': existingLocation};
                }
                if (endpoint.contains('/unread-count')) {
                  return {'unread_count': 0};
                }
                return {'success': true, 'services': []};
              },
            ),
          ),
        );

        await submitLogin(
          tester,
          email: 'existingres@test.com',
          password: 'secret123',
        );

        expect(find.byType(LoginScreen), findsNothing);
        expect(find.byType(ResidentLocation), findsNothing);
        expect(find.byType(LocationPickerView), findsNothing);
        expect(find.byType(ResidentDashboard), findsOneWidget);
        expect(find.text('Current Saved Location'), findsOneWidget);
        expect(find.text('Satellite Town, Rawalpindi'), findsOneWidget);
      },
    );

    testWidgets(
      '4. Already registered provider with saved location -> skips Map and goes directly to ProviderDashboard',
      (tester) async {
        final existingLocation = {
          'address_id': 22,
          'latitude': 33.5973,
          'longitude': 73.0510,
          'area': 'Saddar',
          'city': 'Rawalpindi',
          'province': 'Punjab',
          'country': 'Pakistan',
          'title': 'Saddar',
        };

        await tester.pumpWidget(
          MaterialApp(
            home: LoginScreen(
              enableTracking: false,
              apiGet: (endpoint, {queryParameters}) async {
                if (endpoint == '/api/auth/login_user') {
                  return {
                    'has_saved_location': true,
                    'user': {
                      'user_id': 904,
                      'user_name': 'Existing Provider',
                      'user_email': 'existingprov@test.com',
                      'user_password': '',
                      'role': 'PROVIDER',
                      'service_name': 'Newspaper',
                      'has_saved_location': true,
                    },
                  };
                }
                if (endpoint == '/api/provider/location/904') {
                  return {'success': true, 'location': existingLocation};
                }
                if (endpoint.contains('/visits/today')) {
                  return {
                    'success': true,
                    'today_date': '2026-12-01',
                    'today_weekday': 'Tuesday',
                    'shifts': {'Morning': [], 'Afternoon': [], 'Evening': []},
                  };
                }
                if (endpoint.contains('/unread-count')) {
                  return {'unread_count': 0};
                }
                return {'success': true};
              },
            ),
          ),
        );

        await submitLogin(
          tester,
          email: 'existingprov@test.com',
          password: 'secret123',
        );

        expect(find.byType(LoginScreen), findsNothing);
        expect(find.byType(ProviderLocation), findsNothing);
        expect(find.byType(LocationPickerView), findsNothing);
        expect(find.byType(ProviderDashboard), findsOneWidget);
        expect(find.text('Current Saved Location'), findsOneWidget);
        expect(find.text('Saddar, Rawalpindi'), findsOneWidget);
      },
    );

    testWidgets(
      '5. Existing Resident Change Location flow opens Map and pops true back to Dashboard without resetting completion status',
      (tester) async {
        currentUser = UserModel(
          userId: 905,
          userName: 'Dash Resident',
          userEmail: 'dashres@test.com',
          userPassword: '',
          role: 'RESIDENT',
          hasSavedLocation: true,
        );

        bool? residentPopResult;
        Map<String, dynamic> residentLocationData = {
          'address_id': 50,
          'latitude': 33.6,
          'longitude': 73.0,
          'area': 'Old Area',
          'city': 'Rawalpindi',
          'province': 'Punjab',
          'country': 'Pakistan',
          'title': 'Old Area',
        };

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      residentPopResult = await Navigator.push<bool>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => ResidentLocation(
                            apiGet: (endpoint, {queryParameters}) async => {
                              'success': true,
                              'location': residentLocationData,
                            },
                            apiPut: (endpoint, {body}) async {
                              residentLocationData = {
                                'address_id': 50,
                                ...?body,
                              };
                              return {'success': true, 'message': 'Updated'};
                            },
                            reverseGeocode: (lat, lon) async => null,
                          ),
                        ),
                      );
                    },
                    child: const Text('Resident Change Location'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Resident Change Location'));
        await tester.pumpAndSettle();
        expect(find.byType(ResidentLocation), findsOneWidget);

        await tester.tap(find.widgetWithText(ElevatedButton, 'Save Location'));
        await tester.pumpAndSettle();
        expect(find.byType(ResidentLocation), findsNothing);
        expect(residentPopResult, isTrue);
        expect(currentUser?.hasSavedLocation, isTrue);
      },
    );

    testWidgets(
      '6. Existing Provider Change Location flow opens Map and pops true back to Dashboard without resetting completion status',
      (tester) async {
        currentUser = UserModel(
          userId: 906,
          userName: 'Dash Provider',
          userEmail: 'dashprov@test.com',
          userPassword: '',
          role: 'PROVIDER',
          hasSavedLocation: true,
        );

        bool? providerPopResult;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      providerPopResult = await Navigator.push<bool>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => ProviderLocation(
                            apiGet: (endpoint, {queryParameters}) async => {
                              'success': true,
                              'location': {
                                'address_id': 60,
                                'latitude': 33.61,
                                'longitude': 73.02,
                                'area': 'Bahria Town',
                                'city': 'Rawalpindi',
                                'province': 'Punjab',
                                'country': 'Pakistan',
                                'title': 'Bahria Town',
                              },
                            },
                            apiPut: (endpoint, {body}) async => {
                              'success': true,
                              'message': 'Provider location updated',
                            },
                            reverseGeocode: (lat, lon) async => null,
                          ),
                        ),
                      );
                    },
                    child: const Text('Provider Change Location'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Provider Change Location'));
        await tester.pumpAndSettle();
        expect(find.byType(ProviderLocation), findsOneWidget);

        await tester.tap(find.widgetWithText(ElevatedButton, 'Save Location'));
        await tester.pumpAndSettle();
        expect(find.byType(ProviderLocation), findsNothing);
        expect(providerPopResult, isTrue);
        expect(currentUser?.hasSavedLocation, isTrue);
      },
    );

    testWidgets(
      '7. First login saves location to DB -> simulated logout/restart -> subsequent login goes directly to Dashboard (including location fallback)',
      (tester) async {
        Map<String, dynamic>? persistedLocation;
        bool includeExplicitFlag = true;

        Future<dynamic> fakeApiGet(
          String endpoint, {
          Map<String, String>? queryParameters,
        }) async {
          if (endpoint == '/api/auth/login_user') {
            return {
              if (includeExplicitFlag)
                'has_saved_location': persistedLocation != null,
              'user': {
                'user_id': 907,
                'user_name': 'Lifecycle Resident',
                'user_email': 'lifecycle@test.com',
                'user_password': '',
                'role': 'RESIDENT',
                if (includeExplicitFlag)
                  'has_saved_location': persistedLocation != null,
              },
            };
          }
          if (endpoint == '/api/resident/location/907') {
            return {'success': true, 'location': persistedLocation};
          }
          if (endpoint.contains('/unread-count')) {
            return {'unread_count': 0};
          }
          return {'success': true, 'services': []};
        }

        Future<dynamic> fakeApiPut(
          String endpoint, {
          Map<String, dynamic>? body,
        }) async {
          persistedLocation = {
            'address_id': 77,
            ...?body,
          };
          return {'success': true, 'message': 'Saved'};
        }

        Widget buildLoginApp() => MaterialApp(
              home: LoginScreen(
                enableTracking: false,
                apiGet: fakeApiGet,
                apiPut: fakeApiPut,
                reverseGeocode: (lat, lon) async => null,
              ),
            );

        // Login #1 (new user) -> Map -> Save Location -> Dashboard
        await tester.pumpWidget(buildLoginApp());
        await submitLogin(
          tester,
          email: 'lifecycle@test.com',
          password: 'pass',
        );
        expect(find.byType(ResidentLocation), findsOneWidget);

        await tester.tap(find.widgetWithText(ElevatedButton, 'Save Location'));
        await tester.pumpAndSettle();
        expect(find.byType(ResidentDashboard), findsOneWidget);
        expect(persistedLocation, isNotNull);

        // Simulated logout + restart (fresh LoginScreen, currentUser cleared)
        currentUser = null;
        await tester.pumpWidget(Container());
        await tester.pumpWidget(buildLoginApp());

        await submitLogin(
          tester,
          email: 'lifecycle@test.com',
          password: 'pass',
        );
        expect(find.byType(ResidentLocation), findsNothing);
        expect(find.byType(ResidentDashboard), findsOneWidget);

        // Fallback verification when login payload omits has_saved_location
        currentUser = null;
        includeExplicitFlag = false;
        await tester.pumpWidget(Container());
        await tester.pumpWidget(buildLoginApp());

        await submitLogin(
          tester,
          email: 'lifecycle@test.com',
          password: 'pass',
        );
        expect(find.byType(ResidentLocation), findsNothing);
        expect(find.byType(ResidentDashboard), findsOneWidget);
      },
    );
  });
}
