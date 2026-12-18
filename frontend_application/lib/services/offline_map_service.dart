import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mbtiles/mbtiles.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart' as sq;
import 'package:vector_map_tiles/vector_map_tiles.dart';
import 'package:vector_map_tiles_mbtiles/vector_map_tiles_mbtiles.dart';

enum OfflineMapInitState {
  uninitialized,
  initializing,
  ready,
  unavailable,
  error,
}

class OfflineMapStatus {
  final OfflineMapInitState state;
  final String? databasePath;
  final String? errorMessage;
  final bool outsideOfflineCoverage;

  const OfflineMapStatus({
    required this.state,
    this.databasePath,
    this.errorMessage,
    this.outsideOfflineCoverage = false,
  });

  OfflineMapStatus copyWith({
    OfflineMapInitState? state,
    String? databasePath,
    String? errorMessage,
    bool? outsideOfflineCoverage,
  }) {
    return OfflineMapStatus(
      state: state ?? this.state,
      databasePath: databasePath ?? this.databasePath,
      errorMessage: errorMessage ?? this.errorMessage,
      outsideOfflineCoverage:
          outsideOfflineCoverage ?? this.outsideOfflineCoverage,
    );
  }
}

typedef SupportDirResolver = Future<Directory> Function();
typedef AssetInstaller = Future<bool> Function(
  String assetKey,
  String targetPath,
);

/// Manages the preloaded Punjab, Pakistan offline MBTiles SQLite database
/// stored permanently in app-private storage (never temporary cache).
class OfflineMapService {
  static const String defaultAssetKey = 'assets/map/punjab_pakistan.mbtiles';
  static const String defaultFileName = 'punjab_pakistan.mbtiles';
  static const MethodChannel _platformChannel = MethodChannel(
    'com.dailyvisitor/offline_map',
  );

  // Bundled offline MBTiles bounding box (Punjab province only)
  static const double punjabMinLon = 69.26175;
  static const double punjabMinLat = 27.70554;
  static const double punjabMaxLon = 75.38148;
  static const double punjabMaxLat = 34.01876;

  // Complete Pakistan bounding box (Punjab, Sindh, KPK, Balochistan, Islamabad, GB, AJK)
  static const double pakistanMinLon = 60.87;
  static const double pakistanMinLat = 23.63;
  static const double pakistanMaxLon = 77.84;
  static const double pakistanMaxLat = 37.15;
  static const int _maxCacheEntries = 2048;

  static final OfflineMapService instance = OfflineMapService();

  final SupportDirResolver? _supportDirResolver;
  final AssetInstaller? _customAssetInstaller;

  final ValueNotifier<OfflineMapStatus> statusNotifier = ValueNotifier(
    const OfflineMapStatus(state: OfflineMapInitState.uninitialized),
  );

  Future<bool>? _inFlightInit;
  MbTiles? _mbtiles;
  sq.Database? _indexDb;
  sq.PreparedStatement? _tileExistsStmt;
  sq.PreparedStatement? _offlineTokenSearchStmt;
  sq.PreparedStatement? _offlinePhraseSearchStmt;
  bool _hasOfflineSearchIndex = false;
  MbTilesVectorTileProvider? _vectorTileProvider;
  MbTilesMetadata? _metadata;
  String? _dbPath;
  int _minZoom = 0;
  int _maxZoom = 14;
  int? _cachedTileCount;

  // Bounded LRU cache of (z,x,y) -> exists locally so pan/zoom doesn't re-query SQLite repeatedly
  final LinkedHashMap<String, bool> _coverageCache =
      LinkedHashMap<String, bool>();

  OfflineMapService({
    SupportDirResolver? supportDirResolver,
    AssetInstaller? customAssetInstaller,
  }) : _supportDirResolver = supportDirResolver,
       _customAssetInstaller = customAssetInstaller;

  bool get isReady =>
      statusNotifier.value.state == OfflineMapInitState.ready &&
      _mbtiles != null &&
      _vectorTileProvider != null;

  bool get hasOfflineSearchIndex => isReady && _hasOfflineSearchIndex;

  VectorTileProvider? get vectorTileProvider => _vectorTileProvider;
  MbTilesMetadata? get metadata => _metadata;
  String? get databasePath => _dbPath;
  int get minZoom => _minZoom;
  int get maxZoom => _maxZoom;

