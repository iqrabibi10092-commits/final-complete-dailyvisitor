import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../../services/ad_feature_config.dart';
import '../api_router.dart';
import '../helpers/app_helpers.dart';

/// Persistent SQLite Announcement handler supporting Admin, Resident, and
/// Provider creation with strict server-side audience targeting and ownership
/// authorization. Reuses the existing `Announcements` table and the existing
/// [isAdsFeatureEnabled] (`enableAdvertisementFeature`) flag — zero duplicate
/// tables, systems, or flags.
class AnnouncementsHandler {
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

  static Map<String, dynamic> _formatRow(Map<String, dynamic> r) {
    List<int> targetIds = const [];
    final rawIds = (r['target_user_ids_json'] ?? '').toString().trim();
    if (rawIds.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawIds);
        if (decoded is List) {
          targetIds = decoded
              .map((e) => int.tryParse(e.toString()))
              .whereType<int>()
              .toList();
        }
      } catch (_) {}
    }
    final creatorRole = (r['creator_role'] ?? 'ADMIN').toString().toUpperCase();
    final audienceType = r['audience_type']?.toString() ?? 'everyone';
    final gType = r['group_type']?.toString();
    final gVal = r['group_value']?.toString();
    String audienceLabel;
    if (audienceType == 'everyone') {
      audienceLabel = 'Everyone (${r['target_role'] ?? 'ALL'})';
    } else if (audienceType == 'specific_people') {
      audienceLabel = creatorRole == 'PROVIDER'
          ? 'My Service Subscribers'
          : 'Specific People (${targetIds.length})';
    } else {
      audienceLabel = gVal != null && gVal.isNotEmpty
          ? '${gType ?? 'Area'}: $gVal'
          : 'Specific Group';
    }

    return {
      'announcement_id': r['announcement_id'],
      'created_by_user_id': r['created_by_user_id'],
      'creator_name': r['creator_name']?.toString() ?? 'Admin',
      'creator_role': creatorRole,
      'title': r['title']?.toString() ?? '',
      'description': r['description']?.toString() ?? '',
      'audience_type': audienceType,
      'target_role': r['target_role']?.toString() ?? 'ALL',
      'target_user_ids': targetIds,
      'group_type': gType,
      'group_value': gVal,
      'audience_label': audienceLabel,
      'created_at': r['created_at']?.toString() ?? '',
    };
  }

  static LocalResponse? _requireFlagEnabled() {
    if (!isAdsFeatureEnabled) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Announcement features are currently disabled.',
      });
    }
    return null;
  }

  static Map<String, String>? _loadLatestAddress(Database db, int userId) {
    final rows = db.select(
      '''
      SELECT title, area, city, province
      FROM Addresses
      WHERE user_id = ?
      ORDER BY address_id DESC
      LIMIT 1;
      ''',
      [userId],
    );
    if (rows.isEmpty) return null;
    return {
      'title': (rows.first['title'] ?? '').toString().trim(),
      'area': (rows.first['area'] ?? '').toString().trim(),
      'city': (rows.first['city'] ?? '').toString().trim(),
      'province': (rows.first['province'] ?? '').toString().trim(),
    };
  }

  static List<Map<String, dynamic>> _loadProviderOfferings(
    Database db,
    int providerUserId,
  ) {
    final rows = db.select(
      '''
      SELECT sp.provider_id AS offering_id, sp.subservice_id,
             s.name AS product_name, s.service_name AS category_name
      FROM ServiceProviders sp
      INNER JOIN SubService s ON sp.subservice_id = s.Id
      WHERE sp.user_id = ? AND sp.is_active = 1
      ORDER BY s.service_name ASC, s.name ASC;
      ''',
      [providerUserId],
    );
    return rows.map((r) => Map<String, dynamic>.from(r)).toList();
  }

  /// GET `/api/announcements/admin/targets` — Admin only (gated by flag).
  static LocalResponse getTargets(
    Database db, {
    required Map<String, String> headers,
  }) {
    final flagDenied = _requireFlagEnabled();
    if (flagDenied != null) return flagDenied;
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null || _roleOf(user) != 'ADMIN') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Admin access required.',
      });
    }

    final residents = db.select(
      '''
      SELECT u.user_id, u.user_name, u.user_email,
             a.title AS address_title, a.area, a.city
      FROM Users u
      LEFT JOIN Addresses a ON a.address_id = (
        SELECT MAX(a2.address_id) FROM Addresses a2 WHERE a2.user_id = u.user_id
      )
      WHERE UPPER(u.role) = 'RESIDENT'
      ORDER BY u.user_name ASC;
      ''',
    );
    final providers = db.select(
      '''
      SELECT u.user_id, u.user_name, u.user_email, u.service_name
      FROM Users u
      WHERE UPPER(u.role) = 'PROVIDER'
      ORDER BY u.user_name ASC;
      ''',
    );
    final services = db.select(
      '''
      SELECT DISTINCT service_name AS category_name
      FROM SubService
      WHERE service_name IS NOT NULL AND LENGTH(TRIM(service_name)) > 0
      ORDER BY service_name ASC;
      ''',
    );
    final areas = db.select(
      '''
      SELECT DISTINCT TRIM(area) AS label
      FROM Addresses
      WHERE area IS NOT NULL AND LENGTH(TRIM(area)) > 0
      ORDER BY label ASC;
      ''',
    );

    return LocalResponse(200, {
      'success': true,
      'residents': residents.map((r) => Map<String, dynamic>.from(r)).toList(),
      'providers': providers.map((r) => Map<String, dynamic>.from(r)).toList(),
      'services': services
          .map((r) => (r['category_name'] ?? '').toString())
          .where((s) => s.isNotEmpty)
          .toList(),
      'blocks': areas
          .map((r) => (r['label'] ?? '').toString())
          .where((s) => s.isNotEmpty)
          .toList(),
    });
  }

  /// GET `/api/announcements/composer-options` — returns role-scoped areas and
  /// services for the authenticated Resident or Provider.
  static LocalResponse getComposerOptions(
    Database db, {
    required Map<String, String> headers,
  }) {
    final flagDenied = _requireFlagEnabled();
    if (flagDenied != null) return flagDenied;
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'User not found.',
      });
    }
    final role = _roleOf(user);
    final addr = _loadLatestAddress(db, authUid);
    final myArea = addr?['area'] ?? '';
    final myCity = addr?['city'] ?? '';
    final myTitle = addr?['title'] ?? '';

    final areas = <String>[];
    if (myCity.isNotEmpty) {
      final aRows = db.select(
        '''
        SELECT DISTINCT TRIM(area) AS label
        FROM Addresses
        WHERE LOWER(TRIM(city)) = LOWER(TRIM(?))
          AND area IS NOT NULL AND LENGTH(TRIM(area)) > 0
        ORDER BY label ASC;
        ''',
        [myCity],
      );
      for (final r in aRows) {
        final v = (r['label'] ?? '').toString();
        if (v.isNotEmpty) areas.add(v);
      }
    } else if (myArea.isNotEmpty) {
      areas.add(myArea);
    }

    return LocalResponse(200, {
      'success': true,
      'role': role,
      'my_area': myArea,
      'my_city': myCity,
      'my_title': myTitle,
      'allowed_areas': areas,
      'services': role == 'PROVIDER' ? _loadProviderOfferings(db, authUid) : [],
    });
  }

  /// GET `/api/announcements/admin` — Admin only (gated by flag).
  static LocalResponse getAdminAnnouncements(
    Database db, {
    required Map<String, String> headers,
  }) {
    final flagDenied = _requireFlagEnabled();
    if (flagDenied != null) return flagDenied;
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null || _roleOf(user) != 'ADMIN') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Admin access required.',
      });
    }

    final rows = db.select(
      '''
      SELECT a.*, u.user_name AS creator_name, u.role AS creator_role
      FROM Announcements a
      INNER JOIN Users u ON a.created_by_user_id = u.user_id
      ORDER BY a.created_at DESC, a.announcement_id DESC;
      ''',
    );
    return LocalResponse(200, {
      'success': true,
      'announcements':
          rows.map((r) => _formatRow(Map<String, dynamic>.from(r))).toList(),
    });
  }

  /// POST `/api/announcements` — Admin, Resident, or Provider creation with
  /// strict backend role-based audience validation.
  static LocalResponse createAnnouncement(
    Database db, {
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final flagDenied = _requireFlagEnabled();
    if (flagDenied != null) return flagDenied;
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'User not found.',
      });
    }
    final role = _roleOf(user);

    final title = (body['title'] ?? '').toString().trim();
    final description = (body['description'] ?? '').toString().trim();
    if (title.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Announcement title is required.',
      });
    }
    if (description.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Announcement description is required.',
      });
    }

    final rawAudience = (body['audience_type'] ?? 'everyone')
        .toString()
        .trim()
        .toLowerCase();
    String dbAudienceType;
    String dbTargetRole = 'RESIDENT';
    String? dbTargetUserIdsJson;
    String? dbGroupType;
    String? dbGroupValue;

    if (role == 'ADMIN') {
      dbTargetRole = (body['target_role'] ?? 'RESIDENT')
          .toString()
          .trim()
          .toUpperCase();
      if (!const {'everyone', 'specific_people', 'specific_group'}
          .contains(rawAudience)) {
        return const LocalResponse(400, {
          'success': false,
          'message': 'Invalid audience_type.',
        });
      }
      if (!const {'RESIDENT', 'PROVIDER', 'ALL'}.contains(dbTargetRole)) {
        return const LocalResponse(400, {
          'success': false,
          'message': 'Invalid target_role.',
        });
      }
      dbAudienceType = rawAudience;
      if (rawAudience == 'specific_people') {
        final raw = body['target_user_ids'];
        final ids = raw is List
            ? raw
                .map((e) => int.tryParse(e.toString()))
                .whereType<int>()
                .where((id) => id > 0)
                .toSet()
                .toList()
            : <int>[];
        if (ids.isEmpty) {
          return const LocalResponse(400, {
            'success': false,
            'message': 'Select at least one person for Specific People audience.',
          });
        }
        dbTargetUserIdsJson = jsonEncode(ids);
      } else if (rawAudience == 'specific_group') {
        final gType = (body['group_type'] ?? '').toString().trim().toLowerCase();
        final gVal = (body['group_value'] ?? '').toString().trim();
        if (!const {'block', 'floor', 'service'}.contains(gType)) {
          return const LocalResponse(400, {
            'success': false,
            'message': 'Select group_type: block, floor, or service.',
          });
        }
        if (gVal.isEmpty) {
          return const LocalResponse(400, {
            'success': false,
            'message': 'Enter or select a target group value.',
          });
        }
        dbGroupType = gType;
        dbGroupValue = gVal;
      }
    } else if (role == 'RESIDENT') {
      // Residents may ONLY target: 'my_area' or 'specific_area' within their OWN community.
      if (rawAudience == 'everyone' || rawAudience == 'specific_people') {
        return const LocalResponse(403, {
          'success': false,
          'message':
              'Residents cannot publish to everyone or arbitrary individuals.',
        });
      }
      final addr = _loadLatestAddress(db, authUid);
      if (addr == null ||
          (addr['area']!.isEmpty && addr['title']!.isEmpty)) {
        return const LocalResponse(400, {
          'success': false,
          'message': 'Please save your community/area address first.',
        });
      }
      final myArea = addr['area']!;
      final myCity = addr['city']!;

      dbAudienceType = 'specific_group';
      dbTargetRole = 'RESIDENT';

      if (rawAudience == 'my_area') {
        dbGroupType = 'block';
        dbGroupValue = myArea.isNotEmpty ? myArea : addr['title']!;
      } else if (rawAudience == 'specific_area' || rawAudience == 'specific_group') {
        final gType =
            (body['group_type'] ?? 'block').toString().trim().toLowerCase();
        if (gType == 'service') {
          return const LocalResponse(403, {
            'success': false,
            'message': 'Residents cannot target service subscriber groups.',
          });
        }
        final gVal = (body['group_value'] ?? '').toString().trim();
        if (gVal.isEmpty) {
          return const LocalResponse(400, {
            'success': false,
            'message': 'Please select a block or floor within your community.',
          });
        }
        // Reject targeting a block/area that belongs to another city/community.
        if (myCity.isNotEmpty && gType == 'block') {
          final matchRows = db.select(
            '''
            SELECT 1 FROM Addresses
            WHERE LOWER(TRIM(city)) = LOWER(TRIM(?))
              AND (LOWER(TRIM(area)) LIKE LOWER(?) OR LOWER(TRIM(title)) LIKE LOWER(?))
            LIMIT 1;
            ''',
            [myCity, '%$gVal%', '%$gVal%'],
          );
          if (matchRows.isEmpty) {
            return LocalResponse(403, {
              'success': false,
              'message':
                  'You can only target areas within your own community ($myCity).',
            });
          }
        }
        dbGroupType = gType == 'floor' ? 'floor' : 'block';
        dbGroupValue = gVal;
      } else {
        return const LocalResponse(400, {
          'success': false,
          'message': 'Invalid audience selection for Resident.',
        });
      }
    } else if (role == 'PROVIDER') {
      final addr = _loadLatestAddress(db, authUid);
      final myArea = addr?['area'] ?? '';
      final myCity = addr?['city'] ?? '';
      dbTargetRole = 'RESIDENT';

      if (rawAudience == 'everyone') {
        return const LocalResponse(403, {
          'success': false,
          'message':
              'Providers cannot publish to the entire community. Use My Service Area, Specific Area, or My Service Subscribers.',
        });
      }

      if (rawAudience == 'my_service_area') {
        if (myArea.isEmpty) {
          return const LocalResponse(400, {
            'success': false,
            'message': 'Please save your service area address first.',
          });
        }
        dbAudienceType = 'specific_group';
        dbGroupType = 'block';
        dbGroupValue = myArea;
      } else if (rawAudience == 'specific_area' || rawAudience == 'specific_group') {
        final gType =
            (body['group_type'] ?? 'block').toString().trim().toLowerCase();
        final gVal = (body['group_value'] ?? '').toString().trim();
        if (gVal.isEmpty) {
          return const LocalResponse(400, {
            'success': false,
            'message': 'Please specify an authorized target area.',
          });
        }
        if (gType == 'service') {
          // Verify provider owns this service!
          final owned = _loadProviderOfferings(db, authUid);
          final ownsService = owned.any((o) {
            final cat = (o['category_name'] ?? '').toString().toLowerCase();
            final nm = (o['product_name'] ?? '').toString().toLowerCase();
            return cat == gVal.toLowerCase() || nm == gVal.toLowerCase();
          });
          if (!ownsService) {
            return const LocalResponse(403, {
              'success': false,
              'message':
                  'Unauthorized: You can only target subscribers of your own services.',
            });
          }
          // Resolve ONLY THIS provider's active subscribers on the server!
          final subRows = db.select(
            '''
            SELECT DISTINCT sr.resident_id
            FROM ServiceRequests sr
            INNER JOIN SubService s ON sr.sub_service_id = s.Id
            LEFT JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
            WHERE (sp.user_id = ? OR sr.provider_id = ?)
              AND LOWER(sr.status) IN ('accepted', 'active')
              AND (LOWER(TRIM(s.service_name)) = LOWER(TRIM(?)) OR LOWER(TRIM(s.name)) = LOWER(TRIM(?)));
            ''',
            [authUid, authUid, gVal, gVal],
          );
          final ids = subRows
              .map((r) => (r['resident_id'] as num).toInt())
              .toSet()
              .toList();
          dbAudienceType = 'specific_people';
          dbTargetUserIdsJson = jsonEncode(ids);
        } else {
          if (myCity.isNotEmpty) {
            final matchRows = db.select(
              '''
              SELECT 1 FROM Addresses
              WHERE LOWER(TRIM(city)) = LOWER(TRIM(?))
                AND (LOWER(TRIM(area)) LIKE LOWER(?) OR LOWER(TRIM(title)) LIKE LOWER(?))
              LIMIT 1;
              ''',
              [myCity, '%$gVal%', '%$gVal%'],
            );
            if (matchRows.isEmpty) {
              return LocalResponse(403, {
                'success': false,
                'message':
                    'Unauthorized: You can only target areas within your registered service city ($myCity).',
              });
            }
          }
          dbAudienceType = 'specific_group';
          dbGroupType = gType == 'floor' ? 'floor' : 'block';
          dbGroupValue = gVal;
        }
      } else if (rawAudience == 'my_subscribers' ||
          rawAudience == 'specific_people') {
        final reqOfferingId =
            int.tryParse((body['provider_offering_id'] ?? '').toString());
        if (reqOfferingId != null && reqOfferingId > 0) {
          final offCheck = db.select(
            'SELECT provider_id FROM ServiceProviders WHERE provider_id = ? AND user_id = ? LIMIT 1;',
            [reqOfferingId, authUid],
          );
          if (offCheck.isEmpty) {
            return const LocalResponse(403, {
              'success': false,
              'message':
                  'Unauthorized: You cannot target another provider\'s service subscribers.',
            });
          }
        }
        final subRows = db.select(
          '''
          SELECT DISTINCT sr.resident_id
          FROM ServiceRequests sr
          LEFT JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
          WHERE (sp.user_id = ? OR sr.provider_id = ?)
            AND LOWER(sr.status) IN ('accepted', 'active')
            ${reqOfferingId != null && reqOfferingId > 0 ? 'AND (sr.provider_id = ? OR sp.provider_id = ?)' : ''};
          ''',
          [
            authUid,
            authUid,
            if (reqOfferingId != null && reqOfferingId > 0) ...[
              reqOfferingId,
              reqOfferingId,
            ],
          ],
        );
        final ids = subRows
            .map((r) => (r['resident_id'] as num).toInt())
            .toSet()
            .toList();
        dbAudienceType = 'specific_people';
        dbTargetUserIdsJson = jsonEncode(ids);
      } else {
        return const LocalResponse(400, {
          'success': false,
          'message': 'Invalid audience selection for Provider.',
        });
      }
    } else {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized role.',
      });
    }

    final nowIso = AppClockHelper.getAppNowIso(db);
    final ins = db.select(
      '''
      INSERT INTO Announcements (
        created_by_user_id, title, description, audience_type, target_role,
        target_user_ids_json, group_type, group_value, created_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
      RETURNING announcement_id;
      ''',
      [
        authUid,
        title,
        description,
        dbAudienceType,
        dbTargetRole,
        dbTargetUserIdsJson,
        dbGroupType,
        dbGroupValue,
        nowIso,
      ],
    );
    final savedId = ins.first['announcement_id'] as int;
    final savedRow = db.select(
      '''
      SELECT a.*, u.user_name AS creator_name, u.role AS creator_role
      FROM Announcements a
      INNER JOIN Users u ON a.created_by_user_id = u.user_id
      WHERE a.announcement_id = ?
      LIMIT 1;
      ''',
      [savedId],
    );

    return LocalResponse(201, {
      'success': true,
      'message': 'Announcement published.',
      'announcement': _formatRow(Map<String, dynamic>.from(savedRow.first)),
    });
  }

  /// PUT `/api/announcements/:id` — owner or Admin only.
  static LocalResponse updateAnnouncement(
    Database db, {
    required int announcementId,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) {
    final flagDenied = _requireFlagEnabled();
    if (flagDenied != null) return flagDenied;
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'User not found.',
      });
    }
    final rows = db.select(
      'SELECT * FROM Announcements WHERE announcement_id = ? LIMIT 1;',
      [announcementId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Announcement not found.',
      });
    }
    final existing = rows.first;
    final isOwner = (existing['created_by_user_id'] as num).toInt() == authUid;
    final isAdmin = _roleOf(user) == 'ADMIN';
    if (!isOwner && !isAdmin) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You can only edit your own announcements.',
      });
    }

    final title = (body['title'] ?? existing['title']).toString().trim();
    final desc =
        (body['description'] ?? existing['description']).toString().trim();
    if (title.isEmpty || desc.isEmpty) {
      return const LocalResponse(400, {
        'success': false,
        'message': 'Title and description are required.',
      });
    }

    db.execute(
      'UPDATE Announcements SET title = ?, description = ? WHERE announcement_id = ?;',
      [title, desc, announcementId],
    );
    final updated = db.select(
      '''
      SELECT a.*, u.user_name AS creator_name, u.role AS creator_role
      FROM Announcements a
      INNER JOIN Users u ON a.created_by_user_id = u.user_id
      WHERE a.announcement_id = ?
      LIMIT 1;
      ''',
      [announcementId],
    );
    return LocalResponse(200, {
      'success': true,
      'message': 'Announcement updated.',
      'announcement': _formatRow(Map<String, dynamic>.from(updated.first)),
    });
  }

  /// DELETE `/api/announcements/:id` — owner or Admin only.
  static LocalResponse deleteAnnouncement(
    Database db, {
    required int announcementId,
    required Map<String, String> headers,
  }) {
    final flagDenied = _requireFlagEnabled();
    if (flagDenied != null) return flagDenied;
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'User not found.',
      });
    }
    final rows = db.select(
      'SELECT created_by_user_id FROM Announcements WHERE announcement_id = ? LIMIT 1;',
      [announcementId],
    );
    if (rows.isEmpty) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'Announcement not found.',
      });
    }
    final isOwner =
        (rows.first['created_by_user_id'] as num).toInt() == authUid;
    final isAdmin = _roleOf(user) == 'ADMIN';
    if (!isOwner && !isAdmin) {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Unauthorized: You can only delete your own announcements.',
      });
    }
    db.execute(
      'DELETE FROM Announcements WHERE announcement_id = ?;',
      [announcementId],
    );
    return const LocalResponse(200, {
      'success': true,
      'message': 'Announcement deleted.',
    });
  }

  /// GET `/api/announcements/feed` — returns ONLY announcements targeted to
  /// (or authored by) the authenticated Resident or Provider.
  static LocalResponse getUserFeed(
    Database db, {
    required Map<String, String> headers,
  }) {
    final flagDenied = _requireFlagEnabled();
    if (flagDenied != null) return flagDenied;
    final authUid = _parseAuthUserId(headers);
    if (authUid == null) {
      return const LocalResponse(401, {
        'success': false,
        'message': 'Authentication required.',
      });
    }
    final user = _loadUser(db, authUid);
    if (user == null) {
      return const LocalResponse(404, {
        'success': false,
        'message': 'User not found.',
      });
    }
    final role = _roleOf(user);
    if (role != 'RESIDENT' && role != 'PROVIDER') {
      return const LocalResponse(403, {
        'success': false,
        'message': 'Announcements feed is for residents and providers.',
      });
    }

    final addrRows = db.select(
      'SELECT title, area, city FROM Addresses WHERE user_id = ?;',
      [authUid],
    );
    final addrBlob = addrRows
        .map((a) => '${a['title'] ?? ''} ${a['area'] ?? ''} ${a['city'] ?? ''}')
        .join(' ')
        .toLowerCase();

    final activeServices = <String>{};
    if (role == 'RESIDENT') {
      final srRows = db.select(
        '''
        SELECT DISTINCT s.service_name, s.name
        FROM ServiceRequests sr
        INNER JOIN SubService s ON sr.sub_service_id = s.Id
        WHERE sr.resident_id = ?
          AND LOWER(sr.status) IN ('accepted', 'active');
        ''',
        [authUid],
      );
      for (final r in srRows) {
        final cat = (r['service_name'] ?? '').toString().trim().toLowerCase();
        final nm = (r['name'] ?? '').toString().trim().toLowerCase();
        if (cat.isNotEmpty) activeServices.add(cat);
        if (nm.isNotEmpty) activeServices.add(nm);
      }
    } else {
      final spRows = db.select(
        '''
        SELECT DISTINCT s.service_name, s.name
        FROM ServiceProviders sp
        INNER JOIN SubService s ON sp.subservice_id = s.Id
        WHERE sp.user_id = ? AND sp.is_active = 1;
        ''',
        [authUid],
      );
      for (final r in spRows) {
        final cat = (r['service_name'] ?? '').toString().trim().toLowerCase();
        final nm = (r['name'] ?? '').toString().trim().toLowerCase();
        if (cat.isNotEmpty) activeServices.add(cat);
        if (nm.isNotEmpty) activeServices.add(nm);
      }
    }

    final rows = db.select(
      '''
      SELECT a.*, u.user_name AS creator_name, u.role AS creator_role
      FROM Announcements a
      INNER JOIN Users u ON a.created_by_user_id = u.user_id
      ORDER BY a.created_at DESC, a.announcement_id DESC;
      ''',
    );
    final matched = <Map<String, dynamic>>[];
    for (final raw in rows) {
      final a = _formatRow(Map<String, dynamic>.from(raw));
      final isMine = (a['created_by_user_id'] as num).toInt() == authUid;
      if (isMine) {
        matched.add(a);
        continue;
      }
      final targetRole = a['target_role'].toString();
      if (targetRole != 'ALL' && targetRole != role) continue;

      final type = a['audience_type'].toString();
      if (type == 'everyone') {
        matched.add(a);
      } else if (type == 'specific_people') {
        final ids = (a['target_user_ids'] as List).cast<int>();
        if (ids.contains(authUid)) {
          matched.add(a);
        }
      } else if (type == 'specific_group') {
        final gType = (a['group_type'] ?? '').toString();
        final gVal = (a['group_value'] ?? '').toString().trim().toLowerCase();
        if (gVal.isEmpty) continue;
        if (gType == 'block' || gType == 'floor') {
          if (addrBlob.contains(gVal)) {
            matched.add(a);
          }
        } else if (gType == 'service') {
          if (activeServices.any(
            (s) => s == gVal || s.contains(gVal) || gVal.contains(s),
          )) {
            matched.add(a);
          }
        }
      }
    }

    return LocalResponse(200, {
      'success': true,
      'announcements': matched,
    });
  }
}
