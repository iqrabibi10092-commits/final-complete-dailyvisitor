import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';

class RatingsService {
  static const Set<String> eligibleAttendanceStatuses = {
    'Confirmed',
    'Auto-confirmed',
  };
  static const Set<String> blockedRequestStatuses = {
    'PENDING',
    'REJECTED',
    'CANCELLED',
    'CANCELED',
  };

  static String? _normalizeOptionalComment(dynamic rawComment) {
    if (rawComment == null) return null;
    final trimmed = rawComment.toString().trim();
    return trimmed.isNotEmpty ? trimmed : null;
  }

  static int? _parseStars(dynamic rawStars) {
    final n = int.tryParse(rawStars?.toString() ?? '');
    if (n == null || n < 1 || n > 5) return null;
    return n;
  }

  static bool _parseIsPublic(dynamic raw, {bool fallback = true}) {
    if (raw == null) return fallback;
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    final s = raw.toString().trim().toLowerCase();
    if (s == '0' || s == 'false' || s == 'private' || s == 'no') return false;
    if (s == '1' || s == 'true' || s == 'public' || s == 'yes') return true;
    return fallback;
  }

  static Map<String, dynamic>? formatRatingRow(Map<String, dynamic>? row) {
    if (row == null) return null;
    final rawDate = row['delivery_date']?.toString();
    final cleanDate = (rawDate != null && rawDate.length >= 10)
        ? rawDate.substring(0, 10)
        : rawDate;
    final isPublic = _parseIsPublic(row['is_public'], fallback: true);
    return {
      'rating_id': row['rating_id'],
      'attendance_id': row['attendance_id'],
      'request_id': row['request_id'],
      'rater_user_id': row['rater_user_id'],
      'ratee_user_id': row['ratee_user_id'],
      'rater_role': row['rater_role'],
      'rater_name': row['rater_name'],
      'rater_image': row['rater_image'],
      'service_name': row['service_name'],
      'delivery_date': cleanDate,
      'stars': (row['stars'] as num).toInt(),
      'comment': row['comment'],
      'is_public': isPublic,
      'created_at': row['created_at']?.toString(),
      'updated_at': row['updated_at']?.toString(),
    };
  }

