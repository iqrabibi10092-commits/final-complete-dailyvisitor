import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../db_manager.dart';
import '../helpers/app_helpers.dart';
import '../helpers/date_and_sharing_helpers.dart';
import '../helpers/schedule_helpers.dart';
import 'price_revisions_feature.dart';

class ResidentRequestsHandler {
  static Map<String, dynamic> _validateAndFormatSchedule({
    required Database db,
    required int providerOfferingId,
    required int providerUserId,
    required dynamic schedule,
    bool enforceStrictProviderConfig = true,
  }) {
    final offeredMap =
        ShiftValidationHelper.fetchProviderOfferedShiftsMap(db, [providerOfferingId]);
    final providerDayMap = offeredMap[providerOfferingId];
    final providerHasConfig = providerDayMap != null && providerDayMap.isNotEmpty;

    var fallbackProviderShifts = <Map<String, dynamic>>[];
    if (!providerHasConfig) {
      fallbackProviderShifts = db.select(
        '''
        SELECT shift_id, title, substr(from_time, 1, 5) AS from_time, substr(to_time, 1, 5) AS to_time
        FROM ProviderShift
        WHERE provider_id = ?;
        ''',
        [providerUserId],
      ).map((r) => Map<String, dynamic>.from(r)).toList();
    }

    String? overallFromTime;
    String? overallToTime;
    final formattedDays = <Map<String, dynamic>>[];

    if (schedule is! List || schedule.isEmpty) {
      return {
        'formattedDays': formattedDays,
        'overallFromTime': '06:00',
        'overallToTime': '10:00',
      };
    }

    for (final item in schedule) {
      final dayTitle =
          (item is Map && item['day_title'] != null && item['day_title'].toString().trim().isNotEmpty)
              ? item['day_title'].toString().trim()
              : 'Monday';
      final dayLower = dayTitle.toLowerCase();
      final rawShifts = (item is Map && item['shifts'] is List)
          ? item['shifts'] as List
          : const [];
      final quantity = (item is Map && item['quantity'] != null)
          ? item['quantity'].toString()
          : '';

      final offeredForDay = providerHasConfig
          ? (providerDayMap[dayLower] ?? const <OfferedShiftEntry>[])
          : const <OfferedShiftEntry>[];

      if (enforceStrictProviderConfig && providerHasConfig) {
        if (offeredForDay.isEmpty) {
          return {'error': 'Selected provider is not available on $dayTitle.'};
        }
        if (rawShifts.isEmpty) {
          return {
            'error':
                'Please select a valid shift for $dayTitle. Available shift(s): ${offeredForDay.map((o) => o.title).join(', ')}.',
          };
        }
      }

      final structuredShifts = <Map<String, String>>[];
      final seenShiftKeys = <String>{};

      for (final shiftEntry in rawShifts) {
        final rawTitle = shiftEntry is Map ? shiftEntry['title'] : shiftEntry;
        final reqTitle = ShiftValidationHelper.canonicalShiftTitle(rawTitle);
        final reqKey = ShiftValidationHelper.normalizeShiftKey(reqTitle);
        if (reqKey.isEmpty || seenShiftKeys.contains(reqKey)) continue;
        seenShiftKeys.add(reqKey);

        if (providerHasConfig) {
          final matched =
              offeredForDay.where((o) => o.shiftKey == reqKey).firstOrNull;
          if (matched == null) {
            if (enforceStrictProviderConfig) {
              return {
                'error':
                    'Selected provider does not offer $reqTitle shift on $dayTitle. Available shift(s): ${offeredForDay.map((o) => o.title).join(', ')}.',
              };
            }
            continue;
          }
          structuredShifts.add({
            'title': matched.title,
            'from_time': matched.fromTime,
            'to_time': matched.toTime,
          });
        } else {
          final matched = fallbackProviderShifts
              .where((ps) =>
                  ShiftValidationHelper.normalizeShiftKey(ps['title']) == reqKey)
              .firstOrNull;
          final defaults = ShiftValidationHelper.defaultTimesForShift(reqTitle);
          structuredShifts.add({
            'title': matched != null
                ? ShiftValidationHelper.canonicalShiftTitle(matched['title'])
                : reqTitle,
            'from_time': matched != null
                ? (matched['from_time']?.toString() ?? defaults['from_time']!)
                : ((shiftEntry is Map && shiftEntry['from_time'] != null)
                    ? shiftEntry['from_time'].toString()
                    : defaults['from_time']!),
            'to_time': matched != null
                ? (matched['to_time']?.toString() ?? defaults['to_time']!)
                : ((shiftEntry is Map && shiftEntry['to_time'] != null)
                    ? shiftEntry['to_time'].toString()
                    : defaults['to_time']!),
          });
        }
      }

      if (enforceStrictProviderConfig && providerHasConfig && structuredShifts.isEmpty) {
        return {
          'error':
              'Please select at least one offered shift for $dayTitle: ${offeredForDay.map((o) => o.title).join(', ')}.',
        };
      }

      for (final s in structuredShifts) {
        final ft = s['from_time']!;
        final tt = s['to_time']!;
        if (overallFromTime == null || ft.compareTo(overallFromTime) < 0) {
          overallFromTime = ft;
        }
        if (overallToTime == null || tt.compareTo(overallToTime) > 0) {
          overallToTime = tt;
        }
      }

      formattedDays.add({
        'day_title': dayTitle,
        'shifts': structuredShifts,
        'quantity': quantity,
      });
    }

    return {
      'formattedDays': formattedDays,
      'overallFromTime': overallFromTime ?? '06:00',
      'overallToTime': overallToTime ?? '10:00',
    };
  }

