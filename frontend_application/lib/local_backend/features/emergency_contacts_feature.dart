import 'package:sqlite3/sqlite3.dart';

import '../api_router.dart';
import '../helpers/app_helpers.dart';
import '../helpers/date_and_sharing_helpers.dart';
import '../helpers/schedule_helpers.dart';

/// Backend handler for the two-role Emergency Contact feature.
///
/// Strictly limited to:
/// - **Resident**: add / view / edit / remove their own single primary contact.
/// - **Assigned Service Provider**: read-only access to the emergency contact of
///   a Resident who has an actual assigned delivery/subscription with that Provider.
///
/// Admin has NO involvement or access.
class EmergencyContactsHandler {
  static int? _parseAuthUserId(Map<String, String> headers) {
    final raw = (headers['x-user-id'] ?? headers['user-id'] ?? '').trim();
    final id = int.tryParse(raw);
    return (id != null && id > 0) ? id : null;
  }

  static Map<String, dynamic>? _loadUser(Database db, int userId) {
    final rows = db.select(
      'SELECT user_id, user_name, role FROM Users WHERE user_id = ? LIMIT 1;',
      [userId],
    );
    if (rows.isEmpty) return null;
    return Map<String, dynamic>.from(rows.first);
  }

  static String _roleOf(Map<String, dynamic> user) =>
      (user['role'] ?? '').toString().trim().toUpperCase();

  static Map<String, dynamic> _formatRow(Map<String, dynamic> row) {
    return {
      'contact_id': row['contact_id'],
      'resident_id': row['resident_id'],
      'contact_name': row['contact_name'],
      'phone_number': row['phone_number'],
      'relationship': row['relationship'],
      'created_at': row['created_at'],
      'updated_at': row['updated_at'],
    };
  }

  static bool _isValidPhone(String phone) {
    final digitsOnly = phone.replaceAll(RegExp(r'[^0-9]'), '');
    return digitsOnly.length >= 7 && digitsOnly.length <= 15;
  }

