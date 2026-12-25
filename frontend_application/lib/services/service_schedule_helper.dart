import 'dart:convert';
import 'package:flutter/material.dart';
import 'app_clock_service.dart';

class ServiceScheduleHelper {
  static const List<String> dayNames = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  /// Normalized current local time (Pakistan standard time Asia/Karachi UTC+5)
  static DateTime getNow([DateTime? customNow]) {
    final now = customNow ?? AppClockService.instance.now;
    // Both DateTime.now() / AppClockService.now use Asia/Karachi wall-clock time
    return now;
  }

  /// Normalizes status string
  static String normalizeStatus(dynamic rawStatus) {
    if (rawStatus == null) return 'Pending';
    final s = rawStatus.toString().trim().toLowerCase();
    if (s == 'accepted' || s == 'active') return 'Active';
    if (s == 'paused' || s == 'pause') return 'Paused';
    if (s == 'ended' || s == 'terminated') return 'Ended';
    if (s == 'in progress' || s == 'in_progress') return 'In Progress';
    if (s == 'arrived') return 'Arrived';
    if (s == 'completed') return 'Completed';
    if (s == 'rejected') return 'Rejected';
    if (s == 'pending') return 'Pending';
    if (s == 'cancelled' || s == 'canceled') return 'Cancelled';
    if (s == 'unable') return 'Unable';
    if (s == 'shared – awaiting acceptance' || s == 'shared - awaiting acceptance') {
      return 'Shared – Awaiting Acceptance';
    }
    if (s == 'accepted by alternate provider') {
      return 'Accepted by Alternate Provider';
    }
    if (s == 'received by alternate provider' || s == 'received') {
      return 'Received by Alternate Provider';
    }
    return s.isNotEmpty ? s[0].toUpperCase() + s.substring(1) : 'Pending';
  }

  /// Check if the service subscription is active/eligible for deliveries
  static bool isSubscriptionActive(dynamic rawStatus) {
    final status = normalizeStatus(rawStatus);
    return status == 'Active';
  }

  static bool _isOneTimeService(Map<String, dynamic> service) {
    if (service['is_one_time'] == true) return true;
    final kind = (service['request_kind'] ?? '').toString().trim().toLowerCase();
    if (kind == 'extra') return false;
    final st = (service['service_type'] ?? '').toString().trim().toLowerCase();
    final rt = (service['repeat_type'] ?? '').toString().trim().toLowerCase();
    return st == 'one-time' ||
        st == 'one time' ||
        st == 'onetime' ||
        rt == 'one-time' ||
        rt == 'one time' ||
        rt == 'onetime';
  }

  static String? _resolveOneTimeDateStr(Map<String, dynamic> service) {
    final candidates = [
      service['one_time_date'],
      service['expiry_date'],
      service['end_date'],
      service['start_date'],
    ];
    for (final c in candidates) {
      if (c != null) {
        final s = c.toString().trim();
        if (s.length >= 10) return s.substring(0, 10);
      }
    }
    return null;
  }

  /// Checks both subscription status and provider/lifecycle flags
  static bool isServiceEntryActive(Map<String, dynamic> service) {
    if (service['is_ended'] == true) return false;
    if (service['is_expired'] == true) return false;
    if (service['provider_is_active'] == false) return false;
    if (!isSubscriptionActive(service['status'])) return false;
    if (_isOneTimeService(service)) {
      final oneTimeDateStr = _resolveOneTimeDateStr(service);
      if (oneTimeDateStr != null) {
        final now = getNow();
        final todayStr = '${now.year.toString().padLeft(4, '0')}-'
            '${now.month.toString().padLeft(2, '0')}-'
            '${now.day.toString().padLeft(2, '0')}';
        if (oneTimeDateStr.compareTo(todayStr) < 0) return false;
      }
    }
    return true;
  }

