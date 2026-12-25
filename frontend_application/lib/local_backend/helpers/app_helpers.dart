import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

class AppClockStateData {
  final int settingId;
  final int referenceAppUtcMs;
  final int serverUpdatedAtUtcMs;
  final String timezone;
  final int version;
  final int? updatedByUserId;
  final String? updatedByRole;
  final String? updatedAtIso;

  const AppClockStateData({
    required this.settingId,
    required this.referenceAppUtcMs,
    required this.serverUpdatedAtUtcMs,
    required this.timezone,
    required this.version,
    this.updatedByUserId,
    this.updatedByRole,
    this.updatedAtIso,
  });
}

class AppClockHelper {
  static const String appTimezone = 'Asia/Karachi';
  static const int pktOffsetMs = 5 * 60 * 60 * 1000;

  static AppClockStateData? _cachedState;

  static void resetCache() {
    _cachedState = null;
  }

  static String toPktIsoString(int utcMs) {
    final pkt = DateTime.fromMillisecondsSinceEpoch(utcMs + pktOffsetMs, isUtc: true);
    final y = pkt.year.toString().padLeft(4, '0');
    final m = pkt.month.toString().padLeft(2, '0');
    final d = pkt.day.toString().padLeft(2, '0');
    final hh = pkt.hour.toString().padLeft(2, '0');
    final mm = pkt.minute.toString().padLeft(2, '0');
    final ss = pkt.second.toString().padLeft(2, '0');
    return '$y-$m-${d}T$hh:$mm:$ss+05:00';
  }

  static String toPktDateString(int utcMs) {
    final pkt = DateTime.fromMillisecondsSinceEpoch(utcMs + pktOffsetMs, isUtc: true);
    final y = pkt.year.toString().padLeft(4, '0');
    final m = pkt.month.toString().padLeft(2, '0');
    final d = pkt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static String toPktTimeString(int utcMs) {
    final pkt = DateTime.fromMillisecondsSinceEpoch(utcMs + pktOffsetMs, isUtc: true);
    final hh = pkt.hour.toString().padLeft(2, '0');
    final mm = pkt.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  static int? parseAppDateTimeToUtcMs(dynamic input) {
    if (input is DateTime) {
      return input.toUtc().millisecondsSinceEpoch;
    }
    if (input is num && input.isFinite) {
      return input.toInt();
    }
    if (input is! String) return null;
    final raw = input.trim();
    if (raw.isEmpty) return null;

    if (RegExp(r'[zZ]$|[+-]\d{2}:?\d{2}$').hasMatch(raw)) {
      final dt = DateTime.tryParse(raw);
      return dt?.toUtc().millisecondsSinceEpoch;
    }

    final m = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})(?:[T\s](\d{2}):(\d{2})(?::(\d{2}))?)?$',
    ).firstMatch(raw);
    if (m == null) {
      final dt = DateTime.tryParse(raw);
      return dt?.toUtc().millisecondsSinceEpoch;
    }

    final year = int.parse(m.group(1)!);
    final month = int.parse(m.group(2)!);
    final day = int.parse(m.group(3)!);
    final hour = m.group(4) != null ? int.parse(m.group(4)!) : 0;
    final minute = m.group(5) != null ? int.parse(m.group(5)!) : 0;
    final second = m.group(6) != null ? int.parse(m.group(6)!) : 0;

    if (month < 1 ||
        month > 12 ||
        day < 1 ||
        day > 31 ||
        hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59 ||
        second < 0 ||
        second > 59) {
      return null;
    }

