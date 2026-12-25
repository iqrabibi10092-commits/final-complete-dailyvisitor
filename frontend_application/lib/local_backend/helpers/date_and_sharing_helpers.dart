import '../helpers/app_helpers.dart';

class ExtraDatesHelper {
  static const List<String> _days = [
    'Sunday',
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
  ];

  static const List<String> _months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  static String getDayNameFromYmd(dynamic ymd) {
    if (ymd == null) return '';
    final clean = ymd.toString().trim();
    if (clean.length < 10) return '';
    final parts = clean.substring(0, 10).split('-').map(int.tryParse).toList();
    if (parts.length < 3 || parts.any((e) => e == null)) return '';
    final dt = DateTime.utc(parts[0]!, parts[1]!, parts[2]!);
    return _days[dt.weekday % 7];
  }

  static String formatReadableExtraDate(dynamic ymd) {
    if (ymd == null) return '';
    final clean = ymd.toString().trim();
    if (clean.length < 10) return clean;
    final sub = clean.substring(0, 10);
    final parts = sub.split('-').map(int.tryParse).toList();
    if (parts.length < 3 || parts.any((e) => e == null)) return sub;
    return '${parts[2]} ${_months[parts[1]! - 1]} ${parts[0]}';
  }

  static String normalizeDateStatus(dynamic rawStatus, [String fallbackStatus = 'Pending']) {
    final s = (rawStatus ?? fallbackStatus).toString().trim().toLowerCase();
    if (s == 'accepted') return 'Accepted';
    if (s == 'rejected' || s == 'declined') return 'Rejected';
    if (s == 'cancelled' || s == 'canceled') return 'Cancelled';
    return 'Pending';
  }

  static List<Map<String, dynamic>> normalizeExtraDates(
    dynamic rawSelectedDates, [
    String fallbackParentStatus = 'Pending',
  ]) {
    if (rawSelectedDates is! List) return [];
    final seen = <String>{};
    final out = <Map<String, dynamic>>[];

    for (final item in rawSelectedDates) {
      var dateStr = '';
      dynamic qty;
      dynamic rawStatus;
      dynamic respondedAt;
      dynamic respondedBy;

      if (item is String) {
        final t = item.trim();
        dateStr = t.length >= 10 ? t.substring(0, 10) : t;
      } else if (item is Map) {
        final rawD = (item['date'] ?? item['service_date'] ?? '').toString().trim();
        dateStr = rawD.length >= 10 ? rawD.substring(0, 10) : rawD;
        qty = item['quantity'];
        rawStatus = item['status'];
        respondedAt = item['responded_at'];
        respondedBy = item['responded_by_user_id'];
      }

      if (dateStr.isEmpty || seen.contains(dateStr)) continue;
      seen.add(dateStr);

      out.add({
        'date': dateStr,
        'day_name': (item is Map && item['day_name'] != null)
            ? item['day_name']
            : getDayNameFromYmd(dateStr),
        if (qty != null) 'quantity': qty,
        'status': normalizeDateStatus(rawStatus, fallbackParentStatus),
        if (respondedAt != null) 'responded_at': respondedAt,
        if (respondedBy != null) 'responded_by_user_id': respondedBy,
      });
    }

    return out;
  }

  static Map<String, dynamic> computeExtraGroupSummary(List<Map<String, dynamic>> normalizedDates) {
    var pendingCount = 0;
    var acceptedCount = 0;
    var rejectedCount = 0;

    for (final d in normalizedDates) {
      final st = normalizeDateStatus(d['status']);
      if (st == 'Accepted') {
        acceptedCount++;
      } else if (st == 'Rejected') {
        rejectedCount++;
      } else if (st == 'Pending') {
        pendingCount++;
      }
    }

    final totalCount = normalizedDates.length;
    var groupStatus = 'Pending';
    if (totalCount > 0 && pendingCount == 0) {
      groupStatus = 'Fully Processed';
    } else if (pendingCount < totalCount && pendingCount > 0) {
      groupStatus = 'Partially Processed';
    }

    var parentSqlStatus = 'Pending';
    if (acceptedCount > 0) {
      parentSqlStatus = 'Accepted';
    } else if (totalCount > 0 && pendingCount == 0 && rejectedCount > 0) {
      parentSqlStatus = 'Rejected';
    }

    return {
      'total_count': totalCount,
      'pending_count': pendingCount,
      'accepted_count': acceptedCount,
      'rejected_count': rejectedCount,
      'group_status': groupStatus,
      'parent_sql_status': parentSqlStatus,
    };
  }