  static LocalResponse createServiceRequest(
    Database db, {
    required Map<String, dynamic> body,
  }) {
    final availabilityStartTime = body['availability_start_time'];
    OneHourWindow? requestedWindow;
    if (availabilityStartTime != null &&
        availabilityStartTime.toString().trim().isNotEmpty) {
      requestedWindow =
          ShiftValidationHelper.computeOneHourWindow(availabilityStartTime);
      if (requestedWindow == null) {
        return const LocalResponse(400, {
          'success': false,
          'message': 'Invalid availability_start_time format. Use HH:mm or h:mm AM/PM.',
        });
      }
    }

    final parentReqId = body['parent_request_id'] != null
        ? int.tryParse(body['parent_request_id'].toString())
        : null;
    final isExtra = body['request_kind'] == 'Extra' || parentReqId != null;
    final resId = int.tryParse((body['resident_id'] ?? '').toString());
    var provId = int.tryParse((body['provider_id'] ?? '').toString());
    var subId = int.tryParse(
        (body['subservice_id'] ?? body['sub_service_id'] ?? '').toString());

    if (resId == null || resId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid resident_id is required.',
      });
    }

    Map<String, dynamic>? parentParsedSchedule;
    if (isExtra && parentReqId != null) {
      final parentRes = db.select(
        '''
        SELECT
          sr.request_id, sr.resident_id, sr.provider_id, sr.sub_service_id,
          sr.service_price, sr.price_unit, sr.status, sr.selected_days,
          sp.provider_id AS sp_provider_id, sp.user_id AS sp_user_id
        FROM ServiceRequests sr
        LEFT JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
        WHERE sr.request_id = ?
        LIMIT 1;
        ''',
        [parentReqId],
      );
      if (parentRes.isEmpty) {
        return const LocalResponse(404, {
          'success': false,
          'message': 'Parent service subscription not found.',
        });
      }
      final parentSr = parentRes.first;
      if (parentSr['resident_id'] != resId) {
        return const LocalResponse(403, {
          'success': false,
          'message': 'Unauthorized: You do not own the parent subscription.',
        });
      }
      if (provId == null || provId <= 0) {
        provId = (parentSr['sp_provider_id'] ?? parentSr['provider_id']) as int?;
      }
      if (subId == null || subId <= 0) {
        subId = parentSr['sub_service_id'] as int?;
      }
      parentParsedSchedule =
          JsonScheduleHelper.parseSelectedDaysSafe(parentSr['selected_days']);
    }

    if (provId == null || provId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid provider_id is required.',
      });
    }
    if (subId == null || subId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid subservice_id is required.',
      });
    }

    final residentRes = db.select(
      'SELECT user_id, user_name, role FROM Users WHERE user_id = ?;',
      [resId],
    );
    if (residentRes.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Resident user not found.',
      });
    }
    final residentUser = residentRes.first;
    if ((residentUser['role'] ?? '').toString().toUpperCase() != 'RESIDENT') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'User is not authorized as a resident.',
      });
    }

    final subRes = db.select(
      'SELECT Id, name, service_name, unit FROM SubService WHERE Id = ?;',
      [subId],
    );
    if (subRes.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Selected subservice does not exist.',
      });
    }
    final subservice = subRes.first;

    final provRes = db.select(
      '''
      SELECT sp.provider_id, sp.user_id AS provider_user_id, sp.unit_price, sp.service_radius_km, sp.is_active,
             u.user_name AS provider_name, u.role
      FROM ServiceProviders sp
      INNER JOIN Users u ON sp.user_id = u.user_id
      WHERE (sp.provider_id = ? OR sp.user_id = ?)
        AND sp.subservice_id = ?
        AND UPPER(TRIM(u.role)) = 'PROVIDER'
      ORDER BY CASE WHEN sp.provider_id = ? THEN 0 ELSE 1 END, sp.is_active DESC, sp.provider_id DESC
      LIMIT 1;
      ''',
      [provId, provId, subId, provId],
    );
    if (provRes.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Selected provider is not registered for this subservice.',
      });
    }
    final providerData = provRes.first;
    if (providerData['is_active'] != 1 && providerData['is_active'] != true) {
      return const LocalResponse(400, {
        'success': false,
        'message':
            'Selected provider offering is currently inactive and not accepting new service requests.',
      });
    }
    provId = providerData['provider_id'] as int;
    final targetProviderUserId = providerData['provider_user_id'] as int;

    if (!isExtra) {
      final dupCheck = db.select(
        '''
        SELECT request_id FROM ServiceRequests
        WHERE resident_id = ? AND provider_id = ? AND sub_service_id = ? AND status = 'Pending'
        LIMIT 1;
        ''',
        [resId, provId, subId],
      );
      if (dupCheck.isNotEmpty) {
        return const LocalResponse(409, {
          'success': false,
          'message': 'You already have a pending request for this service with this provider.',
        });
      }
    } else {
      if (parentReqId != null) {
        final parentSrRes = db.select(
          'SELECT selected_days, status FROM ServiceRequests WHERE request_id = ?;',
          [parentReqId],
        );
        if (parentSrRes.isNotEmpty) {
          final parentParsed =
              JsonScheduleHelper.parseSelectedDaysSafe(parentSrRes.first['selected_days']);
          final lc = parentParsed['subscription_lifecycle'];
          final lcState = lc is Map ? lc['state'] : null;
          if (lcState == 'Paused' || lcState == 'Ended') {
            return LocalResponse(400, {
              'success': false,
              'message': lcState == 'Ended'
                  ? 'Cannot request extra delivery: this subscription has ended.'
                  : 'Cannot request extra delivery while this subscription is paused pending unsubscribe approval.',
            });
          }
        }
      }

      final selectedDates = body['selected_dates'];
      final incomingDates = (selectedDates is List)
          ? selectedDates
              .map((d) => d is Map ? (d['date'] ?? '').toString() : d.toString())
              .where((s) => s.isNotEmpty)
              .toList()
          : <String>[];

      final extraCheckRes = db.select(
        '''
        SELECT request_id, selected_days FROM ServiceRequests
        WHERE resident_id = ? AND provider_id = ? AND sub_service_id = ? AND status = 'Pending';
        ''',
        [resId, provId, subId],
      );
      for (final row in extraCheckRes) {
        final parsed = JsonScheduleHelper.parseSelectedDaysSafe(row['selected_days']);
        if (parsed['request_kind'] == 'Extra') {
          final existingParentId = parsed['parent_request_id'] != null
              ? int.tryParse(parsed['parent_request_id'].toString())
              : null;
          if (parentReqId == existingParentId) {
            final existingDates = (parsed['selected_dates'] is List)
                ? (parsed['selected_dates'] as List)
                    .map((d) => d is Map ? (d['date'] ?? '').toString() : d.toString())
                    .where((s) => s.isNotEmpty)
                    .toList()
                : <String>[];
            final hasOverlap = incomingDates.any((inD) => existingDates.contains(inD));
            if (hasOverlap || (incomingDates.isEmpty && existingDates.isEmpty)) {
              return const LocalResponse(409, {
                'success': false,
                'message':
                    'A pending extra request already exists for this service on the requested date(s).',
              });
            }
          }
        }
      }
    }

    final validationResult = _validateAndFormatSchedule(
      db: db,
      providerOfferingId: provId,
      providerUserId: targetProviderUserId,
      schedule: body['schedule'],
      enforceStrictProviderConfig: !isExtra,
    );
    if (validationResult['error'] != null) {
      return LocalResponse(400, {
        'success': false,
        'message': validationResult['error'],
      });
    }

    final formattedDays = validationResult['formattedDays'] as List<Map<String, dynamic>>;
    final overallFromTime = validationResult['overallFromTime'] as String;
    final overallToTime = validationResult['overallToTime'] as String;

    if (requestedWindow != null && !isExtra && formattedDays.isNotEmpty) {
      for (final dayObj in formattedDays) {
        final shifts = dayObj['shifts'] as List<Map<String, String>>;
        final fitsAnyShift = shifts.any((s) =>
            ShiftValidationHelper.isWindowContainedInShift(
              requestedWindow!.startMinutes,
              requestedWindow.endMinutes,
              s['from_time'],
              s['to_time'],
            ));
        if (!fitsAnyShift) {
          return LocalResponse(400, {
            'success': false,
            'message':
                'Your 1-hour availability (${requestedWindow.startTime}-${requestedWindow.endTime}) must fall completely within the provider\'s offered shift on ${dayObj['day_title']}.',
          });
        }
      }
    }

    final effectiveFromTime = requestedWindow?.startTime ?? overallFromTime;
    final effectiveToTime = requestedWindow?.endTime ?? overallToTime;
    final requestStartDate =
        (body['start_date']?.toString().isNotEmpty == true)
            ? body['start_date'].toString()
            : AppClockHelper.getAppTodayDateString(db);

    final serviceType = (body['service_type'] ?? (isExtra ? 'One-Time' : 'Regular')).toString();
    final repeatType = (body['repeat_type'] ?? 'Weekly').toString();
    final isOneTimeReq = !isExtra &&
        OneTimeSubscriptionHelper.isOneTimeSubscription({
          'request_kind': 'Regular',
          'service_type': serviceType,
          'repeat_type': repeatType,
        });
    final oneTimeYmd =
        isOneTimeReq ? OneTimeSubscriptionHelper.formatYmdSafe(requestStartDate) : null;

    var normalizedExtraDates = <Map<String, dynamic>>[];
    late String selectedDaysJson;
    if (isExtra) {
      normalizedExtraDates =
          ExtraDatesHelper.normalizeExtraDates(body['selected_dates'], 'Pending');
      final inheritedStart =
          (requestedWindow?.startTime?.trim().isNotEmpty == true)
              ? requestedWindow!.startTime
              : parentParsedSchedule?['availability_start_time']?.toString();
      final inheritedEnd =
          (requestedWindow?.endTime?.trim().isNotEmpty == true)
              ? requestedWindow!.endTime
              : parentParsedSchedule?['availability_end_time']?.toString();
      selectedDaysJson = jsonEncode({
        'request_kind': 'Extra',
        'service_type': serviceType,
        'repeat_type': repeatType,
        'days': formattedDays,
        'availability_start_time': inheritedStart,
        'availability_end_time': inheritedEnd,
        'extra_details': (body['extra_details'] ?? '').toString().trim(),
        'parent_request_id': parentReqId,
        'selected_dates': normalizedExtraDates,
        'cancelled_dates': const [],
        'visit_statuses': <String, dynamic>{},
      });
    } else {
      selectedDaysJson = jsonEncode({
        'request_kind': 'Regular',
        'service_type': serviceType,
        'repeat_type': repeatType,
        if (oneTimeYmd != null) ...{
          'one_time_date': oneTimeYmd,
          'end_date': oneTimeYmd,
          'expiry_date': oneTimeYmd,
        },
        'days': formattedDays,
        'availability_start_time': requestedWindow?.startTime,
        'availability_end_time': requestedWindow?.endTime,
        'extra_details': null,
        'parent_request_id': null,
        'selected_dates': const [],
        'cancelled_dates': const [],
        'visit_statuses': <String, dynamic>{},
      });
    }

    // Ensure any due price revisions are active before capturing the
    // authoritative Provider-Service price on the new subscription.
    PriceRevisionsHandler.applyDuePriceRevisions(db);
    final freshProvPriceRow = db.select(
      'SELECT unit_price FROM ServiceProviders WHERE provider_id = ? LIMIT 1;',
      [provId],
    );
    final authoritativeUnitPrice = freshProvPriceRow.isNotEmpty
        ? ((freshProvPriceRow.first['unit_price'] as num?)?.toDouble() ?? 0.0)
        : ((providerData['unit_price'] as num?)?.toDouble() ?? 0.0);
    // Backend is the authority for service pricing; never trust client-formatted
    // price strings (e.g. "Rs. 1500").
    final parsedPrice = authoritativeUnitPrice > 0
        ? authoritativeUnitPrice
        : ((providerData['unit_price'] as num?)?.toDouble() ?? 0.0);
    final finalPriceUnit = (subservice['unit'] ?? 'unit').toString();
    final nowIso = AppClockHelper.getAppNowIso(db);

    return LocalDatabaseManager.instance.runInTransaction((txDb) {
      final insRes = txDb.select(
        '''
        INSERT INTO ServiceRequests (
          resident_id, provider_id, sub_service_id, start_date, selected_days,
          from_time, to_time, status, created_at, service_price, price_unit
        ) VALUES (?, ?, ?, ?, ?, ?, ?, 'Pending', ?, ?, ?)
        RETURNING request_id;
        ''',
        [
          resId,
          provId,
          subId,
          requestStartDate,
          selectedDaysJson,
          effectiveFromTime,
          effectiveToTime,
          nowIso,
          parsedPrice,
          finalPriceUnit,
        ],
      );
      final createdRequestId = insRes.first['request_id'] as int;

      final residentDisplayName =
          (residentUser['user_name'] ?? 'Resident').toString();
      final daysLabel = formattedDays
          .map((d) => (d['day_title'] ?? '').toString().trim())
          .where((s) => s.isNotEmpty)
          .join(', ');
      final timeLabel = (effectiveFromTime.isNotEmpty && effectiveToTime.isNotEmpty)
          ? '$effectiveFromTime - $effectiveToTime'
          : '';
      final notificationTitle =
          isExtra ? 'New Extra Service Request' : 'New service request';
      final baseExtraMsg = isExtra
          ? ExtraDatesHelper.buildExtraGroupedNotificationMessage(
              residentName: residentDisplayName,
              subserviceName: subservice['name']?.toString(),
              normalizedDates: normalizedExtraDates,
            )
          : '';
      final notificationMessage = isExtra
          ? (timeLabel.isNotEmpty
              ? '$baseExtraMsg | Available time: $timeLabel'
              : baseExtraMsg)
          : '$residentDisplayName requested ${subservice['name']}${timeLabel.isNotEmpty ? ' ($timeLabel)' : ''}${daysLabel.isNotEmpty ? ' on $daysLabel' : ''}.';

      final dupNotif = txDb.select(
        '''
        SELECT notification_id FROM Notifications
        WHERE request_id = ? AND user_id = ? AND notification_type = 'RequestPending'
        LIMIT 1;
        ''',
        [createdRequestId, targetProviderUserId],
      );
      if (dupNotif.isEmpty) {
        txDb.execute(
          '''
          INSERT INTO Notifications (
            user_id, request_id, notification_type, title, message, is_read, created_at, sender_user_id
          ) VALUES (?, ?, 'RequestPending', ?, ?, 0, ?, ?);
          ''',
          [
            targetProviderUserId,
            createdRequestId,
            notificationTitle,
            notificationMessage,
            nowIso,
            resId,
          ],
        );
      }

      return LocalResponse(201, {
        'success': true,
        'message': isExtra
            ? 'Extra service request sent to provider.'
            : 'Service request sent to provider.',
        'request_id': createdRequestId,
        'status': 'Pending',
      });
    });
  }

  static LocalResponse updateServiceRequest(
    Database db, {
    required int requestId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final currentUserId =
        int.tryParse((headers['x-user-id'] ?? body['resident_id'] ?? '').toString());
    if (requestId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId is required.',
      });
    }
    if (currentUserId == null || currentUserId <= 0) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Valid authenticated user ID is required.',
      });
    }

    OneHourWindow? requestedWindow;
    final availStart = body['availability_start_time'];
    if (availStart != null && availStart.toString().trim().isNotEmpty) {
      requestedWindow = ShiftValidationHelper.computeOneHourWindow(availStart);
      if (requestedWindow == null) {
        return const LocalResponse(400, {
          'success': false,
          'message': 'Invalid availability_start_time format. Use HH:mm or h:mm AM/PM.',
        });
      }
    }

    final srRes = db.select(
      'SELECT * FROM ServiceRequests WHERE request_id = ?;',
      [requestId],
    );
    if (srRes.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found.',
      });
    }
    final sr = srRes.first;
    if (sr['resident_id'] != currentUserId) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You do not own this service.',
      });
    }

    final normStatus = (sr['status'] ?? '').toString().trim().toUpperCase();
    if (normStatus == 'CANCELLED' || normStatus == 'REJECTED') {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Cannot edit cancelled or rejected services.',
      });
    }

    final parsed = JsonScheduleHelper.parseSelectedDaysSafe(sr['selected_days']);
    final lc = parsed['subscription_lifecycle'];
    final lcState = lc is Map ? lc['state'] : null;
    if (lcState == 'Paused' || lcState == 'Ended') {
      return LocalResponse(400, {
        'success': false,
        'message': lcState == 'Ended'
            ? 'Cannot edit a subscription that has ended.'
            : 'Cannot edit a subscription while an unsubscribe request is pending.',
      });
    }

    final quantity = body['quantity'];
    if (quantity != null && quantity.toString().isNotEmpty) {
      final numQty = double.tryParse(quantity.toString());
      if (numQty != null && numQty > 0 && parsed['days'] is List) {
        for (final d in parsed['days'] as List) {
          if (d is Map) d['quantity'] = numQty.toString();
        }
      }
    }

    final schedule = body['schedule'];
    if (schedule is List && schedule.isNotEmpty) {
      final spLookup = db.select(
        '''
        SELECT provider_id, user_id FROM ServiceProviders
        WHERE provider_id = ? OR (user_id = ? AND subservice_id = ?) OR user_id = ?
        ORDER BY CASE
          WHEN provider_id = ? THEN 0
          WHEN user_id = ? AND subservice_id = ? THEN 1
          ELSE 2 END, is_active DESC, provider_id DESC
        LIMIT 1;
        ''',
        [
          sr['provider_id'],
          sr['provider_id'],
          sr['sub_service_id'],
          sr['provider_id'],
          sr['provider_id'],
          sr['provider_id'],
          sr['sub_service_id'],
        ],
      );
      if (spLookup.isNotEmpty) {
        final spInfo = spLookup.first;
        final editValidation = _validateAndFormatSchedule(
          db: db,
          providerOfferingId: spInfo['provider_id'] as int,
          providerUserId: spInfo['user_id'] as int,
          schedule: schedule,
          enforceStrictProviderConfig: (parsed['request_kind'] ?? 'Regular') != 'Extra',
        );
        if (editValidation['error'] != null) {
          return LocalResponse(400, {
            'success': false,
            'message': editValidation['error'],
          });
        }
        parsed['days'] = editValidation['formattedDays'];
      } else {
        parsed['days'] = schedule;
      }
    }

    if (body['repeat_type'] != null &&
        body['repeat_type'].toString().trim().isNotEmpty) {
      parsed['repeat_type'] = body['repeat_type'].toString().trim();
    }

    if (requestedWindow != null) {
      final checkDays = parsed['days'] is List ? parsed['days'] as List : const [];
      if ((parsed['request_kind'] ?? 'Regular') != 'Extra' && checkDays.isNotEmpty) {
        for (final dayObj in checkDays) {
          if (dayObj is! Map) continue;
          final shifts = dayObj['shifts'] is List ? dayObj['shifts'] as List : const [];
          final fitsAnyShift = shifts.any((s) {
            final sTitle = s is Map ? s['title'] : s;
            final def = ShiftValidationHelper.defaultTimesForShift(sTitle);
            final fTime =
                (s is Map && s['from_time'] != null) ? s['from_time'] : def['from_time'];
            final tTime =
                (s is Map && s['to_time'] != null) ? s['to_time'] : def['to_time'];
            return ShiftValidationHelper.isWindowContainedInShift(
              requestedWindow!.startMinutes,
              requestedWindow.endMinutes,
              fTime,
              tTime,
            );
          });
          if (!fitsAnyShift) {
            return LocalResponse(400, {
              'success': false,
              'message':
                  'Your 1-hour availability (${requestedWindow.startTime}-${requestedWindow.endTime}) must fall completely within the provider\'s offered shift on ${dayObj['day_title']}.',
            });
          }
        }
      }
      parsed['availability_start_time'] = requestedWindow.startTime;
      parsed['availability_end_time'] = requestedWindow.endTime;
    }

    if (body['notes'] != null) {
      parsed['extra_details'] = body['notes'].toString();
    }

    final startDate = body['start_date']?.toString();
    if (OneTimeSubscriptionHelper.isOneTimeSubscription(parsed)) {
      final updatedOneTimeDate = OneTimeSubscriptionHelper.formatYmdSafe(
        startDate ?? sr['start_date'] ?? parsed['one_time_date'] ?? parsed['end_date'],
      );
      if (updatedOneTimeDate != null) {
        parsed['one_time_date'] = updatedOneTimeDate;
        parsed['end_date'] = updatedOneTimeDate;
        parsed['expiry_date'] = updatedOneTimeDate;
      }
    }

    final newPrice = sr['service_price'];
    final setClauses = <String>['selected_days = ?', 'service_price = ?'];
    final args = <Object?>[jsonEncode(parsed), newPrice];
    if (startDate != null && startDate.isNotEmpty) {
      setClauses.add('start_date = ?');
      args.add(startDate);
    }
    if (requestedWindow != null) {
      setClauses.add('from_time = ?');
      setClauses.add('to_time = ?');
      args.add(requestedWindow.startTime);
      args.add(requestedWindow.endTime);
    }
    args.add(requestId);

    db.execute(
      'UPDATE ServiceRequests SET ${setClauses.join(', ')} WHERE request_id = ?;',
      args,
    );

    // Notify provider about updated schedule / days / time / quantity
    final infoRows = db.select(
      '''
      SELECT
        sr.resident_id,
        sr.provider_id,
        substr(sr.from_time, 1, 5) AS from_time,
        substr(sr.to_time, 1, 5) AS to_time,
        u_res.user_name AS resident_name,
        s.name AS subservice_name,
        sp.user_id AS provider_user_id
      FROM ServiceRequests sr
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      LEFT JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (infoRows.isNotEmpty) {
      final info = infoRows.first;
      final provUserId = (info['provider_user_id'] ?? info['provider_id']) as int?;
      final resUserId = info['resident_id'] as int?;
      if (provUserId != null && provUserId > 0) {
        final resName = (info['resident_name'] ?? 'Resident').toString();
        final svcName = (info['subservice_name'] ?? 'service').toString();
        final daysList = (parsed['days'] is List) ? parsed['days'] as List : const [];
        final daysLabel = daysList
            .map((d) => d is Map ? (d['day_title'] ?? d['day'] ?? '').toString().trim() : d.toString().trim())
            .where((s) => s.isNotEmpty)
            .join(', ');
        final fromStr = (parsed['availability_start_time'] ?? info['from_time'] ?? '').toString().trim();
        final toStr = (parsed['availability_end_time'] ?? info['to_time'] ?? '').toString().trim();
        final timeLabel = (fromStr.isNotEmpty && toStr.isNotEmpty) ? '$fromStr - $toStr' : fromStr;
        final notifMsg =
            '$resName updated $svcName schedule${timeLabel.isNotEmpty ? ' ($timeLabel)' : ''}${daysLabel.isNotEmpty ? ' • Days: $daysLabel' : ''}.';
        final nowIso = AppClockHelper.getAppNowIso(db);
        db.execute(
          '''
          INSERT INTO Notifications (
            user_id, request_id, notification_type, title, message, is_read, created_at, sender_user_id
          ) VALUES (?, ?, 'ResidentMessage', ?, ?, 0, ?, ?);
          ''',
          [
            provUserId,
            requestId,
            'Service Schedule Updated',
            notifMsg,
            nowIso,
            resUserId,
          ],
        );
      }
    }

    return LocalResponse(200, {
      'success': true,
      'message': 'Service details updated successfully.',
      'service': {
        'request_id': requestId,
        'service_price': newPrice,
        'selected_days': parsed,
      },
    });
  }

  static LocalResponse cancelExtraDate(
    Database db, {
    required int requestId,
    required String serviceDate,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    if (requestId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId is required.',
      });
    }
    if (serviceDate.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid serviceDate is required.',
      });
    }
    final residentId =
        int.tryParse((body['resident_id'] ?? headers['x-user-id'] ?? '').toString());

    final srRes = db.select(
      'SELECT request_id, resident_id, provider_id, selected_days, status FROM ServiceRequests WHERE request_id = ?;',
      [requestId],
    );
    if (srRes.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found.',
      });
    }
    final sr = srRes.first;
    if (residentId != null && sr['resident_id'] != residentId) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You do not own this service request.',
      });
    }

    final scheduleData = JsonScheduleHelper.parseSelectedDaysSafe(sr['selected_days']);
    final cancelled = scheduleData['cancelled_dates'] is List
        ? List<dynamic>.from(scheduleData['cancelled_dates'] as List)
        : <dynamic>[];
    if (!cancelled.contains(serviceDate)) {
      cancelled.add(serviceDate);
    }
    scheduleData['cancelled_dates'] = cancelled;

    final visitStatuses = scheduleData['visit_statuses'] is Map
        ? Map<String, dynamic>.from(scheduleData['visit_statuses'] as Map)
        : <String, dynamic>{};
    final prev = visitStatuses[serviceDate] is Map
        ? Map<String, dynamic>.from(visitStatuses[serviceDate] as Map)
        : <String, dynamic>{};
    visitStatuses[serviceDate] = {
      ...prev,
      'status': 'Cancelled',
      'cancelled_at': DateTime.now().toUtc().toIso8601String(),
      'cancelled_by': 'Resident',
    };
    scheduleData['visit_statuses'] = visitStatuses;

    db.execute(
      'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
      [jsonEncode(scheduleData), requestId],
    );

    return LocalResponse(200, {
      'success': true,
      'message': 'Extra service date cancelled successfully.',
      'request_id': requestId,
      'cancelled_date': serviceDate,
    });
  }

  static List<String> _normalizeDateList(dynamic rawDates) {
    final out = <String>[];
    final seen = <String>{};
    if (rawDates is List) {
      for (final item in rawDates) {
        final formatted = JsonScheduleHelper.formatSqlDate(item);
        if (formatted != null && formatted.isNotEmpty && seen.add(formatted)) {
          out.add(formatted);
        }
      }
    } else if (rawDates != null) {
      final formatted = JsonScheduleHelper.formatSqlDate(rawDates);
      if (formatted != null && formatted.isNotEmpty && seen.add(formatted)) {
        out.add(formatted);
      }
    }
    out.sort();
    return out;
  }

  static LocalResponse skipDeliveryDates(
    Database db, {
    required int requestId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final residentId = int.tryParse(
      (headers['x-user-id'] ?? body['resident_id'] ?? body['user_id'] ?? '')
          .toString(),
    );
    final dates = _normalizeDateList(body['dates'] ?? body['service_date']);

    if (requestId <= 0 || dates.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId and at least one calendar date are required.',
      });
    }

    final rows = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.provider_id, sr.status, sr.selected_days,
             s.name AS service_name,
             sp.user_id AS provider_user_id,
             u_res.user_name AS resident_name
      FROM ServiceRequests sr
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      LEFT JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      LEFT JOIN Users u_res ON sr.resident_id = u_res.user_id
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service subscription not found.',
      });
    }

    final sr = rows.first;
    if (residentId != null && residentId > 0 && sr['resident_id'] != residentId) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You do not own this service subscription.',
      });
    }

    final statusUpper = (sr['status'] ?? '').toString().trim().toUpperCase();
    if (statusUpper != 'ACCEPTED' && statusUpper != 'ACTIVE') {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Only active subscriptions can skip delivery dates.',
      });
    }

    final scheduleData = JsonScheduleHelper.parseSelectedDaysSafe(sr['selected_days']);
    if ((scheduleData['request_kind'] ?? '').toString().toLowerCase() == 'extra') {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Use extra date cancellation for extra requests.',
      });
    }
    if (JsonScheduleHelper.getLifecycleInfo(scheduleData).isEnded) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Cannot skip dates on an ended subscription.',
      });
    }

    final todayStr = AppClockHelper.getAppTodayDateString(db);
    final visitStatuses = scheduleData['visit_statuses'] is Map
        ? Map<String, dynamic>.from(scheduleData['visit_statuses'] as Map)
        : <String, dynamic>{};

    // 1. Protect past, In Progress, Arrived, and Completed dates
    for (final d in dates) {
      if (d.compareTo(todayStr) < 0) {
        return LocalResponse(400, {
          'success': false,
          'message': 'Cannot skip past date $d (today is $todayStr).',
        });
      }
      final vEntry = visitStatuses[d];
      final vStatus = vEntry is Map ? (vEntry['status'] ?? '').toString().trim() : '';
      if (vStatus == 'In Progress' || vStatus == 'Arrived' || vStatus == 'Completed') {
        return LocalResponse(400, {
          'success': false,
          'message': 'Cannot skip $d because that delivery is already $vStatus.',
        });
      }
      final attRows = db.select(
        '''
        SELECT attendance_status FROM DeliveryAttendances
        WHERE request_id = ? AND substr(delivery_date, 1, 10) = ?
        LIMIT 1;
        ''',
        [requestId, d],
      );
      if (attRows.isNotEmpty) {
        final attSt = (attRows.first['attendance_status'] ?? '').toString().trim();
        if (attSt == 'Confirmed' ||
            attSt == 'Auto-confirmed' ||
            attSt == 'Awaiting Resident') {
          return LocalResponse(400, {
            'success': false,
            'message': 'Cannot skip $d because delivery attendance is already $attSt.',
          });
        }
      }
    }

    // 2. Option A: Block skipping any date with Pending or Accepted sharing arrangement
    final arrRows = db.select(
      '''
      SELECT a.arrangement_id, substr(a.service_date, 1, 10) AS service_date, a.status,
             u_rec.user_name AS recipient_name
      FROM ResidentNeighbourArrangements a
      LEFT JOIN Users u_rec ON a.recipient_user_id = u_rec.user_id
      WHERE a.service_request_id = ?
        AND a.status IN ('Pending', 'Accepted');
      ''',
      [requestId],
    );
    final sharedArrs = scheduleData['shared_arrangements'] is Map
        ? Map<String, dynamic>.from(scheduleData['shared_arrangements'] as Map)
        : <String, dynamic>{};

    for (final a in arrRows) {
      final aId = a['arrangement_id'].toString();
      final aStatus = (a['status'] ?? '').toString();
      final recName = (a['recipient_name'] ?? 'your friend').toString().trim();
      final sharedDatesForArr = <String>{};
      final baseD = a['service_date']?.toString();
      if (baseD != null && baseD.isNotEmpty) sharedDatesForArr.add(baseD);
      final metaEntry = sharedArrs[aId];
      if (metaEntry is Map && metaEntry['selected_dates'] is List) {
        for (final sd in metaEntry['selected_dates'] as List) {
          final clean = JsonScheduleHelper.formatSqlDate(sd);
          if (clean != null && clean.isNotEmpty) sharedDatesForArr.add(clean);
        }
      }
      for (final d in dates) {
        if (sharedDatesForArr.contains(d)) {
          return LocalResponse(409, {
            'success': false,
            'message':
                'Cannot skip $d because it has a $aStatus sharing arrangement with $recName. Manage or cancel the sharing arrangement first.',
          });
        }
      }
    }

    final existingCancelled = _normalizeDateList(scheduleData['cancelled_dates']);
    final newlySkipped = dates.where((d) => !existingCancelled.contains(d)).toList();
    if (newlySkipped.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Selected date(s) are already skipped.',
      });
    }

    final updatedCancelled = {...existingCancelled, ...newlySkipped}.toList()..sort();
    final nowIso = AppClockHelper.getAppNowIso(db);

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      scheduleData['cancelled_dates'] = updatedCancelled;
      for (final d in newlySkipped) {
        final prev = visitStatuses[d] is Map
            ? Map<String, dynamic>.from(visitStatuses[d] as Map)
            : <String, dynamic>{};
        visitStatuses[d] = {
          ...prev,
          'status': 'Cancelled',
          'skip_type': 'Skipped',
          'cancelled_at': nowIso,
          'cancelled_by': 'Resident',
        };
      }
      scheduleData['visit_statuses'] = visitStatuses;

      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(scheduleData), requestId],
      );

      final provUserId = sr['provider_user_id'] as int?;
      if (provUserId != null && provUserId > 0) {
        final resName = (sr['resident_name'] ?? 'Resident').toString().trim();
        final svcName = (sr['service_name'] ?? 'service').toString().trim();
        final formattedDates =
            AlternateAssignmentHelper.formatCalendarDates(newlySkipped);
        final dateLabel =
            formattedDates.isNotEmpty ? formattedDates : newlySkipped.join(', ');
        txDb.execute(
          '''
          INSERT INTO Notifications (
            user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
          ) VALUES (?, ?, 'ServicePaused', 'Delivery Skipped', ?, 0, ?, ?, ?);
          ''',
          [
            provUserId,
            requestId,
            '$resName has skipped $svcName delivery on $dateLabel.',
            nowIso,
            newlySkipped.first,
            sr['resident_id'],
          ],
        );
      }
    });

    return LocalResponse(200, {
      'success': true,
      'message': 'Selected delivery date(s) skipped successfully.',
      'request_id': requestId,
      'skipped_dates': newlySkipped,
      'cancelled_dates': updatedCancelled,
    });
  }

  static LocalResponse resumeDeliveryDates(
    Database db, {
    required int requestId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final residentId = int.tryParse(
      (headers['x-user-id'] ?? body['resident_id'] ?? body['user_id'] ?? '')
          .toString(),
    );
    final dates = _normalizeDateList(body['dates'] ?? body['service_date']);

    if (requestId <= 0 || dates.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid requestId and at least one skipped date are required.',
      });
    }

    final rows = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.provider_id, sr.status, sr.selected_days,
             s.name AS service_name,
             sp.user_id AS provider_user_id,
             u_res.user_name AS resident_name
      FROM ServiceRequests sr
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      LEFT JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      LEFT JOIN Users u_res ON sr.resident_id = u_res.user_id
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service subscription not found.',
      });
    }

    final sr = rows.first;
    if (residentId != null && residentId > 0 && sr['resident_id'] != residentId) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You do not own this service subscription.',
      });
    }

    final scheduleData = JsonScheduleHelper.parseSelectedDaysSafe(sr['selected_days']);
    if (JsonScheduleHelper.getLifecycleInfo(scheduleData).isEnded) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Cannot resume dates on an ended subscription.',
      });
    }

    final existingCancelled = _normalizeDateList(scheduleData['cancelled_dates']);
    final toResume = dates.where((d) => existingCancelled.contains(d)).toList();
    if (toResume.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'None of the selected dates are currently skipped.',
      });
    }

    final remainingCancelled =
        existingCancelled.where((d) => !toResume.contains(d)).toList();
    final visitStatuses = scheduleData['visit_statuses'] is Map
        ? Map<String, dynamic>.from(scheduleData['visit_statuses'] as Map)
        : <String, dynamic>{};
    final nowIso = AppClockHelper.getAppNowIso(db);

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      scheduleData['cancelled_dates'] = remainingCancelled;
      for (final d in toResume) {
        final prev = visitStatuses[d];
        if (prev is Map && (prev['status'] ?? '').toString() == 'Cancelled') {
          visitStatuses.remove(d);
        }
      }
      scheduleData['visit_statuses'] = visitStatuses;

      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(scheduleData), requestId],
      );

      final provUserId = sr['provider_user_id'] as int?;
      if (provUserId != null && provUserId > 0) {
        final resName = (sr['resident_name'] ?? 'Resident').toString().trim();
        final svcName = (sr['service_name'] ?? 'service').toString().trim();
        final formattedDates =
            AlternateAssignmentHelper.formatCalendarDates(toResume);
        final dateLabel =
            formattedDates.isNotEmpty ? formattedDates : toResume.join(', ');
        txDb.execute(
          '''
          INSERT INTO Notifications (
            user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
          ) VALUES (?, ?, 'ServiceResumed', 'Delivery Resumed', ?, 0, ?, ?, ?);
          ''',
          [
            provUserId,
            requestId,
            '$resName has resumed $svcName delivery on $dateLabel.',
            nowIso,
            toResume.first,
            sr['resident_id'],
          ],
        );
      }
    });

    return LocalResponse(200, {
      'success': true,
      'message': 'Selected delivery date(s) resumed successfully.',
      'request_id': requestId,
      'resumed_dates': toResume,
      'cancelled_dates': remainingCancelled,
    });
  }

  static LocalResponse decideRequest(
    Database db, {
    required int requestId,
    required Map<String, dynamic> body,
    required String decision, // 'Accepted' or 'Rejected'
  }) {
    final rawProvId =
        body['provider_user_id'] ?? body['user_id'] ?? body['provider_id'];
    final providerUserId = int.tryParse((rawProvId ?? '').toString());

    if (requestId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'A valid requestId is required in the URL.',
      });
    }
    if (providerUserId == null || providerUserId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'provider_user_id is required in the request body.',
      });
    }

    final res = db.select(
      '''
      SELECT
        sr.request_id, sr.resident_id, sr.provider_id, sr.sub_service_id,
        sr.status, sr.selected_days,
        s.name AS subservice_name, sp.user_id AS provider_user_id, u_prov.user_name AS provider_name
      FROM ServiceRequests sr
      INNER JOIN ServiceProviders sp ON sr.provider_id = sp.provider_id
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (res.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found.',
      });
    }

    final requestRecord = Map<String, dynamic>.from(res.first);
    if (providerUserId != requestRecord['provider_user_id']) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'You are not authorized to decide on this service request.',
      });
    }

    final parsed =
        JsonScheduleHelper.parseSelectedDaysSafe(requestRecord['selected_days']);
    final isExtra = parsed['request_kind'] == 'Extra';
    final parsedSelectedDates = parsed['selected_dates'] is List
        ? parsed['selected_dates'] as List
        : const [];

    var hasPendingExtraDates = false;
    if (isExtra && parsedSelectedDates.isNotEmpty) {
      final normDates = ExtraDatesHelper.normalizeExtraDates(
        parsedSelectedDates,
        (requestRecord['status'] ?? 'Pending').toString(),
      );
      hasPendingExtraDates = normDates.any((d) => d['status'] == 'Pending');
    }

    final currentStatus = (requestRecord['status'] ?? '').toString().trim().toLowerCase();
    if (currentStatus != 'pending' && !hasPendingExtraDates) {
      return LocalResponse(400, {
        'success': false,
        'message':
            'This service request has already been $currentStatus. Repeated decisions are not allowed.',
      });
    }

    final requestedDate = body['date'] ?? body['service_date'];
    if (isExtra && (requestedDate != null || parsedSelectedDates.length == 1)) {
      final rawTarget = requestedDate ??
          (parsedSelectedDates.first is Map
              ? parsedSelectedDates.first['date']
              : parsedSelectedDates.first);
      final targetDate = JsonScheduleHelper.formatSqlDate(rawTarget);
      if (targetDate != null && targetDate.isNotEmpty) {
        return _processExtraDateDecision(
          db: db,
          requestId: requestId,
          providerUserId: providerUserId,
          requestRecord: requestRecord,
          targetDate: targetDate,
          decision: decision,
        );
      }
    }

    return LocalDatabaseManager.instance.runInTransaction((txDb) {
      final upd = txDb.select(
        '''
        UPDATE ServiceRequests
        SET status = ?
        WHERE request_id = ? AND LOWER(status) = 'pending'
        RETURNING request_id;
        ''',
        [decision, requestId],
      );
      if (upd.isEmpty) {
        return const LocalResponse(400, {
          'success': false,
          'message': 'This service request has already been processed or is no longer pending.',
        });
      }

      final isAccepted = decision == 'Accepted';
      final notifType = isAccepted ? 'RequestAccepted' : 'RequestRejected';
      final notifTitle =
          isAccepted ? 'Service request accepted' : 'Service request declined';
      final notifMsg = isAccepted
          ? (isExtra
              ? 'Your extra ${requestRecord['subservice_name']} request has been accepted.'
              : 'Your ${requestRecord['subservice_name']} service is subscribed successfully.')
          : 'Your request for ${requestRecord['subservice_name']} was declined by the provider.';

      final dup = txDb.select(
        'SELECT notification_id FROM Notifications WHERE request_id = ? AND notification_type = ? LIMIT 1;',
        [requestId, notifType],
      );
      if (dup.isEmpty) {
        txDb.execute(
          '''
          INSERT INTO Notifications (
            user_id, request_id, notification_type, title, message, is_read, created_at, sender_user_id
          ) VALUES (?, ?, ?, ?, ?, 0, ?, ?);
          ''',
          [
            requestRecord['resident_id'],
            requestId,
            notifType,
            notifTitle,
            notifMsg,
            DateTime.now().toUtc().toIso8601String(),
            providerUserId,
          ],
        );
      }

      return LocalResponse(200, {
        'success': true,
        'message': isAccepted ? 'Service request accepted.' : 'Service request declined.',
        'request_id': requestId,
        'status': decision,
      });
    });
  }

  static LocalResponse _processExtraDateDecision({
    required Database db,
    required int requestId,
    required int providerUserId,
    required Map<String, dynamic> requestRecord,
    required String targetDate,
    required String decision,
  }) {
    return LocalDatabaseManager.instance.runInTransaction((txDb) {
      final srRes = txDb.select(
        'SELECT request_id, resident_id, status, selected_days FROM ServiceRequests WHERE request_id = ?;',
        [requestId],
      );
      if (srRes.isEmpty) {
        return const LocalResponse(404, {
          'success': false,
          'message': 'Service request not found.',
        });
      }
      final sr = srRes.first;
      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(sr['selected_days']);
      final normalizedDates = ExtraDatesHelper.normalizeExtraDates(
        parsed['selected_dates'],
        (sr['status'] ?? 'Pending').toString(),
      );
      final targetIdx = normalizedDates.indexWhere((d) => d['date'] == targetDate);
      if (targetIdx == -1) {
        return LocalResponse(404, {
          'success': false,
          'message':
              'Requested date $targetDate was not found in this extra service request.',
        });
      }

      final currentDateStatus = normalizedDates[targetIdx]['status'] as String;
      if (currentDateStatus != 'Pending') {
        return LocalResponse(400, {
          'success': false,
          'message':
              'Requested date $targetDate has already been ${currentDateStatus.toLowerCase()}.',
        });
      }

      final nowIso = AppClockHelper.getAppNowIso(txDb);
      normalizedDates[targetIdx] = {
        ...normalizedDates[targetIdx],
        'status': decision,
        'responded_at': nowIso,
        'responded_by_user_id': providerUserId,
      };
      parsed['selected_dates'] = normalizedDates;

      final summary = ExtraDatesHelper.computeExtraGroupSummary(normalizedDates);
      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ?, status = ? WHERE request_id = ?;',
        [jsonEncode(parsed), summary['parent_sql_status'], requestId],
      );

      final dayName = normalizedDates[targetIdx]['day_name'] ??
          ExtraDatesHelper.getDayNameFromYmd(targetDate);
      final readableDate = ExtraDatesHelper.formatReadableExtraDate(targetDate);
      final subName = requestRecord['subservice_name'] ?? 'service';
      final isAccepted = decision == 'Accepted';
      final notifType = isAccepted ? 'RequestAccepted' : 'RequestRejected';
      final notifTitle =
          isAccepted ? 'Extra Service Accepted' : 'Extra Service Rejected';
      final notifMsg = isAccepted
          ? 'Your extra $subName request for $dayName, $readableDate has been accepted and added to your schedule.'
          : 'Your extra $subName request for $dayName, $readableDate has been rejected.';

      final dup = txDb.select(
        '''
        SELECT notification_id FROM Notifications
        WHERE user_id = ? AND request_id = ? AND service_date = ? AND notification_type = ?
        LIMIT 1;
        ''',
        [sr['resident_id'], requestId, targetDate, notifType],
      );
      if (dup.isEmpty) {
        txDb.execute(
          '''
          INSERT INTO Notifications (
            user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
          ) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?);
          ''',
          [
            sr['resident_id'],
            requestId,
            notifType,
            notifTitle,
            notifMsg,
            nowIso,
            targetDate,
            providerUserId,
          ],
        );
      }

      return LocalResponse(200, {
        'success': true,
        'message': isAccepted
            ? 'Extra service for $dayName, $readableDate accepted.'
            : 'Extra service for $dayName, $readableDate rejected.',
        'request_id': requestId,
        'date': targetDate,
        'date_status': decision,
        'status': summary['parent_sql_status'],
        'group_status': summary['group_status'],
        'counts': summary,
        'selected_dates': normalizedDates,
      });
    });
  }
}