  /// Decodes schedule list from dynamic (List or String JSON)
  static List<Map<String, dynamic>> decodeSchedule(dynamic value) {
    if (value is List) {
      return value
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
    }
    if (value is! String || value.trim().isEmpty) return [];
    try {
      final decoded = jsonDecode(value);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList();
      }
      if (decoded is Map && decoded['days'] is List) {
        return (decoded['days'] as List)
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList();
      }
      return [];
    } catch (_) {
      return [];
    }
  }

  /// Extracts the complete weekly delivery days for a service subscription
  static List<String> getDeliveryDays(Map<String, dynamic> service) {
    final rawDays = service['delivery_days'];
    if (rawDays is List && rawDays.isNotEmpty) {
      final list = rawDays.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList();
      if (list.isNotEmpty) return list;
    }

    final repeatType = (service['repeat_type'] ?? 'Weekly').toString().toLowerCase();
    if (repeatType == 'daily') {
      return ['Every day (Monday - Sunday)'];
    }

    final schedule = decodeSchedule(service['schedule']);
    final days = <String>[];
    for (final dayItem in schedule) {
      final dayTitle = (dayItem['day_title'] ?? '').toString().trim();
      if (dayTitle.isNotEmpty && !days.contains(dayTitle)) {
        days.add(dayTitle);
      }
    }
    if (days.isNotEmpty) return days;

    final rawSelected = service['selected_days'];
    if (rawSelected is String && rawSelected.trim().isNotEmpty && !rawSelected.startsWith('{')) {
      final parts = rawSelected.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
      if (parts.isNotEmpty) return parts;
    }

    return ['Scheduled Days'];
  }

  /// Normalizes shift labels so "Morning" and "Morning Shift" match consistently
  static String normalizeShiftName(dynamic rawShift) {
    final trimmed = (rawShift ?? '').toString().trim();
    if (trimmed.isEmpty) return '';
    final lower = trimmed.toLowerCase();
    if (lower == 'morning' || lower == 'morning shift') return 'Morning';
    if (lower == 'afternoon' || lower == 'afternoon shift') return 'Afternoon';
    if (lower == 'evening' || lower == 'evening shift') return 'Evening';
    return trimmed;
  }

  /// Extracts shifts from service or schedule (handling both String and Map shift formats)
  static String getDeliveryShifts(Map<String, dynamic> service) {
    final schedule = decodeSchedule(service['schedule']);
    final shifts = <String>{};
    for (final day in schedule) {
      final rawShifts = day['shifts'];
      if (rawShifts is List) {
        for (final sh in rawShifts) {
          final rawTitle = sh is Map
              ? (sh['title'] ?? sh['shift'] ?? sh['shift_title'])
              : sh;
          final normalized = normalizeShiftName(rawTitle);
          if (normalized.isNotEmpty) {
            shifts.add(normalized);
          }
        }
      }
    }
    if (shifts.isNotEmpty) return shifts.join(', ');

    final rawShift = normalizeShiftName(service['shift']);
    if (rawShift.isNotEmpty) return rawShift;
    return '';
  }

  /// Extracts delivery quantity
  static String getDeliveryQuantity(Map<String, dynamic> service) {
    final rawQty = service['quantity']?.toString().trim() ?? '';
    if (rawQty.isNotEmpty) return rawQty;

    final schedule = decodeSchedule(service['schedule']);
    for (final day in schedule) {
      final q = day['quantity']?.toString().trim() ?? '';
      if (q.isNotEmpty) {
        final unit = (service['price_unit'] ?? service['unit'] ?? '').toString().trim();
        if (unit.isNotEmpty && !q.toLowerCase().contains(unit.toLowerCase())) {
          return '$q $unit';
        }
        return q;
      }
    }
    return '';
  }

  /// Extracts active extra items with their delivery days
  static List<Map<String, dynamic>> getExtraItems(Map<String, dynamic> service, List<String> parentDays) {
    final rawExtras = service['extra_requests'] ?? service['extra_items'];
    final List<Map<String, dynamic>> extras = [];
    if (rawExtras is List) {
      for (final ex in rawExtras) {
        if (ex is Map) {
          final st = (ex['status'] ?? 'accepted').toString().toLowerCase();
          if (st == 'accepted' || st == 'active' || st == 'in progress') {
            final map = Map<String, dynamic>.from(ex);
            final name = (map['item_name'] ?? map['extra_details'] ?? map['subservice_name'] ?? map['service_name'] ?? 'Extra Item').toString();
            map['item_name'] = name;

            // Resolve extra days
            final extraDays = <String>[];
            final rawDays = map['delivery_days'];
            if (rawDays is List && rawDays.isNotEmpty) {
              for (final d in rawDays) {
                final ds = d.toString().trim();
                if (ds.isNotEmpty && !extraDays.contains(ds)) extraDays.add(ds);
              }
            } else {
              final dates = map['selected_dates'];
              if (dates is List && dates.isNotEmpty) {
                for (final d in dates) {
                  final dateStr = (d is Map ? d['date'] : d)?.toString() ?? '';
                  if (dateStr.isNotEmpty) {
                    try {
                      final dt = DateTime.parse(dateStr.split('T')[0].trim());
                      final dayName = dayNames[dt.weekday - 1];
                      if (!extraDays.contains(dayName)) extraDays.add(dayName);
                    } catch (_) {}
                  }
                }
              }
            }

            if (extraDays.isEmpty) {
              map['delivery_days'] = parentDays;
            } else {
              map['delivery_days'] = extraDays;
            }
            extras.add(map);
          }
        }
      }
    }
    return extras;
  }

  /// Formats shift times from day object
  static String formatShifts(Map<String, dynamic> day) {
    final shifts = day['shifts'];
    if (shifts is List && shifts.isNotEmpty && shifts.first is Map) {
      return shifts
          .map((entry) {
            if (entry is! Map) return entry.toString();
            final title = entry['title'] ?? 'Shift';
            final from = entry['from_time'];
            final to = entry['to_time'];
            if (from != null && to != null) {
              return '$title ($from - $to)';
            }
            return title.toString();
          })
          .join(', ');
    }
    if (shifts is List && shifts.isNotEmpty) {
      return shifts.map((s) => s.toString()).join(', ');
    }
    return 'General';
  }

  /// Formats time window from service request
  /// Returns all 7 weekdays (`Monday`..`Sunday`) paired with each day's actual
  /// configured quantity from `service['schedule']` (or `0 <unit>` for
  /// unscheduled days). Never assumes all days share the same quantity.
  static List<Map<String, dynamic>> getAllWeekdayQuantities(
    Map<String, dynamic> service,
  ) {
    final unit = (service['price_unit'] ?? service['unit'] ?? '').toString().trim();
    final schedule = decodeSchedule(service['schedule']);
    final qtyByDay = <String, String>{};
    for (final day in schedule) {
      final rawName =
          (day['day_title'] ?? day['day'] ?? day['name'] ?? '').toString().trim();
      final lower = rawName.toLowerCase();
      final qRaw = day['quantity']?.toString().trim() ?? '';
      final qFormatted = qRaw.isNotEmpty
          ? ((unit.isNotEmpty && !qRaw.toLowerCase().contains(unit.toLowerCase()))
              ? '$qRaw $unit'
              : qRaw)
          : '';
      if (lower == 'every day' || lower == 'all days' || lower == 'daily') {
        for (final wd in dayNames) {
          qtyByDay[wd] = qFormatted;
        }
      } else {
        for (final wd in dayNames) {
          if (wd.toLowerCase() == lower ||
              wd.toLowerCase().startsWith(lower.substring(0, lower.length >= 3 ? 3 : lower.length))) {
            qtyByDay[wd] = qFormatted;
            break;
          }
        }
      }
    }
    return dayNames.map((wd) {
      final q = qtyByDay[wd] ?? '';
      final hasScheduled = q.isNotEmpty && !q.startsWith('0 ') && q != '0';
      return {
        'day': wd,
        'quantity': q.isNotEmpty ? q : (unit.isNotEmpty ? '0 $unit' : '0'),
        'is_scheduled': hasScheduled,
      };
    }).toList();
  }

  static String formatTimeWindow(Map<String, dynamic> service, [Map<String, dynamic>? day]) {
    // 1. Prefer the Resident's actual selected delivery window (availability window).
    final availStart = (service['availability_start_time'] ?? '').toString().trim();
    final availEnd = (service['availability_end_time'] ?? '').toString().trim();
    if (availStart.isNotEmpty && availEnd.isNotEmpty) {
      return '$availStart - $availEnd';
    }
    // 2. Next use the subscription's stored from_time / to_time.
    final from = (service['from_time'] ?? '').toString().trim();
    final to = (service['to_time'] ?? '').toString().trim();
    if (from.isNotEmpty && to.isNotEmpty) {
      return '$from - $to';
    }
    // 3. Fall back to the day's configured shift window.
    if (day != null) {
      final shifts = day['shifts'];
      if (shifts is List && shifts.isNotEmpty && shifts.first is Map) {
        final list = shifts.whereType<Map>().map((s) {
          final sf = s['from_time']?.toString().trim() ?? '';
          final st = s['to_time']?.toString().trim() ?? '';
          final title = s['title']?.toString().trim() ?? '';
          if (sf.isNotEmpty && st.isNotEmpty) {
            return title.isNotEmpty ? '$title ($sf - $st)' : '$sf - $st';
          }
          return title;
        }).where((str) => str.isNotEmpty).toList();
        if (list.isNotEmpty) return list.join(', ');
      }
    }
    if (from.isNotEmpty) {
      return from;
    }
    return '';
  }

  /// Returns active temporary pause metadata if present
  static Map<String, dynamic>? getActiveTemporaryPause(Map<String, dynamic> service) {
    final direct = service['active_temporary_pause'];
    if (direct is Map) {
      return Map<String, dynamic>.from(direct);
    }
    final list = service['temporary_pauses'];
    if (list is List && list.isNotEmpty) {
      final first = list.firstWhere((e) => e is Map, orElse: () => null);
      if (first is Map) return Map<String, dynamic>.from(first);
    }
    return null;
  }

  /// Checks whether a given date falls inside a temporary pause window for this service
  static bool isDateTemporarilyPaused(
    Map<String, dynamic> service,
    DateTime targetDate,
  ) {
    final dateOnly = DateTime(targetDate.year, targetDate.month, targetDate.day);
    final dateStr = '${dateOnly.year.toString().padLeft(4, '0')}-'
        '${dateOnly.month.toString().padLeft(2, '0')}-'
        '${dateOnly.day.toString().padLeft(2, '0')}';

    final visits = service['visits'];
    if (visits is List) {
      for (final v in visits) {
        if (v is Map) {
          final vDate = (v['service_date'] ?? '').toString();
          final vStatus = (v['status'] ?? '').toString().trim().toLowerCase();
          if (vDate.startsWith(dateStr) && vStatus == 'paused') {
            return true;
          }
        }
      }
    }

    final pauses = <Map<String, dynamic>>[];
    if (service['temporary_pauses'] is List) {
      for (final p in service['temporary_pauses'] as List) {
        if (p is Map) pauses.add(Map<String, dynamic>.from(p));
      }
    } else if (service['active_temporary_pause'] is Map) {
      pauses.add(Map<String, dynamic>.from(service['active_temporary_pause'] as Map));
    }

    for (final p in pauses) {
      final status = (p['status'] ?? 'Active').toString().trim().toLowerCase();
      if (status != 'active') continue;
      final fromD = (p['from_date'] ?? '').toString().trim();
      final toD = (p['to_date'] ?? '').toString().trim();
      if (fromD.length >= 10 && toD.length >= 10) {
        final f = fromD.substring(0, 10);
        final t = toD.substring(0, 10);
        if (dateStr.compareTo(f) >= 0 && dateStr.compareTo(t) <= 0) {
          return true;
        }
      }
    }
    return false;
  }

  /// Checks if regular service is scheduled on a particular target date
  static bool isScheduledOnDate(
    Map<String, dynamic> service,
    DateTime targetDate,
  ) {
    if (!isSubscriptionActive(service['status'])) return false;
    if (isDateTemporarilyPaused(service, targetDate)) return false;

    // Check start date if available
    final startDateStr = service['start_date']?.toString();
    if (startDateStr != null && startDateStr.isNotEmpty) {
      try {
        final startDate = DateTime.parse(startDateStr);
        final dateOnly = DateTime(targetDate.year, targetDate.month, targetDate.day);
        final startOnly = DateTime(startDate.year, startDate.month, startDate.day);
        if (dateOnly.isBefore(startOnly)) return false;
      } catch (_) {}
    }

    if (service['is_shared_service'] == true) {
      if (service['selected_dates'] is List &&
          (service['selected_dates'] as List).isNotEmpty) {
        final targetDateStr = '${targetDate.year.toString().padLeft(4, '0')}-'
            '${targetDate.month.toString().padLeft(2, '0')}-'
            '${targetDate.day.toString().padLeft(2, '0')}';
        final allowedDates = (service['selected_dates'] as List)
            .map((e) => e.toString().trim())
            .where((s) => s.length >= 10)
            .map((s) => s.substring(0, 10))
            .toSet();
        return allowedDates.contains(targetDateStr);
      }
      final endDateStr = (service['end_date'] ?? service['expiry_date'])?.toString();
      if (endDateStr != null && endDateStr.isNotEmpty) {
        try {
          final endDate = DateTime.parse(endDateStr);
          final dateOnly = DateTime(targetDate.year, targetDate.month, targetDate.day);
          final endOnly = DateTime(endDate.year, endDate.month, endDate.day);
          if (dateOnly.isAfter(endOnly)) return false;
        } catch (_) {}
      }
    }

    if (_isOneTimeService(service)) {
      final oneTimeDateStr = _resolveOneTimeDateStr(service);
      if (oneTimeDateStr != null) {
        final targetDateStr = '${targetDate.year.toString().padLeft(4, '0')}-'
            '${targetDate.month.toString().padLeft(2, '0')}-'
            '${targetDate.day.toString().padLeft(2, '0')}';
        return targetDateStr == oneTimeDateStr;
      }
    }

    final repeatType = (service['repeat_type'] ?? 'Weekly').toString().toLowerCase();
    final schedule = decodeSchedule(service['schedule']);
    final targetWeekday = targetDate.weekday; // 1 = Mon, 7 = Sun
    final targetDayName = dayNames[targetWeekday - 1].toLowerCase();

    // Check if any schedule entry matches target day
    final matchingDays = schedule.where((d) {
      final dayTitle = (d['day_title'] ?? d['day'] ?? d['name'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      return dayTitle == targetDayName ||
          dayTitle == 'every day' ||
          dayTitle == 'everyday' ||
          dayTitle == 'all days';
    }).toList();

    if (matchingDays.isEmpty) {
      // If repeat type is Daily and schedule is empty or doesn't specify days
      if (repeatType == 'daily') return true;
      return false;
    }

    // If weekly or daily with day matched
    if (repeatType == 'weekly' || repeatType == 'daily') {
      return true;
    }

    // If monthly: Check month rule
    // By project convention, monthly service repeats on the configured weekday each week of the month,
    // or if specific day of month is configured.
    return true;
  }

  /// Calculates next occurrence date from today
  static DateTime? getNextOccurrence(
    Map<String, dynamic> service, [
    DateTime? fromDate,
  ]) {
    final start = fromDate ?? getNow();
    final today = DateTime(start.year, start.month, start.day);

    if (!isSubscriptionActive(service['status'])) return null;

    // Search up to 60 days ahead
    for (int i = 0; i < 60; i++) {
      final candidate = today.add(Duration(days: i));
      if (isScheduledOnDate(service, candidate)) {
        return candidate;
      }
    }
    return null;
  }

  /// Gathers all occurrences for today from active services and accepted extra service dates
  static List<Map<String, dynamic>> getTodayOccurrences(
    List<Map<String, dynamic>> services, [
    DateTime? now,
  ]) {
    final current = now ?? getNow();
    final today = DateTime(current.year, current.month, current.day);
    final todayStr = '${today.year.toString().padLeft(4, '0')}-'
        '${today.month.toString().padLeft(2, '0')}-'
        '${today.day.toString().padLeft(2, '0')}';
    final targetWeekday = today.weekday;
    final targetDayName = dayNames[targetWeekday - 1].toLowerCase();

    final List<Map<String, dynamic>> occurrences = [];

    for (final service in services) {
      if (!isServiceEntryActive(service)) {
        continue;
      }

      final isSharedService = service['is_shared_service'] == true ||
          service['request_kind']?.toString().toLowerCase() == 'shared';
      final altDeliveryMap = (service['alternate_delivery_statuses'] is Map)
          ? (service['alternate_delivery_statuses'] as Map)[todayStr]
          : null;
      final String? altDeliveryLabel = (altDeliveryMap is Map)
          ? altDeliveryMap['label']?.toString().trim()
          : null;
      final String? altAssignedName = (altDeliveryMap is Map)
          ? altDeliveryMap['alternate_user_name']?.toString().trim()
          : null;

      // 1. Regular active service
      if (isScheduledOnDate(service, today)) {
        final schedule = decodeSchedule(service['schedule']);
        final dayMatches = schedule
            .where((d) =>
                (d['day_title'] ?? d['day'] ?? '')
                    .toString()
                    .trim()
                    .toLowerCase() ==
                targetDayName)
            .toList();
        final dayObj = dayMatches.isNotEmpty ? dayMatches.first : null;
        
        final quantity = dayObj?['quantity']?.toString().trim();
        final unit = (service['price_unit'] ?? service['unit'] ?? '').toString().trim();
        final quantityDisplay = (quantity != null && quantity.isNotEmpty)
            ? (unit.isNotEmpty && !quantity.toLowerCase().contains(unit.toLowerCase())
                ? '$quantity $unit'.trim()
                : quantity)
            : (unit.isNotEmpty ? '1 $unit' : '');

        // Determine today's visit status and alternative provider if available
        String deliveryStatus = normalizeStatus(service['status']);
        String providerName = (service['provider_name'] ?? 'Provider').toString();
        final visits = service['visits'];
        if (visits is List) {
          final todayVisit = visits.whereType<Map>().firstWhere(
            (v) => (v['service_date'] ?? '').toString().startsWith(todayStr),
            orElse: () => {},
          );
          if (todayVisit.isNotEmpty) {
            if (todayVisit['status'] != null) {
              final vStat = todayVisit['status'].toString().trim();
              if (vStat.isNotEmpty) {
                deliveryStatus = normalizeStatus(vStat);
              }
            }
            final altName = todayVisit['alternative_provider_name'] ??
                todayVisit['proposed_alternative_provider_name'];
            if (altName != null && altName.toString().trim().isNotEmpty) {
              providerName = altName.toString().trim();
            }
          }
        }
        if (!isSharedService &&
            altDeliveryLabel != null &&
            altDeliveryLabel.isNotEmpty) {
          deliveryStatus = altDeliveryLabel;
          if (altAssignedName != null && altAssignedName.isNotEmpty) {
            providerName = altAssignedName;
          }
        }
        final serviceAddress = (service['address'] ?? service['area'] ?? '').toString();

        // Extract shifts configured for this day
        final shiftsList = (dayObj != null && dayObj['shifts'] is List)
            ? (dayObj['shifts'] as List)
            : [];

        if (shiftsList.isNotEmpty) {
          final seenShiftKeys = <String>{};
          for (final s in shiftsList) {
            String sTitle = 'Morning';
            String sTimeWindow = '';
            if (s is Map) {
              final normalized = normalizeShiftName(
                s['title'] ?? s['shift'] ?? s['shift_title'],
              );
              sTitle = normalized.isNotEmpty ? normalized : 'Morning';
              final from = s['from_time']?.toString() ?? '';
              final to = s['to_time']?.toString() ?? '';
              if (from.isNotEmpty && to.isNotEmpty) {
                sTimeWindow = '$from - $to';
              } else if (from.isNotEmpty) {
                sTimeWindow = from;
              }
            } else if (s is String && s.trim().isNotEmpty) {
              final normalized = normalizeShiftName(s);
              sTitle = normalized.isNotEmpty ? normalized : 'Morning';
              final sLower = sTitle.toLowerCase();
              if (sLower == 'morning') {
                sTimeWindow = '06:00 - 10:00';
              } else if (sLower == 'afternoon') {
                sTimeWindow = '12:00 - 16:00';
              } else if (sLower == 'evening') {
                sTimeWindow = '18:00 - 22:00';
              }
            }

            final shiftKey = sTitle.toLowerCase();
            if (!seenShiftKeys.add(shiftKey)) {
              continue;
            }

            occurrences.add({
              'is_extra': false,
              'request_id': service['request_id'],
              'is_shared_service': isSharedService,
              'shared_by_name': service['shared_by_name'],
              'arrangement_id': service['arrangement_id'],
              'service_name': service['service_name'] ?? 'Service',
              'subservice_name': service['subservice_name'] ?? '',
              'provider_name': providerName,
              'provider_image': service['provider_image'],
              'provider_contact': service['provider_contact'] ?? '',
              'shift': sTitle,
              'time_window': sTimeWindow.isNotEmpty ? sTimeWindow : formatTimeWindow(service, dayObj),
              'quantity': quantityDisplay,
              'status': normalizeStatus(service['status']),
              'delivery_status': deliveryStatus,
              'price': service['service_price'],
              'unit': unit,
              'address': serviceAddress,
              'service_data': service,
            });
          }
        } else {
          occurrences.add({
            'is_extra': false,
            'request_id': service['request_id'],
            'is_shared_service': isSharedService,
            'shared_by_name': service['shared_by_name'],
            'arrangement_id': service['arrangement_id'],
            'service_name': service['service_name'] ?? 'Service',
            'subservice_name': service['subservice_name'] ?? '',
            'provider_name': providerName,
            'provider_image': service['provider_image'],
            'provider_contact': service['provider_contact'] ?? '',
            'shift': 'Morning',
            'time_window': formatTimeWindow(service, dayObj),
            'quantity': quantityDisplay,
            'status': normalizeStatus(service['status']),
            'delivery_status': deliveryStatus,
            'price': service['service_price'],
            'unit': unit,
            'address': serviceAddress,
            'service_data': service,
          });
        }
      }

      // 2. Accepted extra requests under this service scheduled for today.
      // Attach to the parent regular occurrence(s) for today so Resident
      // sees Regular + Extra together in ONE card using the parent's actual
      // address and shift/time window. Emit standalone only if the parent
      // regular service is not scheduled today.
      final extraRequests = service['extra_requests'];
      final todayExtras = <Map<String, dynamic>>[];
      if (extraRequests is List) {
        for (final extra in extraRequests) {
          if (extra is! Map) continue;
          final extraMap = Map<String, dynamic>.from(extra);
          final extraStatus = normalizeStatus(extraMap['status']);
          if (extraStatus != 'Active') continue;

          final selectedDates = extraMap['selected_dates'];
          final cancelledDates = (extraMap['cancelled_dates'] as List? ?? [])
              .map((e) => e.toString())
              .toSet();

          bool hasToday = false;
          String extraQuantity = '';
          String extraDateStatus = 'Accepted';
          if (selectedDates is List) {
            for (final d in selectedDates) {
              String dStr = '';
              if (d is Map) {
                dStr = d['date']?.toString() ?? '';
                final dSt =
                    (d['status'] ?? 'Accepted').toString().trim().toLowerCase();
                if (dStr == todayStr &&
                    !cancelledDates.contains(dStr) &&
                    dSt == 'accepted') {
                  hasToday = true;
                  extraQuantity = d['quantity']?.toString() ?? '';
                  extraDateStatus =
                      (d['delivery_status'] ?? d['status'] ?? 'Accepted')
                          .toString();
                  break;
                }
              } else if (d is String) {
                dStr = d;
                if (dStr == todayStr && !cancelledDates.contains(dStr)) {
                  hasToday = true;
                  break;
                }
              }
            }
          }

          if (hasToday) {
            final unit = service['price_unit'] ?? service['unit'] ?? '';
            todayExtras.add({
              'request_id': extraMap['request_id'],
              'quantity': extraQuantity.isNotEmpty
                  ? '$extraQuantity $unit'.trim()
                  : 'Extra Service',
              'status': normalizeStatus(extraDateStatus),
              'extra_details': extraMap['extra_details'] ?? '',
              'service_data': extraMap,
            });
          }
        }
      }

      if (todayExtras.isNotEmpty) {
        final parentOccurrencesForToday = occurrences
            .where((occ) =>
                occ['is_extra'] != true &&
                occ['request_id'] == service['request_id'])
            .toList();
        if (parentOccurrencesForToday.isNotEmpty) {
          for (final occ in parentOccurrencesForToday) {
            occ['extra_items'] = todayExtras;
          }
        } else {
          // Non-regular day extra: still inherit parent's actual address and
          // schedule time window instead of hardcoding 'Morning' / 'Active'.
          final unit = service['price_unit'] ?? service['unit'] ?? '';
          final inheritedShift = getDeliveryShifts(service);
          final firstExtra = todayExtras.first;
          final fallbackProvider =
              (service['provider_name'] ?? 'Provider').toString();
          final fallbackAddress =
              (service['address'] ?? service['delivery_address'] ?? '')
                  .toString()
                  .trim();
          occurrences.add({
            'is_extra': true,
            'request_id': firstExtra['request_id'] ?? service['request_id'],
            'parent_request_id': service['request_id'],
            'service_name': service['service_name'] ?? 'Service',
            'subservice_name': service['subservice_name'] ?? '',
            'provider_name': fallbackProvider,
            'provider_image': service['provider_image'],
            'provider_contact': service['provider_contact'] ?? '',
            'shift': inheritedShift.isNotEmpty ? inheritedShift : 'Morning',
            'time_window': formatTimeWindow(service),
            'quantity': firstExtra['quantity'],
            'status': firstExtra['status'],
            'delivery_status': firstExtra['status'],
            'price': service['service_price'],
            'unit': unit,
            'address': fallbackAddress,
            'service_data': service,
            'extra_details': firstExtra['extra_details'] ?? '',
            'extra_items': todayExtras,
          });
        }
      }
    }

    return occurrences;
  }

  /// Maps service category name to an IconData
  static IconData getServiceIcon(String? serviceName) {
    final name = (serviceName ?? '').toLowerCase();
    if (name.contains('milk')) {
      return Icons.local_drink_rounded;
    } else if (name.contains('garbage') || name.contains('waste')) {
      return Icons.delete_outline_rounded;
    } else if (name.contains('newspaper') || name.contains('news')) {
      return Icons.menu_book_rounded;
    } else if (name.contains('clean')) {
      return Icons.cleaning_services_rounded;
    } else if (name.contains('water')) {
      return Icons.water_drop_rounded;
    }
    return Icons.miscellaneous_services_rounded;
  }

  /// Color for service icon background
  static Color getServiceColor(String? serviceName) {
    final name = (serviceName ?? '').toLowerCase();
    if (name.contains('milk')) {
      return Colors.blue;
    } else if (name.contains('garbage') || name.contains('waste')) {
      return Colors.teal;
    } else if (name.contains('newspaper') || name.contains('news')) {
      return Colors.orange;
    }
    return Colors.indigo;
  }

  static String formatDisplayDate(DateTime date) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return '${date.day} ${months[date.month - 1]} ${date.year}';
  }
}