  static bool isExtraDateAccepted(dynamic dateEntry, [String parentRowStatus = 'Pending']) {
    if (dateEntry is Map && dateEntry['status'] != null) {
      return normalizeDateStatus(dateEntry['status']) == 'Accepted';
    }
    return normalizeDateStatus(parentRowStatus) == 'Accepted';
  }

  static List<String> buildExtraSummaryLines(List<Map<String, dynamic>> normalizedDates) {
    final lines = <String>[];
    for (var i = 0; i < normalizedDates.length; i++) {
      final d = normalizedDates[i];
      final day = d['day_name'] ?? getDayNameFromYmd(d['date']);
      final readable = formatReadableExtraDate(d['date']);
      final st = normalizeDateStatus(d['status']);
      lines.add('${i + 1}. $day - $readable - $st');
    }
    return lines;
  }

  static String buildExtraGroupedNotificationMessage({
    String? residentName,
    String? subserviceName,
    required List<Map<String, dynamic>> normalizedDates,
  }) {
    final count = normalizedDates.length;
    final header =
        '${residentName ?? 'Resident'} requested $count extra ${subserviceName ?? 'service'} date(s):';
    final lines = buildExtraSummaryLines(normalizedDates);
    final full = [header, ...lines].join('\n');
    return full.length > 495 ? '${full.substring(0, 492)}...' : full;
  }
}

class OneTimeSubscriptionHelper {
  static String? formatYmdSafe(dynamic val) {
    if (val == null) return null;
    if (val is String) {
      final trimmed = val.trim();
      return trimmed.length >= 10 ? trimmed.substring(0, 10) : null;
    }
    if (val is DateTime) {
      return AppClockHelper.toPktDateString(val.toUtc().millisecondsSinceEpoch);
    }
    return null;
  }

  static bool isOneTimeSubscription(dynamic parsedSelectedDays) {
    if (parsedSelectedDays is! Map) return false;
    final kind = (parsedSelectedDays['request_kind'] ?? '').toString().trim().toLowerCase();
    if (kind == 'extra') return false;
    final st = (parsedSelectedDays['service_type'] ?? '').toString().trim().toLowerCase();
    final rt = (parsedSelectedDays['repeat_type'] ?? '').toString().trim().toLowerCase();
    return st == 'one-time' ||
        st == 'one time' ||
        st == 'onetime' ||
        rt == 'one-time' ||
        rt == 'one time' ||
        rt == 'onetime';
  }

  static String? getOneTimeScheduledDate(dynamic parsedSelectedDays, [dynamic rowStartDate]) {
    if (!isOneTimeSubscription(parsedSelectedDays)) return null;
    final map = parsedSelectedDays as Map;
    final explicit = formatYmdSafe(map['one_time_date']) ??
        formatYmdSafe(map['end_date']) ??
        formatYmdSafe(map['expiry_date']) ??
        formatYmdSafe(rowStartDate);
    if (explicit != null) return explicit;

    final selectedDates = map['selected_dates'];
    if (selectedDates is List && selectedDates.isNotEmpty) {
      final first = selectedDates.first;
      return formatYmdSafe(first is Map ? first['date'] : first);
    }
    return null;
  }

