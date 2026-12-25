import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../db_manager.dart';
import '../helpers/app_helpers.dart';
import '../helpers/date_and_sharing_helpers.dart';
import '../helpers/schedule_helpers.dart';

class FriendsHandler {
  static void expirePendingArrangements(Database db) {
    final todayStr = AppClockHelper.getAppTodayDateString(db);
    final nowIso = AppClockHelper.getAppNowIso(db);
    db.execute(
      '''
      UPDATE ResidentNeighbourArrangements
      SET status = 'Expired', responded_at = COALESCE(responded_at, ?)
      WHERE status = 'Pending'
        AND substr(service_date, 1, 10) < ?;
      ''',
      [nowIso, todayStr],
    );
  }

  static String? _canonicalCategory(String? name) {
    if (name == null) return null;
    final trimmed = name.trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (lower.contains('milk') || lower.contains('dairy')) {
      return 'Milkman';
    }
    if (lower.contains('newspaper') || lower.contains('paper')) {
      return 'Newspaper';
    }
    if (lower.contains('garbage') || lower.contains('waste')) {
      return 'Garbage Collector';
    }
    return trimmed;
  }

  static Set<String> _getUserCategories(
    Database db,
    int userId, {
    String? explicitHint,
  }) {
    final categories = <String>{};
    if (explicitHint != null && explicitHint.trim().isNotEmpty) {
      final hintCat = _canonicalCategory(explicitHint);
      if (hintCat != null) categories.add(hintCat);
    }

    final rows = db.select(
      '''
      SELECT DISTINCT sub.service_name AS sub_category,
                      u.service_name AS user_service_name,
                      u.user_name
      FROM Users u
      LEFT JOIN ServiceProviders sp
        ON u.user_id = sp.user_id AND (sp.is_active = 1 OR sp.is_active IS NULL)
      LEFT JOIN SubService sub ON sp.subservice_id = sub.Id
      WHERE u.user_id = ?;
      ''',
      [userId],
    );

    for (final row in rows) {
      final c1 = _canonicalCategory(row['sub_category']?.toString());
      if (c1 != null) categories.add(c1);
      final c2 = _canonicalCategory(row['user_service_name']?.toString());
      if (c2 != null) categories.add(c2);
      if (categories.isEmpty) {
        final c3 = _canonicalCategory(row['user_name']?.toString());
        if (c3 != null) categories.add(c3);
      }
    }
    return categories;
  }

