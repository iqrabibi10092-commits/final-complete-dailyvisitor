import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/local_backend/api_router.dart';
import 'package:frontend_application/local_backend/db_manager.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/provider/provider_i_am_here.dart';
import 'package:frontend_application/services/global.dart';
import 'package:latlong2/latlong.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('ProviderIAmHereScreen Service Area & Active Visit Map Tests', () {
    tearDown(() => currentUser = null);

    Map<String, dynamic> customerJson({
      required int residentId,
      required String name,
      double? lat,
      double? lon,
      String serviceName = 'Milk',
    }) {
      return {
        'resident_id': residentId,
        'resident_name': name,
        'resident_address': 'Street 1, Rawalpindi',
        'resident_lat': lat,
        'resident_lon': lon,
        'address': {
          'address_id': residentId,
          'title': 'House $residentId',
          'area': 'Satellite Town',
          'city': 'Rawalpindi',
          'latitude': lat,
          'longitude': lon,
          'formatted_address': 'House $residentId, Satellite Town, Rawalpindi',
        },
        'services': [
          {
            'request_id': residentId * 10,
            'service_name': serviceName,
            'display_service': serviceName,
            'status': 'Accepted',
          },
        ],
      };
    }

    testWidgets(
      'displays maximum service area circle on saved base location, shows customers with coordinates, and ignores customers without coordinates',
      (tester) async {
        currentUser = UserModel(
          userId: 1,
          userName: 'Provider One',
          userEmail: 'p1@test.local',
          userPassword: '',
          role: 'PROVIDER',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderIAmHereScreen(
              apiGet: (endpoint, {queryParameters, headers}) async {
                if (endpoint == '/api/provider/location-history') {
                  return {
                    'success': true,
                    'history': [
                      {
                        'id': 1,
                        'provider_user_id': 1,
                        'latitude': 33.6100,
                        'longitude': 73.0600,
                      },
                    ],
                  };
                }
                if (endpoint == '/api/provider/location/1') {
                  return {
                    'success': true,
                    'location': {
                      'latitude': 33.6000,
                      'longitude': 73.0500,
                    },
                  };
                }
                if (endpoint == '/api/provider/1') {
                  return {
                    'success': true,
                    'active_services': [
                      {
                        'provider_id': 11,
                        'sub_service_id': 1,
                        'sub_service_name': 'Milk',
                        'service_radius_km': 15,
                      },
                      {
                        'provider_id': 12,
                        'sub_service_id': 2,
                        'sub_service_name': 'Newspaper',
                        'service_radius_km': 8,
                      },
                    ],
                  };
                }
                if (endpoint == '/api/visits/provider/1') {
                  return {'success': true, 'visits': []};
                }
                if (endpoint == '/api/provider/customers/1') {
                  return {
                    'success': true,
                    'customers': [
                      customerJson(
                        residentId: 101,
                        name: 'Ayesha',
                        lat: 33.6050,
                        lon: 73.0550,
                      ),
                      customerJson(
                        residentId: 102,
                        name: 'Bilal',
                        lat: 33.6090,
                        lon: 73.0590,
                        serviceName: 'Newspaper',
                      ),
                      customerJson(
                        residentId: 103,
                        name: 'NoCoords',
                        lat: null,
                        lon: null,
                      ),
                    ],
                  };
                }
                return {'success': true};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Maximum service area: 15 km'), findsOneWidget);
        expect(find.text('2 Active Customers'), findsOneWidget);

        final circleLayer = tester.widget<CircleLayer>(find.byType(CircleLayer));
        expect(circleLayer.circles.length, 1);
        final circle = circleLayer.circles.first;
        expect(circle.point, const LatLng(33.6000, 73.0500));
        expect(circle.useRadiusInMeter, isTrue);
        expect(circle.radius, 15000.0);

        expect(find.byKey(const Key('customer_marker_101')), findsOneWidget);
        expect(find.byKey(const Key('customer_marker_102')), findsOneWidget);
        expect(find.byKey(const Key('customer_marker_103')), findsNothing);

        final icon101 = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('customer_marker_101')),
            matching: find.byIcon(Icons.location_on),
          ),
        );
        expect(icon101.color, Colors.deepOrange.shade700);
      },
    );

    testWidgets(
      'shows clear message and hides circle when saved base location is unavailable (never falls back to moving pin)',
      (tester) async {
        currentUser = UserModel(
          userId: 1,
          userName: 'Provider One',
          userEmail: 'p1@test.local',
          userPassword: '',
          role: 'PROVIDER',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderIAmHereScreen(
              apiGet: (endpoint, {queryParameters, headers}) async {
                if (endpoint == '/api/provider/location-history') {
                  return {
                    'success': true,
                    'history': [
                      {
                        'id': 1,
                        'provider_user_id': 1,
                        'latitude': 33.6100,
                        'longitude': 73.0600,
                      },
                    ],
                  };
                }
                if (endpoint == '/api/provider/location/1') {
                  return {'success': true, 'location': null};
                }
                if (endpoint == '/api/provider/1') {
                  return {
                    'success': true,
                    'active_services': [
                      {
                        'provider_id': 11,
                        'sub_service_id': 1,
                        'sub_service_name': 'Milk',
                        'service_radius_km': 15,
                      },
                    ],
                  };
                }
                if (endpoint == '/api/visits/provider/1') {
                  return {'success': true, 'visits': []};
                }
                if (endpoint == '/api/provider/customers/1') {
                  return {'success': true, 'customers': []};
                }
                return {'success': true};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(CircleLayer), findsNothing);
        expect(
          find.text(
            'Saved service location is unavailable. Service-area circle cannot be shown.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'highlights active Start Visit customer, dims others (still tappable), shows active service radius, and resets when visit ends',
      (tester) async {
        currentUser = UserModel(
          userId: 1,
          userName: 'Provider One',
          userEmail: 'p1@test.local',
          userPassword: '',
          role: 'PROVIDER',
        );

        var visitActive = true;

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderIAmHereScreen(
              targetResidentId: 102,
              targetRequestId: 202,
              targetServiceName: 'Newspaper',
              apiGet: (endpoint, {queryParameters, headers}) async {
                if (endpoint == '/api/provider/location-history') {
                  return {
                    'success': true,
                    'history': [
                      {
                        'id': 1,
                        'provider_user_id': 1,
                        'latitude': 33.6150,
                        'longitude': 73.0650,
                      },
                    ],
                  };
                }
                if (endpoint == '/api/provider/location/1') {
                  return {
                    'success': true,
                    'location': {
                      'latitude': 33.6000,
                      'longitude': 73.0500,
                    },
                  };
                }
                if (endpoint == '/api/provider/1') {
                  return {
                    'success': true,
                    'active_services': [
                      {
                        'provider_id': 11,
                        'sub_service_id': 1,
                        'sub_service_name': 'Milk',
                        'service_radius_km': 15,
                      },
                      {
                        'provider_id': 12,
                        'sub_service_id': 2,
                        'sub_service_name': 'Newspaper',
                        'service_radius_km': 8,
                      },
                    ],
                  };
                }
                if (endpoint == '/api/visits/provider/1') {
                  return {
                    'success': true,
                    'visits': [
                      {
                        'request_id': 202,
                        'resident_id': 102,
                        'provider_id': 12,
                        'sub_service_id': 2,
                        'sub_service_name': 'Newspaper',
                        'status': visitActive ? 'In Progress' : 'Completed',
                      },
                    ],
                  };
                }
                if (endpoint == '/api/provider/customers/1') {
                  return {
                    'success': true,
                    'customers': [
                      customerJson(
                        residentId: 101,
                        name: 'Ayesha',
                        lat: 33.6050,
                        lon: 73.0550,
                      ),
                      customerJson(
                        residentId: 102,
                        name: 'Bilal',
                        lat: 33.6090,
                        lon: 73.0590,
                        serviceName: 'Newspaper',
                      ),
                    ],
                  };
                }
                return {'success': true};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Active visit uses Newspaper's 8 km radius on saved base centre (33.6, 73.05)
        expect(find.text('Newspaper service area: 8 km'), findsOneWidget);
        final circleLayer = tester.widget<CircleLayer>(find.byType(CircleLayer));
        expect(circleLayer.circles.first.radius, 8000.0);
        expect(circleLayer.circles.first.point, const LatLng(33.6000, 73.0500));

        // Active customer (102) is bright green, other customer (101) is dimmed grey
        final icon102 = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('customer_marker_102')),
            matching: find.byIcon(Icons.location_on),
          ),
        );
        final icon101 = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('customer_marker_101')),
            matching: find.byIcon(Icons.location_on),
          ),
        );
        expect(icon102.color, Colors.green.shade600);
        expect(icon101.color, Colors.grey.shade400);

        // Dimmed customer is still interactive/tappable
        await tester.tap(find.byKey(const Key('customer_marker_101')));
        await tester.pumpAndSettle();
        expect(find.text('Ayesha'), findsAtLeastNWidgets(1));

        // End/complete visit and refresh
        visitActive = false;
        await tester.tap(find.byIcon(Icons.refresh));
        await tester.pumpAndSettle();

        expect(find.text('Maximum service area: 15 km'), findsOneWidget);
        final icon102After = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('customer_marker_102')),
            matching: find.byIcon(Icons.location_on),
          ),
        );
        final icon101After = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('customer_marker_101')),
            matching: find.byIcon(Icons.location_on),
          ),
        );
        expect(icon102After.color, Colors.deepOrange.shade700);
        expect(icon101After.color, Colors.deepOrange.shade700);
      },
    );

    testWidgets(
      'retains maximum service area label when active visit service radius cannot be identified',
      (tester) async {
        currentUser = UserModel(
          userId: 1,
          userName: 'Provider One',
          userEmail: 'p1@test.local',
          userPassword: '',
          role: 'PROVIDER',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderIAmHereScreen(
              apiGet: (endpoint, {queryParameters, headers}) async {
                if (endpoint == '/api/provider/location-history') {
                  return {'success': true, 'history': []};
                }
                if (endpoint == '/api/provider/location/1') {
                  return {
                    'success': true,
                    'location': {'latitude': 33.6000, 'longitude': 73.0500},
                  };
                }
                if (endpoint == '/api/provider/1') {
                  return {
                    'success': true,
                    'active_services': [
                      {
                        'provider_id': 11,
                        'sub_service_id': 1,
                        'sub_service_name': 'Milk',
                        'service_radius_km': 15,
                      },
                    ],
                  };
                }
                if (endpoint == '/api/visits/provider/1') {
                  return {
                    'success': true,
                    'visits': [
                      {
                        'request_id': 999,
                        'resident_id': 101,
                        'provider_id': 99,
                        'sub_service_id': 99,
                        'status': 'In Progress',
                      },
                    ],
                  };
                }
                if (endpoint == '/api/provider/customers/1') {
                  return {
                    'success': true,
                    'customers': [
                      customerJson(
                        residentId: 101,
                        name: 'Ayesha',
                        lat: 33.6050,
                        lon: 73.0550,
                      ),
                    ],
                  };
                }
                return {'success': true};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Maximum service area: 15 km'), findsOneWidget);
      },
    );
  });

  group('Provider account isolation in SQLite for I Am Here data', () {
    late Database db;
    final router = LocalBackendRouter.instance;

    setUp(() {
      db = LocalDatabaseManager.instance.openInMemory();
      db.execute(
        "INSERT INTO Users (user_id, user_name, user_email, user_password, role) VALUES "
        "(1, 'ProvA', 'pa@test.local', 'pass', 'PROVIDER'),"
        "(2, 'ProvB', 'pb@test.local', 'pass', 'PROVIDER'),"
        "(3, 'ResA', 'ra@test.local', 'pass', 'RESIDENT'),"
        "(4, 'ResB', 'rb@test.local', 'pass', 'RESIDENT');",
      );
      db.execute(
        "INSERT INTO Addresses (address_id, user_id, latitude, longitude, area, city) VALUES "
        "(1, 1, 33.6000, 73.0500, 'Area A', 'Rawalpindi'),"
        "(2, 2, 31.5200, 74.3500, 'Area B', 'Lahore'),"
        "(3, 3, 33.6050, 73.0550, 'Res Area A', 'Rawalpindi'),"
        "(4, 4, 31.5250, 74.3550, 'Res Area B', 'Lahore');",
      );
      db.execute(
        "INSERT INTO ServiceProviders (provider_id, user_id, subservice_id, service_radius_km, unit_price, is_active) VALUES "
        "(11, 1, 1, 15, 200, 1),"
        "(12, 2, 1, 6, 220, 1);",
      );
      db.execute(
        "INSERT INTO ServiceRequests (request_id, resident_id, provider_id, sub_service_id, status, selected_days, created_at) VALUES "
        "(10, 3, 11, 1, 'Accepted', ?, '2026-12-18T08:00:00Z'),"
        "(11, 4, 12, 1, 'Accepted', ?, '2026-12-18T08:00:00Z');",
        [
          jsonEncode({'days': [{'day_title': 'Monday'}]}),
          jsonEncode({'days': [{'day_title': 'Monday'}]}),
        ],
      );
    });

    tearDown(() => LocalDatabaseManager.instance.close());

    test('Provider A endpoints only return Provider A location, radius, and customers', () async {
      final locA = await router.dispatchWithDb(db, 'GET', '/api/provider/location/1');
      final svcA = await router.dispatchWithDb(db, 'GET', '/api/provider/1');
      final custA = await router.dispatchWithDb(db, 'GET', '/api/provider/customers/1');

      expect(locA.body['location']['latitude'], 33.6);
      expect((svcA.body['active_services'] as List).length, 1);
      expect((svcA.body['active_services'] as List).first['service_radius_km'], 15);
      final custListA = custA.body['customers'] as List;
      expect(custListA.length, 1);
      expect(custListA.first['resident_id'], 3);
    });
  });
}
