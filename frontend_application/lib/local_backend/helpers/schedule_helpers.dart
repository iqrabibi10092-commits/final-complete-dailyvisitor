import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../helpers/app_helpers.dart';

class LifecycleInfo {
  final String state;
  final bool isPaused;
  final bool isEnded;
  final String? pausedFromDate;
  final String? endedFromDate;
  final String? resumedAt;
  final dynamic terminationId;
  final String? reason;
  final String? status;
  final dynamic initiatorUserId;
  final String? initiatorRole;
  final dynamic recipientUserId;
  final String? recipientRole;

  const LifecycleInfo({
    required this.state,
    required this.isPaused,
    required this.isEnded,
    this.pausedFromDate,
    this.endedFromDate,
    this.resumedAt,
    this.terminationId,
    this.reason,
    this.status,
    this.initiatorUserId,
    this.initiatorRole,
    this.recipientUserId,
    this.recipientRole,
  });
}

class JsonScheduleHelper {
  static String? formatSqlDate(dynamic val) {
    if (val == null) return null;
    if (val is String) {
      final t = val.trim();
      if (t.isEmpty) return null;
      return t.length >= 10 ? t.substring(0, 10) : t;
    }
    if (val is DateTime) {
      return AppClockHelper.toPktDateString(val.toUtc().millisecondsSinceEpoch);
    }
    return null;
  }

  static Map<String, dynamic> parseSelectedDaysSafe(dynamic rawSelectedDays) {
    if (rawSelectedDays == null) return {};
    if (rawSelectedDays is Map<String, dynamic>) {
      return Map<String, dynamic>.from(rawSelectedDays);
    }
    if (rawSelectedDays is Map) {
      return Map<String, dynamic>.from(rawSelectedDays);
    }
    if (rawSelectedDays is List) {
      return {'days': rawSelectedDays};
    }
    final str = rawSelectedDays.toString().trim();
    if (str.isEmpty) return {};
    if (str.startsWith('{') || str.startsWith('[')) {
      try {
        final parsed = jsonDecode(str);
        if (parsed is List) return {'days': parsed};
        if (parsed is Map) return Map<String, dynamic>.from(parsed);
      } catch (_) {
        return {};
      }
    }
    final dayTitles = str.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    return {
      'days': dayTitles
          .map((dayTitle) => {
                'day_title': dayTitle,
                'shifts': [
                  {'title': 'Morning'}
                ],
              })
          .toList(),
    };
  }

  static LifecycleInfo getLifecycleInfo(
    dynamic rawSelectedDays, [
    Map<String, dynamic>? latestTermRow,
  ]) {
    final parsed = parseSelectedDaysSafe(rawSelectedDays);
    final lc = parsed['subscription_lifecycle'] is Map
        ? Map<String, dynamic>.from(parsed['subscription_lifecycle'] as Map)
        : <String, dynamic>{};

    var state = 'Active';
    if (latestTermRow != null && latestTermRow['status'] == 'Approved') {
      state = 'Ended';
    } else if (latestTermRow != null && latestTermRow['status'] == 'Pending') {
      state = 'Paused';
    } else if (lc['state'] == 'Ended' || lc['state'] == 'Paused' || lc['state'] == 'Active') {
      state = lc['state'].toString();
    }

    final pausedFromDate = (latestTermRow != null && latestTermRow['paused_from_date'] != null)
        ? formatSqlDate(latestTermRow['paused_from_date'])
        : formatSqlDate(lc['paused_from_date']);
    final endedFromDate =
        formatSqlDate(lc['ended_from_date']) ?? (state == 'Ended' ? pausedFromDate : null);

    return LifecycleInfo(
      state: state,
      isPaused: state == 'Paused',
      isEnded: state == 'Ended',
      pausedFromDate: pausedFromDate,
      endedFromDate: endedFromDate,
      resumedAt: lc['resumed_at']?.toString(),
      terminationId:
          latestTermRow?['termination_id'] ?? lc['termination_id'] ?? lc['last_termination_id'],
      reason: (latestTermRow?['reason'] ?? lc['reason'] ?? lc['last_termination_reason'])
          ?.toString(),
      status: (latestTermRow?['status'] ?? lc['status'] ?? lc['last_termination_status'])
          ?.toString(),
      initiatorUserId: latestTermRow?['initiator_user_id'] ?? lc['initiator_user_id'],
      initiatorRole: (latestTermRow?['initiator_role'] ?? lc['initiator_role'])?.toString(),
      recipientUserId: latestTermRow?['recipient_user_id'] ?? lc['recipient_user_id'],
      recipientRole: (latestTermRow?['recipient_role'] ?? lc['recipient_role'])?.toString(),
    );
  }