  static LocalResponse submitRating(
    Database db, {
    required int attendanceId,
    required int raterUserId,
    required dynamic stars,
    dynamic comment,
    dynamic isPublic,
  }) {
    final parsedStars = _parseStars(stars);
    if (parsedStars == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Stars rating must be an integer between 1 and 5.',
      });
    }

    final cleanComment = _normalizeOptionalComment(comment);
    if (cleanComment != null && cleanComment.length > 500) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Comment cannot exceed 500 characters.',
      });
    }

    final userRes = db.select(
      'SELECT user_id, role FROM Users WHERE user_id = ? LIMIT 1;',
      [raterUserId],
    );
    if (userRes.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Authenticated user not found.',
      });
    }

    final attRes = db.select(
      '''
      SELECT
        da.attendance_id, da.request_id, da.resident_id, da.provider_user_id,
        da.service_name, substr(da.delivery_date, 1, 10) AS delivery_date,
        da.attendance_status, sr.status AS request_status
      FROM DeliveryAttendances da
      INNER JOIN ServiceRequests sr ON da.request_id = sr.request_id
      WHERE da.attendance_id = ?;
      ''',
      [attendanceId],
    );

    if (attRes.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Delivery attendance record not found.',
      });
    }

    final att = attRes.first;
    final reqStatusUpper = (att['request_status'] ?? '').toString().trim().toUpperCase();
    if (blockedRequestStatuses.contains(reqStatusUpper)) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Cannot rate a pending, rejected, or cancelled service request.',
      });
    }

    final attStatus = (att['attendance_status'] ?? '').toString();
    if (!eligibleAttendanceStatuses.contains(attStatus)) {
      return LocalResponse(400, {
        'success': false,
        'message':
            'Ratings are only allowed after delivery completion (Confirmed or Auto-confirmed). Current status: $attStatus.',
      });
    }

    final residentId = (att['resident_id'] as num).toInt();
    final providerUserId = (att['provider_user_id'] as num).toInt();
    final deliveryDate = (att['delivery_date'] ?? '').toString();
    final requestId = (att['request_id'] as num).toInt();

    // If a resident-to-resident sharing arrangement was Accepted for this exact
    // delivery date, the actual recipient (R2) is the resident who received the
    // delivery and is eligible to rate the provider; R1 is not.
    final sharedRows = db.select(
      '''
      SELECT rna.recipient_user_id
      FROM ResidentNeighbourArrangements rna
      INNER JOIN Users u_req ON rna.requester_user_id = u_req.user_id
      WHERE rna.service_request_id = ?
        AND substr(rna.service_date, 1, 10) = ?
        AND rna.status = 'Accepted'
        AND UPPER(u_req.role) = 'RESIDENT'
      ORDER BY rna.arrangement_id DESC
      LIMIT 1;
      ''',
      [requestId, deliveryDate],
    );
    final actualRecipientUserId = sharedRows.isNotEmpty
        ? (sharedRows.first['recipient_user_id'] as num).toInt()
        : residentId;

    late String raterRole;
    late int rateeUserId;

    if (actualRecipientUserId == raterUserId) {
      raterRole = 'RESIDENT';
      rateeUserId = providerUserId;
    } else if (providerUserId == raterUserId) {
      raterRole = 'PROVIDER';
      rateeUserId = actualRecipientUserId;
    } else {
      return LocalResponse(403, {
        'success': false,
        'message': (residentId == raterUserId && actualRecipientUserId != residentId)
            ? 'This shared delivery was received by another resident, so only the recipient can rate it.'
            : 'Unauthorized: You are not a participant in this delivery.',
      });
    }

    if (rateeUserId == raterUserId) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'You cannot rate yourself.',
      });
    }

    final isPublicFlag = _parseIsPublic(isPublic, fallback: true) ? 1 : 0;

    final dupRes = db.select(
      'SELECT * FROM DeliveryRatings WHERE attendance_id = ? AND rater_user_id = ? LIMIT 1;',
      [attendanceId, raterUserId],
    );
    if (dupRes.isNotEmpty) {
      final existingMap = Map<String, dynamic>.from(dupRes.first);
      final existingComment = (existingMap['comment'] ?? '').toString();
      if (existingComment.startsWith('Auto-feedback:')) {
        final nowIso = DateTime.now().toUtc().toIso8601String();
        final updRes = db.select(
          '''
          UPDATE DeliveryRatings
          SET stars = ?, comment = ?, is_public = ?, updated_at = ?
          WHERE rating_id = ?
          RETURNING *;
          ''',
          [parsedStars, cleanComment, isPublicFlag, nowIso, existingMap['rating_id']],
        );
        final saved = formatRatingRow({
          ...Map<String, dynamic>.from(updRes.first),
          'service_name': att['service_name'],
          'delivery_date': att['delivery_date'],
        });
        final summary = getUserReputation(db, rateeUserId, viewerUserId: raterUserId);
        return LocalResponse(200, {
          'success': true,
          'message': 'Rating submitted successfully.',
          'rating': saved,
          'ratee_reputation':
              summary.isSuccess ? summary.body['reputation'] : null,
        });
      }
      return LocalResponse(409, {
        'success': false,
        'message':
            'You have already rated this completed delivery. Please edit your existing rating instead.',
        'rating': formatRatingRow(existingMap),
      });
    }

    final nowIso = DateTime.now().toUtc().toIso8601String();
    final insRes = db.select(
      '''
      INSERT INTO DeliveryRatings (
        attendance_id, request_id, rater_user_id, ratee_user_id, rater_role, stars, comment, is_public, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      RETURNING *;
      ''',
      [
        attendanceId,
        att['request_id'],
        raterUserId,
        rateeUserId,
        raterRole,
        parsedStars,
        cleanComment,
        isPublicFlag,
        nowIso,
        nowIso,
      ],
    );

    final saved = formatRatingRow({
      ...Map<String, dynamic>.from(insRes.first),
      'service_name': att['service_name'],
      'delivery_date': att['delivery_date'],
    });

    final summary = getUserReputation(db, rateeUserId, viewerUserId: raterUserId);
    return LocalResponse(201, {
      'success': true,
      'message': 'Rating submitted successfully.',
      'rating': saved,
      'ratee_reputation': summary.isSuccess ? summary.body['reputation'] : null,
    });
  }

  static LocalResponse updateRating(
    Database db, {
    required int ratingId,
    required int raterUserId,
    required dynamic stars,
    dynamic comment,
    dynamic isPublic,
  }) {
    final parsedStars = _parseStars(stars);
    if (parsedStars == null) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Stars rating must be an integer between 1 and 5.',
      });
    }

    final cleanComment = _normalizeOptionalComment(comment);
    if (cleanComment != null && cleanComment.length > 500) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Comment cannot exceed 500 characters.',
      });
    }

    final existingRes = db.select(
      'SELECT * FROM DeliveryRatings WHERE rating_id = ? LIMIT 1;',
      [ratingId],
    );
    if (existingRes.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Rating not found.',
      });
    }

    final existing = existingRes.first;
    if ((existing['rater_user_id'] as num).toInt() != raterUserId) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You can only edit your own submitted rating.',
      });
    }

    final existingIsPublic = _parseIsPublic(existing['is_public'], fallback: true);
    final updatedIsPublic =
        _parseIsPublic(isPublic, fallback: existingIsPublic) ? 1 : 0;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final updRes = db.select(
      '''
      UPDATE DeliveryRatings
      SET stars = ?, comment = ?, is_public = ?, updated_at = ?
      WHERE rating_id = ?
      RETURNING *;
      ''',
      [parsedStars, cleanComment, updatedIsPublic, nowIso, ratingId],
    );

    final updated = formatRatingRow(Map<String, dynamic>.from(updRes.first));
    final summary = getUserReputation(
      db,
      (existing['ratee_user_id'] as num).toInt(),
      viewerUserId: raterUserId,
    );

    return LocalResponse(200, {
      'success': true,
      'message': 'Rating updated successfully.',
      'rating': updated,
      'ratee_reputation': summary.isSuccess ? summary.body['reputation'] : null,
    });
  }

  static LocalResponse getAttendanceRatings(
    Database db, {
    required int attendanceId,
    int? viewerUserId,
  }) {
    final attRes = db.select(
      '''
      SELECT attendance_id, request_id, resident_id, provider_user_id, service_name,
             substr(delivery_date, 1, 10) AS delivery_date, attendance_status
      FROM DeliveryAttendances
      WHERE attendance_id = ?;
      ''',
      [attendanceId],
    );
    if (attRes.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Attendance record not found.',
      });
    }

    final att = attRes.first;
    if (viewerUserId != null &&
        (att['resident_id'] as num).toInt() != viewerUserId &&
        (att['provider_user_id'] as num).toInt() != viewerUserId) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized to view ratings for this attendance.',
      });
    }

    final ratingsRes = db.select(
      '''
      SELECT dr.*, u.user_name AS rater_name, u.user_image AS rater_image
      FROM DeliveryRatings dr
      INNER JOIN Users u ON dr.rater_user_id = u.user_id
      WHERE dr.attendance_id = ?;
      ''',
      [attendanceId],
    );

    final formatted = ratingsRes
        .map((r) => formatRatingRow({
              ...Map<String, dynamic>.from(r),
              'service_name': att['service_name'],
              'delivery_date': att['delivery_date'],
            })!)
        .toList();

    final residentRating =
        formatted.where((r) => r['rater_role'] == 'RESIDENT').firstOrNull;
    final providerRating =
        formatted.where((r) => r['rater_role'] == 'PROVIDER').firstOrNull;
    final myRating = viewerUserId != null
        ? formatted
            .where((r) => (r['rater_user_id'] as num).toInt() == viewerUserId)
            .firstOrNull
        : null;

    return LocalResponse(200, {
      'success': true,
      'attendance_id': att['attendance_id'],
      'attendance_status': att['attendance_status'],
      'can_rate': eligibleAttendanceStatuses.contains(att['attendance_status']),
      'resident_rating': residentRating,
      'provider_rating': providerRating,
      'my_rating': myRating,
    });
  }

  static LocalResponse getUserReputation(
    Database db,
    int targetUserId, {
    int? viewerUserId,
  }) {
    final userRes = db.select(
      'SELECT user_id, user_name, role, user_image FROM Users WHERE user_id = ? LIMIT 1;',
      [targetUserId],
    );
    if (userRes.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'User not found.',
      });
    }
    final targetUser = userRes.first;

    final aggRes = db.select(
      '''
      SELECT
        COUNT(*) AS total_ratings,
        ROUND(AVG(CAST(stars AS REAL)), 1) AS average_rating,
        SUM(CASE WHEN stars = 5 THEN 1 ELSE 0 END) AS star_5,
        SUM(CASE WHEN stars = 4 THEN 1 ELSE 0 END) AS star_4,
        SUM(CASE WHEN stars = 3 THEN 1 ELSE 0 END) AS star_3,
        SUM(CASE WHEN stars = 2 THEN 1 ELSE 0 END) AS star_2,
        SUM(CASE WHEN stars = 1 THEN 1 ELSE 0 END) AS star_1
      FROM DeliveryRatings
      WHERE ratee_user_id = ?;
      ''',
      [targetUserId],
    );

    final agg = aggRes.first;
    final totalRatings = ((agg['total_ratings'] as num?) ?? 0).toInt();
    final avgRating = totalRatings > 0 && agg['average_rating'] != null
        ? (agg['average_rating'] as num).toDouble()
        : 0.0;

    final isRecipientViewer =
        viewerUserId != null && viewerUserId == targetUserId;

    // Written reviews enforce Public/Private visibility while numerical
    // aggregates above always use ALL eligible DeliveryRatings.stars.
    final reviewsRes = db.select(
      '''
      SELECT
        dr.*, u.user_name AS rater_name, u.user_image AS rater_image,
        da.service_name, substr(da.delivery_date, 1, 10) AS delivery_date
      FROM DeliveryRatings dr
      INNER JOIN Users u ON dr.rater_user_id = u.user_id
      INNER JOIN DeliveryAttendances da ON dr.attendance_id = da.attendance_id
      WHERE dr.ratee_user_id = ?
        AND (
          dr.is_public = 1
          OR ? = 1
          OR dr.rater_user_id = ?
        )
      ORDER BY dr.updated_at DESC, dr.rating_id DESC;
      ''',
      [targetUserId, isRecipientViewer ? 1 : 0, viewerUserId ?? -1],
    );

    // Operational termination `reason` is ALWAYS private to the two parties
    // (recipient & initiator). Public profile views only receive public
    // optional feedback comments (with `reason` omitted/null).
    final termRes = db.select(
      '''
      SELECT
        t.termination_id, t.request_id, t.initiator_user_id, t.initiator_role,
        t.reason, t.comment, t.is_public, t.status, substr(t.paused_from_date, 1, 10) AS paused_from_date,
        t.created_at, t.responded_at,
        u_init.user_name AS initiator_name, u_init.user_image AS initiator_image,
        COALESCE(sub.name, sub.service_name, 'Service') AS service_name
      FROM SubscriptionTerminationRequests t
      INNER JOIN Users u_init ON t.initiator_user_id = u_init.user_id
      INNER JOIN ServiceRequests sr ON t.request_id = sr.request_id
      LEFT JOIN SubService sub ON sr.sub_service_id = sub.Id
      WHERE t.recipient_user_id = ?
        AND t.status = 'Approved'
        AND (
          (t.is_public = 1 AND t.comment IS NOT NULL AND LENGTH(TRIM(t.comment)) > 0)
          OR ? = 1
          OR t.initiator_user_id = ?
        )
      ORDER BY t.responded_at DESC, t.created_at DESC;
      ''',
      [targetUserId, isRecipientViewer ? 1 : 0, viewerUserId ?? -1],
    );

    return LocalResponse(200, {
      'success': true,
      'user': {
        'user_id': targetUser['user_id'],
        'user_name': targetUser['user_name'],
        'role': targetUser['role'],
        'user_image': targetUser['user_image'],
      },
      'reputation': {
        'average_rating': avgRating,
        'total_ratings': totalRatings,
        'distribution': {
          '5': ((agg['star_5'] as num?) ?? 0).toInt(),
          '4': ((agg['star_4'] as num?) ?? 0).toInt(),
          '3': ((agg['star_3'] as num?) ?? 0).toInt(),
          '2': ((agg['star_2'] as num?) ?? 0).toInt(),
          '1': ((agg['star_1'] as num?) ?? 0).toInt(),
        },
      },
      'reviews': reviewsRes
          .map((r) => formatRatingRow(Map<String, dynamic>.from(r))!)
          .toList(),
      'discontinuation_feedback': termRes
          .map((t) {
            final initiatorUid = (t['initiator_user_id'] as num?)?.toInt();
            final canSeeOperationalReason =
                isRecipientViewer ||
                (viewerUserId != null && viewerUserId == initiatorUid);
            final isPublic = _parseIsPublic(t['is_public'], fallback: true);
            return {
              'termination_id': t['termination_id'],
              'request_id': t['request_id'],
              'initiator_user_id': initiatorUid,
              'initiator_role': t['initiator_role'],
              'initiator_name': t['initiator_name'],
              'initiator_image': t['initiator_image'],
              'service_name': t['service_name'],
              'reason': canSeeOperationalReason ? t['reason'] : null,
              'comment': t['comment'],
              'feedback': t['comment'],
              'is_public': isPublic,
              'status': t['status'],
              'paused_from_date': t['paused_from_date'],
              'created_at': t['created_at']?.toString(),
              'responded_at': t['responded_at']?.toString(),
            };
          })
          .toList(),
    });
  }
}