  /// Initializes the local Punjab MBTiles database idempotently.
  /// Safe to call concurrently from main() and multiple map screens.
  Future<bool> ensureInitialized({
    String assetKey = defaultAssetKey,
    String? overrideDatabasePath,
  }) {
    if (isReady) {
      return Future<bool>.value(true);
    }
    _inFlightInit ??= _performInitialize(
      assetKey: assetKey,
      overrideDatabasePath: overrideDatabasePath,
    );
    return _inFlightInit!;
  }

  Future<bool> _performInitialize({
    required String assetKey,
    String? overrideDatabasePath,
  }) async {
    statusNotifier.value = statusNotifier.value.copyWith(
      state: OfflineMapInitState.initializing,
      errorMessage: null,
    );

    try {
      final String targetPath;
      if (overrideDatabasePath != null && overrideDatabasePath.isNotEmpty) {
        targetPath = overrideDatabasePath;
      } else {
        final supportDir =
            await (_supportDirResolver ?? getApplicationSupportDirectory)();
        final offlineDir = Directory(p.join(supportDir.path, 'offline_maps'));
        if (!offlineDir.existsSync()) {
          offlineDir.createSync(recursive: true);
        }
        targetPath = p.join(offlineDir.path, defaultFileName);
      }

      final dbFile = File(targetPath);
      final needsInstall =
          !_isValidSqliteFile(dbFile) ||
          (overrideDatabasePath == null &&
              _customAssetInstaller == null &&
              !_hasSearchIndexTable(dbFile));
      if (needsInstall) {
        final installed = await _installBundledDataset(assetKey, targetPath);
        if (!installed || !_isValidSqliteFile(dbFile)) {
          statusNotifier.value = statusNotifier.value.copyWith(
            state: OfflineMapInitState.unavailable,
            errorMessage: 'Offline Punjab map dataset is not available.',
          );
          _inFlightInit = null;
          return false;
        }
      }

      await _openDatabase(targetPath);
      statusNotifier.value = statusNotifier.value.copyWith(
        state: OfflineMapInitState.ready,
        databasePath: targetPath,
        errorMessage: null,
      );
      return true;
    } catch (e) {
      statusNotifier.value = statusNotifier.value.copyWith(
        state: OfflineMapInitState.error,
        errorMessage: e.toString(),
      );
      _inFlightInit = null;
      return false;
    }
  }

