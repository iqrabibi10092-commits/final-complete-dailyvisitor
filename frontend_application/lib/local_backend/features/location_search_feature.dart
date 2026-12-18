import 'dart:convert';

import 'package:http/http.dart' as http;

import '../api_router.dart';

class LocationSearchHandler {
  static final Map<String, _CachedEntry> _searchCache = {};
  static final Map<String, _CachedEntry> _reverseCache = {};
  static const Duration _cacheTtl = Duration(minutes: 10);

  static const _minLat = 23.5;
  static const _maxLat = 37.25;
  static const _minLon = 60.8;
  static const _maxLon = 77.9;

  static Future<LocalResponse> searchPlaces(Map<String, String> queryParams) async {
    final query = (queryParams['q'] ?? queryParams['query'] ?? '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final rawLimit = int.tryParse(queryParams['limit'] ?? '') ?? 8;
    final limit = rawLimit.clamp(1, 15);

    if (query.length < 2) {
      return const LocalResponse(200, {'success': true, 'places': []});
    }

    final cacheKey = 'pk_v2_${query.toLowerCase()}_$limit';
    final cached = _getCached(_searchCache, cacheKey);
    if (cached != null) {
      return LocalResponse(200, {
        'success': true,
        'places': cached,
        'cached': true,
      });
    }

    try {
      final uri = Uri.https('photon.komoot.io', '/api/', {
        'q': query,
        'bbox': '60.87,23.63,77.84,37.15',
        'limit': '${(limit * 2).clamp(10, 20)}',
        'lang': 'en',
      });
      final resp = await http.get(uri, headers: {
        'User-Agent': 'DailyVisitorApp/1.0 (dailyvisitor.fyp2@gmail.com)',
      }).timeout(const Duration(seconds: 4));

      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body);
        final features = decoded is Map && decoded['features'] is List
            ? decoded['features'] as List
            : const [];
        final places = <Map<String, dynamic>>[];
        for (final f in features) {
          if (f is! Map) continue;
          final props = f['properties'] is Map ? f['properties'] as Map : const {};
          final geom = f['geometry'] is Map ? f['geometry'] as Map : const {};
          final coords = geom['coordinates'] is List ? geom['coordinates'] as List : null;
          if (coords == null || coords.length < 2) continue;
          final lon = double.tryParse(coords[0].toString());
          final lat = double.tryParse(coords[1].toString());
          if (lat == null || lon == null) continue;
          if (lat < _minLat || lat > _maxLat || lon < _minLon || lon > _maxLon) continue;

          final cc = (props['countrycode'] ?? '').toString().trim().toLowerCase();
          final country = (props['country'] ?? '').toString().trim();
          if (cc.isNotEmpty && cc != 'pk') continue;
          if (cc.isEmpty && !country.toLowerCase().contains('pakistan')) continue;

          final name = (props['name'] ??
                  props['street'] ??
                  props['district'] ??
                  props['locality'] ??
                  props['city'] ??
                  'Selected Place')
              .toString()
              .trim();
          final city = (props['city'] ?? props['town'] ?? props['county'] ?? '').toString().trim();
          final area = (props['district'] ?? props['locality'] ?? props['street'] ?? name)
              .toString()
              .trim();
          final province = (props['state'] ?? '').toString().trim();
          final parts = [
            props['name'],
            props['street'],
            props['district'] ?? props['locality'],
            props['city'],
            props['state'],
            props['country'],
          ]
              .where((v) => v != null && v.toString().trim().isNotEmpty)
              .map((v) => v.toString().trim())
              .toSet()
              .toList();

          places.add({
            'place_id': props['osm_id'] != null
                ? 'photon_${props['osm_type'] ?? 'n'}_${props['osm_id']}'
                : 'photon_${lat.toStringAsFixed(5)},${lon.toStringAsFixed(5)}',
            'name': name,
            'display_name': parts.isNotEmpty ? parts.join(', ') : name,
            'latitude': lat,
            'longitude': lon,
            'type': (props['osm_value'] ?? props['osm_key'] ?? 'place').toString(),
            'address': {
              'country': country,
              'country_code': cc,
              'province': province,
              'city': city,
              'area': area,
              'title': name,
            },
          });
          if (places.length >= limit) break;
        }
        _setCached(_searchCache, cacheKey, places);
        return LocalResponse(200, {'success': true, 'places': places});
      }
    } catch (_) {}

