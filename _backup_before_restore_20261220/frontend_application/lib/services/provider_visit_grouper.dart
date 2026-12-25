import 'dart:math' as math;

import '../models/provider_visit_model.dart';

/// Represents one or more compatible deliveries going to the same actual
/// recipient at the same address and overlapping time window on the same date.
///
/// Underlying [ProviderVisitModel] records remain completely separate and are
/// never merged or overwritten.
class ProviderVisitGroup {
  final int? recipientUserId;
  final String displayName;
  final String addressLabel;
  final List<ProviderVisitModel> visits;

  const ProviderVisitGroup({
    required this.recipientUserId,
    required this.displayName,
    required this.addressLabel,
    required this.visits,
  });

  bool get isGrouped => visits.length > 1;
  ProviderVisitModel get primaryVisit => visits.first;

  bool get hasRegular => visits.any((v) => !v.isExtra);
  bool get hasExtra => visits.any((v) => v.isExtra);

  /// Visits that are still eligible to transition (not yet Completed/Confirmed/Awaiting Resident).
  List<ProviderVisitModel> get unfinishedVisits =>
      visits.where((v) => !ProviderVisitGrouper.isFinalStatus(v)).toList();

  bool get allCompleted => unfinishedVisits.isEmpty;
  bool get anyInProgress => unfinishedVisits.any((v) => v.isInProgress);
  bool get anyArrived => unfinishedVisits.any((v) => v.isArrived);
  bool get anyStopped => unfinishedVisits.any((v) => v.isStopped);
}

class ProviderVisitGrouper {
  /// Resolves the actual recipient user ID for a delivery occurrence.
  /// Strictly uses numeric IDs — never displayed names.
  static int? actualRecipientId(ProviderVisitModel v) {
    if (v.isSharedDelivery && v.deliverToUserId != null) {
      return v.deliverToUserId;
    }
    return v.residentId;
  }

  /// Counts unique customers using actual recipient user IDs.
  /// Visits without a user ID fall back to their unique `requestId` so two
  /// different residents with the same name are never collapsed into one.
  static int countUniqueCustomers(Iterable<ProviderVisitModel> visits) {
    final keys = <String>{};
    for (final v in visits) {
      final uid = actualRecipientId(v);
      if (uid != null && uid > 0) {
        keys.add('u:$uid');
      } else {
        keys.add('r:${v.requestId}');
      }
    }
    return keys.length;
  }

  static bool isFinalStatus(ProviderVisitModel v) {
    final att = (v.attendanceStatus ?? '').trim();
    return v.isCompleted ||
        v.status == 'Completed' ||
        att == 'Confirmed' ||
        att == 'Auto-confirmed' ||
        att == 'Awaiting Resident' ||
        att == 'Disputed';
  }

  static String _normalizeAddress(ProviderVisitModel v) {
    final dest = (v.destinationAddress ?? '').trim().toLowerCase();
    if (dest.isNotEmpty && !dest.contains('not configured')) {
      return dest.replaceAll(RegExp(r'\s+'), ' ');
    }
    final parts = [v.houseName, v.area, v.city]
        .where((p) => p != null && p.trim().isNotEmpty)
        .map((p) => p!.trim().toLowerCase())
        .toList();
    return parts.join(', ').replaceAll(RegExp(r'\s+'), ' ');
  }

  static int? _parseMinutes(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final m = RegExp(r'(\d{1,2}):(\d{2})').firstMatch(raw.trim());
    if (m == null) return null;
    final h = int.tryParse(m.group(1)!);
    final min = int.tryParse(m.group(2)!);
    if (h == null || min == null || h < 0 || h > 23 || min < 0 || min > 59) {
      return null;
    }
    return h * 60 + min;
  }

  /// Returns true when two delivery time windows overlap (or share exact start time).
  /// Non-overlapping windows (e.g. 06:00–09:00 vs 17:00–20:00) return false.
  static bool areTimeWindowsCompatible(
    ProviderVisitModel a,
    ProviderVisitModel b,
  ) {
    final aStart = _parseMinutes(a.time);
    final bStart = _parseMinutes(b.time);
    if (aStart == null || bStart == null) {
      return a.time.trim() == b.time.trim();
    }
    final aEnd = _parseMinutes(a.toTime) ?? (aStart + 60);
    final bEnd = _parseMinutes(b.toTime) ?? (bStart + 60);
    // Overlap if start of one is strictly before or equal to end of the other
    return aStart <= bEnd && bStart <= aEnd;
  }

  static bool areLocationsCompatible(
    ProviderVisitModel a,
    ProviderVisitModel b,
  ) {
    final aLat = a.destinationLat;
    final aLon = a.destinationLon;
    final bLat = b.destinationLat;
    final bLon = b.destinationLon;
    if (aLat != null && aLon != null && bLat != null && bLon != null) {
      final dLat = (aLat - bLat) * 111.0;
      final dLon =
          (aLon - bLon) * 111.0 * math.cos(aLat * math.pi / 180.0);
      final distKm = math.sqrt(dLat * dLat + dLon * dLon);
      if (distKm > 0.05) return false; // > 50 m apart -> separate delivery stop
    }
    final addrA = _normalizeAddress(a);
    final addrB = _normalizeAddress(b);
    if (addrA.isNotEmpty && addrB.isNotEmpty && addrA != addrB) {
      return false;
    }
    return true;
  }

  static bool canGroupTogether(ProviderVisitModel a, ProviderVisitModel b) {
    final idA = actualRecipientId(a);
    final idB = actualRecipientId(b);
    if (idA == null || idB == null || idA != idB) return false;
    if (a.date != b.date) return false;
    if (a.isSharedDelivery != b.isSharedDelivery) return false;
    if (a.isAlternativeProvider != b.isAlternativeProvider) return false;
    if (!areLocationsCompatible(a, b)) return false;
    if (!areTimeWindowsCompatible(a, b)) return false;
    return true;
  }

  /// Groups compatible deliveries while preserving the original ranking order.
  static List<ProviderVisitGroup> groupCompatibleVisits(
    List<ProviderVisitModel> visits,
  ) {
    final groups = <List<ProviderVisitModel>>[];
    for (final v in visits) {
      List<ProviderVisitModel>? target;
      for (final g in groups) {
        if (g.every((existing) => canGroupTogether(existing, v))) {
          target = g;
          break;
        }
      }
      if (target != null) {
        target.add(v);
      } else {
        groups.add([v]);
      }
    }

    return groups.map((list) {
      // Show Regular lines first, then Extra lines.
      list.sort((a, b) {
        if (a.isExtra == b.isExtra) return a.requestId.compareTo(b.requestId);
        return a.isExtra ? 1 : -1;
      });
      final primary = list.first;
      final name = (primary.isSharedDelivery &&
              primary.deliverToName != null &&
              primary.deliverToName!.trim().isNotEmpty)
          ? primary.deliverToName!.trim()
          : primary.clientName;
      return ProviderVisitGroup(
        recipientUserId: actualRecipientId(primary),
        displayName: name,
        addressLabel: primary.areaCityDisplay,
        visits: list,
      );
    }).toList();
  }
}
