/// Sorts notification maps newest-first by creation timestamp, with
/// notification_id DESC as a deterministic tie-breaker.
class NotificationSortHelper {
  static const Map<String, int> _monthMap = {
    'jan': 1,
    'feb': 2,
    'mar': 3,
    'apr': 4,
    'may': 5,
    'jun': 6,
    'jul': 7,
    'aug': 8,
    'sep': 9,
    'oct': 10,
    'nov': 11,
    'dec': 12,
  };

  static int parseCreatedAtMs(Map<String, dynamic> notification) {
    final rawMs = notification['created_at_ms'];
    if (rawMs is int && rawMs > 0) return rawMs;
    if (rawMs != null) {
      final parsedMs = int.tryParse(rawMs.toString());
      if (parsedMs != null && parsedMs > 0) return parsedMs;
    }

    final rawIso = notification['created_at_iso']?.toString().trim() ?? '';
    if (rawIso.isNotEmpty) {
      final dt = _tryParseIsoOrSqlite(rawIso);
      if (dt != null) return dt.millisecondsSinceEpoch;
    }

    final rawCreated = notification['created_at']?.toString().trim() ?? '';
    if (rawCreated.isNotEmpty) {
      final dt = _tryParseIsoOrSqlite(rawCreated) ??
          _tryParseDisplayTimestamp(rawCreated);
      if (dt != null) return dt.millisecondsSinceEpoch;
    }

    return 0;
  }

  static DateTime? _tryParseIsoOrSqlite(String s) {
    final sqliteSpaceNoTz =
        RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}(\.\d+)?$');
    final normalized =
        sqliteSpaceNoTz.hasMatch(s) ? '${s.replaceFirst(' ', 'T')}Z' : s;
    return DateTime.tryParse(normalized)?.toUtc();
  }

  static DateTime? _tryParseDisplayTimestamp(String s) {
    // Matches "Nov 29, 2026, 11:22 AM" or "Dec 1, 2026"
    final withTime = RegExp(
      r'^([A-Za-z]{3})\s+(\d{1,2}),\s*(\d{4}),\s*(\d{1,2}):(\d{2})\s*(AM|PM)$',
      caseSensitive: false,
    ).firstMatch(s);
    if (withTime != null) {
      final month = _monthMap[withTime.group(1)!.toLowerCase()];
      final day = int.tryParse(withTime.group(2)!);
      final year = int.tryParse(withTime.group(3)!);
      var hour = int.tryParse(withTime.group(4)!);
      final minute = int.tryParse(withTime.group(5)!);
      final ampm = withTime.group(6)!.toUpperCase();
      if (month != null &&
          day != null &&
          year != null &&
          hour != null &&
          minute != null) {
        if (ampm == 'PM' && hour != 12) hour += 12;
        if (ampm == 'AM' && hour == 12) hour = 0;
        return DateTime.utc(year, month, day, hour, minute);
      }
    }

    final dateOnly = RegExp(
      r'^([A-Za-z]{3})\s+(\d{1,2}),\s*(\d{4})$',
      caseSensitive: false,
    ).firstMatch(s);
    if (dateOnly != null) {
      final month = _monthMap[dateOnly.group(1)!.toLowerCase()];
      final day = int.tryParse(dateOnly.group(2)!);
      final year = int.tryParse(dateOnly.group(3)!);
      if (month != null && day != null && year != null) {
        return DateTime.utc(year, month, day);
      }
    }
    return null;
  }

  static List<Map<String, dynamic>> sortNewestFirst(
    Iterable<Map<String, dynamic>> items,
  ) {
    final list = items.toList();
    list.sort((a, b) {
      final tsA = parseCreatedAtMs(a);
      final tsB = parseCreatedAtMs(b);
      if (tsA != tsB) return tsB.compareTo(tsA);
      final idA = int.tryParse((a['notification_id'] ?? '').toString()) ?? 0;
      final idB = int.tryParse((b['notification_id'] ?? '').toString()) ?? 0;
      return idB.compareTo(idA);
    });
    return list;
  }
}