    return const LocalResponse(200, {
      'success': true,
      'places': [],
      'warning': 'Offline mode: tap the map directly to pin your location.',
    });
  }

  static Future<LocalResponse> reverseGeocode(Map<String, String> queryParams) async {
    final lat = double.tryParse((queryParams['lat'] ?? queryParams['latitude'] ?? '').toString());
    final lon = double.tryParse((queryParams['lon'] ?? queryParams['longitude'] ?? '').toString());
    if (lat == null ||
        lon == null ||
        lat < -90 ||
        lat > 90 ||
        lon < -180 ||
        lon > 180) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid latitude (-90 to 90) and longitude (-180 to 180) are required.',
      });
    }

    final cacheKey = '${lat.toStringAsFixed(5)},${lon.toStringAsFixed(5)}';
    final cached = _getCached(_reverseCache, cacheKey);
    if (cached != null) {
      return LocalResponse(200, {
        'success': true,
        'place': cached,
        'cached': true,
      });
    }

    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {
        'lat': lat.toString(),
        'lon': lon.toString(),
        'format': 'json',
        'addressdetails': '1',
      });
      final resp = await http.get(uri, headers: {
        'User-Agent': 'DailyVisitorApp/1.0 (dailyvisitor.fyp2@gmail.com)',
        'Accept-Language': 'en-US,en;q=0.9',
      }).timeout(const Duration(seconds: 5));

      if (resp.statusCode == 200) {
        final item = jsonDecode(resp.body) as Map<String, dynamic>;
        final addr = (item['address'] is Map) ? item['address'] as Map : const {};
        final name = (item['name']?.toString().trim().isNotEmpty == true)
            ? item['name'].toString().trim()
            : (addr['amenity'] ??
                    addr['hospital'] ??
                    addr['shop'] ??
                    addr['building'] ??
                    addr['suburb'] ??
                    addr['neighbourhood'] ??
                    addr['road'] ??
                    'Selected Place')
                .toString();
        final area = (addr['suburb'] ??
                addr['neighbourhood'] ??
                addr['residential'] ??
                addr['road'] ??
                'Area')
            .toString();
        final city = (addr['city'] ?? addr['town'] ?? addr['county'] ?? '').toString();
        final province = (addr['state'] ?? addr['province'] ?? '').toString();
        final country = (addr['country'] ?? 'Pakistan').toString();

        final place = {
          'place_id': item['place_id']?.toString() ?? '$lat,$lon',
          'name': name,
          'display_name': item['display_name'] ?? '$area, $city, $province',
          'latitude': lat,
          'longitude': lon,
          'address': {
            'country': country,
            'country_code': (addr['country_code'] ?? '').toString().toLowerCase(),
            'province': province,
            'city': city,
            'area': area,
            'title': name,
          },
        };
        _setCached(_reverseCache, cacheKey, place);
        return LocalResponse(200, {'success': true, 'place': place});
      }
    } catch (_) {}

    return LocalResponse(200, {
      'success': true,
      'place': {
        'place_id': '$lat,$lon',
        'name': 'Pinned Location',
        'display_name': 'Pinned Location ($lat, $lon)',
        'latitude': lat,
        'longitude': lon,
        'address': {
          'country': 'Pakistan',
          'province': '',
          'city': '',
          'area': 'Pinned Area',
          'title': 'Pinned Location',
        },
      },
    });
  }

  static dynamic _getCached(Map<String, _CachedEntry> cache, String key) {
    final item = cache[key];
    if (item == null) return null;
    if (DateTime.now().difference(item.timestamp) > _cacheTtl) {
      cache.remove(key);
      return null;
    }
    return item.data;
  }

  static void _setCached(Map<String, _CachedEntry> cache, String key, dynamic data) {
    if (cache.length > 200) {
      cache.remove(cache.keys.first);
    }
    cache[key] = _CachedEntry(data, DateTime.now());
  }
}

class _CachedEntry {
  final dynamic data;
  final DateTime timestamp;
  _CachedEntry(this.data, this.timestamp);
}