  static bool isOneTimeExpired(
    dynamic parsedSelectedDays,
    dynamic rowStartDate,
    String todayYmd,
  ) {
    final oneTimeDate = getOneTimeScheduledDate(parsedSelectedDays, rowStartDate);
    if (oneTimeDate == null || todayYmd.isEmpty) return false;
    final cleanToday = todayYmd.length >= 10 ? todayYmd.substring(0, 10) : todayYmd;
    return oneTimeDate.compareTo(cleanToday) < 0;
  }
}

class AlternateAssignmentInfo {
  bool hasAlternateRecipient = false;
  int? alternateRecipientUserId;
  String? alternateRecipientName;
  String? alternateDeliveryAddress;
  int? arrangementId;
  bool isResidentSharedAway = false;
  bool isProviderSubstituted = false;
  int? alternateProviderUserId;
  String? alternateProviderName;
  String? alternateUserRole;
}

class AlternateAssignmentHelper {
  static int? _asInt(dynamic v) {
    if (v == null) return null;
    if (v is int) return v;
    return int.tryParse(v.toString());
  }

  /// Parses a quantity string such as `"5"`, `"5 KG"`, `"2.5 liter"` into
  /// numeric value and optional unit. Returns `null` if no valid positive number.
  static ({double value, String unit})? parsePositiveQuantity(dynamic raw) {
    final text = (raw ?? '').toString().trim();
    if (text.isEmpty) return null;
    final m = RegExp(r'^(\d+(?:\.\d+)?)\s*(.*)$').firstMatch(text);
    if (m == null) return null;
    final val = double.tryParse(m.group(1)!);
    if (val == null || val <= 0) return null;
    return (value: val, unit: (m.group(2) ?? '').trim());
  }

  /// Returns all accepted resident-to-resident Split Service entries matching
  /// [dateStr], keeping each alternate household's quantity and details separate.
  static List<Map<String, dynamic>> resolveAllSplitRecipientsForDate(
    dynamic parsedSelectedDays,
    String? dateStr,
  ) {
    final results = <Map<String, dynamic>>[];
    if (parsedSelectedDays is! Map || dateStr == null || dateStr.isEmpty) {
      return results;
    }
    final cleanDate = dateStr.length >= 10 ? dateStr.substring(0, 10) : dateStr;
    final shared = parsedSelectedDays['shared_arrangements'];
    if (shared is! Map) return results;

    for (final entry in shared.values) {
      if (entry is! Map) continue;
      if (entry['is_split_service'] != true) continue;
      final entryStatus = (entry['status'] ?? '').toString().trim().toLowerCase();
      if (entryStatus != 'accepted') continue;
      final reqRole =
          (entry['requester_role'] ?? '').toString().trim().toUpperCase();
      final recRole =
          (entry['recipient_role'] ?? '').toString().trim().toUpperCase();
      if (reqRole == 'PROVIDER' || recRole == 'PROVIDER') continue;

      final recUid = _asInt(entry['recipient_user_id']);
      if (recUid == null || recUid <= 0) continue;

      final rawD = entry['service_date']?.toString();
      final entryDate =
          rawD != null && rawD.length >= 10 ? rawD.substring(0, 10) : rawD;
      bool matchesDate = entryDate == cleanDate;
      if (!matchesDate && entry['selected_dates'] is List) {
        final selDates = (entry['selected_dates'] as List)
            .map((d) => d.toString().trim())
            .where((s) => s.length >= 10)
            .map((s) => s.substring(0, 10))
            .toSet();
        if (selDates.contains(cleanDate)) {
          matchesDate = true;
        }
      }
      if (!matchesDate &&
          entry['selected_dates'] == null &&
          entryDate != null &&
          cleanDate.compareTo(entryDate) >= 0 &&
          entry['selected_days'] is List) {
        final targetWeekday =
            GeoHelper.getDayNameFromDateString(cleanDate).toLowerCase();
        final selDays = (entry['selected_days'] as List)
            .map((d) => d.toString().trim().toLowerCase())
            .where((d) => d.isNotEmpty)
            .toList();
        if (targetWeekday.isNotEmpty && selDays.contains(targetWeekday)) {
          matchesDate = true;
        }
      }

      if (matchesDate) {
        results.add(Map<String, dynamic>.from(entry));
      }
    }
    return results;
  }