  Future<bool> _installBundledDataset(
    String assetKey,
    String targetPath,
  ) async {
    if (_customAssetInstaller != null) {
      return _customAssetInstaller(assetKey, targetPath);
    }

    // Prefer streaming copy via Android MethodChannel (64 KB buffer, off UI thread)
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final copiedBytes = await _platformChannel.invokeMethod<int>(
          'copyAssetToFile',
          <String, dynamic>{'assetKey': assetKey, 'targetPath': targetPath},
        );
        if (copiedBytes != null && copiedBytes > 0) {
          return true;
        }
      } on MissingPluginException {
        // Fallback to Dart rootBundle below (e.g. desktop or unit tests)
      } on PlatformException catch (e) {
        if (e.code == 'INSUFFICIENT_STORAGE') {
          throw FileSystemException(
            e.message ?? 'Insufficient storage for offline map.',
            targetPath,
          );
        }
        // Fallback below if another asset lookup issue occurred
      }
    }

    // Dart asset fallback (chunked write to .tmp then atomic rename)
    try {
      final data = await rootBundle.load(assetKey);
      final targetFile = File(targetPath);
      if (!targetFile.parent.existsSync()) {
        targetFile.parent.createSync(recursive: true);
      }
      final tmpFile = File('$targetPath.tmp');
      if (tmpFile.existsSync()) {
        tmpFile.deleteSync();
      }
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final sink = tmpFile.openWrite();
      const chunkSize = 256 * 1024;
      for (int offset = 0; offset < bytes.length; offset += chunkSize) {
        final end = math.min(offset + chunkSize, bytes.length);
        sink.add(bytes.sublist(offset, end));
        if (offset % (chunkSize * 8) == 0) {
          await sink.flush();
        }
      }
      await sink.flush();
      await sink.close();

      if (targetFile.existsSync()) {
        targetFile.deleteSync();
      }
      tmpFile.renameSync(targetPath);
      return true;
    } on FlutterError {
      return false;
    }
  }

  bool _hasSearchIndexTable(File file) {
    sq.Database? tempDb;
    try {
      tempDb = sq.sqlite3.open(file.path, mode: sq.OpenMode.readOnly);
      return tempDb
          .select(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'offline_places' LIMIT 1",
          )
          .isNotEmpty;
    } catch (_) {
      return false;
    } finally {
      tempDb?.close();
    }
  }

  bool _isValidSqliteFile(File file) {
    if (!file.existsSync()) return false;
    final len = file.lengthSync();
    if (len < 4096) return false;
    RandomAccessFile? raf;
    try {
      raf = file.openSync(mode: FileMode.read);
      final header = raf.readSync(16);
      final headerStr = ascii.decode(header, allowInvalid: true);
      return headerStr.startsWith('SQLite format 3');
    } catch (_) {
      return false;
    } finally {
      raf?.closeSync();
    }
  }

  Future<void> _openDatabase(String path) async {
    _closeInternal();
    final mbtiles = MbTiles(path: path, gzip: true);
    final meta = mbtiles.getMetadata();

    final indexDb = sq.sqlite3.open(path, mode: sq.OpenMode.readOnly);
    final hasShallow = indexDb
        .select(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'tiles_shallow' LIMIT 1",
        )
        .isNotEmpty;
    final tileTable = hasShallow ? 'tiles_shallow' : 'tiles';
    final stmt = indexDb.prepare(
      'SELECT 1 FROM $tileTable WHERE zoom_level = ? AND tile_column = ? AND tile_row = ? LIMIT 1',
      persistent: true,
    );

    final hasPlaces = indexDb
        .select(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'offline_places' LIMIT 1",
        )
        .isNotEmpty;
    final hasTokens = indexDb
        .select(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'offline_place_tokens' LIMIT 1",
        )
        .isNotEmpty;

    sq.PreparedStatement? offlineSearchStmt;
    sq.PreparedStatement? offlinePhraseStmt;
    if (hasPlaces && hasTokens) {
      offlineSearchStmt = indexDb.prepare(
        '''
        SELECT DISTINCT p.id, p.name, p.name_norm, p.category, p.city_context, p.lat, p.lon, p.rank_score
        FROM offline_place_tokens t
        JOIN offline_places p ON p.id = t.place_id
        WHERE t.token >= ? AND t.token < ?
        ORDER BY p.rank_score DESC
        LIMIT 300
        ''',
        persistent: true,
      );
      offlinePhraseStmt = indexDb.prepare(
        '''
        SELECT id, name, name_norm, category, city_context, lat, lon, rank_score
        FROM offline_places
        WHERE name_norm LIKE ?
        ORDER BY rank_score DESC
        LIMIT 60
        ''',
        persistent: true,
      );
    }

    _dbPath = path;
    _mbtiles = mbtiles;
    _metadata = meta;
    _minZoom = (meta.minZoom ?? 0).truncate();
    _maxZoom = (meta.maxZoom ?? 14).truncate();
    _indexDb = indexDb;
    _tileExistsStmt = stmt;
    _offlineTokenSearchStmt = offlineSearchStmt;
    _offlinePhraseSearchStmt = offlinePhraseStmt;
    _hasOfflineSearchIndex = offlineSearchStmt != null;
    _vectorTileProvider = MbTilesVectorTileProvider(
      mbtiles: mbtiles,
      minimumZoom: _minZoom,
      maximumZoom: _maxZoom,
    );
    _coverageCache.clear();
    _cachedTileCount = null;
  }

  int getTileCount() {
    if (_cachedTileCount != null) return _cachedTileCount!;
    final db = _indexDb;
    if (db == null) return 0;
    try {
      final hasShallow = db
          .select(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'tiles_shallow' LIMIT 1",
          )
          .isNotEmpty;
      final table = hasShallow ? 'tiles_shallow' : 'tiles';
      final row = db.select('SELECT COUNT(*) AS cnt FROM $table').first;
      _cachedTileCount = (row['cnt'] as int?) ?? 0;
      return _cachedTileCount!;
    } catch (_) {
      return 0;
    }
  }

  /// Reads raw decompressed MVT tile bytes at XYZ coordinates (for verification/tests).
  Uint8List? readTileXyz(int z, int x, int yXyz) {
    final mbtiles = _mbtiles;
    if (mbtiles == null) return null;
    final yTms = ((1 << z) - 1) - yXyz;
    return mbtiles.getTile(z: z, x: x, y: yTms);
  }

  /// Checks quickly via geographic bounds + indexed SQLite primary key whether
  /// local offline Punjab MBTiles covers the given XYZ tile coordinate.
  /// Above [_maxZoom], checks the ancestor tile at [_maxZoom] because vector tiles overzoom seamlessly.
  bool coversTile(int z, int x, int yXyz) {
    if (!isReady || _tileExistsStmt == null) return false;
    if (z < _minZoom) return false;

    final int lookupZ;
    final int lookupX;
    final int lookupY;
    if (z > _maxZoom) {
      final shift = z - _maxZoom;
      lookupZ = _maxZoom;
      lookupX = x >> shift;
      lookupY = yXyz >> shift;
    } else {
      lookupZ = z;
      lookupX = x;
      lookupY = yXyz;
    }

    if (!_tileIntersectsPunjabBounds(lookupZ, lookupX, lookupY)) {
      return false;
    }

    final cacheKey = '$lookupZ/$lookupX/$lookupY';
    final cached = _coverageCache.remove(cacheKey);
    if (cached != null) {
      _coverageCache[cacheKey] = cached;
      return cached;
    }

    final tmsY = ((1 << lookupZ) - 1) - lookupY;
    bool exists = false;
    try {
      final rs = _tileExistsStmt!.select([lookupZ, lookupX, tmsY]);
      exists = rs.isNotEmpty;
    } catch (_) {
      exists = false;
    }

    if (_coverageCache.length >= _maxCacheEntries) {
      _coverageCache.remove(_coverageCache.keys.first);
    }
    _coverageCache[cacheKey] = exists;
    return exists;
  }

  bool coversCoordinate(LatLng point) {
    if (!isReady) return false;
    final bounds = _metadata?.bounds;
    final minLon = bounds?.left ?? punjabMinLon;
    final minLat = bounds?.bottom ?? punjabMinLat;
    final maxLon = bounds?.right ?? punjabMaxLon;
    final maxLat = bounds?.top ?? punjabMaxLat;

    if (point.longitude < minLon ||
        point.longitude > maxLon ||
        point.latitude < minLat ||
        point.latitude > maxLat) {
      return false;
    }

    final z = _maxZoom.clamp(0, 14);
    final x = ((point.longitude + 180.0) / 360.0 * (1 << z)).floor();
    final rad = point.latitude * math.pi / 180.0;
    final y =
        ((1.0 -
                    math.log(math.tan(rad) + 1.0 / math.cos(rad)) /
                        math.pi) /
                2.0 *
                (1 << z))
            .floor();
    return coversTile(z, x, y);
  }

  bool _tileIntersectsPunjabBounds(int z, int x, int yXyz) {
    final bounds = _metadata?.bounds;
    final minLon = bounds?.left ?? punjabMinLon;
    final minLat = bounds?.bottom ?? punjabMinLat;
    final maxLon = bounds?.right ?? punjabMaxLon;
    final maxLat = bounds?.top ?? punjabMaxLat;

    final n = (1 << z).toDouble();
    final tileWest = x / n * 360.0 - 180.0;
    final tileEast = (x + 1) / n * 360.0 - 180.0;

    final latNorthRad = math.atan(
      _sinh(math.pi * (1.0 - 2.0 * yXyz / n)),
    );
    final latSouthRad = math.atan(
      _sinh(math.pi * (1.0 - 2.0 * (yXyz + 1) / n)),
    );
    final tileNorth = latNorthRad * 180.0 / math.pi;
    final tileSouth = latSouthRad * 180.0 / math.pi;

    return tileEast >= minLon &&
        tileWest <= maxLon &&
        tileNorth >= minLat &&
        tileSouth <= maxLat;
  }

  double _sinh(double x) => (math.exp(x) - math.exp(-x)) / 2.0;

  void notifyOutsideOfflineCoverage(bool isMissing) {
    if (statusNotifier.value.outsideOfflineCoverage != isMissing) {
      statusNotifier.value = statusNotifier.value.copyWith(
        outsideOfflineCoverage: isMissing,
      );
    }
  }

  /// Queries the indexed Punjab SQLite places/roads/POIs table offline.
  /// Handles partial prefixes, multi-word queries, case-insensitivity, and common spelling variations.
  Future<List<Map<String, dynamic>>> searchOfflinePlaces(
    String rawQuery, {
    int limit = 8,
  }) async {
    final stmt = _offlineTokenSearchStmt;
    if (!isReady || !_hasOfflineSearchIndex || stmt == null) {
      return const [];
    }

    final normQuery = _normalizeSearchQuery(rawQuery);
    if (normQuery.length < 2) return const [];

    final tokens = normQuery
        .split(' ')
        .where((t) => t.length >= 2)
        .toList(growable: false);
    if (tokens.isEmpty) return const [];

    // Use the longest / most specific token first for fast indexed B-tree prefix scan
    final sortedTokens = List<String>.from(tokens)
      ..sort((a, b) => b.length.compareTo(a.length));
    final anchorTok = sortedTokens.first;
    final anchorPhonetic = _phoneticNorm(anchorTok);

    final candidates = <int, Map<String, dynamic>>{};
    try {
      // Exact/phrase match first so multi-word streets/markets ("Mall Road", "Liberty Market") always surface
      if (_offlinePhraseSearchStmt != null) {
        final phraseRows = _offlinePhraseSearchStmt!.select(['%$normQuery%']);
        for (final r in phraseRows) {
          final id = r['id'] as int;
          candidates[id] = {
            'id': id,
            'name': r['name'] as String,
            'name_norm': r['name_norm'] as String,
            'category': r['category'] as String,
            'city_context': r['city_context'] as String,
            'lat': (r['lat'] as num).toDouble(),
            'lon': (r['lon'] as num).toDouble(),
            'rank_score': (r['rank_score'] as num).toInt(),
          };
        }
      }
      for (final qTok in <String>{anchorTok, anchorPhonetic}) {
        final rows = stmt.select([qTok, '$qTok\uffff']);
        for (final r in rows) {
          final id = r['id'] as int;
          if (!candidates.containsKey(id)) {
            candidates[id] = {
              'id': id,
              'name': r['name'] as String,
              'name_norm': r['name_norm'] as String,
              'category': r['category'] as String,
              'city_context': r['city_context'] as String,
              'lat': (r['lat'] as num).toDouble(),
              'lon': (r['lon'] as num).toDouble(),
              'rank_score': (r['rank_score'] as num).toInt(),
            };
          }
        }
      }
    } catch (_) {
      return const [];
    }

    if (candidates.length < limit && anchorTok.length >= 4) {
      // Fallback prefix scan on first 3 chars for minor spelling variations
      final shortPrefix = anchorTok.substring(0, 3);
      try {
        final rows = stmt.select([shortPrefix, '$shortPrefix\uffff']);
        for (final r in rows) {
          final id = r['id'] as int;
          candidates[id] = {
            'id': id,
            'name': r['name'] as String,
            'name_norm': r['name_norm'] as String,
            'category': r['category'] as String,
            'city_context': r['city_context'] as String,
            'lat': (r['lat'] as num).toDouble(),
            'lon': (r['lon'] as num).toDouble(),
            'rank_score': (r['rank_score'] as num).toInt(),
          };
        }
      } catch (_) {}
    }

    final scored = <MapEntry<int, Map<String, dynamic>>>[];
    for (final row in candidates.values) {
      final nameNorm = row['name_norm'] as String;
      final cityCtx = row['city_context'] as String;
      final cityNorm = _normalizeSearchQuery(cityCtx);
      final combinedNorm = '$nameNorm $cityNorm';
      final combinedPh = _phoneticNorm(combinedNorm);

      int matchCount = 0;
      for (final tok in tokens) {
        final phTok = _phoneticNorm(tok);
        if (combinedNorm.contains(tok) || combinedPh.contains(phTok)) {
          matchCount++;
        } else if (tok.length >= 4 && _hasCloseToken(combinedNorm, tok)) {
          matchCount++;
        }
      }

      // Multi-word queries require matching at least 1 anchor token and strongly prefer matching all tokens
      if (matchCount == 0) continue;
      if (tokens.length >= 2 && matchCount < tokens.length && !nameNorm.contains(normQuery)) {
        // Still allow partial match at lower priority only when nothing else matches
        if (matchCount < (tokens.length / 2).ceil()) continue;
      }

      int totalScore = row['rank_score'] as int;
      totalScore += matchCount * 55;
      if (matchCount == tokens.length) totalScore += 80;
      if (nameNorm == normQuery) {
        totalScore += 220;
      } else if (nameNorm.startsWith(normQuery)) {
        totalScore += 130;
      } else if (nameNorm.contains(normQuery)) {
        totalScore += 90;
      }

      final name = row['name'] as String;
      final cat = row['category'] as String;
      final lat = row['lat'] as double;
      final lon = row['lon'] as double;
      final displayParts = <String>[
        name,
        if (cityCtx.isNotEmpty && cityCtx.toLowerCase() != name.toLowerCase()) cityCtx,
        'Punjab, Pakistan',
      ];

      scored.add(
        MapEntry(totalScore, {
          'place_id': 'offline_${row['id']}',
          'name': name,
          'display_name': displayParts.join(', '),
          'latitude': lat,
          'longitude': lon,
          'type': cat,
          'source': 'offline',
          'address': {
            'country': 'Pakistan',
            'province': 'Punjab',
            'city': cat == 'city' ? name : cityCtx,
            'area': name,
            'title': name,
          },
        }),
      );
    }

    scored.sort((a, b) => b.key.compareTo(a.key));

    final deduped = <Map<String, dynamic>>[];
    for (final entry in scored) {
      final cand = entry.value;
      final candLat = cand['latitude'] as double;
      final candLon = cand['longitude'] as double;
      final candName = (cand['name'] as String).toLowerCase();
      final dup = deduped.any(
        (m) =>
            (m['name'] as String).toLowerCase() == candName &&
            ((m['latitude'] as double) - candLat).abs() < 0.004 &&
            ((m['longitude'] as double) - candLon).abs() < 0.004,
      );
      if (!dup) {
        deduped.add(cand);
        if (deduped.length >= limit) break;
      }
    }
    return deduped;
  }

  String _normalizeSearchQuery(String input) {
    return input
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  String _phoneticNorm(String input) {
    return input
        .toLowerCase()
        .replaceAll('aa', 'a')
        .replaceAll('ee', 'i')
        .replaceAll('oo', 'u')
        .replaceAll('ph', 'f')
        .replaceAll('q', 'k');
  }

  bool _hasCloseToken(String haystack, String tok) {
    for (final word in haystack.split(' ')) {
      if ((word.length - tok.length).abs() > 2 || word.length < 3) continue;
      if (_levenshteinWithin1Or2(word, tok)) return true;
    }
    return false;
  }

  bool _levenshteinWithin1Or2(String a, String b) {
    final maxDist = a.length >= 6 ? 2 : 1;
    final m = a.length;
    final n = b.length;
    var prev = List<int>.generate(n + 1, (j) => j);
    for (int i = 1; i <= m; i++) {
      final curr = List<int>.filled(n + 1, 0);
      curr[0] = i;
      int rowMin = curr[0];
      for (int j = 1; j <= n; j++) {
        final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
        final val = math.min(
          math.min(curr[j - 1] + 1, prev[j] + 1),
          prev[j - 1] + cost,
        );
        curr[j] = val;
        if (val < rowMin) rowMin = val;
      }
      if (rowMin > maxDist) return false;
      prev = curr;
    }
    return prev[n] <= maxDist;
  }

  void _closeInternal() {
    try {
      _offlinePhraseSearchStmt?.close();
    } catch (_) {}
    try {
      _offlineTokenSearchStmt?.close();
    } catch (_) {}
    try {
      _tileExistsStmt?.close();
    } catch (_) {}
    try {
      _indexDb?.close();
    } catch (_) {}
    try {
      _mbtiles?.close();
    } catch (_) {}
    _tileExistsStmt = null;
    _offlineTokenSearchStmt = null;
    _offlinePhraseSearchStmt = null;
    _hasOfflineSearchIndex = false;
    _indexDb = null;
    _mbtiles = null;
    _vectorTileProvider = null;
    _metadata = null;
    _coverageCache.clear();
    _cachedTileCount = null;
  }

  @visibleForTesting
  void resetForTesting() {
    _closeInternal();
    _dbPath = null;
    _inFlightInit = null;
    statusNotifier.value = const OfflineMapStatus(
      state: OfflineMapInitState.uninitialized,
    );
  }

  void dispose() {
    _closeInternal();
    _inFlightInit = null;
  }
}