  static Map<String, dynamic>? formatTerminationRecord(Map<String, dynamic>? row) {
    if (row == null) return null;
    return {
      'termination_id': row['termination_id'],
      'request_id': row['request_id'],
      'initiator_user_id': row['initiator_user_id'],
      'initiator_role': row['initiator_role'],
      'initiator_name': row['initiator_name'],
      'recipient_user_id': row['recipient_user_id'],
      'recipient_role': row['recipient_role'],
      'recipient_name': row['recipient_name'],
      'reason': row['reason'],
      'comment': row['comment'],
      'status': row['status'],
      'paused_from_date': formatSqlDate(row['paused_from_date']),
      'created_at': row['created_at']?.toString(),
      'responded_at': row['responded_at']?.toString(),
      'responded_by_user_id': row['responded_by_user_id'],
    };
  }

  static bool isVisitRecordedForDate(dynamic v) {
    if (v is! Map) return false;
    final s = (v['status'] ?? '').toString().trim();
    return s.isNotEmpty &&
        s != 'Pending' &&
        s != 'Alternative Proposed' &&
        s != 'Alternative Rejected';
  }

  static bool shouldSkipDeliveryForLifecycle(
    dynamic rawSelectedDays,
    String? targetDate,
    dynamic visitEntryForDate, [
    List<Map<String, dynamic>>? activePauseRows,
  ]) {
    if (visitEntryForDate is Map && visitEntryForDate['status'] == 'Paused') {
      return true;
    }

    final parsed = parseSelectedDaysSafe(rawSelectedDays);
    if (activePauseRows != null && targetDate != null && targetDate.isNotEmpty) {
      final covered = activePauseRows.any((p) {
        if (p['status'] != 'Active') return false;
        final fromD = formatSqlDate(p['from_date']);
        final toD = formatSqlDate(p['to_date']);
        return fromD != null &&
            toD != null &&
            targetDate.compareTo(fromD) >= 0 &&
            targetDate.compareTo(toD) <= 0;
      });
      if (covered && !isVisitRecordedForDate(visitEntryForDate)) {
        return true;
      }
    }

    final tp = parsed['temporary_pause'];
    if (tp is Map &&
        tp['status'] == 'Active' &&
        tp['from_date'] != null &&
        tp['to_date'] != null &&
        targetDate != null &&
        targetDate.isNotEmpty) {
      final fromD = tp['from_date'].toString();
      final toD = tp['to_date'].toString();
      if (targetDate.compareTo(fromD) >= 0 &&
          targetDate.compareTo(toD) <= 0 &&
          !isVisitRecordedForDate(visitEntryForDate)) {
        return true;
      }
    }

    final lc = getLifecycleInfo(parsed);
    if (!lc.isPaused && !lc.isEnded) return false;
    if (isVisitRecordedForDate(visitEntryForDate)) return false;

    final today = AppClockHelper.getAppTodayDateString();
    final cutoffDate = lc.isEnded
        ? (lc.endedFromDate ?? lc.pausedFromDate ?? today)
        : (lc.pausedFromDate ?? today);
    if (targetDate == null || targetDate.isEmpty) return true;
    return targetDate.compareTo(cutoffDate) >= 0;
  }
}

class OfferedShiftEntry {
  final int shiftId;
  final String title;
  final String shiftKey;
  final String fromTime;
  final String toTime;

  const OfferedShiftEntry({
    required this.shiftId,
    required this.title,
    required this.shiftKey,
    required this.fromTime,
    required this.toTime,
  });
}

class OneHourWindow {
  final String startTime;
  final String endTime;
  final int startMinutes;
  final int endMinutes;

  const OneHourWindow({
    required this.startTime,
    required this.endTime,
    required this.startMinutes,
    required this.endMinutes,
  });
}