  static bool isSplitServiceActiveForDate(
    dynamic parsedSelectedDays,
    String? dateStr,
  ) {
    return resolveAllSplitRecipientsForDate(parsedSelectedDays, dateStr)
        .isNotEmpty;
  }

  static AlternateAssignmentInfo resolveAlternateAssignmentForDate(
    dynamic parsedSelectedDays,
    String? dateStr,
    int? originalResidentId, [
    int? originalProviderUserId,
  ]) {
    final result = AlternateAssignmentInfo();
    if (parsedSelectedDays is! Map || dateStr == null || dateStr.isEmpty) {
      return result;
    }

    final cleanDate = dateStr.length >= 10 ? dateStr.substring(0, 10) : dateStr;

    final shared = parsedSelectedDays['shared_arrangements'];
    if (shared is Map) {
      for (final entry in shared.values) {
        if (entry is! Map) continue;
        final entryStatus = (entry['status'] ?? '').toString().trim().toLowerCase();
        final rawD = entry['service_date']?.toString();
        final entryDate = rawD != null && rawD.length >= 10 ? rawD.substring(0, 10) : rawD;
        final recUid = _asInt(entry['recipient_user_id']);
        bool matchesDate = entryDate == cleanDate;
        if (!matchesDate && entry['selected_dates'] is List) {
          final selDates = (entry['selected_dates'] as List)
              .map((d) => d.toString().trim())
              .where((s) => s.length >= 10)
              .map((s) => s.substring(0, 10))
              .toSet();
          if (selDates.contains(cleanDate)) {
            matchesDate = true;
          }
        }
        if (!matchesDate &&
            entry['selected_dates'] == null &&
            entryDate != null &&
            cleanDate.compareTo(entryDate) >= 0 &&
            entry['selected_days'] is List) {
          final targetWeekday =
              GeoHelper.getDayNameFromDateString(cleanDate).toLowerCase();
          final selDays = (entry['selected_days'] as List)
              .map((d) => d.toString().trim().toLowerCase())
              .where((d) => d.isNotEmpty)
              .toList();
          if (targetWeekday.isNotEmpty && selDays.contains(targetWeekday)) {
            matchesDate = true;
          }
        }
        if (entryStatus == 'accepted' && matchesDate && recUid != null) {
          final reqRole =
              (entry['requester_role'] ?? '').toString().trim().toUpperCase();
          final recRole =
              (entry['recipient_role'] ?? '').toString().trim().toUpperCase();
          if (reqRole == 'PROVIDER' || recRole == 'PROVIDER') {
            result.isProviderSubstituted = true;
            result.alternateProviderUserId = recUid;
            result.alternateProviderName = entry['recipient_name']?.toString();
            result.arrangementId = _asInt(entry['arrangement_id']);
            result.alternateUserRole = 'PROVIDER';
          } else {
            result.hasAlternateRecipient = true;
            result.isResidentSharedAway = true;
            result.alternateRecipientUserId = recUid;
            result.alternateRecipientName = entry['recipient_name']?.toString();
            result.alternateDeliveryAddress = entry['delivery_address']?.toString();
            result.arrangementId = _asInt(entry['arrangement_id']);
            result.alternateUserRole = 'RESIDENT';
          }
          break;
        }
      }
    }

    final visitStatuses = parsedSelectedDays['visit_statuses'];
    final v = visitStatuses is Map ? visitStatuses[cleanDate] : null;
    if (v is Map) {
      final altUid = _asInt(v['alternative_user_id']);
      final actualProvId = _asInt(v['actual_provider_id']);
      final assignedBy = _asInt(v['assigned_by_user_id']);
      final vStatus = (v['status'] ?? '').toString().trim();

      if (altUid != null &&
          ((originalResidentId != null && assignedBy == originalResidentId) ||
              vStatus == 'Alternative Assigned' ||
              v['arrangement_id'] != null)) {
        result.isResidentSharedAway = true;
        result.alternateProviderUserId = actualProvId ?? altUid;
        result.alternateProviderName =
            (v['alternative_user_name'] ?? v['proposed_alternative_provider_name'])?.toString();
        result.alternateUserRole = v['alternative_user_role']?.toString() ?? result.alternateUserRole;
        result.arrangementId ??= _asInt(v['arrangement_id']);
      } else if (vStatus == 'Alternative Accepted' ||
          (actualProvId != null &&
              originalProviderUserId != null &&
              actualProvId != originalProviderUserId)) {
        result.isProviderSubstituted = true;
        result.alternateProviderUserId =
            actualProvId ?? altUid ?? _asInt(v['proposed_provider_id']);
        result.alternateProviderName =
            (v['alternative_user_name'] ?? v['proposed_alternative_provider_name'])?.toString();
        result.alternateUserRole = v['alternative_user_role']?.toString() ?? 'PROVIDER';
      }
    }

    return result;
  }

