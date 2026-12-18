import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import 'api_service.dart';
import 'offline_map_service.dart';

enum MapSearchSourceMode {
  online,
  offlineOnly,
  hybrid,
}

class MapSearchResponse {
  final List<Map<String, dynamic>> places;
  final MapSearchSourceMode sourceMode;
  final bool onlineFailed;
  final String? statusHint;

  const MapSearchResponse({
    required this.places,
    required this.sourceMode,
    this.onlineFailed = false,
    this.statusHint,
  });
}

typedef OnlinePlacesFetcher = Future<List<Map<String, dynamic>>> Function(
  String query,
  int limit,
);

class _CachedSearchEntry {
  final MapSearchResponse response;
  final DateTime cachedAt;
  _CachedSearchEntry(this.response, this.cachedAt);
}

/// Fast hybrid map search service supporting:
/// - In-memory LRU caching + duplicate query coalescing
/// - Online geocoding (Node `/api/location/search` + fast direct Photon OSM fallback)
/// - Instant offline Punjab SQLite index search via [OfflineMapService]
/// - Cooldown after failed online checks so offline typing never lags
class MapSearchService {
  static final MapSearchService instance = MapSearchService();

  static const int _maxCacheEntries = 120;
  static const Duration _cacheTtl = Duration(minutes: 10);
  static const Duration _onlineFailureCooldown = Duration(seconds: 12);

  final OfflineMapService _offlineMapService;
  final OnlinePlacesFetcher? _customOnlineFetcher;
  final http.Client _httpClient;

  final LinkedHashMap<String, _CachedSearchEntry> _cache =
      LinkedHashMap<String, _CachedSearchEntry>();
  final Map<String, Future<MapSearchResponse>> _inFlight = {};
  DateTime? _lastOnlineFailureAt;

  MapSearchService({
    OfflineMapService? offlineMapService,
    OnlinePlacesFetcher? customOnlineFetcher,
    http.Client? httpClient,
  }) : _offlineMapService = offlineMapService ?? OfflineMapService.instance,
       _customOnlineFetcher = customOnlineFetcher,
       _httpClient = httpClient ?? http.Client();

  bool get isInOnlineCooldown {
    final last = _lastOnlineFailureAt;
    if (last == null) return false;
    return DateTime.now().difference(last) < _onlineFailureCooldown;
  }

  void clearCache() {
    _cache.clear();
    _lastOnlineFailureAt = null;
  }

  static const double pakistanMinLat = 23.5;
  static const double pakistanMaxLat = 37.25;
  static const double pakistanMinLon = 60.8;
  static const double pakistanMaxLon = 77.9;

  static const List<String> _foreignRegionExclusions = [
    'india',
    'delhi',
    'new delhi',
    'himachal pradesh',
    'madhya pradesh',
    'uttar pradesh',
    'rajasthan',
    'haryana',
    'maharashtra',
    'gujarat',
    'ladakh',
    'uttarakhand',
    'jammu and kashmir',
    'afghanistan',
    'iran',
    'tajikistan',
  ];

  static const List<String> _punjabKeywords = [
    'punjab',
    'lahore',
    'faisalabad',
    'multan',
    'gujranwala',
    'sialkot',
    'bahawalpur',
    'sargodha',
    'gujrat',
    'jhelum',
    'attock',
    'chakwal',
    'mianwali',
    'rahim yar khan',
    'dera ghazi khan',
    'sheikhupura',
    'kasur',
    'okara',
    'sahiwal',
    'vehari',
    'khanewal',
    'hafizabad',
    'jhang',
    'toba tek singh',
    'chiniot',
    'narowal',
    'mandi bahauddin',
    'pakpattan',
    'khushab',
    'bhakkar',
    'layyah',
    'muzaffargarh',
    'rajanpur',
    'bahawalnagar',
    'lodhran',
    'nankana sahib',
    'taxila',
    'wah cantt',
    'murree',
  ];

