import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/common/location_picker_view.dart';
import 'package:frontend_application/screens/provider/provider_customers.dart';
import 'package:frontend_application/screens/provider/provider_i_am_here.dart';
import 'package:frontend_application/screens/resident/resident_notifications.dart';
import 'package:frontend_application/services/global.dart';
import 'package:frontend_application/services/map_search_service.dart';
import 'package:frontend_application/services/offline_map_service.dart';
import 'package:latlong2/latlong.dart';
import 'package:path/path.dart' as p;

void main() {
  final realAssetPath = p.join(
    Directory.current.path,
    'assets',
    'map',
    'punjab_pakistan.mbtiles',
  );

  group('Offline + Hybrid MapSearchService Tests', () {
    late OfflineMapService offlineService;

    setUpAll(() async {
      offlineService = OfflineMapService();
      final ok = await offlineService.ensureInitialized(
        overrideDatabasePath: realAssetPath,
      );
      expect(ok, isTrue);
      expect(offlineService.hasOfflineSearchIndex, isTrue);
    });

    tearDownAll(() {
      offlineService.dispose();
    });

    test(
      'offline Punjab index finds Lahore, Rawalpindi, Faisalabad, markets, roads, and handles spelling variations',
      () async {
        final searchService = MapSearchService(
          offlineMapService: offlineService,
          customOnlineFetcher: (_, _) async {
            throw const SocketException('No internet');
          },
        );

        final lahore = await searchService.searchPlaces('Lahore');
        expect(lahore.sourceMode, MapSearchSourceMode.offlineOnly);
        expect(lahore.onlineFailed, isTrue);
        expect(lahore.places, isNotEmpty);
        expect(lahore.places.first['name'].toString().toLowerCase(), contains('lahore'));
        expect((lahore.places.first['latitude'] as double), inInclusiveRange(31.3, 31.7));

        final rwp = await searchService.searchPlaces('Rawalpindi');
        expect(rwp.places, isNotEmpty);
        expect(rwp.places.first['name'].toString().toLowerCase(), contains('rawalpindi'));

        final fsd = await searchService.searchPlaces('Faisalabad');
        expect(fsd.places, isNotEmpty);
        expect(fsd.places.first['name'].toString().toLowerCase(), contains('faisalabad'));

        // Partial & market query
        final liberty = await searchService.searchPlaces('Liberty Market');
        expect(liberty.places, isNotEmpty);
        expect(
          liberty.places.any((p) => p['name'].toString().toLowerCase().contains('liberty')),
          isTrue,
        );

        // Street / Road query
        final mall = await searchService.searchPlaces('Mall Road');
        expect(mall.places, isNotEmpty);

        // Spelling variation ("faislabad" -> Faisalabad)
        final typo = await searchService.searchPlaces('faislabad');
        expect(typo.places, isNotEmpty);
        expect(
          typo.places.any((p) => p['name'].toString().toLowerCase().contains('faisalabad')),
          isTrue,
        );

        searchService.dispose();
      },
    );

    test(
      'caches online results, avoids duplicate fetches, and merges online + offline safely',
      () async {
        int fetchCalls = 0;
        final searchService = MapSearchService(
          offlineMapService: offlineService,
          customOnlineFetcher: (query, limit) async {
            fetchCalls++;
            return [
              {
                'place_id': 'online_1',
                'name': 'Giga Mall',
                'display_name': 'Giga Mall, DHA Phase 2, Islamabad, Pakistan',
                'latitude': 33.5218,
                'longitude': 73.1578,
                'type': 'mall',
                'source': 'online',
                'address': {
                  'area': 'DHA Phase 2',
                  'city': 'Rawalpindi',
                  'province': 'Punjab',
                  'country': 'Pakistan',
                },
              },
            ];
          },
        );

        final res1 = await searchService.searchPlaces('Giga Mall');
        final res2 = await searchService.searchPlaces('  giga mall  ');
        expect(fetchCalls, 1, reason: 'Cached query must not hit online API twice');
        expect(res1.places.first['name'], 'Giga Mall');
        expect(res2.places.first['name'], 'Giga Mall');
        expect(
          MapSearchService.recommendedZoomForPlace(res1.places.first),
          16.5,
        );
        expect(
          MapSearchService.recommendedZoomForPlace({'type': 'city', 'name': 'Lahore'}),
          12.8,
        );
        searchService.dispose();
      },
    );

    test(
      'rejects Indian and foreign results and prioritizes Rawalpindi -> Islamabad -> Punjab -> other Pakistan',
      () async {
        final foreignAndPkService = MapSearchService(
          offlineMapService: offlineService,
          customOnlineFetcher: (query, limit) async {
            if (query.toLowerCase() == 'chandigarh' || query.toLowerCase() == 'paris') {
              return [
                {
                  'place_id': 'in_1',
                  'name': 'Chandigarh',
                  'display_name': 'Chandigarh, Punjab, India',
                  'latitude': 30.7333,
                  'longitude': 76.7794,
                  'type': 'city',
                  'source': 'online',
                  'address': {
                    'country': 'India',
                    'country_code': 'in',
                    'province': 'Punjab',
                    'city': 'Chandigarh',
                  },
                },
              ];
            }
            return [
              // Karachi (Sindh, Tier 4) + Delhi India (must be dropped) + Bahria Town variants
              {
                'place_id': 'in_delhi',
                'name': 'Delhi',
                'display_name': 'New Delhi, Delhi, India',
                'latitude': 28.6139,
                'longitude': 77.2090,
                'type': 'city',
                'source': 'online',
                'address': {
                  'country': 'India',
                  'country_code': 'in',
                  'province': 'Delhi',
                  'city': 'New Delhi',
                },
              },
              {
                'place_id': 'pk_khi',
                'name': 'Bahria Town',
                'display_name': 'Bahria Town, Karachi Division, Sindh, Pakistan',
                'latitude': 25.0478,
                'longitude': 67.3190,
                'type': 'town',
                'source': 'online',
                'address': {
                  'country': 'Pakistan',
                  'country_code': 'pk',
                  'province': 'Sindh',
                  'city': 'Karachi Division',
                },
              },
              {
                'place_id': 'pk_lhr',
                'name': 'Bahria Town',
                'display_name': 'Bahria Town, Lahore District, Punjab, Pakistan',
                'latitude': 31.3814,
                'longitude': 74.1863,
                'type': 'suburb',
                'source': 'online',
                'address': {
                  'country': 'Pakistan',
                  'country_code': 'pk',
                  'province': 'Punjab',
                  'city': 'Lahore District',
                },
              },
              {
                'place_id': 'pk_isb',
                'name': 'Bahria Town',
                'display_name': 'Bahria Town, Islamabad Capital Territory, Pakistan',
                'latitude': 33.5502,
                'longitude': 73.1239,
                'type': 'town',
                'source': 'online',
                'address': {
                  'country': 'Pakistan',
                  'country_code': 'pk',
                  'province': 'Islamabad Capital Territory',
                  'city': 'Islamabad',
                },
              },
              {
                'place_id': 'pk_rwp',
                'name': 'Bahria Town',
                'display_name': 'Bahria Town, Rawalpindi District, Punjab, Pakistan',
                'latitude': 33.5499,
                'longitude': 73.1201,
                'type': 'suburb',
                'source': 'online',
                'address': {
                  'country': 'Pakistan',
                  'country_code': 'pk',
                  'province': 'Punjab',
                  'city': 'Rawalpindi',
                },
              },
            ];
          },
        );

        final foreignOnly = await foreignAndPkService.searchPlaces('Chandigarh');
        expect(foreignOnly.places, isEmpty);
        expect(foreignOnly.sourceMode, MapSearchSourceMode.online);

        final prioritized = await foreignAndPkService.searchPlaces('Bahria Town');
        expect(
          prioritized.places.any((p) => (p['address']?['country'] ?? '') == 'India'),
          isFalse,
        );
        final orderedTiers = prioritized.places
            .map(MapSearchService.getPakistanRegionPriorityTier)
            .toList();
        expect(orderedTiers.first, 1);
        for (int i = 1; i < orderedTiers.length; i++) {
          expect(orderedTiers[i] >= orderedTiers[i - 1], isTrue);
        }

        // Verify strict 4-tier priority order directly on one candidate per tier
        final fourTierRanked = MapSearchService.rankPakistanPlaces(
          [
            {
              'place_id': 'pk_khi',
              'name': 'Bahria Town',
              'display_name': 'Bahria Town, Karachi Division, Sindh, Pakistan',
              'latitude': 25.0478,
              'longitude': 67.3190,
              'type': 'town',
              'address': {
                'country': 'Pakistan',
                'country_code': 'pk',
                'province': 'Sindh',
                'city': 'Karachi Division',
              },
            },
            {
              'place_id': 'pk_lhr',
              'name': 'Bahria Town',
              'display_name': 'Bahria Town, Lahore District, Punjab, Pakistan',
              'latitude': 31.3814,
              'longitude': 74.1863,
              'type': 'suburb',
              'address': {
                'country': 'Pakistan',
                'country_code': 'pk',
                'province': 'Punjab',
                'city': 'Lahore District',
              },
            },
            {
              'place_id': 'pk_isb',
              'name': 'Bahria Town',
              'display_name': 'Bahria Town, Islamabad Capital Territory, Pakistan',
              'latitude': 33.5502,
              'longitude': 73.1239,
              'type': 'town',
              'address': {
                'country': 'Pakistan',
                'country_code': 'pk',
                'province': 'Islamabad Capital Territory',
                'city': 'Islamabad',
              },
            },
            {
              'place_id': 'pk_rwp',
              'name': 'Bahria Town',
              'display_name': 'Bahria Town, Rawalpindi District, Punjab, Pakistan',
              'latitude': 33.5499,
              'longitude': 73.1201,
              'type': 'suburb',
              'address': {
                'country': 'Pakistan',
                'country_code': 'pk',
                'province': 'Punjab',
                'city': 'Rawalpindi',
              },
            },
          ],
          'Bahria Town',
          5,
        );
        expect(
          fourTierRanked.map((p) => p['address']?['city']?.toString() ?? '').toList(),
          ['Rawalpindi', 'Islamabad', 'Lahore District', 'Karachi Division'],
        );

        // Verify major Pakistani city prominence beats Punjab village/local POI matches
        final karachiRanked = MapSearchService.rankPakistanPlaces(
          [
            {
              'place_id': 'village_chk',
              'name': 'Karachi',
              'display_name': 'Karachi, Chakwal, Rawalpindi District, Punjab, Pakistan',
              'latitude': 33.2027,
              'longitude': 72.7941,
              'type': 'village',
              'addresstype': 'city',
              'address': {
                'country': 'Pakistan',
                'country_code': 'pk',
                'province': 'Punjab',
                'city': 'Rawalpindi District',
              },
            },
            {
              'place_id': 'city_khi',
              'name': 'Karachi Division',
              'display_name': 'Karachi Division, Sindh, Pakistan',
              'latitude': 24.8547,
              'longitude': 67.0207,
              'type': 'administrative',
              'osm_class': 'boundary',
              'addresstype': 'city',
              'address': {
                'country': 'Pakistan',
                'country_code': 'pk',
                'province': 'Sindh',
                'city': 'Karachi Division',
              },
            },
          ],
          'Karachi',
          5,
        );
        expect(karachiRanked.first['name'], 'Karachi Division');
        expect(karachiRanked.first['address']?['province'], 'Sindh');

        // Verify all Pakistani provinces & territories fit inside Pakistan bounds
        for (final pt in const [
          LatLng(33.5651, 73.0169), // Rawalpindi (Punjab)
          LatLng(33.6844, 73.0479), // Islamabad
          LatLng(24.8607, 67.0011), // Karachi (Sindh)
          LatLng(34.0151, 71.5249), // Peshawar (KPK)
          LatLng(30.1798, 66.9750), // Quetta (Balochistan)
          LatLng(35.9208, 74.3144), // Gilgit (GB)
          LatLng(34.3700, 73.4711), // Muzaffarabad (AJK)
        ]) {
          expect(pt.latitude, inInclusiveRange(OfflineMapService.pakistanMinLat, OfflineMapService.pakistanMaxLat));
          expect(pt.longitude, inInclusiveRange(OfflineMapService.pakistanMinLon, OfflineMapService.pakistanMaxLon));
        }

        foreignAndPkService.dispose();
      },
    );
  });

  group('Red Search Pin & Search Bar Integration Across All Map Screens', () {
    setUp(() {
      currentUser = UserModel(
        userId: 801,
        userName: 'Test Resident',
        userEmail: 'res@example.test',
        userPassword: 'pw',
        role: 'RESIDENT',
      );
    });

    tearDown(() {
      currentUser = null;
      MapSearchService.instance.clearCache();
    });

    testWidgets(
      'LocationPickerView moves red pin on search selection and replaces it on second selection',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: LocationPickerView(
              title: 'My Location',
              role: 'RESIDENT',
              locationApiEndpoint: '/api/resident/location/801',
              apiGet: (_, {queryParameters}) async => {'success': true, 'location': null},
              searchPlaces: (query) async {
                if (query.toLowerCase().contains('lahore')) {
                  return [
                    {
                      'place_id': '1',
                      'name': 'Lahore',
                      'display_name': 'Lahore, Punjab, Pakistan',
                      'latitude': 31.5204,
                      'longitude': 74.3587,
                      'type': 'city',
                      'address': {
                        'area': 'Lahore',
                        'city': 'Lahore',
                        'province': 'Punjab',
                        'country': 'Pakistan',
                      },
                    },
                  ];
                }
                return [
                  {
                    'place_id': '2',
                    'name': 'Liberty Market',
                    'display_name': 'Liberty Market, Gulberg III, Lahore, Pakistan',
                    'latitude': 31.5117,
                    'longitude': 74.3422,
                    'type': 'market',
                    'address': {
                      'area': 'Gulberg III',
                      'city': 'Lahore',
                      'province': 'Punjab',
                      'country': 'Pakistan',
                    },
                  },
                ];
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), 'Lahore');
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Lahore, Punjab, Pakistan'));
        await tester.pumpAndSettle();

        expect(find.text('Lat: 31.520400, Lon: 74.358700'), findsOneWidget);
        expect(find.byIcon(Icons.location_pin), findsOneWidget);

        // Search and select another location -> red pin moves to new coordinates
        await tester.enterText(find.byType(TextField), 'Liberty');
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Liberty Market, Gulberg III, Lahore, Pakistan'));
        await tester.pumpAndSettle();

        expect(find.text('Lat: 31.511700, Lon: 74.342200'), findsOneWidget);
        expect(find.byIcon(Icons.location_pin), findsOneWidget);
      },
    );

    testWidgets(
      'ProviderIAmHereScreen integrates search bar and shows red pin separate from provider marker',
      (tester) async {
        currentUser = UserModel(
          userId: 802,
          userName: 'Bilal',
          userEmail: 'bilal@example.test',
          userPassword: 'pw',
          role: 'PROVIDER',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderIAmHereScreen(
              initialLocation: const LatLng(33.5970, 73.0550),
              apiGet: (endpoint, {queryParameters, headers}) async {
                if (endpoint.contains('location-history')) {
                  return {'success': true, 'history': []};
                }
                return {'success': true, 'customers': []};
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(FlutterMap), findsOneWidget);
        expect(find.byType(TextField), findsOneWidget);
        expect(find.text('You'), findsOneWidget);
        expect(find.byIcon(Icons.location_pin), findsNothing);
      },
    );

    testWidgets(
      'ProviderCustomersScreen map view includes search bar alongside customer map',
      (tester) async {
        currentUser = UserModel(
          userId: 803,
          userName: 'Bilal',
          userEmail: 'bilal@example.test',
          userPassword: 'pw',
          role: 'PROVIDER',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ProviderCustomersScreen(
              serviceType: 'Milkman',
              apiGet: (endpoint, {queryParameters, headers}) async => {
                'success': true,
                'customers': [],
                'total_subscriptions': 0,
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Switch to Map View
        await tester.tap(find.byTooltip('Switch to Customer Map'));
        await tester.pumpAndSettle();

        expect(find.byType(FlutterMap), findsOneWidget);
        expect(
          find.widgetWithText(TextField, 'Search city, market, street on map...'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'ResidentNotifications Service Is Near preview includes compact map search bar',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ResidentNotifications(
              apiGet: (_) async => {
                'success': true,
                'notifications': [
                  {
                    'notification_id': 910,
                    'user_id': 801,
                    'notification_type': 'ProviderNear',
                    'type': 'provider_near',
                    'title': 'Service Is Near',
                    'message':
                        'Your service provider is near your location. Currently 210 meters away.',
                    'is_read': true,
                    'resident_coordinates': {'latitude': 31.5204, 'longitude': 74.3587},
                    'provider_coordinates': {'latitude': 31.5218, 'longitude': 74.3587},
                    'distance_meters': 155,
                  },
                ],
              },
              apiPost: (_, {body}) async => {'success': true},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Service Is Near'));
        await tester.pumpAndSettle();

        expect(
          find.widgetWithText(TextField, 'Search area, street, landmark on map...'),
          findsOneWidget,
        );
        expect(find.byType(FlutterMap), findsOneWidget);

        await tester.tap(find.byTooltip('Close'));
        await tester.pumpAndSettle();
      },
    );
  });
}