  static List<String> getSharedAwayDatesForResident(
    dynamic parsedSelectedDays,
    int? originalResidentId,
  ) {
    final dates = <String>{};
    if (parsedSelectedDays is! Map) return [];

    final shared = parsedSelectedDays['shared_arrangements'];
    if (shared is Map) {
      for (final entry in shared.values) {
        if (entry is! Map) continue;
        final entryStatus = (entry['status'] ?? '').toString().trim().toLowerCase();
        final rawD = entry['service_date']?.toString();
        final entryDate = rawD != null && rawD.length >= 10 ? rawD.substring(0, 10) : rawD;
        if (entryStatus == 'accepted' && entryDate != null && entryDate.isNotEmpty) {
          dates.add(entryDate);
        }
      }
    }

    final visitStatuses = parsedSelectedDays['visit_statuses'];
    if (visitStatuses is Map) {
      for (final entry in visitStatuses.entries) {
        final dStr = entry.key.toString();
        final v = entry.value;
        if (v is! Map) continue;
        final vStatus = (v['status'] ?? '').toString().trim();
        final assignedBy = _asInt(v['assigned_by_user_id']);
        if (vStatus == 'Alternative Assigned' ||
            (v['alternative_user_id'] != null &&
                ((originalResidentId != null && assignedBy == originalResidentId) ||
                    v['arrangement_id'] != null))) {
          dates.add(dStr.length >= 10 ? dStr.substring(0, 10) : dStr);
        }
      }
    }

    return dates.toList();
  }

  /// Formats selected calendar dates (e.g. "20 Dec 2026" or "20, 23 and 24 Dec 2026").
  static String formatCalendarDates(Iterable<String> rawDates) {
    final parsed = <DateTime>[];
    final seen = <String>{};
    for (final raw in rawDates) {
      final clean = raw.trim();
      final iso = clean.length >= 10 ? clean.substring(0, 10) : clean;
      if (iso.isEmpty || !seen.add(iso)) continue;
      final dt = DateTime.tryParse(iso);
      if (dt != null) {
        parsed.add(DateTime(dt.year, dt.month, dt.day));
      }
    }
    if (parsed.isEmpty) return '';
    parsed.sort((a, b) => a.compareTo(b));
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];

    if (parsed.length == 1) {
      final d = parsed.first;
      return '${d.day} ${months[d.month - 1]} ${d.year}';
    }

    final first = parsed.first;
    final allSameMonthYear = parsed.every(
      (d) => d.year == first.year && d.month == first.month,
    );
    if (allSameMonthYear) {
      final days = parsed.map((d) => d.day.toString()).toList();
      final head = days.sublist(0, days.length - 1).join(', ');
      return '$head and ${days.last} ${months[first.month - 1]} ${first.year}';
    }

    final formatted = parsed
        .map((d) => '${d.day} ${months[d.month - 1]} ${d.year}')
        .toList();
    final head = formatted.sublist(0, formatted.length - 1).join(', ');
    return '$head and ${formatted.last}';
  }
}
