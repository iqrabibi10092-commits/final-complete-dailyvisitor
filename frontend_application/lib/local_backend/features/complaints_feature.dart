import 'dart:io';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../helpers/app_helpers.dart';
import '../helpers/schedule_helpers.dart';

/// Backend handler for the Resident Delivery Complaint Management System.
///
/// Extended to use real resident subscriptions (`ServiceRequests`), real
/// assigned providers (`ServiceProviders` -> `Users`), complete provider
/// Accept/Reject/In Progress/Resolved workflow, strict ownership checks,
/// status history tracking, and real in-app `Notifications`.
class ComplaintsHandler {
  static const List<String> allowedStatuses = [
    'Submitted',
    'Accepted',
    'Under Review',
    'In Progress',
    'Resolved',
    'Rejected',
  ];

  static int? _parseAuthUserId(Map<String, String> headers) {
    final raw = (headers['x-user-id'] ?? headers['user-id'] ?? '').trim();
    final id = int.tryParse(raw);
    return (id != null && id > 0) ? id : null;
  }

  static Map<String, dynamic>? _loadUser(Database db, int userId) {
    final rows = db.select(
      'SELECT user_id, user_name, user_email, role, contact_no FROM Users WHERE user_id = ? LIMIT 1;',
      [userId],
    );
    if (rows.isEmpty) return null;
    return Map<String, dynamic>.from(rows.first);
  }

  static String _roleOf(Map<String, dynamic> user) =>
      (user['role'] ?? '').toString().trim().toUpperCase();

  static T _runInTx<T>(Database db, T Function(Database txDb) action) {
    db.execute('BEGIN IMMEDIATE;');
    try {
      final result = action(db);
      db.execute('COMMIT;');
      return result;
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    }
  }

  static Map<String, dynamic> _formatComplaintRow(Map<String, dynamic> row) {
    return {
      'complaint_id': row['complaint_id'],
      'complaint_code': row['complaint_code'],
      'resident_id': row['resident_id'],
      'resident_name': row['resident_name'],
      'resident_email': row['resident_email'],
      'resident_contact': row['resident_contact'],
      'subscription_id': row['subscription_id'],
      'service_id': row['service_id'],
      'service_name': row['service_name'] ?? row['complaint_type'],
      'parent_service_name': row['parent_service_name'],
      'provider_id': row['provider_id'],
      'provider_name': row['provider_name'],
      'provider_email': row['provider_email'],
      'provider_contact': row['provider_contact'],
      'delivery_id': row['delivery_id'],
      'delivery_date': row['delivery_date'],
      'delivery_service_name': row['delivery_service_name'],
      'delivery_quantity': row['delivery_quantity'],
      'delivery_unit': row['delivery_unit'],
      'delivery_status': row['delivery_status'],
      'complaint_type': row['complaint_type'],
      'description': row['description'],
      'photo_path': row['photo_path'],
      'status': row['status'],
      'provider_remarks': row['provider_remarks'],
      'rejection_reason': row['rejection_reason'],
      'provider_responded_at': row['provider_responded_at'],
      'admin_remarks': row['admin_remarks'],
      'created_at': row['created_at'],
      'updated_at': row['updated_at'],
    };
  }

  static const String _selectBase = '''
    SELECT c.complaint_id, c.complaint_code, c.resident_id,
           c.subscription_id, c.service_id, c.provider_id,
           c.delivery_id, c.complaint_type, c.description, c.photo_path,
           c.status, c.provider_remarks, c.rejection_reason,
           c.provider_responded_at, c.admin_remarks,
           c.created_at, c.updated_at,
           u.user_name AS resident_name, u.user_email AS resident_email,
           u.contact_no AS resident_contact,
           p.user_name AS provider_name, p.user_email AS provider_email,
           p.contact_no AS provider_contact,
           s.name AS service_name, s.service_name AS parent_service_name,
           da.delivery_date, da.service_name AS delivery_service_name,
           da.billable_quantity AS delivery_quantity,
           da.price_unit AS delivery_unit,
           da.attendance_status AS delivery_status
    FROM Complaints c
    INNER JOIN Users u ON c.resident_id = u.user_id
    LEFT JOIN Users p ON c.provider_id = p.user_id
    LEFT JOIN SubService s ON c.service_id = s.Id
    LEFT JOIN DeliveryAttendances da ON c.delivery_id = da.attendance_id
  ''';