    final check = DateTime.utc(year, month, day, hour, minute, second);
    if (check.year != year || check.month != month || check.day != day) {
      return null;
    }
    return check.millisecondsSinceEpoch - pktOffsetMs;
  }

  static AppClockStateData _normalizeRowToState(Map<String, dynamic> row) {
    final refDt = DateTime.parse(row['reference_app_datetime_utc'].toString()).toUtc();
    final srvDt = DateTime.parse(row['server_updated_at_utc'].toString()).toUtc();
    return AppClockStateData(
      settingId: (row['setting_id'] as int?) ?? 1,
      referenceAppUtcMs: refDt.millisecondsSinceEpoch,
      serverUpdatedAtUtcMs: srvDt.millisecondsSinceEpoch,
      timezone: (row['timezone'] as String?) ?? appTimezone,
      version: (row['version'] as int?) ?? 1,
      updatedByUserId: row['updated_by_user_id'] as int?,
      updatedByRole: row['updated_by_role'] as String?,
      updatedAtIso: row['updated_at']?.toString(),
    );
  }

  static Map<String, dynamic> _computeEffectiveSnapshot(AppClockStateData? state) {
    final serverNowUtcMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final activeState = state ??
        AppClockStateData(
          settingId: 1,
          referenceAppUtcMs: serverNowUtcMs,
          serverUpdatedAtUtcMs: serverNowUtcMs,
          timezone: appTimezone,
          version: 0,
          updatedAtIso: DateTime.fromMillisecondsSinceEpoch(serverNowUtcMs, isUtc: true).toIso8601String(),
        );

    final elapsedMs = (serverNowUtcMs - activeState.serverUpdatedAtUtcMs).clamp(0, 1 << 62);
    final effectiveAppUtcMs = activeState.referenceAppUtcMs + elapsedMs;

    return {
      'setting_id': activeState.settingId,
      'timezone': activeState.timezone,
      'version': activeState.version,
      'reference_app_utc_ms': activeState.referenceAppUtcMs,
      'reference_app_datetime': toPktIsoString(activeState.referenceAppUtcMs),
      'server_updated_at_utc_ms': activeState.serverUpdatedAtUtcMs,
      'server_now_utc_ms': serverNowUtcMs,
      'effective_app_utc_ms': effectiveAppUtcMs,
      'effective_app_datetime': toPktIsoString(effectiveAppUtcMs),
      'app_date': toPktDateString(effectiveAppUtcMs),
      'app_time': toPktTimeString(effectiveAppUtcMs),
      'updated_by_user_id': activeState.updatedByUserId,
      'updated_by_role': activeState.updatedByRole,
      'updated_at': activeState.updatedAtIso,
    };
  }

  static Map<String, dynamic> getAppClockSnapshot(Database? db) {
    if (db != null) {
      final res = db.select(
        '''
        SELECT setting_id, reference_app_datetime_utc, server_updated_at_utc,
               timezone, version, updated_by_user_id, updated_by_role, updated_at
        FROM AppSettings WHERE setting_id = 1 LIMIT 1;
        ''',
      );
      if (res.isNotEmpty) {
        _cachedState = _normalizeRowToState(res.first);
      } else {
        final nowIso = DateTime.now().toUtc().toIso8601String();
        db.execute(
          '''
          INSERT INTO AppSettings (
            setting_id, reference_app_datetime_utc, server_updated_at_utc,
            timezone, version, updated_by_user_id, updated_by_role, updated_at
          ) VALUES (1, ?, ?, 'Asia/Karachi', 1, NULL, 'SYSTEM', ?);
          ''',
          [nowIso, nowIso, nowIso],
        );
        final inserted = db.select('SELECT * FROM AppSettings WHERE setting_id = 1 LIMIT 1;');
        if (inserted.isNotEmpty) {
          _cachedState = _normalizeRowToState(inserted.first);
        }
      }
    }
    return _computeEffectiveSnapshot(_cachedState);
  }

  static Map<String, dynamic> getCachedClockSnapshot() {
    return _computeEffectiveSnapshot(_cachedState);
  }

  static DateTime getAppNow([Database? db]) {
    final snap = db != null ? getAppClockSnapshot(db) : getCachedClockSnapshot();
    return DateTime.fromMillisecondsSinceEpoch(snap['effective_app_utc_ms'] as int, isUtc: true);
  }

  static String getAppTodayDateString([Database? db]) {
    final snap = db != null ? getAppClockSnapshot(db) : getCachedClockSnapshot();
    return snap['app_date'] as String;
  }

  static String getAppTimeString([Database? db]) {
    final snap = db != null ? getAppClockSnapshot(db) : getCachedClockSnapshot();
    return snap['app_time'] as String;
  }

  static String getAppDateStr([Database? db]) => getAppTodayDateString(db);

  static String getAppNowIso([Database? db]) {
    final snap = db != null ? getAppClockSnapshot(db) : getCachedClockSnapshot();
    return snap['effective_app_datetime'] as String;
  }

  static Map<String, dynamic> updateAppDateTime(
    Database db, {
    required int targetUtcMs,
    int? userId,
    String? role,
  }) {
    final serverNowIso = DateTime.now().toUtc().toIso8601String();
    final refIso = DateTime.fromMillisecondsSinceEpoch(targetUtcMs, isUtc: true).toIso8601String();
    final normRole = role?.toString().toUpperCase().trim();

    db.execute(
      '''
      UPDATE AppSettings
      SET reference_app_datetime_utc = ?,
          server_updated_at_utc = ?,
          timezone = ?,
          version = version + 1,
          updated_by_user_id = ?,
          updated_by_role = ?,
          updated_at = ?
      WHERE setting_id = 1;
      ''',
      [refIso, serverNowIso, appTimezone, userId, normRole, serverNowIso],
    );

    final res = db.select('SELECT * FROM AppSettings WHERE setting_id = 1 LIMIT 1;');
    if (res.isNotEmpty) {
      _cachedState = _normalizeRowToState(res.first);
    }
    return _computeEffectiveSnapshot(_cachedState);
  }
}