  static LocalResponse getNearbyResidents(
    Database db,
    Map<String, String> query,
  ) {
    final userId = int.tryParse(query['user_id'] ?? '');
    if (userId == null || userId <= 0) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Valid authenticated user ID is required.',
      });
    }

    final meRows = db.select(
      '''
      SELECT u.user_id, u.user_name, u.role, u.service_name,
             a.latitude, a.longitude, a.area, a.city
      FROM Users u
      LEFT JOIN Addresses a ON u.user_id = a.user_id
      WHERE u.user_id = ?
      ORDER BY a.address_id DESC
      LIMIT 1;
      ''',
      [userId],
    );
    if (meRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Current user not found.',
      });
    }

    final me = meRows.first;
    final myLat = (me['latitude'] as num?)?.toDouble();
    final myLon = (me['longitude'] as num?)?.toDouble();
    final maxRadiusKm = double.tryParse(query['radius'] ?? '') ?? 1.0;
    final searchQuery = (query['search'] ?? '').trim().toLowerCase();

    if (myLat == null || myLon == null) {
      return LocalResponse(200, {
        'success': true,
        'message': 'Please set your location first to discover nearby users.',
        'current_user_has_location': false,
        'current_radius_km': maxRadiusKm,
        'users': <Map<String, dynamic>>[],
        'residents': <Map<String, dynamic>>[],
        'nearby': <Map<String, dynamic>>[],
      });
    }

    final effectiveRole =
        (query['role'] ?? me['role'] ?? '').toString().toUpperCase().trim();
    final targetRole = effectiveRole == 'PROVIDER' ? 'PROVIDER' : 'RESIDENT';

    Set<String> myCategories = <String>{};
    if (targetRole == 'PROVIDER') {
      myCategories = _getUserCategories(
        db,
        userId,
        explicitHint: query['service_category'] ??
            query['service_name'] ??
            me['service_name']?.toString(),
      );
    }

    final friendsRows = db.select(
      '''
      SELECT friend_request_id, requester_user_id, recipient_user_id, status
      FROM ResidentFriendRequests
      WHERE requester_user_id = ? OR recipient_user_id = ?;
      ''',
      [userId, userId],
    );
    final relationByUser = <int, Map<String, dynamic>>{};
    for (final f in friendsRows) {
      final otherId = f['requester_user_id'] == userId
          ? f['recipient_user_id'] as int
          : f['requester_user_id'] as int;
      relationByUser[otherId] = Map<String, dynamic>.from(f);
    }

    final candidates = db.select(
      '''
      SELECT u.user_id, u.user_name, u.user_email AS email, u.role,
             u.contact_no, u.user_image,
             a.area, a.city, a.latitude, a.longitude
      FROM Users u
      LEFT JOIN Addresses a
        ON a.address_id = (
          SELECT MAX(a2.address_id)
          FROM Addresses a2
          WHERE a2.user_id = u.user_id
        )
      WHERE UPPER(u.role) = ?
        AND u.user_id != ?;
      ''',
      [targetRole, userId],
    );

    final nearby = <Map<String, dynamic>>[];
    for (final r in candidates) {
      final otherId = (r['user_id'] as num).toInt();

      String? matchedCategory;
      if (targetRole == 'PROVIDER') {
        final candidateCats = _getUserCategories(db, otherId);
        for (final c in myCategories) {
          if (candidateCats.contains(c)) {
            matchedCategory = c;
            break;
          }
        }
        if (matchedCategory == null) {
          continue;
        }
      }

      if (searchQuery.isNotEmpty) {
        final nameMatch =
            (r['user_name']?.toString() ?? '').toLowerCase().contains(searchQuery);
        final emailMatch =
            (r['email']?.toString() ?? '').toLowerCase().contains(searchQuery);
        final contactMatch =
            (r['contact_no']?.toString() ?? '').toLowerCase().contains(searchQuery);
        final areaMatch =
            (r['area']?.toString() ?? '').toLowerCase().contains(searchQuery);
        final cityMatch =
            (r['city']?.toString() ?? '').toLowerCase().contains(searchQuery);
        final catMatch = matchedCategory != null &&
            matchedCategory.toLowerCase().contains(searchQuery);
        if (!nameMatch &&
            !emailMatch &&
            !contactMatch &&
            !areaMatch &&
            !cityMatch &&
            !catMatch) {
          continue;
        }
      }

      final rLat = (r['latitude'] as num?)?.toDouble();
      final rLon = (r['longitude'] as num?)?.toDouble();
      final distKm = (rLat != null && rLon != null)
          ? GeoHelper.calculateDistanceKm(myLat, myLon, rLat, rLon)
          : null;
      if (distKm == null || distKm > maxRadiusKm) {
        continue;
      }

      final rel = relationByUser[otherId];
      String friendStatus = 'None';
      final reqId = rel?['friend_request_id'];
      if (rel != null) {
        final relStatus = rel['status']?.toString();
        if (relStatus == 'Accepted') {
          continue;
        } else if (relStatus == 'Pending') {
          friendStatus =
              rel['requester_user_id'] == userId ? 'RequestSent' : 'RequestReceived';
        }
      }

      final roundedDist = double.parse(distKm.toStringAsFixed(1));
      nearby.add({
        'user_id': otherId,
        'user_name': r['user_name'],
        'role': r['role'],
        'email': r['email'],
        'phone_num': r['contact_no'],
        'contact_no': r['contact_no'] ?? '',
        'service_category': matchedCategory,
        'area': r['area'] ?? '',
        'city': r['city'] ?? '',
        'address': r['area'] ?? '',
        'latitude': r['latitude'],
        'longitude': r['longitude'],
        'user_image': r['user_image'],
        'distance_km': roundedDist,
        'distance_meters': (roundedDist * 1000).round(),
        'friend_status': friendStatus,
        'friendship_status': rel?['status'],
        'friend_id': reqId,
        'friend_request_id': reqId,
        'is_requester': rel != null ? rel['requester_user_id'] == userId : false,
      });
    }

    nearby.sort((a, b) {
      final da = (a['distance_km'] as num?)?.toDouble() ?? double.infinity;
      final db = (b['distance_km'] as num?)?.toDouble() ?? double.infinity;
      return da.compareTo(db);
    });

    return LocalResponse(200, {
      'success': true,
      'current_user_has_location': true,
      'current_radius_km': maxRadiusKm,
      'count': nearby.length,
      'users': nearby,
      'residents': nearby,
      'nearby': nearby,
    });
  }

  static LocalResponse getAcceptedFriends(
    Database db,
    Map<String, String> query,
  ) {
    final userId = int.tryParse(query['user_id'] ?? '');
    if (userId == null || userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'user_id is required',
      });
    }

    final meRows = db.select(
      '''
      SELECT u.user_id, u.role, u.service_name, a.latitude, a.longitude
      FROM Users u
      LEFT JOIN Addresses a ON u.user_id = a.user_id
      WHERE u.user_id = ?
      ORDER BY a.address_id DESC
      LIMIT 1;
      ''',
      [userId],
    );
    final me = meRows.isNotEmpty ? meRows.first : null;
    final curLat = (me?['latitude'] as num?)?.toDouble();
    final curLon = (me?['longitude'] as num?)?.toDouble();

    final requestedRole = (query['role'] ?? '').trim().toUpperCase();
    final effectiveRole = requestedRole.isNotEmpty
        ? requestedRole
        : (me?['role']?.toString() ?? '').trim().toUpperCase();

    Set<String> myCategories = <String>{};
    if (effectiveRole == 'PROVIDER') {
      myCategories = _getUserCategories(
        db,
        userId,
        explicitHint: query['service_category'] ??
            query['service_name'] ??
            me?['service_name']?.toString(),
      );
    }

    final rows = db.select(
      '''
      SELECT f.friend_request_id AS friend_id, f.friend_request_id, f.status,
             f.created_at, f.responded_at,
             u.user_id, u.user_name, u.user_email AS email, u.role,
             u.contact_no AS phone_num, u.contact_no,
             u.user_image,
             a.title AS address_title, a.area, a.city, a.province, a.country,
             a.area AS address, a.latitude, a.longitude
      FROM ResidentFriendRequests f
      INNER JOIN Users u
        ON u.user_id = CASE WHEN f.requester_user_id = ? THEN f.recipient_user_id ELSE f.requester_user_id END
      LEFT JOIN Addresses a
        ON a.address_id = (
          SELECT MAX(a2.address_id)
          FROM Addresses a2
          WHERE a2.user_id = u.user_id
        )
      WHERE (f.requester_user_id = ? OR f.recipient_user_id = ?)
        AND f.status = 'Accepted'
        ${effectiveRole.isNotEmpty ? 'AND UPPER(u.role) = ?' : ''}
      ORDER BY u.user_name ASC;
      ''',
      [
        userId,
        userId,
        userId,
        if (effectiveRole.isNotEmpty) effectiveRole,
      ],
    );

    final pendingReceived = db.select(
      '''
      SELECT f.friend_request_id AS friend_id, f.friend_request_id, f.status, f.created_at,
             u.user_id, u.user_name, u.user_email AS email, u.contact_no AS phone_num,
             u.user_image, a.area AS address
      FROM ResidentFriendRequests f
      INNER JOIN Users u ON u.user_id = f.requester_user_id
      LEFT JOIN Addresses a
        ON a.address_id = (
          SELECT MAX(a2.address_id)
          FROM Addresses a2
          WHERE a2.user_id = u.user_id
        )
      WHERE f.recipient_user_id = ? AND f.status = 'Pending'
      ORDER BY f.friend_request_id DESC;
      ''',
      [userId],
    );

    final friends = <Map<String, dynamic>>[];
    final seenFriendIds = <int>{};
    for (final r in rows) {
      final friendUserId = (r['user_id'] as num).toInt();
      if (!seenFriendIds.add(friendUserId)) continue;
      String? matchedCategory;
      if (effectiveRole == 'PROVIDER' && myCategories.isNotEmpty) {
        final candidateCats = _getUserCategories(db, friendUserId);
        for (final c in myCategories) {
          if (candidateCats.contains(c)) {
            matchedCategory = c;
            break;
          }
        }
        if (matchedCategory == null) continue;
      }

      final rLat = (r['latitude'] as num?)?.toDouble();
      final rLon = (r['longitude'] as num?)?.toDouble();
      final dist = (curLat != null && curLon != null && rLat != null && rLon != null)
          ? GeoHelper.calculateDistanceKm(curLat, curLon, rLat, rLon)
          : null;
      final roundedDist =
          dist != null ? double.parse(dist.toStringAsFixed(1)) : null;

      final addrParts = <String>[];
      for (final rawPart in [
        r['address_title'],
        r['area'],
        r['city'],
        r['province'],
      ]) {
        final part = rawPart?.toString().trim() ?? '';
        if (part.isNotEmpty && part != 'Not available') {
          addrParts.add(part);
        }
      }
      final fullAddress = addrParts.join(', ');

      friends.add({
        ...Map<String, dynamic>.from(r),
        'service_category': matchedCategory,
        'contact_no': r['contact_no'] ?? '',
        'address_title': r['address_title'] ?? '',
        'area': r['area'] ?? '',
        'city': r['city'] ?? '',
        'province': r['province'] ?? '',
        'country': r['country'] ?? '',
        'full_address': fullAddress,
        'has_saved_address': rLat != null && rLon != null,
        'distance_km': roundedDist,
        'distance_meters':
            roundedDist != null ? (roundedDist * 1000).round() : null,
        'accepted_at': r['responded_at'] ?? r['created_at'],
      });
    }

    final pending = pendingReceived.map((r) => Map<String, dynamic>.from(r)).toList();

    return LocalResponse(200, {
      'success': true,
      'count': friends.length,
      'friends': friends,
      'pending_requests': pending,
    });
  }

  static LocalResponse sendFriendRequest(
    Database db,
    Map<String, dynamic> body,
  ) {
    final userId = int.tryParse(
      (body['user_id'] ?? body['requester_user_id'] ?? '').toString(),
    );
    final friendUserId = int.tryParse(
      (body['friend_user_id'] ?? body['recipient_user_id'] ?? '').toString(),
    );
    if (userId == null || friendUserId == null || userId <= 0 || friendUserId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'user_id and friend_user_id are required',
      });
    }
    if (userId == friendUserId) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Cannot send friend request to yourself',
      });
    }

    final existing = db.select(
      '''
      SELECT friend_request_id, status
      FROM ResidentFriendRequests
      WHERE (requester_user_id = ? AND recipient_user_id = ?)
         OR (requester_user_id = ? AND recipient_user_id = ?)
      LIMIT 1;
      ''',
      [userId, friendUserId, friendUserId, userId],
    );
    if (existing.isNotEmpty) {
      return LocalResponse(409, {
        'success': false,
        'message': 'Friend relationship already exists (${existing.first['status']})',
      });
    }

    final nowIso = AppClockHelper.getAppNowIso(db);
    final senderRows = db.select(
      'SELECT user_name FROM Users WHERE user_id = ? LIMIT 1;',
      [userId],
    );
    final senderName =
        senderRows.isNotEmpty ? senderRows.first['user_name'].toString() : 'Resident';

    final friendId = LocalDatabaseManager.instance.runInTransaction((txDb) {
      final ins = txDb.select(
        '''
        INSERT INTO ResidentFriendRequests (requester_user_id, recipient_user_id, status, created_at)
        VALUES (?, ?, 'Pending', ?)
        RETURNING friend_request_id;
        ''',
        [userId, friendUserId, nowIso],
      );
      final fid = ins.first['friend_request_id'] as int;

      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, friend_request_id, notification_type, title, message, is_read, created_at, sender_user_id
        ) VALUES (?, ?, 'FriendRequest', 'New Friend Request', ?, 0, ?, ?);
        ''',
        [friendUserId, fid, '$senderName sent you a friend request.', nowIso, userId],
      );
      return fid;
    });

    return LocalResponse(201, {
      'success': true,
      'friend_id': friendId,
      'friend_request_id': friendId,
      'status': 'Pending',
      'message': 'Friend request sent',
    });
  }

  static LocalResponse respondToFriendRequest(
    Database db,
    Map<String, dynamic> body,
  ) {
    final friendId = int.tryParse(
      (body['friend_id'] ?? body['friend_request_id'] ?? '').toString(),
    );
    final action = (body['action'] ?? body['status'] ?? '').toString().trim().toLowerCase();
    if (friendId == null ||
        friendId <= 0 ||
        (action != 'accept' &&
            action != 'accepted' &&
            action != 'reject' &&
            action != 'rejected')) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid friend_id and action (accept/reject) are required',
      });
    }

    final newStatus =
        (action == 'accept' || action == 'accepted') ? 'Accepted' : 'Rejected';
    final callerUserId = int.tryParse((body['user_id'] ?? '').toString());
    final nowIso = AppClockHelper.getAppNowIso(db);

    int earlyStatus = 200;
    Map<String, dynamic>? earlyBody;

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      final rows = txDb.select(
        '''
        SELECT f.friend_request_id, f.requester_user_id, f.recipient_user_id, f.status,
               u_rec.user_name AS recipient_name
        FROM ResidentFriendRequests f
        LEFT JOIN Users u_rec ON u_rec.user_id = f.recipient_user_id
        WHERE f.friend_request_id = ?
        LIMIT 1;
        ''',
        [friendId],
      );
      if (rows.isEmpty) {
        earlyStatus = 404;
        earlyBody = {
          'success': false,
          'message': 'Friend request not found',
        };
        return;
      }

      final row = rows.first;
      final recipientId = (row['recipient_user_id'] as num).toInt();
      if (callerUserId != null && callerUserId > 0 && callerUserId != recipientId) {
        earlyStatus = 403;
        earlyBody = {
          'success': false,
          'message': 'Unauthorized: Only the intended recipient can respond to this friend request.',
        };
        return;
      }

      final currentStatus = (row['status'] ?? '').toString().trim();
      if (currentStatus.toLowerCase() != 'pending') {
        earlyStatus = 409;
        earlyBody = {
          'success': false,
          'status': currentStatus,
          'message':
              'This friend request has already been ${currentStatus.toLowerCase()}.',
        };
        return;
      }

      txDb.execute(
        "UPDATE ResidentFriendRequests SET status = ?, responded_at = ? WHERE friend_request_id = ? AND LOWER(status) = 'pending';",
        [newStatus, nowIso, friendId],
      );
      if (txDb.updatedRows != 1) {
        earlyStatus = 409;
        earlyBody = {
          'success': false,
          'message': 'This friend request has already been processed.',
        };
        return;
      }

      txDb.execute(
        '''
        UPDATE Notifications
        SET is_read = 1
        WHERE notification_type = 'FriendRequest'
          AND (
            friend_request_id = ?
            OR (friend_request_id IS NULL AND user_id = ? AND sender_user_id = ?)
          );
        ''',
        [friendId, recipientId, row['requester_user_id']],
      );
      final recipientName = (row['recipient_name'] ?? 'Your friend').toString().trim();
      final notifTitle = newStatus == 'Accepted'
          ? 'Friend Request Accepted'
          : 'Friend Request Declined';
      final notifMessage = newStatus == 'Accepted'
          ? '$recipientName accepted your friend request.'
          : '$recipientName declined your friend request.';
      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, friend_request_id, notification_type, title, message, is_read, created_at, sender_user_id
        ) VALUES (?, ?, ?, ?, ?, 0, ?, ?);
        ''',
        [
          row['requester_user_id'],
          friendId,
          newStatus == 'Accepted' ? 'FriendAccepted' : 'RequestRejected',
          notifTitle,
          notifMessage,
          nowIso,
          recipientId,
        ],
      );
    });

    if (earlyBody != null) {
      return LocalResponse(earlyStatus, earlyBody!);
    }

    return LocalResponse(200, {
      'success': true,
      'friend_id': friendId,
      'friend_request_id': friendId,
      'status': newStatus,
      'message': 'Friend request $newStatus',
    });
  }

  /// Splits an original Resident service quantity between EXACTLY two accepted
  /// Alternates. Preserves all existing location, date, schedule, and timing
  /// information. Sends ONLY an OK confirmation to the original Resident, and
  /// sends each Alternate ONLY their own allocated quantity and delivery info.
  static LocalResponse splitService(Database db, Map<String, dynamic> body) {
    final requestId = int.tryParse(
      (body['request_id'] ?? body['service_request_id'] ?? '').toString(),
    );
    final ownerUserId = int.tryParse(
      (body['owner_user_id'] ?? body['requester_user_id'] ?? body['user_id'] ?? '')
          .toString(),
    );
    final serviceDate = JsonScheduleHelper.formatSqlDate(
      body['service_date'] ?? body['date'],
    );
    final shiftTitle = (body['shift_title'] ?? '').toString().trim();
    final instructions = (body['instructions'] ?? '').toString().trim();
    final deliveryAddress = (body['delivery_address'] ?? '').toString().trim();
    final rawSelectedDates = body['selected_dates'];
    final normalizedSelectedDates = rawSelectedDates is List
        ? rawSelectedDates
            .map((e) => JsonScheduleHelper.formatSqlDate(e))
            .whereType<String>()
            .toSet()
            .toList()
        : <String>[];
    if (serviceDate != null &&
        normalizedSelectedDates.isNotEmpty &&
        !normalizedSelectedDates.contains(serviceDate)) {
      normalizedSelectedDates.insert(0, serviceDate);
    }
    final rawSelectedDays = body['selected_days'];
    final normalizedSelectedDays = rawSelectedDays is List
        ? rawSelectedDays
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : <String>[];

    final rawAllocations = body['allocations'];
    if (requestId == null ||
        ownerUserId == null ||
        serviceDate == null ||
        rawAllocations is! List ||
        rawAllocations.length != 2) {
      return const LocalResponse(400, {
        'success': false,
        'message':
            'Split Service requires request_id, owner_user_id, service_date, and exactly 2 alternate allocations.',
      });
    }

    final a1Raw = rawAllocations[0];
    final a2Raw = rawAllocations[1];
    if (a1Raw is! Map || a2Raw is! Map) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Each allocation must be an object with friend_user_id and quantity.',
      });
    }

    final alt1Id = int.tryParse(
      (a1Raw['friend_user_id'] ?? a1Raw['recipient_user_id'] ?? '').toString(),
    );
    final alt2Id = int.tryParse(
      (a2Raw['friend_user_id'] ?? a2Raw['recipient_user_id'] ?? '').toString(),
    );
    if (alt1Id == null || alt2Id == null || alt1Id <= 0 || alt2Id <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Please select two valid Alternates.',
      });
    }
    if (alt1Id == alt2Id) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Please select two different Alternates.',
      });
    }
    if (alt1Id == ownerUserId || alt2Id == ownerUserId) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'You cannot split a service with yourself.',
      });
    }

    final q1Parsed = AlternateAssignmentHelper.parsePositiveQuantity(a1Raw['quantity']);
    final q2Parsed = AlternateAssignmentHelper.parsePositiveQuantity(a2Raw['quantity']);
    if (q1Parsed == null || q2Parsed == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Both Alternate quantities must be valid positive numbers.',
      });
    }

    final srRows = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.provider_id, sr.selected_days,
             sr.price_unit, sr.service_price,
             s.name AS service_name, s.unit AS subservice_unit,
             u_res.user_name AS resident_name
      FROM ServiceRequests sr
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      LEFT JOIN Users u_res ON sr.resident_id = u_res.user_id
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (srRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found.',
      });
    }
    final sr = srRows.first;
    if (sr['resident_id'] != ownerUserId) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You do not own this service request.',
      });
    }

    // Verify both alternates are accepted friends of the original resident.
    for (final fid in [alt1Id, alt2Id]) {
      final friendCheck = db.select(
        '''
        SELECT friend_request_id
        FROM ResidentFriendRequests
        WHERE ((requester_user_id = ? AND recipient_user_id = ?)
            OR (requester_user_id = ? AND recipient_user_id = ?))
          AND status = 'Accepted'
        LIMIT 1;
        ''',
        [ownerUserId, fid, fid, ownerUserId],
      );
      if (friendCheck.isEmpty) {
        return const LocalResponse(403, {
          'success': false,
          'message': 'Both Alternates must be your accepted friends.',
        });
      }
    }

    // Determine original quantity from request body or ServiceRequests.selected_days.
    final parsedMeta = JsonScheduleHelper.parseSelectedDaysSafe(sr['selected_days']);
    dynamic rawOrigQty = body['original_quantity'] ?? body['quantity'];
    if (rawOrigQty == null || rawOrigQty.toString().trim().isEmpty) {
      final daysList = parsedMeta['days'];
      if (daysList is List && daysList.isNotEmpty) {
        final targetDay = GeoHelper.getDayNameFromDateString(serviceDate).toLowerCase();
        Map? matchedDay;
        for (final d in daysList) {
          if (d is Map) {
            final dName = (d['day_title'] ?? d['day'] ?? '').toString().trim().toLowerCase();
            if (dName == targetDay) {
              matchedDay = d;
              break;
            }
          }
        }
        matchedDay ??= daysList.first is Map ? daysList.first as Map : null;
        if (matchedDay != null && matchedDay['quantity'] != null) {
          rawOrigQty = matchedDay['quantity'];
        }
      }
    }
    final origParsed = AlternateAssignmentHelper.parsePositiveQuantity(rawOrigQty);
    if (origParsed == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Could not determine the original service quantity.',
      });
    }

    final sum = q1Parsed.value + q2Parsed.value;
    if ((sum - origParsed.value).abs() > 0.0001) {
      return LocalResponse(400, {
        'success': false,
        'message':
            'Split quantities (${_fmtQty(q1Parsed.value)} + ${_fmtQty(q2Parsed.value)} = ${_fmtQty(sum)}) must equal the original service quantity (${_fmtQty(origParsed.value)}).',
      });
    }

    final unit = origParsed.unit.isNotEmpty
        ? origParsed.unit
        : ((q1Parsed.unit.isNotEmpty
                ? q1Parsed.unit
                : (sr['price_unit'] ?? sr['subservice_unit'] ?? ''))
            .toString()
            .trim());
    final qty1Str = unit.isNotEmpty ? '${_fmtQty(q1Parsed.value)} $unit' : _fmtQty(q1Parsed.value);
    final qty2Str = unit.isNotEmpty ? '${_fmtQty(q2Parsed.value)} $unit' : _fmtQty(q2Parsed.value);
    final origQtyStr = unit.isNotEmpty ? '${_fmtQty(origParsed.value)} $unit' : _fmtQty(origParsed.value);

    // Check duplicate Pending/Accepted sharing conflicts on serviceDate for either alternate.
    for (final fid in [alt1Id, alt2Id]) {
      final dupCheck = db.select(
        '''
        SELECT arrangement_id, status
        FROM ResidentNeighbourArrangements
        WHERE service_request_id = ?
          AND recipient_user_id = ?
          AND substr(service_date, 1, 10) = ?
          AND status IN ('Pending', 'Accepted')
        LIMIT 1;
        ''',
        [requestId, fid, serviceDate],
      );
      if (dupCheck.isNotEmpty) {
        final st = dupCheck.first['status'].toString().toLowerCase();
        return LocalResponse(409, {
          'success': false,
          'message': 'An alternative request for one of the selected Alternates on $serviceDate is already $st.',
        });
      }
    }

    final senderName = (sr['resident_name'] ?? '').toString().trim().isNotEmpty
        ? sr['resident_name'].toString().trim()
        : 'Resident';
    final serviceName = (sr['service_name'] ?? '').toString().trim().isNotEmpty
        ? sr['service_name'].toString().trim()
        : 'service';
    final effectiveShift = shiftTitle.isNotEmpty ? shiftTitle : 'Morning Shift';
    final datesForMsg = normalizedSelectedDates.isNotEmpty
        ? normalizedSelectedDates
        : <String>[serviceDate];
    final formattedDates = AlternateAssignmentHelper.formatCalendarDates(datesForMsg);
    final dateLabel = formattedDates.isNotEmpty ? formattedDates : serviceDate;
    final nowIso = AppClockHelper.getAppNowIso(db);
    final splitGroupId = 'split_${requestId}_${serviceDate}_${DateTime.now().millisecondsSinceEpoch}';

    final txResult = LocalDatabaseManager.instance.runInTransaction((txDb) {
      final altInfos = [
        (id: alt1Id, qty: qty1Str, raw: a1Raw),
        (id: alt2Id, qty: qty2Str, raw: a2Raw),
      ];
      final arrIds = <int>[];
      final altNames = <String>[];
      final sharedArrs = parsedMeta['shared_arrangements'] is Map
          ? Map<String, dynamic>.from(parsedMeta['shared_arrangements'] as Map)
          : <String, dynamic>{};

      for (final alt in altInfos) {
        final recRows = txDb.select(
          'SELECT user_name, role FROM Users WHERE user_id = ? LIMIT 1;',
          [alt.id],
        );
        final recName = recRows.isNotEmpty
            ? (recRows.first['user_name'] ?? '').toString().trim()
            : 'Alternate';
        final recRole = recRows.isNotEmpty
            ? (recRows.first['role'] ?? 'RESIDENT').toString().toUpperCase()
            : 'RESIDENT';
        final altAddress = (alt.raw['delivery_address'] ?? deliveryAddress)
            .toString()
            .trim();

        final ins = txDb.select(
          '''
          INSERT INTO ResidentNeighbourArrangements (
            requester_user_id, recipient_user_id, service_request_id, service_date, shift_title,
            status, created_at
          ) VALUES (?, ?, ?, ?, ?, 'Pending', ?)
          RETURNING arrangement_id;
          ''',
          [
            ownerUserId,
            alt.id,
            requestId,
            serviceDate,
            effectiveShift.length > 50
                ? effectiveShift.substring(0, 50)
                : effectiveShift,
            nowIso,
          ],
        );
        final arrId = ins.first['arrangement_id'] as int;
        arrIds.add(arrId);
        altNames.add(recName.isNotEmpty ? recName : 'Alternate');

        sharedArrs[arrId.toString()] = {
          'arrangement_id': arrId,
          'is_split_service': true,
          'split_group_id': splitGroupId,
          'split_original_quantity': origQtyStr,
          'requester_user_id': ownerUserId,
          'requester_name': senderName,
          'requester_role': 'RESIDENT',
          'recipient_user_id': alt.id,
          'recipient_name': recName,
          'recipient_role': recRole,
          'resident_name': senderName,
          'selected_days': normalizedSelectedDays,
          if (normalizedSelectedDates.isNotEmpty)
            'selected_dates': normalizedSelectedDates,
          'quantity': alt.qty,
          'shift_title': effectiveShift,
          'delivery_address': altAddress,
          'instructions': instructions,
          'service_date': serviceDate,
          'status': 'Pending',
          'created_at': nowIso,
        };

        // Alternate receives ONLY their OWN allocated quantity and delivery info.
        txDb.execute(
          '''
          INSERT INTO Notifications (
            user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id, related_notification_id
          ) VALUES (?, ?, 'AlternativeProposed', 'Delivery Sharing Request', ?, 0, ?, ?, ?, ?);
          ''',
          [
            alt.id,
            requestId,
            '$senderName wants you to receive ${alt.qty} of their $serviceName delivery on $dateLabel.',
            nowIso,
            serviceDate,
            ownerUserId,
            arrId,
          ],
        );
      }

      parsedMeta['shared_arrangements'] = sharedArrs;
      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(parsedMeta), requestId],
      );

      // Original Resident receives ONLY ONE OK/confirmation notification.
      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id, related_notification_id
        ) VALUES (?, ?, 'AlternativeAssigned', 'Split Service Confirmed', ?, 0, ?, ?, ?, ?);
        ''',
        [
          ownerUserId,
          requestId,
          'OK: Your $serviceName service ($origQtyStr) has been shared between ${altNames[0]} ($qty1Str) and ${altNames[1]} ($qty2Str) for $dateLabel.',
          nowIso,
          serviceDate,
          ownerUserId,
          arrIds.first,
        ],
      );

      return {
        'arrangement_ids': arrIds,
        'split_group_id': splitGroupId,
      };
    });

    return LocalResponse(201, {
      'success': true,
      'is_split_service': true,
      'split_group_id': txResult['split_group_id'],
      'arrangement_ids': txResult['arrangement_ids'],
      'original_quantity': origQtyStr,
      'allocations': [
        {'friend_user_id': alt1Id, 'quantity': qty1Str},
        {'friend_user_id': alt2Id, 'quantity': qty2Str},
      ],
      'status': 'Pending',
      'message': 'Split service request sent to both Alternates.',
    });
  }

  static String _fmtQty(double v) {
    if ((v - v.roundToDouble()).abs() < 0.0001) {
      return v.round().toString();
    }
    return v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  }

  static LocalResponse shareService(Database db, Map<String, dynamic> body) {
    final requestId = int.tryParse(
      (body['request_id'] ?? body['service_request_id'] ?? '').toString(),
    );
    final ownerUserId = int.tryParse(
      (body['owner_user_id'] ?? body['requester_user_id'] ?? body['user_id'] ?? '').toString(),
    );
    final helperFriendId = int.tryParse(
      (body['helper_friend_id'] ??
              body['recipient_user_id'] ??
              body['friend_user_id'] ??
              body['friend_id'] ??
              '')
          .toString(),
    );
    final serviceDate = JsonScheduleHelper.formatSqlDate(
      body['service_date'] ?? body['date'],
    );
    final shiftTitle = (body['shift_title'] ?? '').toString().trim();
    final instructions = (body['instructions'] ?? '').toString().trim();
    final quantity = (body['quantity'] ?? '').toString().trim();
    final deliveryAddress = (body['delivery_address'] ?? '').toString().trim();
    final rawSelectedDates = body['selected_dates'];
    final normalizedSelectedDates = rawSelectedDates is List
        ? rawSelectedDates
            .map((e) => JsonScheduleHelper.formatSqlDate(e))
            .whereType<String>()
            .toSet()
            .toList()
        : <String>[];
    if (serviceDate != null &&
        normalizedSelectedDates.isNotEmpty &&
        !normalizedSelectedDates.contains(serviceDate)) {
      normalizedSelectedDates.insert(0, serviceDate);
    }
    final rawSelectedDays = body['selected_days'];
    final normalizedSelectedDays = rawSelectedDays is List
        ? rawSelectedDays.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
        : <String>[];

    if (requestId == null ||
        ownerUserId == null ||
        helperFriendId == null ||
        serviceDate == null) {
      return const LocalResponse(400, {
        'success': false,
        'message':
            'request_id, owner_user_id, helper_friend_id, and service_date are required',
      });
    }
    if (ownerUserId == helperFriendId) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'You cannot share a service with yourself.',
      });
    }

    final friendCheck = db.select(
      '''
      SELECT friend_request_id
      FROM ResidentFriendRequests
      WHERE ((requester_user_id = ? AND recipient_user_id = ?)
          OR (requester_user_id = ? AND recipient_user_id = ?))
        AND status = 'Accepted'
      LIMIT 1;
      ''',
      [ownerUserId, helperFriendId, helperFriendId, ownerUserId],
    );
    if (friendCheck.isEmpty) {
      return const LocalResponse(403, {
        'success': false,
        'message':
            'You can only share services with users who are your accepted friends.',
      });
    }

    final srRows = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.provider_id, sr.selected_days,
             s.name AS service_name, sp.user_id AS provider_user_id,
             u_res.user_name AS resident_name
      FROM ServiceRequests sr
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      LEFT JOIN Users u_res ON sr.resident_id = u_res.user_id
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [requestId],
    );
    if (srRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Service request not found.',
      });
    }

    final sr = srRows.first;
    final isResidentOwner = sr['resident_id'] == ownerUserId;
    final isProviderOwner =
        sr['provider_user_id'] == ownerUserId || sr['provider_id'] == ownerUserId;
    if (!isResidentOwner && !isProviderOwner) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You do not own or serve this service request.',
      });
    }

    final dupCheck = db.select(
      '''
      SELECT arrangement_id, status
      FROM ResidentNeighbourArrangements
      WHERE service_request_id = ?
        AND recipient_user_id = ?
        AND substr(service_date, 1, 10) = ?
        AND status IN ('Pending', 'Accepted')
      LIMIT 1;
      ''',
      [requestId, helperFriendId, serviceDate],
    );
    if (dupCheck.isNotEmpty) {
      final st = dupCheck.first['status'].toString().toLowerCase();
      return LocalResponse(409, {
        'success': false,
        'message':
            'An alternative request for this service on $serviceDate is already $st.',
      });
    }

    final senderRows = db.select(
      'SELECT user_name, role FROM Users WHERE user_id = ? LIMIT 1;',
      [ownerUserId],
    );
    final senderName = senderRows.isNotEmpty
        ? (senderRows.first['user_name'] ?? '').toString().trim()
        : '';
    final senderRole = senderRows.isNotEmpty
        ? (senderRows.first['role'] ?? '').toString().trim().toUpperCase()
        : '';
    final residentName = (sr['resident_name'] ?? '').toString().trim();
    final serviceName = (sr['service_name'] ?? '').toString().trim();
    final isProviderSharing = !isResidentOwner || senderRole == 'PROVIDER';
    final effectiveShift = shiftTitle.isNotEmpty
        ? shiftTitle
        : (isResidentOwner ? 'Morning Shift' : 'Alternative Service');

    final String notifTitle;
    final String notifMsg;
    if (isProviderSharing) {
      notifTitle = 'Service Sharing Request';
      final origProv = senderName.isNotEmpty ? senderName : 'Another provider';
      final svcLabel = serviceName.isNotEmpty ? serviceName : 'this service';
      notifMsg = residentName.isNotEmpty
          ? '$origProv has asked you to provide $svcLabel for $residentName on the selected date(s).'
          : '$origProv has asked you to provide $svcLabel on the selected date(s).';
    } else {
      notifTitle = 'Delivery Sharing Request';
      final origRes = senderName.isNotEmpty ? senderName : 'A neighbour';
      final svcLabel = serviceName.isNotEmpty ? serviceName : 'service';
      final formattedDates = AlternateAssignmentHelper.formatCalendarDates(
        normalizedSelectedDates.isNotEmpty
            ? normalizedSelectedDates
            : <String>[serviceDate],
      );
      final dateLabel =
          formattedDates.isNotEmpty ? formattedDates : 'the selected date(s)';
      notifMsg = quantity.isNotEmpty
          ? '$origRes wants you to receive their $svcLabel delivery ($quantity) on $dateLabel.'
          : '$origRes wants you to receive their $svcLabel delivery on $dateLabel.';
    }

    final nowIso = AppClockHelper.getAppNowIso(db);
    final arrangementId = LocalDatabaseManager.instance.runInTransaction((txDb) {
      final ins = txDb.select(
        '''
        INSERT INTO ResidentNeighbourArrangements (
          requester_user_id, recipient_user_id, service_request_id, service_date, shift_title,
          status, created_at
        ) VALUES (?, ?, ?, ?, ?, 'Pending', ?)
        RETURNING arrangement_id;
        ''',
        [
          ownerUserId,
          helperFriendId,
          requestId,
          serviceDate,
          effectiveShift.length > 50
              ? effectiveShift.substring(0, 50)
              : effectiveShift,
          nowIso,
        ],
      );
      final arrId = ins.first['arrangement_id'] as int;

      final recipientRows = txDb.select(
        'SELECT user_name, role FROM Users WHERE user_id = ? LIMIT 1;',
        [helperFriendId],
      );
      final recipientName = recipientRows.isNotEmpty
          ? (recipientRows.first['user_name'] ?? '').toString().trim()
          : '';
      final recipientRole = recipientRows.isNotEmpty
          ? (recipientRows.first['role'] ?? 'RESIDENT').toString().toUpperCase()
          : 'RESIDENT';
      final parsedMeta =
          JsonScheduleHelper.parseSelectedDaysSafe(sr['selected_days']);
      final sharedArrs = parsedMeta['shared_arrangements'] is Map
          ? Map<String, dynamic>.from(parsedMeta['shared_arrangements'] as Map)
          : <String, dynamic>{};
      sharedArrs[arrId.toString()] = {
        'arrangement_id': arrId,
        'requester_user_id': ownerUserId,
        'requester_name': senderName,
        'requester_role': isResidentOwner ? 'RESIDENT' : 'PROVIDER',
        'recipient_user_id': helperFriendId,
        'recipient_name': recipientName,
        'recipient_role': recipientRole,
        if (residentName.isNotEmpty) 'resident_name': residentName,
        'selected_days': normalizedSelectedDays,
        if (normalizedSelectedDates.isNotEmpty)
          'selected_dates': normalizedSelectedDates,
        'quantity': quantity.isNotEmpty ? quantity : '1',
        'shift_title': effectiveShift,
        'delivery_address': deliveryAddress,
        'instructions': instructions,
        'service_date': serviceDate,
        'status': 'Pending',
        'created_at': nowIso,
      };
      parsedMeta['shared_arrangements'] = sharedArrs;
      txDb.execute(
        'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
        [jsonEncode(parsedMeta), requestId],
      );

      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id, related_notification_id
        ) VALUES (?, ?, 'AlternativeProposed', ?, ?, 0, ?, ?, ?, ?);
        ''',
        [
          helperFriendId,
          requestId,
          notifTitle,
          notifMsg,
          nowIso,
          serviceDate,
          ownerUserId,
          arrId,
        ],
      );
      return arrId;
    });

    return LocalResponse(201, {
      'success': true,
      'arrangement_id': arrangementId,
      'status': 'Pending',
      'message': 'Service sharing request sent',
    });
  }

  static LocalResponse respondToSharedService(
    Database db,
    Map<String, dynamic> body,
  ) {
    final arrangementId = int.tryParse((body['arrangement_id'] ?? '').toString());
    final action = (body['action'] ?? body['status'] ?? '').toString().trim().toLowerCase();
    if (arrangementId == null ||
        (action != 'accept' &&
            action != 'accepted' &&
            action != 'reject' &&
            action != 'rejected')) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid arrangement_id and action (accept/reject) are required',
      });
    }

    final newStatus =
        (action == 'accept' || action == 'accepted') ? 'Accepted' : 'Rejected';
    final rows = db.select(
      '''
      SELECT a.arrangement_id, a.service_request_id AS request_id,
             a.requester_user_id AS owner_user_id, a.recipient_user_id AS helper_friend_id,
             substr(a.service_date, 1, 10) AS service_date,
             a.shift_title AS arrangement_shift,
             u_owner.user_name AS owner_name, u_owner.role AS owner_role,
             u_helper.user_name AS helper_name, u_helper.role AS helper_role,
             addr_helper.title AS helper_title,
             addr_helper.area AS helper_area,
             addr_helper.city AS helper_city,
             s.name AS service_name,
             u_res.user_name AS resident_name,
             sp.user_id AS provider_user_id
      FROM ResidentNeighbourArrangements a
      INNER JOIN Users u_owner ON a.requester_user_id = u_owner.user_id
      INNER JOIN Users u_helper ON a.recipient_user_id = u_helper.user_id
      LEFT JOIN ServiceRequests sr ON a.service_request_id = sr.request_id
      LEFT JOIN SubService s ON sr.sub_service_id = s.Id
      LEFT JOIN Users u_res ON sr.resident_id = u_res.user_id
      LEFT JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      LEFT JOIN Addresses addr_helper ON addr_helper.address_id = (
        SELECT a2.address_id FROM Addresses a2
        WHERE a2.user_id = u_helper.user_id
        ORDER BY CASE WHEN a2.latitude IS NOT NULL AND a2.longitude IS NOT NULL THEN 0 ELSE 1 END,
                 a2.address_id DESC
        LIMIT 1
      )
      WHERE a.arrangement_id = ?
      LIMIT 1;
      ''',
      [arrangementId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Shared service arrangement not found',
      });
    }

    final arr = rows.first;
    final nowIso = AppClockHelper.getAppNowIso(db);

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      txDb.execute(
        'UPDATE ResidentNeighbourArrangements SET status = ?, responded_at = ? WHERE arrangement_id = ?;',
        [newStatus, nowIso, arrangementId],
      );

      if (newStatus == 'Accepted') {
        final srRows = txDb.select(
          'SELECT selected_days FROM ServiceRequests WHERE request_id = ? LIMIT 1;',
          [arr['request_id']],
        );
        if (srRows.isNotEmpty) {
          final parsed =
              JsonScheduleHelper.parseSelectedDaysSafe(srRows.first['selected_days']);
          final sharedArrs = parsed['shared_arrangements'] is Map
              ? Map<String, dynamic>.from(parsed['shared_arrangements'] as Map)
              : <String, dynamic>{};
          final dateStr = arr['service_date'].toString();
          final existingEntry = sharedArrs[arrangementId.toString()] is Map
              ? Map<String, dynamic>.from(
                  sharedArrs[arrangementId.toString()] as Map)
              : <String, dynamic>{};
          final ownerRole = (arr['owner_role'] ?? '').toString().toUpperCase();
          final helperRole = (arr['helper_role'] ?? '').toString().toUpperCase();
          final isCoService = ownerRole == 'PROVIDER' || helperRole == 'PROVIDER';
          final helperAddrFull = [
            arr['helper_title'],
            arr['helper_area'],
            arr['helper_city'],
          ]
              .where((v) => v != null && v.toString().trim().isNotEmpty)
              .map((v) => v.toString().trim())
              .join(', ');
          sharedArrs[arrangementId.toString()] = {
            ...existingEntry,
            'arrangement_id': arrangementId,
            'service_date': dateStr,
            'status': 'Accepted',
            'requester_role': ownerRole,
            'recipient_role': helperRole,
            'recipient_user_id': arr['helper_friend_id'],
            'recipient_name': arr['helper_name'],
            if (helperAddrFull.isNotEmpty) 'recipient_address': helperAddrFull,
          };
          parsed['shared_arrangements'] = sharedArrs;

          if (isCoService) {
            final visitStatuses = parsed['visit_statuses'] is Map
                ? Map<String, dynamic>.from(parsed['visit_statuses'] as Map)
                : <String, dynamic>{};
            final targetDates = (existingEntry['selected_dates'] is List &&
                    (existingEntry['selected_dates'] as List).isNotEmpty)
                ? (existingEntry['selected_dates'] as List)
                    .map((d) => JsonScheduleHelper.formatSqlDate(d))
                    .whereType<String>()
                    .toSet()
                    .toList()
                : <String>[dateStr];
            for (final dStr in targetDates) {
              final prevV = visitStatuses[dStr] is Map
                  ? Map<String, dynamic>.from(visitStatuses[dStr] as Map)
                  : <String, dynamic>{};
              visitStatuses[dStr] = {
                ...prevV,
                'status': 'Alternative Assigned',
                'alternative_user_id': arr['helper_friend_id'],
                'alternative_user_name': arr['helper_name'],
                'actual_provider_id': arr['helper_friend_id'],
                'assigned_by_user_id': arr['owner_user_id'],
                'shared_by_provider_name': arr['owner_name'],
                'arrangement_id': arrangementId,
                'is_co_service': true,
                if (existingEntry['shift_title'] != null)
                  'shift_title': existingEntry['shift_title'],
                if (existingEntry['quantity'] != null)
                  'quantity': existingEntry['quantity'],
                'updated_at': nowIso,
              };
            }
            parsed['visit_statuses'] = visitStatuses;
          }

          txDb.execute(
            'UPDATE ServiceRequests SET selected_days = ? WHERE request_id = ?;',
            [jsonEncode(parsed), arr['request_id']],
          );
        }
      }

      final ownerRole = (arr['owner_role'] ?? '').toString().toUpperCase();
      final helperRole = (arr['helper_role'] ?? '').toString().toUpperCase();
      final isCoService = ownerRole == 'PROVIDER' || helperRole == 'PROVIDER';
      final helperName = (arr['helper_name'] ?? '').toString().trim();
      final serviceName = (arr['service_name'] ?? '').toString().trim();
      final residentName = (arr['resident_name'] ?? '').toString().trim();
      final isAccepted = newStatus == 'Accepted';

      final String notifType;
      final String notifTitle;
      final String notifMsg;
      if (isCoService) {
        notifType = isAccepted ? 'AlternativeAccepted' : 'AlternativeRejected';
        notifTitle =
            isAccepted ? 'Shared Service Accepted' : 'Shared Service Declined';
        final altProv =
            helperName.isNotEmpty ? helperName : 'The alternative provider';
        final svcLabel = serviceName.isNotEmpty ? serviceName : 'this service';
        if (isAccepted) {
          notifMsg = residentName.isNotEmpty
              ? '$altProv has accepted your request and will provide $svcLabel for $residentName on the selected date(s).'
              : '$altProv has accepted your request and will provide $svcLabel on the selected date(s).';
        } else {
          notifMsg =
              '$altProv has declined your request to provide $svcLabel on the selected date(s).';
        }
      } else {
        notifType = isAccepted ? 'RequestAccepted' : 'RequestRejected';
        notifTitle = isAccepted
            ? 'Delivery Sharing Accepted'
            : 'Delivery Sharing Declined';
        final recRes = helperName.isNotEmpty ? helperName : 'Your neighbour';
        final svcLabel = serviceName.isNotEmpty ? serviceName : 'service';
        notifMsg = isAccepted
            ? '$recRes has agreed to receive your $svcLabel delivery on the selected date(s).'
            : '$recRes has declined your request to receive your $svcLabel delivery on the selected date(s).';
      }

      // Check whether this arrangement is part of a Split Service.
      bool isSplitArrangement = false;
      String? splitAllocQty;
      final srMetaRows = txDb.select(
        'SELECT selected_days FROM ServiceRequests WHERE request_id = ? LIMIT 1;',
        [arr['request_id']],
      );
      if (srMetaRows.isNotEmpty) {
        final parsedSr = JsonScheduleHelper.parseSelectedDaysSafe(
            srMetaRows.first['selected_days']);
        final sharedMap = parsedSr['shared_arrangements'];
        if (sharedMap is Map && sharedMap[arrangementId.toString()] is Map) {
          final entry = sharedMap[arrangementId.toString()] as Map;
          isSplitArrangement = entry['is_split_service'] == true;
          splitAllocQty = entry['quantity']?.toString().trim();
        }
      }

      // For normal Share Service, notify the owner as before.
      // For Split Service, the original Resident receives ONLY the initial OK
      // confirmation and must NOT receive per-alternate delivery updates.
      if (!isSplitArrangement) {
        txDb.execute(
          '''
          INSERT INTO Notifications (
            user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id, related_notification_id
          ) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, ?);
          ''',
          [
            arr['owner_user_id'],
            arr['request_id'],
            notifType,
            notifTitle,
            notifMsg,
            nowIso,
            arr['service_date'],
            arr['helper_friend_id'],
            arrangementId,
          ],
        );
      }

      // Notify P1 when R2 accepts a resident-to-resident delivery sharing request.
      final provUserId = arr['provider_user_id'] as int?;
      if (isAccepted && !isCoService && provUserId != null && provUserId > 0) {
        final r1Name = (arr['owner_name'] ?? '').toString().trim().isNotEmpty
            ? arr['owner_name'].toString().trim()
            : 'Resident';
        final r2Name = helperName.isNotEmpty ? helperName : 'Friend';
        final svcLabel = serviceName.isNotEmpty ? serviceName : 'service';

        // Read selected_dates from ServiceRequests if present
        final srDateRows = txDb.select(
          'SELECT selected_days FROM ServiceRequests WHERE request_id = ? LIMIT 1;',
          [arr['request_id']],
        );
        var targetDates = <String>[arr['service_date'].toString()];
        if (srDateRows.isNotEmpty) {
          final parsedSr = JsonScheduleHelper.parseSelectedDaysSafe(
              srDateRows.first['selected_days']);
          final sharedMap = parsedSr['shared_arrangements'];
          if (sharedMap is Map && sharedMap[arrangementId.toString()] is Map) {
            final entry = sharedMap[arrangementId.toString()] as Map;
            if (entry['selected_dates'] is List &&
                (entry['selected_dates'] as List).isNotEmpty) {
              targetDates = (entry['selected_dates'] as List)
                  .map((d) => JsonScheduleHelper.formatSqlDate(d))
                  .whereType<String>()
                  .toList();
            }
          }
        }
        final formattedDates =
            AlternateAssignmentHelper.formatCalendarDates(targetDates);
        final dateLabel =
            formattedDates.isNotEmpty ? formattedDates : arr['service_date'].toString();
        final provMsg = isSplitArrangement && splitAllocQty != null && splitAllocQty.isNotEmpty
            ? '$r1Name split their $svcLabel delivery: deliver $splitAllocQty to $r2Name for $dateLabel.'
            : '$r1Name has shared their $svcLabel delivery with $r2Name for $dateLabel.';

        txDb.execute(
          '''
          INSERT INTO Notifications (
            user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id, related_notification_id
          ) VALUES (?, ?, 'AlternativeAssigned', 'Shared Delivery Confirmed', ?, 0, ?, ?, ?, ?);
          ''',
          [
            provUserId,
            arr['request_id'],
            provMsg,
            nowIso,
            arr['service_date'],
            arr['owner_user_id'],
            arrangementId,
          ],
        );
      }
    });

    return LocalResponse(200, {
      'success': true,
      'arrangement_id': arrangementId,
      'status': newStatus,
    });
  }

  static LocalResponse markArrangementReceived(
    Database db,
    int arrangementId,
  ) {
    final rows = db.select(
      '''
      SELECT arrangement_id, service_request_id AS request_id,
             requester_user_id AS owner_user_id, recipient_user_id AS helper_friend_id,
             substr(service_date, 1, 10) AS service_date
      FROM ResidentNeighbourArrangements
      WHERE arrangement_id = ?
      LIMIT 1;
      ''',
      [arrangementId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Arrangement not found',
      });
    }

    final arr = rows.first;
    final nowIso = AppClockHelper.getAppNowIso(db);

    LocalDatabaseManager.instance.runInTransaction((txDb) {
      txDb.execute(
        "UPDATE ResidentNeighbourArrangements SET status = 'Completed', responded_at = COALESCE(responded_at, ?) WHERE arrangement_id = ?;",
        [nowIso, arrangementId],
      );
      txDb.execute(
        '''
        INSERT INTO Notifications (
          user_id, request_id, notification_type, title, message, is_read, created_at, service_date, sender_user_id
        ) VALUES (?, ?, 'ServiceCompleted', 'Delivery Received by Friend', ?, 0, ?, ?, ?);
        ''',
        [
          arr['owner_user_id'],
          arr['request_id'],
          'Your friend marked your delivery for ${arr['service_date']} as received.',
          nowIso,
          arr['service_date'],
          arr['helper_friend_id'],
        ],
      );
    });

    return LocalResponse(200, {
      'success': true,
      'arrangement_id': arrangementId,
      'is_received': true,
      'received_at': nowIso,
    });
  }

  static LocalResponse getSharedArrangementDetails(
    Database db,
    int arrangementId,
  ) {
    final rows = db.select(
      '''
      SELECT a.*, a.service_request_id AS request_id,
             a.requester_user_id AS owner_user_id, a.recipient_user_id AS helper_friend_id,
             substr(a.service_date, 1, 10) AS service_date,
             u_owner.user_name AS owner_name, u_owner.contact_no AS owner_phone, addr_owner.area AS owner_address,
             u_helper.user_name AS helper_name, u_helper.contact_no AS helper_phone, addr_helper.area AS helper_address,
             s.name AS sub_service_name, s.service_name,
             u_prov.user_name AS provider_name, u_prov.contact_no AS provider_phone
      FROM ResidentNeighbourArrangements a
      INNER JOIN Users u_owner ON a.requester_user_id = u_owner.user_id
      LEFT JOIN Addresses addr_owner ON u_owner.user_id = addr_owner.user_id
      INNER JOIN Users u_helper ON a.recipient_user_id = u_helper.user_id
      LEFT JOIN Addresses addr_helper ON u_helper.user_id = addr_helper.user_id
      INNER JOIN ServiceRequests sr ON a.service_request_id = sr.request_id
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
      WHERE a.arrangement_id = ?
      LIMIT 1;
      ''',
      [arrangementId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Arrangement not found',
      });
    }
    return LocalResponse(200, {
      'success': true,
      'arrangement': Map<String, dynamic>.from(rows.first),
    });
  }

  static LocalResponse getUserServicesForSharing(
    Database db,
    Map<String, String> query,
  ) {
    final userId = int.tryParse(query['user_id'] ?? '');
    if (userId == null || userId <= 0) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Valid authenticated user ID is required.',
      });
    }

    final requestedRole = (query['role'] ?? '').trim().toUpperCase();
    final whereClause = requestedRole == 'RESIDENT'
        ? 'sr.resident_id = ?'
        : '(sr.resident_id = ? OR sp.user_id = ? OR sr.provider_id = ?)';
    final params = requestedRole == 'RESIDENT' ? [userId] : [userId, userId, userId];

    final rows = db.select(
      '''
      SELECT sr.request_id, sr.resident_id, sr.provider_id, sr.sub_service_id,
             sr.status, substr(sr.start_date, 1, 10) AS start_date,
             sr.selected_days,
             substr(sr.from_time, 1, 5) AS from_time,
             substr(sr.to_time, 1, 5) AS to_time,
             sr.service_price, sr.price_unit,
             s.name AS service_name, s.service_name AS parent_service, s.unit AS subservice_unit,
             u_prov.user_name AS provider_name, u_prov.user_image AS provider_image,
             u_res.user_name AS resident_name, u_res.contact_no AS resident_contact, u_res.user_image AS resident_image,
             addr_res.title AS house_name, addr_res.area AS resident_area, addr_res.city AS resident_city
      FROM ServiceRequests sr
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
      INNER JOIN Users u_res ON sr.resident_id = u_res.user_id
      LEFT JOIN Addresses addr_res
        ON addr_res.address_id = (
          SELECT MAX(a2.address_id)
          FROM Addresses a2
          WHERE a2.user_id = u_res.user_id
        )
      WHERE $whereClause
        AND UPPER(sr.status) IN ('ACCEPTED', 'ACTIVE')
      ORDER BY sr.request_id DESC;
      ''',
      params,
    );

    final seenRequestIds = <int>{};
    final formattedServices = <Map<String, dynamic>>[];
    for (final row in rows) {
      final reqId = (row['request_id'] as num?)?.toInt();
      if (reqId == null || !seenRequestIds.add(reqId)) {
        continue;
      }
      final parsedDays =
          JsonScheduleHelper.parseSelectedDaysSafe(row['selected_days']);
      if (parsedDays['paused_at'] != null ||
          parsedDays['ended_at'] != null ||
          parsedDays['terminated_at'] != null) {
        continue;
      }
      if (requestedRole == 'RESIDENT' &&
          parsedDays['request_kind']?.toString() == 'Extra' &&
          parsedDays['parent_request_id'] != null) {
        continue;
      }

      final scheduledDays = <String>[];
      var quantity = '1';
      var shiftTitle = 'Morning';
      final instructions = (parsedDays['extra_details'] ?? '').toString();

      if (parsedDays['repeat_type']?.toString().toLowerCase() == 'daily') {
        scheduledDays.addAll([
          'Monday',
          'Tuesday',
          'Wednesday',
          'Thursday',
          'Friday',
          'Saturday',
          'Sunday',
        ]);
      } else if (parsedDays['days'] is List && (parsedDays['days'] as List).isNotEmpty) {
        final daysList = parsedDays['days'] as List;
        for (final d in daysList) {
          if (d is String && d.trim().isNotEmpty) {
            scheduledDays.add(d.trim());
          } else if (d is Map) {
            final name = (d['day_title'] ?? d['day'] ?? d['name'] ?? '').toString().trim();
            if (name.isNotEmpty) scheduledDays.add(name);
          }
        }
        final firstDay = daysList.first;
        if (firstDay is Map) {
          if (firstDay['quantity'] != null &&
              firstDay['quantity'].toString().trim().isNotEmpty) {
            quantity = firstDay['quantity'].toString().trim();
          }
          if (firstDay['shifts'] is List && (firstDay['shifts'] as List).isNotEmpty) {
            final s0 = (firstDay['shifts'] as List).first;
            if (s0 is Map && s0['title'] != null) {
              shiftTitle = s0['title'].toString();
            } else {
              shiftTitle = s0.toString();
            }
          }
        }
      }

      final addrParts = <String>[];
      for (final p in [
        row['house_name'],
        row['resident_area'],
        row['resident_city'],
      ]) {
        final s = p?.toString().trim() ?? '';
        if (s.isNotEmpty) addrParts.add(s);
      }
      final fullAddress = addrParts.isNotEmpty
          ? addrParts.join(', ')
          : (row['resident_area']?.toString() ?? 'Rawalpindi');
      final displayUnit =
          (row['price_unit'] ?? row['subservice_unit'] ?? 'unit').toString();
      final fullQuantity = '$quantity $displayUnit'.trim();

      formattedServices.add({
        'request_id': row['request_id'],
        'resident_id': row['resident_id'],
        'provider_id': row['provider_id'],
        'sub_service_id': row['sub_service_id'],
        'start_date': row['start_date'],
        'selected_days': row['selected_days'],
        'scheduled_days': scheduledDays,
        'customer_weekdays': scheduledDays,
        'delivery_days': scheduledDays,
        'from_time': row['from_time'],
        'to_time': row['to_time'],
        'status': row['status'],
        'service_name': row['service_name'],
        'sub_service_name': row['service_name'],
        'parent_service': row['parent_service'],
        'provider_name': row['provider_name'],
        'provider_image': row['provider_image'],
        'resident_name': row['resident_name'],
        'resident_contact': row['resident_contact'],
        'resident_image': row['resident_image'],
        'address': fullAddress,
        'area': row['resident_area'],
        'city': row['resident_city'],
        'quantity': fullQuantity,
        'raw_quantity': quantity,
        'unit': displayUnit,
        'shift': shiftTitle,
        'instructions': instructions,
      });
    }

    return LocalResponse(200, {
      'success': true,
      'count': formattedServices.length,
      'services': formattedServices,
    });
  }

  static LocalResponse getSharedServices(
    Database db,
    Map<String, String> query,
  ) {
    expirePendingArrangements(db);
    final userId = int.tryParse(query['user_id'] ?? '');
    if (userId == null || userId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'user_id is required',
      });
    }

    final incoming = db.select(
      '''
      SELECT a.*, a.service_request_id AS request_id, substr(a.service_date, 1, 10) AS service_date,
             u_owner.user_name AS owner_name, addr_owner.area AS owner_address,
             s.name AS sub_service_name, s.service_name,
             u_prov.user_name AS provider_name
      FROM ResidentNeighbourArrangements a
      INNER JOIN Users u_owner ON a.requester_user_id = u_owner.user_id
      LEFT JOIN Addresses addr_owner ON u_owner.user_id = addr_owner.user_id
      INNER JOIN ServiceRequests sr ON a.service_request_id = sr.request_id
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
      WHERE a.recipient_user_id = ?
      ORDER BY a.arrangement_id DESC;
      ''',
      [userId],
    );

    final outgoing = db.select(
      '''
      SELECT a.*, a.service_request_id AS request_id, substr(a.service_date, 1, 10) AS service_date,
             u_helper.user_name AS helper_name, addr_helper.area AS helper_address,
             s.name AS sub_service_name, s.service_name,
             u_prov.user_name AS provider_name
      FROM ResidentNeighbourArrangements a
      INNER JOIN Users u_helper ON a.recipient_user_id = u_helper.user_id
      LEFT JOIN Addresses addr_helper ON u_helper.user_id = addr_helper.user_id
      INNER JOIN ServiceRequests sr ON a.service_request_id = sr.request_id
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
      INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
      WHERE a.requester_user_id = ?
      ORDER BY a.arrangement_id DESC;
      ''',
      [userId],
    );

    return LocalResponse(200, {
      'success': true,
      'incoming': incoming.map((r) => Map<String, dynamic>.from(r)).toList(),
      'outgoing': outgoing.map((r) => Map<String, dynamic>.from(r)).toList(),
    });
  }
}