class ShiftValidationHelper {
  static String normalizeShiftKey(dynamic raw) {
    final s = (raw ?? '').toString().trim().toLowerCase();
    if (s.isEmpty) return '';
    if (s == 'morning' || s == 'morning shift') return 'morning';
    if (s == 'afternoon' || s == 'afternoon shift') return 'afternoon';
    if (s == 'evening' || s == 'evening shift') return 'evening';
    return s;
  }

  static String canonicalShiftTitle(dynamic raw) {
    final key = normalizeShiftKey(raw);
    if (key == 'morning') return 'Morning';
    if (key == 'afternoon') return 'Afternoon';
    if (key == 'evening') return 'Evening';
    final trimmed = (raw ?? '').toString().trim();
    return trimmed.isNotEmpty ? trimmed : 'Morning';
  }

  static Map<String, String> defaultTimesForShift(dynamic title) {
    final key = normalizeShiftKey(title);
    if (key == 'afternoon') return {'from_time': '12:00', 'to_time': '16:00'};
    if (key == 'evening') return {'from_time': '18:00', 'to_time': '22:00'};
    return {'from_time': '06:00', 'to_time': '10:00'};
  }

  static Map<int, Map<String, List<OfferedShiftEntry>>> fetchProviderOfferedShiftsMap(
    Database db,
    List<int> providerIds,
  ) {
    final map = <int, Map<String, List<OfferedShiftEntry>>>{};
    final cleanIds = providerIds.where((id) => id > 0).toSet().toList();
    if (cleanIds.isEmpty) return map;

    final placeholders = List.filled(cleanIds.length, '?').join(',');
    final rows = db.select(
      '''
      SELECT
        spd.provider_id,
        spd.day_title,
        ps.shift_id,
        ps.title,
        substr(ps.from_time, 1, 5) AS from_time,
        substr(ps.to_time, 1, 5) AS to_time
      FROM ServiceProviderDetail spd
      INNER JOIN ServiceProviders sp ON spd.provider_id = sp.provider_id
      INNER JOIN ProviderShift ps ON spd.shift_id = ps.shift_id AND ps.provider_id = sp.user_id
      WHERE spd.provider_id IN ($placeholders)
      ORDER BY spd.provider_id, spd.day_title, spd.shift_id;
      ''',
      cleanIds,
    );

    for (final row in rows) {
      final provId = row['provider_id'] as int;
      final dayLower = (row['day_title'] ?? '').toString().trim().toLowerCase();
      if (dayLower.isEmpty) continue;

      final dayMap = map.putIfAbsent(provId, () => {});
      final list = dayMap.putIfAbsent(dayLower, () => []);

      final title = canonicalShiftTitle(row['title']);
      final shiftKey = normalizeShiftKey(title);
      if (!list.any((item) => item.shiftKey == shiftKey)) {
        final defaults = defaultTimesForShift(title);
        list.add(
          OfferedShiftEntry(
            shiftId: row['shift_id'] as int,
            title: title,
            shiftKey: shiftKey,
            fromTime: (row['from_time'] as String?) ?? defaults['from_time']!,
            toTime: (row['to_time'] as String?) ?? defaults['to_time']!,
          ),
        );
      }
    }

    return map;
  }