  /// Resident-only: returns the authenticated Resident's own emergency contact.
  static LocalResponse getMyEmergencyContact(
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
        'message': 'Only residents can manage their emergency contact.',
      });
    }

    final rows = db.select(
      '''
      SELECT contact_id, resident_id, contact_name, phone_number,
             relationship, created_at, updated_at
      FROM EmergencyContacts
      WHERE resident_id = ?
      LIMIT 1;
      ''',
      [authUid],
    );
    return LocalResponse(200, {
      'success': true,
      'contact': rows.isNotEmpty
          ? _formatRow(Map<String, dynamic>.from(rows.first))
          : null,
    });
  }

  /// Resident-only: creates or updates the authenticated Resident's single
  /// primary emergency contact.
  static LocalResponse upsertMyEmergencyContact(
    Database db, {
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
    if (user == null || _roleOf(user) != 'RESIDENT') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Only residents can manage their emergency contact.',
      });
    }

    final contactName = (body['contact_name'] ?? '').toString().trim();
    final phoneNumber = (body['phone_number'] ?? '').toString().trim();
    final relationship = (body['relationship'] ?? '').toString().trim();

    if (contactName.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Contact person name is required.',
      });
    }
    if (phoneNumber.isEmpty || !_isValidPhone(phoneNumber)) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Please enter a valid phone number.',
      });
    }

    final nowIso = AppClockHelper.getAppNowIso(db);
    final existing = db.select(
      'SELECT contact_id FROM EmergencyContacts WHERE resident_id = ? LIMIT 1;',
      [authUid],
    );
    if (existing.isEmpty) {
      db.execute(
        '''
        INSERT INTO EmergencyContacts (
          resident_id, contact_name, phone_number, relationship, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?);
        ''',
        [
          authUid,
          contactName,
          phoneNumber,
          relationship.isNotEmpty ? relationship : null,
          nowIso,
          nowIso,
        ],
      );
    } else {
      db.execute(
        '''
        UPDATE EmergencyContacts
        SET contact_name = ?, phone_number = ?, relationship = ?, updated_at = ?
        WHERE resident_id = ?;
        ''',
        [
          contactName,
          phoneNumber,
          relationship.isNotEmpty ? relationship : null,
          nowIso,
          authUid,
        ],
      );
    }

    final saved = db.select(
      '''
      SELECT contact_id, resident_id, contact_name, phone_number,
             relationship, created_at, updated_at
      FROM EmergencyContacts
      WHERE resident_id = ?
      LIMIT 1;
      ''',
      [authUid],
    );
    return LocalResponse(existing.isEmpty ? 201 : 200, {
      'success': true,
      'message': existing.isEmpty
          ? 'Emergency contact saved.'
          : 'Emergency contact updated.',
      'contact': _formatRow(Map<String, dynamic>.from(saved.first)),
    });
  }

  /// Resident-only: removes the authenticated Resident's own emergency contact.
  static LocalResponse deleteMyEmergencyContact(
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
        'message': 'Only residents can remove their emergency contact.',
      });
    }

    db.execute('DELETE FROM EmergencyContacts WHERE resident_id = ?;', [
      authUid,
    ]);
    return const LocalResponse(200, {
      'success': true,
      'message': 'Emergency contact removed.',
    });
  }

  /// Assigned Provider ONLY: fetches a Resident's emergency contact strictly
  /// when the authenticated Provider has an actual assigned subscription or
  /// alternate delivery with that Resident. Never exposes unrelated residents
  /// or grants Admin access.
  static LocalResponse getForAssignedProvider(
    Database db, {
    required int residentId,
    required Map<String, String> headers,
    String? serviceDate,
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
        'message': 'Unauthorized: Only an assigned service provider can view a resident\'s emergency contact.',
      });
    }
    if (residentId <= 0) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Valid resident ID is required.',
      });
    }

    // 1. Direct active subscription / request assignment
    final directRows = db.select(
      '''
      SELECT sr.request_id
      FROM ServiceRequests sr
      INNER JOIN ServiceProviders sp ON (
        sp.provider_id = sr.provider_id
        OR (sp.user_id = sr.provider_id AND sp.subservice_id = sr.sub_service_id)
      )
      WHERE sr.resident_id = ?
        AND sp.user_id = ?
        AND LOWER(sr.status) IN ('accepted', 'active')
      LIMIT 1;
      ''',
      [residentId, authUid],
    );

    var isAuthorized = directRows.isNotEmpty;

    // 2. Also allow when the provider is the accepted alternative/co-service
    // provider for a delivery of that resident (or split/shared delivery).
    if (!isAuthorized) {
      final candidateRows = db.select('''
        SELECT sr.request_id, sr.resident_id, sr.selected_days
        FROM ServiceRequests sr
        WHERE LOWER(sr.status) IN ('accepted', 'active');
        ''');
      final cleanDate = (serviceDate != null && serviceDate.length >= 10)
          ? serviceDate.substring(0, 10)
          : null;
      for (final r in candidateRows) {
        final parsed = JsonScheduleHelper.parseSelectedDaysSafe(
          r['selected_days'],
        );
        if (cleanDate != null) {
          final alt =
              AlternateAssignmentHelper.resolveAlternateAssignmentForDate(
                parsed,
                cleanDate,
                r['resident_id'] as int?,
              );
          if (alt.alternateProviderUserId == authUid &&
              r['resident_id'] == residentId) {
            isAuthorized = true;
            break;
          }
          if (alt.alternateRecipientUserId == residentId &&
              alt.alternateProviderUserId == authUid) {
            isAuthorized = true;
            break;
          }
        }
        final shared = parsed['shared_arrangements'];
        if (shared is Map && r['resident_id'] == residentId) {
          for (final entry in shared.values) {
            if (entry is Map &&
                (entry['status'] ?? '').toString().toLowerCase() ==
                    'accepted' &&
                (entry['recipient_role'] ?? '').toString().toUpperCase() ==
                    'PROVIDER' &&
                entry['recipient_user_id'] == authUid) {
              isAuthorized = true;
              break;
            }
          }
        }
        if (isAuthorized) break;
      }
    }

    if (!isAuthorized) {
      return const LocalResponse(403, {
        'success': false,
        'message':
            'Unauthorized: This resident is not assigned to your deliveries.',
      });
    }

    final contactRows = db.select(
      '''
      SELECT contact_id, resident_id, contact_name, phone_number,
             relationship, created_at, updated_at
      FROM EmergencyContacts
      WHERE resident_id = ?
      LIMIT 1;
      ''',
      [residentId],
    );
    return LocalResponse(200, {
      'success': true,
      'contact': contactRows.isNotEmpty
          ? _formatRow(Map<String, dynamic>.from(contactRows.first))
          : null,
    });
  }
}