class GeoHelper {
  static double? calculateDistanceKm(
    dynamic lat1,
    dynamic lon1,
    dynamic lat2,
    dynamic lon2,
  ) {
    if (lat1 == null || lon1 == null || lat2 == null || lon2 == null) {
      return null;
    }
    final nLat1 = double.tryParse(lat1.toString());
    final nLon1 = double.tryParse(lon1.toString());
    final nLat2 = double.tryParse(lat2.toString());
    final nLon2 = double.tryParse(lon2.toString());
    if (nLat1 == null || nLon1 == null || nLat2 == null || nLon2 == null) {
      return null;
    }

    const earthRadiusKm = 6371.0;
    final dLat = _toRad(nLat2 - nLat1);
    final dLon = _toRad(nLon2 - nLon1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_toRad(nLat1)) *
            math.cos(_toRad(nLat2)) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return double.parse((earthRadiusKm * c).toStringAsFixed(1));
  }

  static int? calculateDistanceMeters(
    dynamic lat1,
    dynamic lon1,
    dynamic lat2,
    dynamic lon2,
  ) {
    if (lat1 == null || lon1 == null || lat2 == null || lon2 == null) {
      return null;
    }
    final nLat1 = double.tryParse(lat1.toString());
    final nLon1 = double.tryParse(lon1.toString());
    final nLat2 = double.tryParse(lat2.toString());
    final nLon2 = double.tryParse(lon2.toString());
    if (nLat1 == null || nLon1 == null || nLat2 == null || nLon2 == null) {
      return null;
    }

    const earthRadiusMeters = 6371000.0;
    final dLat = _toRad(nLat2 - nLat1);
    final dLon = _toRad(nLon2 - nLon1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_toRad(nLat1)) *
            math.cos(_toRad(nLat2)) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return (earthRadiusMeters * c).round();
  }

  static double _toRad(double deg) => (deg * math.pi) / 180.0;

  static String getDayNameFromDateString(String dateStr) {
    final clean = dateStr.length >= 10 ? dateStr.substring(0, 10) : dateStr;
    final parts = clean.split('-').map(int.tryParse).toList();
    if (parts.length < 3 || parts.any((e) => e == null)) return '';
    final dt = DateTime.utc(parts[0]!, parts[1]!, parts[2]!);
    const days = [
      'Sunday',
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
    ];
    return days[dt.weekday % 7];
  }

  static String getPakistanDateString([DateTime? date]) {
    if (date != null) {
      return AppClockHelper.toPktDateString(date.toUtc().millisecondsSinceEpoch);
    }
    return AppClockHelper.getAppTodayDateString();
  }

  static String getPakistanTimeString([DateTime? date]) {
    if (date != null) {
      return AppClockHelper.toPktTimeString(date.toUtc().millisecondsSinceEpoch);
    }
    return AppClockHelper.getAppTimeString();
  }