class RatingsHandler {
  static int? _extractUserId({
    required Map<String, String> headers,
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) {
    final raw = headers['x-user-id'] ?? body?['user_id'] ?? query?['user_id'];
    final parsed = int.tryParse((raw ?? '').toString());
    return (parsed != null && parsed > 0) ? parsed : null;
  }

  static LocalResponse submitRating(
    Database db, {
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final raterUserId = _extractUserId(headers: headers, body: body);
    if (raterUserId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authenticated user ID is required.',
      });
    }
    final attendanceId = int.tryParse((body['attendance_id'] ?? '').toString());
    if (attendanceId == null || attendanceId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid attendance_id is required.',
      });
    }
    return RatingsService.submitRating(
      db,
      attendanceId: attendanceId,
      raterUserId: raterUserId,
      stars: body['stars'],
      comment: body['comment'],
      isPublic: body['is_public'],
    );
  }

  static LocalResponse updateRating(
    Database db, {
    required int ratingId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final raterUserId = _extractUserId(headers: headers, body: body);
    if (raterUserId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authenticated user ID is required.',
      });
    }
    if (ratingId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid ratingId is required.',
      });
    }
    return RatingsService.updateRating(
      db,
      ratingId: ratingId,
      raterUserId: raterUserId,
      stars: body['stars'],
      comment: body['comment'],
      isPublic: body['is_public'],
    );
  }

  static LocalResponse getAttendanceRatings(
    Database db, {
    required int attendanceId,
    required Map<String, String> headers,
    required Map<String, String> query,
  }) {
    final viewerUserId = _extractUserId(headers: headers, query: query);
    if (viewerUserId == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authenticated user ID is required.',
      });
    }
    if (attendanceId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid attendanceId is required.',
      });
    }
    return RatingsService.getAttendanceRatings(
      db,
      attendanceId: attendanceId,
      viewerUserId: viewerUserId,
    );
  }

  static LocalResponse getUserReputation(
    Database db,
    int targetUserId, {
    Map<String, String> headers = const {},
    Map<String, String> query = const {},
  }) {
    if (targetUserId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid userId is required.',
      });
    }
    final viewerUserId = _extractUserId(headers: headers, query: query);
    return RatingsService.getUserReputation(
      db,
      targetUserId,
      viewerUserId: viewerUserId,
    );
  }
}