  static List<Map<String, String>> filterDayShiftsByProviderConfig(
    dynamic rawShifts,
    List<OfferedShiftEntry> offeredForDay,
    bool providerHasConfig,
    String? fallbackFromTime,
    String? fallbackToTime,
  ) {
    final normalizedEntries = <Map<String, String>>[];
    final seenKeys = <String>{};
    final list = rawShifts is List ? rawShifts : const [];

    for (final entry in list) {
      String title = '';
      String? fromTime;
      String? toTime;
      if (entry is Map) {
        title = canonicalShiftTitle(entry['title']);
        fromTime = entry['from_time']?.toString();
        toTime = entry['to_time']?.toString();
      } else if (entry is String && entry.trim().isNotEmpty) {
        title = canonicalShiftTitle(entry);
      } else {
        continue;
      }

      final key = normalizeShiftKey(title);
      if (key.isEmpty || seenKeys.contains(key)) continue;
      seenKeys.add(key);

      final defaults = defaultTimesForShift(title);
      normalizedEntries.add({
        'title': title,
        'shift_key': key,
        'from_time': (fromTime != null && fromTime.isNotEmpty)
            ? fromTime
            : (fallbackFromTime ?? defaults['from_time']!),
        'to_time': (toTime != null && toTime.isNotEmpty)
            ? toTime
            : (fallbackToTime ?? defaults['to_time']!),
      });
    }

    if (providerHasConfig && offeredForDay.isNotEmpty) {
      final matched = <Map<String, String>>[];
      final matchedKeys = <String>{};

      for (final reqShift in normalizedEntries) {
        for (final offered in offeredForDay) {
          if (offered.shiftKey == reqShift['shift_key'] && !matchedKeys.contains(offered.shiftKey)) {
            matchedKeys.add(offered.shiftKey);
            matched.add({
              'title': offered.title,
              'from_time': offered.fromTime,
              'to_time': offered.toTime,
            });
            break;
          }
        }
      }

      if (matched.isNotEmpty) return matched;

      return [
        {
          'title': offeredForDay.first.title,
          'from_time': offeredForDay.first.fromTime,
          'to_time': offeredForDay.first.toTime,
        }
      ];
    }

    if (normalizedEntries.isEmpty) {
      final defaults = defaultTimesForShift('Morning');
      return [
        {
          'title': 'Morning',
          'from_time': fallbackFromTime ?? defaults['from_time']!,
          'to_time': fallbackToTime ?? defaults['to_time']!,
        }
      ];
    }

    return normalizedEntries
        .map((e) => {
              'title': e['title']!,
              'from_time': e['from_time']!,
              'to_time': e['to_time']!,
            })
        .toList();
  }

  static int? parseTimeToMinutes(dynamic rawTime) {
    if (rawTime == null) return null;
    final str = rawTime.toString().trim();
    if (str.isEmpty) return null;

    final amPm = RegExp(r'^(\d{1,2}):(\d{2})(?::\d{2})?\s*(AM|PM)$', caseSensitive: false).firstMatch(str);
    if (amPm != null) {
      var h = int.parse(amPm.group(1)!);
      final m = int.parse(amPm.group(2)!);
      final meridiem = amPm.group(3)!.toUpperCase();
      if (h < 1 || h > 12 || m < 0 || m > 59) return null;
      if (meridiem == 'AM') {
        if (h == 12) h = 0;
      } else {
        if (h != 12) h += 12;
      }
      return h * 60 + m;
    }

    final h24 = RegExp(r'^(\d{1,2}):(\d{2})(?::\d{2})?$').firstMatch(str);
    if (h24 != null) {
      final h = int.parse(h24.group(1)!);
      final m = int.parse(h24.group(2)!);
      if (h < 0 || h > 23 || m < 0 || m > 59) return null;
      return h * 60 + m;
    }

    return null;
  }

  static String formatMinutesToHhMm(int totalMinutes) {
    final wrapped = ((totalMinutes % 1440) + 1440) % 1440;
    final h = wrapped ~/ 60;
    final m = wrapped % 60;
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
  }

  static OneHourWindow? computeOneHourWindow(dynamic rawStartTime) {
    final startMin = parseTimeToMinutes(rawStartTime);
    if (startMin == null) return null;
    final endMin = startMin + 60;
    return OneHourWindow(
      startTime: formatMinutesToHhMm(startMin),
      endTime: formatMinutesToHhMm(endMin),
      startMinutes: startMin,
      endMinutes: endMin,
    );
  }

  static bool isWindowContainedInShift(
    dynamic resStartTime,
    dynamic resEndTime,
    dynamic provStartTime,
    dynamic provEndTime,
  ) {
    final rStart = resStartTime is int ? resStartTime : parseTimeToMinutes(resStartTime);
    var rEnd = resEndTime is int ? resEndTime : parseTimeToMinutes(resEndTime);
    final pStart = provStartTime is int ? provStartTime : parseTimeToMinutes(provStartTime);
    var pEnd = provEndTime is int ? provEndTime : parseTimeToMinutes(provEndTime);

    if (rStart == null || rEnd == null || pStart == null || pEnd == null) {
      return false;
    }
    if (pEnd <= pStart) pEnd += 1440;
    if (rEnd <= rStart) rEnd += 1440;

    return rStart >= pStart && rEnd <= pEnd;
  }
}