  static String normalizeTimeHHmm(dynamic val, String fallback) {
    if (val == null) return fallback;
    if (val is DateTime) {
      final u = val.toUtc();
      return '${u.hour.toString().padLeft(2, '0')}:${u.minute.toString().padLeft(2, '0')}';
    }
    final s = val.toString().trim();
    final match = RegExp(r'(\d{1,2}):(\d{2})').firstMatch(s);
    if (match == null) return fallback;
    return '${match.group(1)!.padLeft(2, '0')}:${match.group(2)!}';
  }

  static bool isCurrentTimeInWindow(
    String? currentTimeStr,
    String? fromTime,
    String? toTime,
  ) {
    if (currentTimeStr == null || fromTime == null || toTime == null) {
      return false;
    }
    final fromHHmm = normalizeTimeHHmm(fromTime, '06:00');
    final toHHmm = normalizeTimeHHmm(toTime, '10:00');
    final crossesMidnight = toHHmm.compareTo(fromHHmm) < 0;
    if (!crossesMidnight) {
      return currentTimeStr.compareTo(fromHHmm) >= 0 &&
          currentTimeStr.compareTo(toHHmm) <= 0;
    }
    return currentTimeStr.compareTo(fromHHmm) >= 0 ||
        currentTimeStr.compareTo(toHHmm) <= 0;
  }
}

class LocalMediaHelper {
  static const int maxProfileImageBytes = 5 * 1024 * 1024;
  static const Set<String> allowedExtensions = {'.jpg', '.jpeg', '.png'};

  static String? _customRootDir;
  static String? _cachedDocsDir;

  /// Allows tests to override the local media storage root directory.
  static void setCustomRootDirForTest(String? dirPath) {
    _customRootDir = dirPath;
  }

  /// Caches the app documents directory path for synchronous URL resolution.
  static void setCachedDocsDir(String? dirPath) {
    _cachedDocsDir = dirPath;
  }

  /// Synchronously resolves a `/uploads/profiles/...` path to a local filesystem path
  /// when the documents directory has been cached.
  static String? resolveLocalPathSync(String? publicOrRelativePath) {
    if (publicOrRelativePath == null || publicOrRelativePath.isEmpty) return null;
    final root = _customRootDir ?? _cachedDocsDir;
    if (root == null) return null;
    final normalized = publicOrRelativePath.replaceAll('\\', '/');
    final fileName = p.basename(normalized);
    if (fileName.isEmpty) return null;
    return p.join(root, 'uploads', 'profiles', fileName);
  }