  static String _normalizeText(String? input) {
    return (input ?? '')
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _stripAdminSuffix(String norm) {
    return norm
        .replaceAll(
          RegExp(
            r'\b(division|district|city tehsil|cantonment tehsil|tehsil|cantonment|metropolitan corporation)\b',
          ),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Strict Pakistan-only validation using BOTH country metadata and Pakistan geographic bounds.
  /// Foreign / Indian places (even if inside the rectangular bbox) are strictly rejected.
  static bool isValidPakistanPlace(Map<String, dynamic> place) {
    final lat = double.tryParse(place['latitude']?.toString() ?? '');
    final lon = double.tryParse(place['longitude']?.toString() ?? '');
    if (lat == null ||
        lon == null ||
        lat < pakistanMinLat ||
        lat > pakistanMaxLat ||
        lon < pakistanMinLon ||
        lon > pakistanMaxLon) {
      return false;
    }

    final addr = place['address'] is Map
        ? place['address'] as Map
        : const <String, dynamic>{};
    final countryCode = (addr['country_code'] ?? place['country_code'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final country = (addr['country'] ?? place['country'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final province = (addr['province'] ?? addr['state'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final display = (place['display_name'] ?? '').toString().trim().toLowerCase();

    if (countryCode.isNotEmpty && countryCode != 'pk') return false;
    if (country.isNotEmpty && !country.contains('pakistan')) return false;

    final isOffline = place['source'] == 'offline';
    if (!isOffline && countryCode.isEmpty && country.isEmpty) {
      return false;
    }

    for (final excluded in _foreignRegionExclusions) {
      if (province == excluded || province.contains(excluded)) return false;
      if (display.endsWith(', $excluded') || display.contains(', $excluded,')) {
        return false;
      }
    }
    return true;
  }

  /// Returns regional priority tier within Pakistan:
  /// 1 = Rawalpindi, 2 = Islamabad, 3 = Punjab, 4 = Other Pakistani provinces & territories.
  static int getPakistanRegionPriorityTier(Map<String, dynamic> place) {
    final addr = place['address'] is Map
        ? place['address'] as Map
        : const <String, dynamic>{};
    final combined = _normalizeText(
      [
        place['name'],
        addr['area'],
        addr['city'],
        addr['province'],
        place['display_name'],
      ].where((e) => e != null).join(' '),
    );

    if (combined.contains('rawalpindi')) return 1;
    if (combined.contains('islamabad') || combined.contains('federal capital')) {
      return 2;
    }
    for (final kw in _punjabKeywords) {
      if (combined.contains(kw)) return 3;
    }
    return 4;
  }

  static const Set<String> _majorPakistanCities = {
    'rawalpindi',
    'islamabad',
    'lahore',
    'karachi',
    'faisalabad',
    'multan',
    'peshawar',
    'quetta',
    'gilgit',
    'muzaffarabad',
    'gujranwala',
    'sialkot',
    'bahawalpur',
    'sargodha',
    'hyderabad',
    'sukkur',
    'larkana',
    'abbottabad',
    'mardan',
    'swat',
    'mingora',
    'gwadar',
    'turbat',
    'khuzdar',
    'mirpur',
    'skardu',
    'chitral',
    'jhelum',
    'gujrat',
    'attock',
    'chakwal',
    'mianwali',
    'sahiwal',
    'okara',
    'kasur',
    'sheikhupura',
    'rahim yar khan',
    'dera ghazi khan',
    'dera ismail khan',
    'bannu',
    'kohat',
    'nawabshah',
  };

  static bool _isMajorCityMatch(Map<String, dynamic> place, String qNorm) {
    final type = (place['type'] ?? '').toString().toLowerCase();
    final osmClass = (place['osm_class'] ?? '').toString().toLowerCase();
    final addrType = (place['addresstype'] ?? '').toString().toLowerCase();
    if (type == 'village' ||
        type == 'hamlet' ||
        type == 'house' ||
        type == 'shop' ||
        type == 'tea') {
      return false;
    }
    final strippedName = _stripAdminSuffix(
      _normalizeText(place['name']?.toString()),
    );
    final isAdminCity =
        type == 'city' ||
        addrType == 'city' ||
        (osmClass == 'boundary' && type == 'administrative');
    if (!isAdminCity) return false;
    return strippedName == qNorm ||
        (_majorPakistanCities.contains(qNorm) && strippedName == qNorm);
  }

  static int scorePakistanPlace(Map<String, dynamic> place, String rawQuery) {
    final qNorm = _normalizeText(rawQuery);
    final qTokens = qNorm.split(' ').where((t) => t.length >= 2).toList();
    final nameNorm = _normalizeText(place['name']?.toString());
    final strippedName = _stripAdminSuffix(nameNorm);
    final addr = place['address'] is Map
        ? place['address'] as Map
        : const <String, dynamic>{};
    final fullText = _normalizeText(
      [
        place['name'],
        addr['area'],
        addr['city'],
        addr['province'],
        place['display_name'],
      ].where((e) => e != null).join(' '),
    );

    int score = 0;

    // Authoritative Pakistani city/capital match outranks villages/shops sharing the city's name
    if (_isMajorCityMatch(place, qNorm)) {
      score += 1600;
    }

    final wordPrefixRegex = qNorm.isNotEmpty
        ? RegExp('(?:^|\\s)${RegExp.escape(qNorm)}(?:\\s|\$)')
        : null;

    if (nameNorm == qNorm || strippedName == qNorm) {
      score += 480;
    } else if (wordPrefixRegex != null && wordPrefixRegex.hasMatch(nameNorm)) {
      score += 420;
    } else if (nameNorm.startsWith(qNorm) || strippedName.startsWith(qNorm)) {
      score += 210;
    } else if (nameNorm.contains(qNorm)) {
      score += 140;
    } else if (fullText.contains(qNorm)) {
      score += 100;
    }

    if (qTokens.isNotEmpty) {
      int matched = 0;
      for (final tok in qTokens) {
        final tokRe = RegExp('(?:^|\\s)${RegExp.escape(tok)}(?:\\s|\$)');
        if (tokRe.hasMatch(fullText)) {
          matched += 2;
        } else if (fullText.contains(tok)) {
          matched += 1;
        }
      }
      score += matched * 55;
      if (matched >= qTokens.length * 2 && qTokens.length >= 2) {
        score += 220;
      }
    }

    final type = (place['type'] ?? '').toString().toLowerCase();
    final osmClass = (place['osm_class'] ?? '').toString().toLowerCase();
    final addrType = (place['addresstype'] ?? '').toString().toLowerCase();
    if (type != 'village' &&
        type != 'hamlet' &&
        (type == 'city' ||
            addrType == 'city' ||
            (osmClass == 'boundary' && type == 'administrative'))) {
      score += 240;
    } else if (type == 'district' ||
        type == 'county' ||
        type == 'state' ||
        type == 'province') {
      score += 160;
    } else if (type == 'town' ||
        type == 'suburb' ||
        type == 'neighbourhood' ||
        type == 'quarter' ||
        type == 'residential' ||
        type == 'locality') {
      score += 130;
    } else if (type == 'road' ||
        type == 'street' ||
        type == 'primary' ||
        type == 'secondary' ||
        type == 'hospital' ||
        type == 'university' ||
        type == 'school' ||
        type == 'mall' ||
        type == 'market' ||
        type == 'station') {
      score += 80;
    } else if (type == 'village' || type == 'hamlet') {
      score += 20;
    }

    if ((type == 'house' ||
            type == 'shop' ||
            type == 'tea' ||
            type == 'restaurant' ||
            type == 'place_of_worship' ||
            type == 'yes') &&
        qTokens.length <= 2) {
      score -= 60;
    }

    final imp = double.tryParse(place['importance']?.toString() ?? '') ?? 0.0;
    if (imp > 0) {
      score += (imp * 120).round();
    }

    final tier = getPakistanRegionPriorityTier(place);
    if (tier == 1) {
      score += 1050;
    } else if (tier == 2) {
      score += 700;
    } else if (tier == 3) {
      score += 350;
    }
    return score;
  }

  static List<Map<String, dynamic>> rankPakistanPlaces(
    List<Map<String, dynamic>> candidates,
    String query,
    int limit,
  ) {
    final valid = <Map<String, dynamic>>[];
    for (final raw in candidates) {
      final lat = double.tryParse(raw['latitude']?.toString() ?? '');
      final lon = double.tryParse(raw['longitude']?.toString() ?? '');
      if (lat == null || lon == null) continue;
      final normalizedItem = Map<String, dynamic>.from(raw)
        ..['latitude'] = lat
        ..['longitude'] = lon;
      if (isValidPakistanPlace(normalizedItem)) {
        valid.add(normalizedItem);
      }
    }

    final scored = valid
        .map(
          (p) => (
            place: p,
            score: scorePakistanPlace(p, query),
            tier: getPakistanRegionPriorityTier(p),
          ),
        )
        .toList()
      ..sort((a, b) {
        if (b.score != a.score) return b.score.compareTo(a.score);
        return a.tier.compareTo(b.tier);
      });

    final merged = <Map<String, dynamic>>[];
    for (final entry in scored) {
      final candidate = entry.place;
      final cLat = candidate['latitude'] as double;
      final cLon = candidate['longitude'] as double;
      final cName = _stripAdminSuffix(
        _normalizeText(candidate['name']?.toString()),
      );
      final duplicate = merged.any((existing) {
        final eLat = existing['latitude'] as double;
        final eLon = existing['longitude'] as double;
        final eName = _stripAdminSuffix(
          _normalizeText(existing['name']?.toString()),
        );
        return eName == cName &&
            (eLat - cLat).abs() < 0.002 &&
            (eLon - cLon).abs() < 0.002;
      });
      if (!duplicate) {
        candidate.remove('osm_class');
        candidate.remove('addresstype');
        candidate.remove('importance');
        merged.add(candidate);
        if (merged.length >= limit) break;
      }
    }
    return merged;
  }

  /// Determines appropriate street/locality/city zoom level for a selected search result.
  static double recommendedZoomForPlace(Map<String, dynamic> place) {
    final type = (place['type'] ?? '').toString().toLowerCase();
    final name = (place['name'] ?? '').toString().toLowerCase();
    if (type == 'city' ||
        type == 'administrative' ||
        type == 'state' ||
        type == 'province' ||
        type == 'district' ||
        type == 'county') {
      return 12.8;
    }
    if (type == 'town' ||
        type == 'suburb' ||
        type == 'locality' ||
        type == 'quarter' ||
        type == 'neighbourhood' ||
        type == 'residential' ||
        type == 'village' ||
        type == 'hamlet') {
      return 15.0;
    }
    if ((name == 'lahore' ||
            name == 'karachi' ||
            name == 'islamabad' ||
            name == 'rawalpindi' ||
            name == 'peshawar' ||
            name == 'quetta' ||
            name == 'multan' ||
            name == 'faisalabad' ||
            name == 'gilgit' ||
            name == 'muzaffarabad') &&
        !name.contains(' ')) {
      return 12.8;
    }
    return 16.5;
  }

  Future<MapSearchResponse> searchPlaces(
    String rawQuery, {
    int limit = 8,
    OnlinePlacesFetcher? overrideOnlineFetcher,
  }) async {
    final normalized = rawQuery
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (normalized.length < 2) {
      return const MapSearchResponse(
        places: [],
        sourceMode: MapSearchSourceMode.online,
      );
    }

    final cacheKey = '${normalized.toLowerCase()}|$limit';
    final cached = _getCached(cacheKey);
    if (cached != null) {
      return cached;
    }

    if (overrideOnlineFetcher == null && _inFlight.containsKey(cacheKey)) {
      return _inFlight[cacheKey]!;
    }

    final future = _executeSearch(
      normalized,
      limit: limit,
      overrideOnlineFetcher: overrideOnlineFetcher,
    );
    if (overrideOnlineFetcher == null) {
      _inFlight[cacheKey] = future;
    }

    try {
      final result = await future;
      if (result.places.isNotEmpty || !result.onlineFailed) {
        _setCached(cacheKey, result);
      }
      return result;
    } finally {
      _inFlight.remove(cacheKey);
    }
  }

  Future<MapSearchResponse> _executeSearch(
    String query, {
    required int limit,
    OnlinePlacesFetcher? overrideOnlineFetcher,
  }) async {
    // 1. Run local indexed Punjab search immediately (<5ms when DB is initialized)
    final offlineFuture = _offlineMapService.searchOfflinePlaces(
      query,
      limit: limit,
    );

    List<Map<String, dynamic>> onlineResults = const [];
    bool onlineFailed = false;

    if (overrideOnlineFetcher != null) {
      try {
        onlineResults = await overrideOnlineFetcher(query, limit);
      } catch (_) {
        onlineFailed = true;
      }
    } else if (_customOnlineFetcher != null) {
      try {
        onlineResults = await _customOnlineFetcher(query, limit);
      } catch (_) {
        onlineFailed = true;
      }
    } else if (!isInOnlineCooldown) {
      final onlineAttempt = await _fetchOnlineWithFallback(query, limit);
      onlineResults = onlineAttempt.places;
      onlineFailed = onlineAttempt.failed;
      if (onlineFailed) {
        _lastOnlineFailureAt = DateTime.now();
      } else {
        _lastOnlineFailureAt = null;
      }
    } else {
      onlineFailed = true;
    }

    final offlineResults = await offlineFuture;

    // Filter online results strictly to verified Pakistani places, then merge & rank:
    // Priority: 1. Rawalpindi -> 2. Islamabad -> 3. Punjab -> 4. Other Pakistan
    final validOnlineResults = rankPakistanPlaces(onlineResults, query, limit * 2);
    final merged = rankPakistanPlaces(
      [...validOnlineResults, ...offlineResults],
      query,
      limit,
    );

    final MapSearchSourceMode mode;
    String? hint;
    if (validOnlineResults.isNotEmpty && offlineResults.isNotEmpty) {
      mode = MapSearchSourceMode.hybrid;
      hint = 'Pakistan online & Punjab offline index';
    } else if (validOnlineResults.isNotEmpty) {
      mode = MapSearchSourceMode.online;
      hint = 'Pakistan online geocoding';
    } else if (!onlineFailed && merged.isEmpty) {
      mode = MapSearchSourceMode.online;
      hint = 'No Pakistani locations found (Pakistan-only search)';
    } else {
      mode = MapSearchSourceMode.offlineOnly;
      if (_offlineMapService.hasOfflineSearchIndex) {
        hint = merged.isNotEmpty
            ? 'Offline Punjab index (internet unavailable)'
            : 'Offline search checks bundled Punjab names only';
      } else {
        hint = 'Internet unavailable for search';
      }
    }

    return MapSearchResponse(
      places: merged,
      sourceMode: mode,
      onlineFailed: onlineFailed,
      statusHint: hint,
    );
  }

  Future<({List<Map<String, dynamic>> places, bool failed})>
  _fetchOnlineWithFallback(String query, int limit) async {
    // 1. Prefer backend Pakistan-filtered geocoding endpoint
    final backendRes = await _queryBackendSearch(query, limit);
    if (!backendRes.failed) {
      return (
        places: rankPakistanPlaces(backendRes.places, query, limit),
        failed: false,
      );
    }

    // 2. If backend is unreachable, fall back directly to Nominatim (countrycodes=pk) + Photon (bbox + strict PK filter)
    final directResults = await Future.wait([
      _queryNominatimDirect(query, limit),
      _queryPhotonDirect(query, limit),
    ]);
    final nominatimRes = directResults[0];
    final photonRes = directResults[1];

    final combined = rankPakistanPlaces(
      [...nominatimRes.places, ...photonRes.places],
      query,
      limit,
    );
    final allFailed = nominatimRes.failed && photonRes.failed;
    return (places: combined, failed: allFailed);
  }

  Future<({List<Map<String, dynamic>> places, bool failed})>
  _queryBackendSearch(String query, int limit) async {
    try {
      dynamic decoded;
      if (ApiService.baseUrl.startsWith('local://')) {
        decoded = await ApiService.get(
          '/api/location/search',
          queryParameters: {'q': query, 'limit': limit.toString()},
        );
      } else {
        final uri = Uri.parse('${ApiService.baseUrl}/api/location/search').replace(
          queryParameters: {'q': query, 'limit': limit.toString()},
        );
        final resp = await _httpClient
            .get(uri)
            .timeout(const Duration(milliseconds: 3000));
        if (resp.statusCode >= 200 && resp.statusCode < 300) {
          decoded = jsonDecode(resp.body);
        }
      }
      if (decoded is Map && decoded['places'] is List) {
        final list = (decoded['places'] as List)
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m)..['source'] = 'online')
            .toList();
        final hasWarning = decoded['warning'] != null;
        return (places: list, failed: hasWarning && list.isEmpty);
      }
      return (places: const <Map<String, dynamic>>[], failed: true);
    } catch (_) {
      return (places: const <Map<String, dynamic>>[], failed: true);
    }
  }

  Future<({List<Map<String, dynamic>> places, bool failed})>
  _queryNominatimDirect(String query, int limit) async {
    try {
      final fetchLimit = math.min(math.max(limit * 3, 12), 25);
      final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
        'q': query,
        'countrycodes': 'pk',
        'viewbox': '60.87,37.15,77.84,23.63',
        'bounded': '1',
        'format': 'json',
        'addressdetails': '1',
        'accept-language': 'en',
        'limit': fetchLimit.toString(),
      });
      final resp = await _httpClient
          .get(
            uri,
            headers: const {
              'User-Agent': 'DailyVisitorApp/1.0 (dailyvisitor.fyp2@gmail.com)',
              'Accept-Language': 'en-US,en;q=0.9',
            },
          )
          .timeout(const Duration(milliseconds: 5000));
      if (resp.statusCode != 200) {
        return (places: const <Map<String, dynamic>>[], failed: true);
      }
      final decoded = jsonDecode(resp.body);
      if (decoded is! List) {
        return (places: const <Map<String, dynamic>>[], failed: false);
      }

      final mapped = <Map<String, dynamic>>[];
      for (final raw in decoded.whereType<Map>()) {
        final lat = double.tryParse(raw['lat']?.toString() ?? '');
        final lon = double.tryParse(raw['lon']?.toString() ?? '');
        if (lat == null || lon == null) continue;
        final addr = raw['address'] is Map ? raw['address'] as Map : const {};
        final displayName = (raw['display_name'] ?? '').toString().trim();
        final rawName = (raw['name'] ?? '').toString().trim();
        final name = rawName.isNotEmpty
            ? rawName
            : (displayName.isNotEmpty
                  ? displayName.split(',').first.trim()
                  : 'Selected Place');
        final city =
            (addr['city'] ??
                    addr['town'] ??
                    addr['municipality'] ??
                    addr['county'] ??
                    addr['state_district'] ??
                    addr['village'] ??
                    '')
                .toString()
                .trim();
        final area =
            (addr['suburb'] ??
                    addr['neighbourhood'] ??
                    addr['residential'] ??
                    addr['road'] ??
                    addr['quarter'] ??
                    addr['town'] ??
                    name)
                .toString()
                .trim();
        final province =
            (addr['state'] ?? addr['province'] ?? addr['region'] ?? '')
                .toString()
                .trim();
        final country = (addr['country'] ?? '').toString().trim();
        final countryCode = (addr['country_code'] ?? '')
            .toString()
            .trim()
            .toLowerCase();

        final candidate = <String, dynamic>{
          'place_id': raw['place_id']?.toString() ?? '$lat,$lon',
          'name': name,
          'display_name': displayName.isNotEmpty ? displayName : name,
          'latitude': lat,
          'longitude': lon,
          'type': (raw['type'] ?? raw['addresstype'] ?? 'place').toString(),
          'osm_class': (raw['class'] ?? '').toString(),
          'addresstype': (raw['addresstype'] ?? '').toString(),
          'importance': raw['importance'] ?? 0,
          'source': 'online',
          'address': {
            'country': country,
            'country_code': countryCode,
            'province': province,
            'city': city,
            'area': area,
            'title': name,
          },
        };
        if (isValidPakistanPlace(candidate)) {
          mapped.add(candidate);
        }
      }
      return (places: mapped, failed: false);
    } catch (_) {
      return (places: const <Map<String, dynamic>>[], failed: true);
    }
  }

  Future<({List<Map<String, dynamic>> places, bool failed})>
  _queryPhotonDirect(String query, int limit) async {
    try {
      final fetchLimit = math.min(math.max(limit * 3, 12), 20);
      final uri = Uri.https('photon.komoot.io', '/api/', {
        'q': query,
        'bbox': '60.87,23.63,77.84,37.15',
        'limit': fetchLimit.toString(),
        'lang': 'en',
      });
      final resp = await _httpClient
          .get(uri, headers: const {'User-Agent': 'DailyVisitorApp/1.0'})
          .timeout(const Duration(milliseconds: 4500));
      if (resp.statusCode != 200) {
        return (places: const <Map<String, dynamic>>[], failed: true);
      }
      final decoded = jsonDecode(resp.body);
      final features = decoded is Map ? decoded['features'] : null;
      if (features is! List) {
        return (places: const <Map<String, dynamic>>[], failed: false);
      }

      final pkOnly = <Map<String, dynamic>>[];
      for (final f in features.whereType<Map>()) {
        final props = f['properties'] is Map ? f['properties'] as Map : const {};
        final geom = f['geometry'] is Map ? f['geometry'] as Map : const {};
        final coords = geom['coordinates'];
        if (coords is! List || coords.length < 2) continue;
        final lon = double.tryParse(coords[0].toString());
        final lat = double.tryParse(coords[1].toString());
        if (lat == null || lon == null) continue;

        final name =
            (props['name'] ??
                    props['street'] ??
                    props['district'] ??
                    props['locality'] ??
                    props['city'] ??
                    'Selected Place')
                .toString()
                .trim();
        final city = (props['city'] ?? props['town'] ?? props['county'] ?? '')
            .toString()
            .trim();
        final area =
            (props['district'] ?? props['locality'] ?? props['street'] ?? name)
                .toString()
                .trim();
        final province = (props['state'] ?? '').toString().trim();
        final country = (props['country'] ?? '').toString().trim();
        final countryCode = (props['countrycode'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
        final displayParts = <String>[
          for (final v in [
            props['name'],
            props['street'],
            props['district'] ?? props['locality'],
            props['city'],
            props['state'],
            props['country'],
          ])
            if (v != null && v.toString().trim().isNotEmpty) v.toString().trim(),
        ];
        final uniqueParts = displayParts.toSet().toList();

        final candidate = <String, dynamic>{
          'place_id': props['osm_id'] != null
              ? 'photon_${props['osm_id']}'
              : 'photon_${lat.toStringAsFixed(5)},${lon.toStringAsFixed(5)}',
          'name': name,
          'display_name': uniqueParts.isNotEmpty ? uniqueParts.join(', ') : name,
          'latitude': lat,
          'longitude': lon,
          'type': (props['osm_value'] ?? props['osm_key'] ?? props['type'] ?? 'place')
              .toString(),
          'osm_class': (props['osm_key'] ?? '').toString(),
          'addresstype': (props['osm_value'] ?? '').toString(),
          'source': 'online',
          'address': {
            'country': country,
            'country_code': countryCode,
            'province': province,
            'city': city,
            'area': area,
            'title': name,
          },
        };

        // Strict Pakistan filter — never fall back to foreign/Indian results
        if (isValidPakistanPlace(candidate)) {
          pkOnly.add(candidate);
        }
      }

      return (
        places: rankPakistanPlaces(pkOnly, query, limit),
        failed: false,
      );
    } catch (_) {
      return (places: const <Map<String, dynamic>>[], failed: true);
    }
  }

  MapSearchResponse? _getCached(String key) {
    final entry = _cache.remove(key);
    if (entry == null) return null;
    if (DateTime.now().difference(entry.cachedAt) > _cacheTtl) {
      return null;
    }
    _cache[key] = entry;
    return entry.response;
  }

  void _setCached(String key, MapSearchResponse response) {
    if (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = _CachedSearchEntry(response, DateTime.now());
  }

  void dispose() {
    _httpClient.close();
  }
}