  static void _insertNotification(
    Database txDb, {
    required int userId,
    required int senderUserId,
    int? requestId,
    required String type,
    required String title,
    required String message,
    required String nowIso,
  }) {
    txDb.execute(
      '''
      INSERT INTO Notifications (
        user_id, request_id, notification_type, title, message,
        is_read, created_at, service_date, sender_user_id
      ) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?);
      ''',
      [
        userId,
        requestId,
        type,
        title,
        message,
        nowIso,
        nowIso.length >= 10 ? nowIso.substring(0, 10) : nowIso,
        senderUserId,
      ],
    );
  }

  /// Dynamically loads ONLY the authenticated resident's active subscriptions
  /// that have a valid assigned service provider. Never returns hardcoded items.
  static LocalResponse getEligibleSubscribedServices(
    Database db, {
    required Map<String, String> headers,
  }) {
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null || _roleOf(user) != 'RESIDENT') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Only residents can view eligible subscribed services.',
      });
    }

    final rows = db.select(
      '''
      SELECT sr.request_id AS subscription_id,
             sr.sub_service_id AS service_id,
             sr.status AS subscription_status,
             sr.selected_days,
             s.name AS service_name,
             s.service_name AS parent_service_name,
             u_prov.user_id AS provider_user_id,
             u_prov.user_name AS provider_name,
             u_prov.contact_no AS provider_contact
      FROM ServiceRequests sr
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      INNER JOIN ServiceProviders sp ON sp.provider_id = (
        SELECT sp2.provider_id FROM ServiceProviders sp2
        WHERE sp2.provider_id = sr.provider_id
           OR (sp2.user_id = sr.provider_id AND sp2.subservice_id = sr.sub_service_id)
        ORDER BY CASE WHEN sp2.provider_id = sr.provider_id THEN 0 ELSE 1 END,
                 sp2.is_active DESC, sp2.provider_id DESC
        LIMIT 1
      )
      INNER JOIN Users u_prov ON sp.user_id = u_prov.user_id
      WHERE sr.resident_id = ?
        AND LOWER(sr.status) IN ('accepted', 'active')
        AND UPPER(u_prov.role) = 'PROVIDER'
      ORDER BY sr.request_id DESC;
      ''',
      [authUid],
    );

    final eligible = <Map<String, dynamic>>[];
    for (final raw in rows) {
      final parsed = JsonScheduleHelper.parseSelectedDaysSafe(
        raw['selected_days'],
      );
      final reqKind = (parsed['request_kind'] ?? 'Regular')
          .toString()
          .trim()
          .toLowerCase();
      if (reqKind == 'extra') continue;
      final lifecycle = parsed['subscription_lifecycle'];
      if (lifecycle is Map &&
          (lifecycle['state'] ?? '').toString().toLowerCase() == 'ended') {
        continue;
      }
      eligible.add({
        'subscription_id': raw['subscription_id'],
        'service_id': raw['service_id'],
        'service_name': raw['service_name'],
        'parent_service_name': raw['parent_service_name'],
        'provider_id': raw['provider_user_id'],
        'provider_name': raw['provider_name'],
        'provider_contact': raw['provider_contact'],
      });
    }

    return LocalResponse(200, {'success': true, 'services': eligible});
  }

  /// Lists real existing deliveries belonging to the authenticated Resident.
  static LocalResponse getResidentDeliveriesForComplaint(
    Database db, {
    required Map<String, String> headers,
    Map<String, String> query = const {},
  }) {
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null || _roleOf(user) != 'RESIDENT') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Only residents can access their deliveries for complaints.',
      });
    }
    final subId = int.tryParse((query['subscription_id'] ?? '').trim());
    final rows = subId != null && subId > 0
        ? db.select(
            '''
            SELECT attendance_id, request_id, service_name, delivery_date,
                   billable_quantity, price_unit, attendance_status
            FROM DeliveryAttendances
            WHERE resident_id = ? AND request_id = ?
            ORDER BY delivery_date DESC, attendance_id DESC
            LIMIT 50;
            ''',
            [authUid, subId],
          )
        : db.select(
            '''
            SELECT attendance_id, request_id, service_name, delivery_date,
                   billable_quantity, price_unit, attendance_status
            FROM DeliveryAttendances
            WHERE resident_id = ?
            ORDER BY delivery_date DESC, attendance_id DESC
            LIMIT 50;
            ''',
            [authUid],
          );
    return LocalResponse(200, {
      'success': true,
      'deliveries': rows.map((r) => Map<String, dynamic>.from(r)).toList(),
    });
  }

  /// Registers a new delivery complaint against a real active subscription of
  /// the authenticated Resident, automatically assigning its actual provider.
  static Future<LocalResponse> createComplaint(
    Database db, {
    required Map<String, String> headers,
    required Map<String, dynamic> body,
    File? imageFile,
    Uint8List? imageBytes,
    String? imageFilename,
  }) async {
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null || _roleOf(user) != 'RESIDENT') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Only residents can register delivery complaints.',
      });
    }

    final subscriptionId = int.tryParse(
      (body['subscription_id'] ?? body['request_id'] ?? '').toString().trim(),
    );
    if (subscriptionId == null || subscriptionId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message':
            'You have no active subscribed services available for complaints.',
      });
    }

    // Look up actual subscription + assigned provider from DB (never trust client provider_id).
    final subRows = db.select(
      '''
      SELECT sr.request_id AS subscription_id,
             sr.resident_id,
             sr.sub_service_id AS service_id,
             sr.status AS subscription_status,
             sr.selected_days,
             s.name AS service_name,
             s.service_name AS parent_service_name,
             u_prov.user_id AS provider_user_id,
             u_prov.user_name AS provider_name
      FROM ServiceRequests sr
      INNER JOIN SubService s ON sr.sub_service_id = s.Id
      LEFT JOIN ServiceProviders sp ON sp.provider_id = (
        SELECT sp2.provider_id FROM ServiceProviders sp2
        WHERE sp2.provider_id = sr.provider_id
           OR (sp2.user_id = sr.provider_id AND sp2.subservice_id = sr.sub_service_id)
        ORDER BY CASE WHEN sp2.provider_id = sr.provider_id THEN 0 ELSE 1 END,
                 sp2.is_active DESC, sp2.provider_id DESC
        LIMIT 1
      )
      LEFT JOIN Users u_prov ON sp.user_id = u_prov.user_id
      WHERE sr.request_id = ?
      LIMIT 1;
      ''',
      [subscriptionId],
    );

    if (subRows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Selected service subscription was not found.',
      });
    }
    final sub = subRows.first;
    if (sub['resident_id'] != authUid) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You can only submit complaints for your own subscriptions.',
      });
    }
    final subStatus = (sub['subscription_status'] ?? '')
        .toString()
        .toLowerCase();
    final parsedDays = JsonScheduleHelper.parseSelectedDaysSafe(
      sub['selected_days'],
    );
    final lifecycle = parsedDays['subscription_lifecycle'];
    final isEnded =
        lifecycle is Map &&
        (lifecycle['state'] ?? '').toString().toLowerCase() == 'ended';
    if ((subStatus != 'accepted' && subStatus != 'active') || isEnded) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Selected subscription is not active.',
      });
    }
    final providerUserId = sub['provider_user_id'] as int?;
    if (providerUserId == null || providerUserId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message':
            'No valid service provider is assigned to this subscription.',
      });
    }

    final serviceId = sub['service_id'] as int;
    final serviceName = (sub['service_name'] ?? 'Service').toString().trim();
    final requestedType = (body['complaint_type'] ?? '').toString().trim();
    final complaintType = requestedType.isNotEmpty
        ? requestedType
        : serviceName;

    final description = (body['description'] ?? '').toString().trim();
    if (description.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Complaint description cannot be empty.',
      });
    }

    final rawDeliveryId = body['delivery_id'];
    int? deliveryId;
    if (rawDeliveryId != null && rawDeliveryId.toString().trim().isNotEmpty) {
      deliveryId = int.tryParse(rawDeliveryId.toString().trim());
      if (deliveryId == null || deliveryId <= 0) {
        return const LocalResponse(400, {
          'success': false,
          'message': 'Invalid delivery record selected.',
        });
      }
      final delRows = db.select(
        'SELECT attendance_id, resident_id FROM DeliveryAttendances WHERE attendance_id = ? LIMIT 1;',
        [deliveryId],
      );
      if (delRows.isEmpty || delRows.first['resident_id'] != authUid) {
        return const LocalResponse(403, {
          'success': false,
          'message': 'Selected delivery does not belong to your account.',
        });
      }
    }

    // Resolve and validate photographic evidence (required).
    Uint8List? bytes = imageBytes;
    String? origName = imageFilename ?? body['image_filename']?.toString();
    if (bytes == null && imageFile != null) {
      try {
        if (!imageFile.existsSync()) {
          return const LocalResponse(400, {
            'success': false,
            'message': 'Selected image file could not be accessed.',
          });
        }
        bytes = await imageFile.readAsBytes();
        origName ??= imageFile.path;
      } catch (_) {
        return const LocalResponse(400, {
          'success': false,
          'message': 'Could not read the selected image file.',
        });
      }
    } else if (bytes == null &&
        body['photo_path'] != null &&
        body['photo_path'].toString().trim().isNotEmpty) {
      final f = File(body['photo_path'].toString().trim());
      if (!f.existsSync()) {
        return const LocalResponse(400, {
          'success': false,
          'message': 'Selected image file could not be found.',
        });
      }
      try {
        bytes = await f.readAsBytes();
        origName ??= f.path;
      } catch (_) {
        return const LocalResponse(400, {
          'success': false,
          'message': 'Could not read the selected image file.',
        });
      }
    }

    if (bytes == null || bytes.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Photographic evidence is required to submit a complaint.',
      });
    }

    final String savedPhotoPath;
    try {
      savedPhotoPath = await LocalMediaHelper.saveComplaintImage(
        residentId: authUid,
        bytes: bytes,
        originalFilename: origName,
      );
    } on FormatException catch (e) {
      return LocalResponse(400, {'success': false, 'message': e.message});
    } catch (_) {
      return const LocalResponse(500, {
        'success': false,
        'message': 'Failed to save photographic evidence locally.',
      });
    }

    final residentName = (user['user_name'] ?? 'Resident').toString().trim();
    final providerName = (sub['provider_name'] ?? 'Provider').toString().trim();
    final nowIso = AppClockHelper.getAppNowIso(db);

    final createdId = _runInTx(db, (txDb) {
      final tempCode = 'CMP-TMP-${DateTime.now().microsecondsSinceEpoch}';
      final ins = txDb.select(
        '''
        INSERT INTO Complaints (
          complaint_code, resident_id, subscription_id, service_id, provider_id,
          delivery_id, complaint_type, description, photo_path, status,
          created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'Submitted', ?, ?)
        RETURNING complaint_id;
        ''',
        [
          tempCode,
          authUid,
          subscriptionId,
          serviceId,
          providerUserId,
          deliveryId,
          complaintType,
          description,
          savedPhotoPath,
          nowIso,
          nowIso,
        ],
      );
      final cid = ins.first['complaint_id'] as int;
      final code = 'CMP-${cid.toString().padLeft(4, '0')}';
      txDb.execute(
        'UPDATE Complaints SET complaint_code = ? WHERE complaint_id = ?;',
        [code, cid],
      );
      txDb.execute(
        '''
        INSERT INTO ComplaintStatusHistory (
          complaint_id, previous_status, new_status, remarks, updated_by, created_at
        ) VALUES (?, NULL, 'Submitted', 'Complaint submitted by resident and assigned to provider.', ?, ?);
        ''',
        [cid, authUid, nowIso],
      );
      // Real notification to assigned Provider
      _insertNotification(
        txDb,
        userId: providerUserId,
        senderUserId: authUid,
        requestId: subscriptionId,
        type: 'ServiceUnable',
        title: 'New Delivery Complaint',
        message:
            '$residentName submitted a complaint ($code) for $serviceName: $description',
        nowIso: nowIso,
      );
      // Real confirmation notification to Resident
      _insertNotification(
        txDb,
        userId: authUid,
        senderUserId: authUid,
        requestId: subscriptionId,
        type: 'RequestPending',
        title: 'Complaint Submitted',
        message:
            'Your complaint ($code) for $serviceName has been submitted to $providerName.',
        nowIso: nowIso,
      );
      return cid;
    });

    final rows = db.select('$_selectBase WHERE c.complaint_id = ? LIMIT 1;', [
      createdId,
    ]);
    return LocalResponse(201, {
      'success': true,
      'message': 'Complaint submitted to $providerName.',
      'complaint': _formatComplaintRow(Map<String, dynamic>.from(rows.first)),
    });
  }

  /// Resident-only: lists complaints submitted by the authenticated Resident.
  static LocalResponse getMyComplaints(
    Database db, {
    required Map<String, String> headers,
  }) {
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null || _roleOf(user) != 'RESIDENT') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Only residents can view their own complaints.',
      });
    }

    final rows = db.select(
      '$_selectBase WHERE c.resident_id = ? ORDER BY c.created_at DESC, c.complaint_id DESC;',
      [authUid],
    );
    return LocalResponse(200, {
      'success': true,
      'complaints': rows
          .map((r) => _formatComplaintRow(Map<String, dynamic>.from(r)))
          .toList(),
    });
  }

  /// Provider-only: lists ONLY complaints assigned to the authenticated Provider.
  static LocalResponse getProviderComplaints(
    Database db, {
    required Map<String, String> headers,
    Map<String, String> query = const {},
  }) {
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null || _roleOf(user) != 'PROVIDER') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Only service providers can access assigned complaints.',
      });
    }

    final statusFilter = (query['status'] ?? '').trim();
    final rows = statusFilter.isNotEmpty && statusFilter.toLowerCase() != 'all'
        ? db.select(
            '$_selectBase WHERE c.provider_id = ? AND c.status = ? ORDER BY c.created_at DESC, c.complaint_id DESC;',
            [authUid, statusFilter],
          )
        : db.select(
            '$_selectBase WHERE c.provider_id = ? ORDER BY c.created_at DESC, c.complaint_id DESC;',
            [authUid],
          );
    return LocalResponse(200, {
      'success': true,
      'complaints': rows
          .map((r) => _formatComplaintRow(Map<String, dynamic>.from(r)))
          .toList(),
    });
  }

  /// Returns full complaint details and chronological status update history.
  /// Accessible strictly by the owning Resident or assigned Provider (no Admin access).
  static LocalResponse getComplaintDetails(
    Database db, {
    required int complaintId,
    required Map<String, String> headers,
  }) {
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'User account not found.',
      });
    }
    final role = _roleOf(user);

    final rows = db.select('$_selectBase WHERE c.complaint_id = ? LIMIT 1;', [
      complaintId,
    ]);
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Complaint not found.',
      });
    }
    final complaint = Map<String, dynamic>.from(rows.first);
    final isOwnerResident =
        role == 'RESIDENT' && complaint['resident_id'] == authUid;
    final isAssignedProvider =
        role == 'PROVIDER' && complaint['provider_id'] == authUid;
    if (!isOwnerResident && !isAssignedProvider) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You cannot view this complaint.',
      });
    }

    final historyRows = db.select(
      '''
      SELECT h.history_id, h.complaint_id, h.previous_status, h.new_status,
             h.remarks, h.updated_by, h.created_at,
             u.user_name AS updated_by_name, u.role AS updated_by_role
      FROM ComplaintStatusHistory h
      LEFT JOIN Users u ON h.updated_by = u.user_id
      WHERE h.complaint_id = ?
      ORDER BY h.history_id ASC;
      ''',
      [complaintId],
    );

    return LocalResponse(200, {
      'success': true,
      'complaint': _formatComplaintRow(complaint),
      'history': historyRows.map((r) => Map<String, dynamic>.from(r)).toList(),
    });
  }

  /// Provider-only workflow: Accept / Reject (reason required) / In Progress / Resolved.
  static LocalResponse providerRespondToComplaint(
    Database db, {
    required int complaintId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null || _roleOf(user) != 'PROVIDER') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: Only the assigned provider can respond to this complaint.',
      });
    }

    final rows = db.select(
      '''
      SELECT c.complaint_id, c.complaint_code, c.resident_id, c.provider_id,
             c.subscription_id, c.status, c.complaint_type,
             s.name AS service_name
      FROM Complaints c
      LEFT JOIN SubService s ON c.service_id = s.Id
      WHERE c.complaint_id = ?
      LIMIT 1;
      ''',
      [complaintId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Complaint not found.',
      });
    }
    final c = rows.first;
    if (c['provider_id'] != authUid) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: This complaint is not assigned to your provider account.',
      });
    }

    final rawAction = (body['action'] ?? body['status'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final currentStatus = (c['status'] ?? '').toString().trim();
    final remarks = (body['remarks'] ?? '').toString().trim();
    final rejectionReason =
        (body['rejection_reason'] ?? body['reason'] ?? remarks)
            .toString()
            .trim();

    String newStatus;
    String notifType;
    String notifTitle;
    String notifMsg;
    final code = (c['complaint_code'] ?? 'CMP-$complaintId').toString();
    final svcName = (c['service_name'] ?? c['complaint_type'] ?? 'service')
        .toString();
    final providerName = (user['user_name'] ?? 'Provider').toString().trim();

    if (rawAction == 'accept' || rawAction == 'accepted') {
      if (currentStatus != 'Submitted') {
        return LocalResponse(409, {
          'success': false,
          'message':
              'Only Submitted complaints can be accepted (current status: $currentStatus).',
        });
      }
      newStatus = 'Accepted';
      notifType = 'RequestAccepted';
      notifTitle = 'Complaint Accepted';
      notifMsg = '$providerName accepted your complaint ($code) for $svcName.';
    } else if (rawAction == 'reject' || rawAction == 'rejected') {
      if (currentStatus != 'Submitted') {
        return LocalResponse(409, {
          'success': false,
          'message':
              'Only Submitted complaints can be rejected (current status: $currentStatus).',
        });
      }
      if (rejectionReason.isEmpty) {
        return const LocalResponse(400, {
          'success': false,
          'message': 'A rejection reason is required to reject a complaint.',
        });
      }
      newStatus = 'Rejected';
      notifType = 'RequestRejected';
      notifTitle = 'Complaint Rejected';
      notifMsg =
          '$providerName rejected your complaint ($code) for $svcName. Reason: $rejectionReason';
    } else if (rawAction == 'in_progress' || rawAction == 'in progress') {
      if (currentStatus != 'Accepted') {
        return LocalResponse(409, {
          'success': false,
          'message':
              'Complaint must be Accepted before marking In Progress (current status: $currentStatus).',
        });
      }
      newStatus = 'In Progress';
      notifType = 'ServiceStarted';
      notifTitle = 'Complaint In Progress';
      notifMsg =
          '$providerName is now working on your complaint ($code) for $svcName.';
    } else if (rawAction == 'resolve' || rawAction == 'resolved') {
      if (currentStatus != 'In Progress' && currentStatus != 'Accepted') {
        return LocalResponse(409, {
          'success': false,
          'message':
              'Complaint must be Accepted or In Progress before resolving (current status: $currentStatus).',
        });
      }
      newStatus = 'Resolved';
      notifType = 'ServiceCompleted';
      notifTitle = 'Complaint Resolved';
      notifMsg = remarks.isNotEmpty
          ? '$providerName resolved your complaint ($code) for $svcName. Remarks: $remarks'
          : '$providerName marked your complaint ($code) for $svcName as resolved.';
    } else {
      return const LocalResponse(400, {
        'success': false,
        'message':
            'Invalid action. Use accept, reject, in_progress, or resolved.',
      });
    }

    final nowIso = AppClockHelper.getAppNowIso(db);
    final historyRemark = newStatus == 'Rejected'
        ? rejectionReason
        : (remarks.isNotEmpty ? remarks : 'Status updated to $newStatus.');

    _runInTx(db, (txDb) {
      if (newStatus == 'Rejected') {
        txDb.execute(
          '''
          UPDATE Complaints
          SET status = 'Rejected',
              rejection_reason = ?,
              provider_responded_at = COALESCE(provider_responded_at, ?),
              updated_at = ?
          WHERE complaint_id = ?;
          ''',
          [rejectionReason, nowIso, nowIso, complaintId],
        );
      } else {
        txDb.execute(
          '''
          UPDATE Complaints
          SET status = ?,
              provider_remarks = CASE WHEN ? != '' THEN ? ELSE provider_remarks END,
              provider_responded_at = COALESCE(provider_responded_at, ?),
              updated_at = ?
          WHERE complaint_id = ?;
          ''',
          [newStatus, remarks, remarks, nowIso, nowIso, complaintId],
        );
      }

      txDb.execute(
        '''
        INSERT INTO ComplaintStatusHistory (
          complaint_id, previous_status, new_status, remarks, updated_by, created_at
        ) VALUES (?, ?, ?, ?, ?, ?);
        ''',
        [complaintId, currentStatus, newStatus, historyRemark, authUid, nowIso],
      );

      _insertNotification(
        txDb,
        userId: c['resident_id'] as int,
        senderUserId: authUid,
        requestId: c['subscription_id'] as int?,
        type: notifType,
        title: notifTitle,
        message: notifMsg,
        nowIso: nowIso,
      );
    });

    return getComplaintDetails(db, complaintId: complaintId, headers: headers);
  }
}