  static Future<Directory> _getProfilesDir() async {
    final String basePath;
    if (_customRootDir != null) {
      basePath = _customRootDir!;
    } else {
      final docs = await getApplicationDocumentsDirectory();
      basePath = docs.path;
    }
    final dir = Directory(p.join(basePath, 'uploads', 'profiles'));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  static bool isValidImageMagicBytes(Uint8List bytes) {
    if (bytes.length < 4) return false;
    final isJpeg = bytes[0] == 0xff && bytes[1] == 0xd8 && bytes[2] == 0xff;
    final isPng = bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4e &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0d &&
        bytes[5] == 0x0a &&
        bytes[6] == 0x1a &&
        bytes[7] == 0x0a;
    return isJpeg || isPng;
  }

  static String? normalizeExtension(String? filename, Uint8List bytes) {
    final ext = p.extension(filename ?? '').toLowerCase();
    if (allowedExtensions.contains(ext)) {
      return ext == '.jpeg' ? '.jpg' : ext;
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4e &&
        bytes[3] == 0x47) {
      return '.png';
    }
    if (bytes.length >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8 && bytes[2] == 0xff) {
      return '.jpg';
    }
    return null;
  }

  /// Validates and saves a profile image locally, returning the public relative
  /// path `/uploads/profiles/<filename>`.
  static Future<String> saveProfileImage({
    required String tag,
    required Uint8List bytes,
    String? originalFilename,
  }) async {
    if (bytes.length > maxProfileImageBytes) {
      throw const FormatException('Profile picture exceeds the maximum size limit of 5 MB.');
    }
    if (!isValidImageMagicBytes(bytes)) {
      throw const FormatException('Invalid image file. Only valid JPG, JPEG, and PNG images are allowed.');
    }
    final ext = normalizeExtension(originalFilename, bytes) ?? '.jpg';
    final safeTag = tag.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    final fileName = 'user_${safeTag.isEmpty ? 'new' : safeTag}_${DateTime.now().millisecondsSinceEpoch}$ext';
    final dir = await _getProfilesDir();
    final file = File(p.join(dir.path, fileName));
    await file.writeAsBytes(bytes, flush: true);
    return '/uploads/profiles/$fileName';
  }

  static Future<void> safeDeleteProfileImage(String? publicOrRelativePath) async {
    if (publicOrRelativePath == null || publicOrRelativePath.isEmpty) return;
    final normalized = publicOrRelativePath.replaceAll('\\', '/');
    if (!normalized.startsWith('/uploads/profiles/')) return;
    final filename = p.basename(normalized);
    if (filename.isEmpty || filename == '.' || filename == '..') return;
    try {
      final dir = await _getProfilesDir();
      final target = File(p.join(dir.path, filename));
      if (target.existsSync()) {
        await target.delete();
      }
    } catch (_) {}
  }

  /// Resolves a `/uploads/profiles/...` path to a local [File] if it exists.
  static Future<File?> resolveLocalFile(String? publicOrRelativePath) async {
    if (publicOrRelativePath == null || publicOrRelativePath.isEmpty) return null;
    final normalized = publicOrRelativePath.replaceAll('\\', '/');
    final fileName = p.basename(normalized);
    if (fileName.isEmpty) return null;
    final dir = await _getProfilesDir();
    final f = File(p.join(dir.path, fileName));
    return f.existsSync() ? f : null;
  }

  static int _complaintFileSeq = 0;

  static Future<Directory> _getComplaintsDir() async {
    final String basePath;
    if (_customRootDir != null) {
      basePath = _customRootDir!;
    } else {
      final docs = await getApplicationDocumentsDirectory();
      basePath = docs.path;
    }
    final dir = Directory(p.join(basePath, 'uploads', 'complaints'));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  /// Synchronously resolves a `/uploads/complaints/...` path to a local path.
  static String? resolveComplaintPathSync(String? publicOrRelativePath) {
    if (publicOrRelativePath == null || publicOrRelativePath.isEmpty) return null;
    final root = _customRootDir ?? _cachedDocsDir;
    if (root == null) return null;
    final normalized = publicOrRelativePath.replaceAll('\\', '/');
    final fileName = p.basename(normalized);
    if (fileName.isEmpty) return null;
    return p.join(root, 'uploads', 'complaints', fileName);
  }

  /// Validates and saves complaint photographic evidence locally using a unique
  /// filename under `/uploads/complaints/`. Never stores image bytes in SQLite.
  static Future<String> saveComplaintImage({
    required int residentId,
    required Uint8List bytes,
    String? originalFilename,
  }) async {
    if (bytes.isEmpty) {
      throw const FormatException('Selected image file is empty.');
    }
    if (bytes.length > maxProfileImageBytes) {
      throw const FormatException(
        'Complaint photo exceeds the maximum size limit of 5 MB.',
      );
    }
    if (!isValidImageMagicBytes(bytes)) {
      throw const FormatException(
        'Invalid image file. Only valid JPG, JPEG, and PNG images are allowed.',
      );
    }
    final ext = normalizeExtension(originalFilename, bytes) ?? '.jpg';
    _complaintFileSeq = (_complaintFileSeq + 1) % 100000;
    final ts = DateTime.now().microsecondsSinceEpoch;
    final fileName = 'complaint_${residentId}_${ts}_$_complaintFileSeq$ext';
    final dir = await _getComplaintsDir();
    final file = File(p.join(dir.path, fileName));
    await file.writeAsBytes(bytes, flush: true);
    return '/uploads/complaints/$fileName';
  }

  /// Resolves a `/uploads/complaints/...` path to a local [File] if it exists.
  static Future<File?> resolveComplaintFile(String? publicOrRelativePath) async {
    if (publicOrRelativePath == null || publicOrRelativePath.isEmpty) return null;
    final normalized = publicOrRelativePath.replaceAll('\\', '/');
    final fileName = p.basename(normalized);
    if (fileName.isEmpty || fileName == '.' || fileName == '..') return null;
    final dir = await _getComplaintsDir();
    final f = File(p.join(dir.path, fileName));
    return f.existsSync() ? f : null;
  }
}

/// Standard RFC 2898 PBKDF2-HMAC-SHA256 password hashing helper (pure Dart,
/// zero external dependencies) with safe migration for legacy plaintext and
/// `sha256_iter` hashes.
class PasswordHashHelper {
  static const String _pbkdf2Prefix = 'pbkdf2_hmac_sha256';
  static const String _legacyIterPrefix = 'sha256_iter';
  static const int _defaultIterations = 100000;
  static const List<int> _k = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ];

  static Uint8List _sha256(Uint8List data) {
    var h0 = 0x6a09e667, h1 = 0xbb67ae85, h2 = 0x3c6ef372, h3 = 0xa54ff53a;
    var h4 = 0x510e527f, h5 = 0x9b05688c, h6 = 0x1f83d9ab, h7 = 0x5be0cd19;

    final bitLen = data.length * 8;
    final padLen = ((56 - ((data.length + 1) % 64)) + 64) % 64;
    final padded = Uint8List(data.length + 1 + padLen + 8);
    padded.setRange(0, data.length, data);
    padded[data.length] = 0x80;
    final bd = ByteData.view(padded.buffer);
    bd.setUint32(padded.length - 8, (bitLen >> 32) & 0xFFFFFFFF, Endian.big);
    bd.setUint32(padded.length - 4, bitLen & 0xFFFFFFFF, Endian.big);

    final w = Uint32List(64);
    int rrot(int x, int n) => ((x >>> n) | (x << (32 - n))) & 0xFFFFFFFF;

    for (var offset = 0; offset < padded.length; offset += 64) {
      for (var i = 0; i < 16; i++) {
        w[i] = bd.getUint32(offset + i * 4, Endian.big);
      }
      for (var i = 16; i < 64; i++) {
        final s0 = rrot(w[i - 15], 7) ^ rrot(w[i - 15], 18) ^ (w[i - 15] >>> 3);
        final s1 = rrot(w[i - 2], 17) ^ rrot(w[i - 2], 19) ^ (w[i - 2] >>> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xFFFFFFFF;
      }

      var a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7;
      for (var i = 0; i < 64; i++) {
        final s1 = rrot(e, 6) ^ rrot(e, 11) ^ rrot(e, 25);
        final ch = (e & f) ^ ((~e & 0xFFFFFFFF) & g);
        final temp1 = (h + s1 + ch + _k[i] + w[i]) & 0xFFFFFFFF;
        final s0 = rrot(a, 2) ^ rrot(a, 13) ^ rrot(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xFFFFFFFF;
        h = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xFFFFFFFF;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xFFFFFFFF;
      }

      h0 = (h0 + a) & 0xFFFFFFFF;
      h1 = (h1 + b) & 0xFFFFFFFF;
      h2 = (h2 + c) & 0xFFFFFFFF;
      h3 = (h3 + d) & 0xFFFFFFFF;
      h4 = (h4 + e) & 0xFFFFFFFF;
      h5 = (h5 + f) & 0xFFFFFFFF;
      h6 = (h6 + g) & 0xFFFFFFFF;
      h7 = (h7 + h) & 0xFFFFFFFF;
    }

    final out = Uint8List(32);
    final outBd = ByteData.view(out.buffer);
    outBd.setUint32(0, h0, Endian.big);
    outBd.setUint32(4, h1, Endian.big);
    outBd.setUint32(8, h2, Endian.big);
    outBd.setUint32(12, h3, Endian.big);
    outBd.setUint32(16, h4, Endian.big);
    outBd.setUint32(20, h5, Endian.big);
    outBd.setUint32(24, h6, Endian.big);
    outBd.setUint32(28, h7, Endian.big);
    return out;
  }

  static String _toHex(Uint8List bytes) {
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  static Uint8List _fromHex(String hex) {
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static bool isHashed(String? stored) {
    if (stored == null) return false;
    return stored.startsWith('$_pbkdf2Prefix\$') ||
        stored.startsWith('$_legacyIterPrefix\$');
  }

  static bool isCurrentStandard(String? stored) {
    if (stored == null) return false;
    return stored.startsWith('$_pbkdf2Prefix\$');
  }

  static String hashPassword(String password, {int iterations = _defaultIterations}) {
    final rng = math.Random.secure();
    final salt = Uint8List.fromList(List.generate(16, (_) => rng.nextInt(256)));
    final derived = _pbkdf2HmacSha256(
      utf8.encode(password),
      salt,
      iterations,
      32,
    );
    return '$_pbkdf2Prefix\$$iterations\$${_toHex(salt)}\$${_toHex(derived)}';
  }

  static Uint8List _hmacSha256(List<int> key, List<int> message) {
    const blockSize = 64;
    var normalizedKey = Uint8List(blockSize);
    if (key.length > blockSize) {
      final hashedKey = _sha256(Uint8List.fromList(key));
      normalizedKey.setRange(0, hashedKey.length, hashedKey);
    } else {
      normalizedKey.setRange(0, key.length, key);
    }

    final oKeyPad = Uint8List(blockSize + 32);
    final iKeyPad = Uint8List(blockSize + message.length);
    for (var i = 0; i < blockSize; i++) {
      oKeyPad[i] = normalizedKey[i] ^ 0x5c;
      iKeyPad[i] = normalizedKey[i] ^ 0x36;
    }
    iKeyPad.setRange(blockSize, iKeyPad.length, message);
    final innerHash = _sha256(iKeyPad);
    oKeyPad.setRange(blockSize, oKeyPad.length, innerHash);
    return _sha256(oKeyPad);
  }

  static Uint8List _pbkdf2HmacSha256(
    List<int> password,
    Uint8List salt,
    int iterations,
    int dkLen,
  ) {
    final blockCount = (dkLen + 31) ~/ 32;
    final out = Uint8List(blockCount * 32);
    for (var blockIndex = 1; blockIndex <= blockCount; blockIndex++) {
      final initialBlock = Uint8List(salt.length + 4);
      initialBlock.setRange(0, salt.length, salt);
      final bd = ByteData.view(initialBlock.buffer);
      bd.setUint32(salt.length, blockIndex, Endian.big);

      var u = _hmacSha256(password, initialBlock);
      final t = Uint8List.fromList(u);
      for (var i = 1; i < iterations; i++) {
        u = _hmacSha256(password, u);
        for (var j = 0; j < 32; j++) {
          t[j] ^= u[j];
        }
      }
      out.setRange((blockIndex - 1) * 32, blockIndex * 32, t);
    }
    return Uint8List.sublistView(out, 0, dkLen);
  }

  static Uint8List _deriveLegacy(String password, Uint8List salt, int iterations) {
    final pwBytes = utf8.encode(password);
    var acc = Uint8List(salt.length + pwBytes.length);
    acc.setRange(0, salt.length, salt);
    acc.setRange(salt.length, acc.length, pwBytes);
    var digest = _sha256(acc);
    for (var i = 1; i < iterations; i++) {
      final nextInput = Uint8List(digest.length + salt.length);
      nextInput.setRange(0, digest.length, digest);
      nextInput.setRange(digest.length, nextInput.length, salt);
      digest = _sha256(nextInput);
    }
    return digest;
  }

  static bool verifyPassword(String password, String stored) {
    if (!isHashed(stored)) {
      return password == stored;
    }
    final parts = stored.split('\$');
    if (parts.length != 4) return false;
    final iterations = int.tryParse(parts[1]);
    if (iterations == null || iterations <= 0) return false;
    try {
      final salt = _fromHex(parts[2]);
      final expected = _fromHex(parts[3]);
      final Uint8List actual;
      if (parts[0] == _pbkdf2Prefix) {
        actual = _pbkdf2HmacSha256(
          utf8.encode(password),
          salt,
          iterations,
          expected.length,
        );
      } else {
        actual = _deriveLegacy(password, salt, iterations);
      }
      if (actual.length != expected.length) return false;
      var diff = 0;
      for (var i = 0; i < actual.length; i++) {
        diff |= actual[i] ^ expected[i];
      }
      return diff == 0;
    } catch (_) {
      return false;
    }
  }
}
