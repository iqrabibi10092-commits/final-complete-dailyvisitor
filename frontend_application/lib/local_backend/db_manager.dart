import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../services/ad_feature_config.dart';
import 'features/price_revisions_feature.dart';
import 'helpers/app_helpers.dart';

/// Centralized SQLite database manager for Daily Visitor's local Dart backend.
///
/// Enforces foreign keys, manages version-controlled non-destructive migrations,
/// seeds required lookup data, and provides atomic transactions plus full
/// local backup/restore support.
class LocalDatabaseManager {
  LocalDatabaseManager._();

  static final LocalDatabaseManager instance = LocalDatabaseManager._();

  static const int currentSchemaVersion = 11;
  static const String dbFileName = 'daily_visitor.db';

  Database? _db;
  String? _dbPath;

  bool get isOpen => _db != null;
  String? get dbPath => _dbPath;

  /// Returns the active [Database] instance, opening the default persistent
  /// SQLite file if not yet opened.
  ///
  /// Production callers should leave [allowInMemoryFallback] as `false` so
  /// storage/permission errors surface to the UI instead of silently creating
  /// an ephemeral in-memory database.
  Future<Database> getDatabase({bool allowInMemoryFallback = false}) async {
    if (_db != null) {
      // Ensure pending migrations or missing wallet tables are applied even if
      // the app was hot-reloaded while an older DB connection remained open.
      _ensureLatestMigrations(_db!);
      return _db!;
    }
    try {
      final docsDir = await getApplicationDocumentsDirectory();
      LocalMediaHelper.setCachedDocsDir(docsDir.path);
      final fullPath = p.join(docsDir.path, dbFileName);
      return openAtPath(fullPath);
    } catch (_) {
      if (allowInMemoryFallback) {
        return openInMemory();
      }
      rethrow;
    }
  }

  /// Synchronous accessor when database is already opened (e.g. in tests or
  /// after initialization).
  Database get database {
    final db = _db;
    if (db == null) {
      throw StateError('LocalDatabaseManager has not been opened yet.');
    }
    return db;
  }

  /// Opens (or creates) the SQLite database at [path], enabling foreign keys
  /// and applying any pending schema migrations.
  Database openAtPath(String path) {
    close();
    final file = File(path);
    if (!file.parent.existsSync()) {
      file.parent.createSync(recursive: true);
    }
    final db = sqlite3.open(path);
    _configureAndMigrate(db, isInMemory: false);
    _db = db;
    _dbPath = path;
    return db;
  }

  /// Opens an isolated in-memory SQLite database (for automated tests).
  Database openInMemory() {
    close();
    final db = sqlite3.openInMemory();
    _configureAndMigrate(db, isInMemory: true);
    _db = db;
    _dbPath = ':memory:';
    return db;
  }

  /// Closes the active database connection.
  void close() {
    _db?.close();
    _db = null;
    _dbPath = null;
  }

  bool _tableExists(Database db, String tableName) {
    final rows = db.select(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1;",
      [tableName],
    );
    return rows.isNotEmpty;
  }

  bool _indexExists(Database db, String indexName) {
    final rows = db.select(
      "SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = ? LIMIT 1;",
      [indexName],
    );
    return rows.isNotEmpty;
  }

  void _configureAndMigrate(Database db, {bool isInMemory = false}) {
    db.execute('PRAGMA foreign_keys = ON;');
    db.execute('PRAGMA busy_timeout = 5000;');
    if (!isInMemory) {
      try {
        db.execute('PRAGMA journal_mode = WAL;');
      } catch (_) {
        // Ignore if WAL is unsupported in memory or restricted FS
      }
    }
    _ensureLatestMigrations(db);
  }

  void _ensureLatestMigrations(Database db) {
    final versionRes = db.select('PRAGMA user_version;');
    final currentVersion = (versionRes.first['user_version'] as int?) ?? 0;

    if (currentVersion < 1) {
      _migrateV1(db);
      db.execute('PRAGMA user_version = 1;');
    }
    if (currentVersion < 2) {
      _migrateV2HashExistingPasswords(db);
      db.execute('PRAGMA user_version = 2;');
    }
    if (currentVersion < 3) {
      _migrateV3AdvertisementsAndAdmin(db);
      db.execute('PRAGMA user_version = 3;');
    }
    final walletSchemaMissing = !_tableExists(db, 'VirtualWallets') ||
        !_tableExists(db, 'VirtualWalletTransactions') ||
        !_indexExists(db, 'idx_wallet_txn_unique_payment_type');
    if (currentVersion < 4 || walletSchemaMissing) {
      _migrateV4VirtualWallet(db);
      if (currentVersion < 4) {
        db.execute('PRAGMA user_version = 4;');
      }
    }
    final complaintsSchemaMissing = !_tableExists(db, 'Complaints') ||
        !_tableExists(db, 'ComplaintStatusHistory') ||
        !_indexExists(db, 'idx_complaints_resident_id') ||
        !_indexExists(db, 'idx_complaint_history_complaint_id');
    if (currentVersion < 5 || complaintsSchemaMissing) {
      _migrateV5Complaints(db);
      if (currentVersion < 5) {
        db.execute('PRAGMA user_version = 5;');
      }
    }
    final v6Missing = !_columnExists(db, 'Complaints', 'provider_id') ||
        !_columnExists(db, 'Complaints', 'subscription_id') ||
        !_indexExists(db, 'idx_complaints_provider_id');
    if (currentVersion < 6 || v6Missing) {
      _migrateV6ComplaintsProviderWorkflow(db);
      if (currentVersion < 6) {
        db.execute('PRAGMA user_version = 6;');
      }
    }
    final emergencyMissing = !_tableExists(db, 'EmergencyContacts');
    if (currentVersion < 7 || emergencyMissing) {
      _migrateV7EmergencyContacts(db);
      if (currentVersion < 7) {
        db.execute('PRAGMA user_version = 7;');
      }
    }
    final priceRevMissing = !_tableExists(db, 'ServicePriceRevisions') ||
        !_indexExists(db, 'idx_price_rev_offering_date');
    if (currentVersion < 8 || priceRevMissing) {
      _migrateV8ServicePriceRevisions(db);
      if (currentVersion < 8) {
        db.execute('PRAGMA user_version = 8;');
      }
    }
    final visibilityMissing =
        (_tableExists(db, 'DeliveryRatings') &&
            !_columnExists(db, 'DeliveryRatings', 'is_public')) ||
        (_tableExists(db, 'SubscriptionTerminationRequests') &&
            !_columnExists(
              db,
              'SubscriptionTerminationRequests',
              'is_public',
            ));
    if (currentVersion < 9 || visibilityMissing) {
      _migrateV9FeedbackVisibility(db);
      if (currentVersion < 9) {
        db.execute('PRAGMA user_version = 9;');
      }
    }
    final altProdMissing =
        !_tableExists(db, 'AlternativeProductSuggestions') ||
        !_indexExists(db, 'idx_alt_prod_req_date');
    if (currentVersion < 10 || altProdMissing) {
      _migrateV10AlternativeProductSuggestions(db);
      if (currentVersion < 10) {
        db.execute('PRAGMA user_version = 10;');
      }
    }
    final announcementsMissing = !_tableExists(db, 'Announcements');
    if (currentVersion < 11 || announcementsMissing) {
      _migrateV11Announcements(db);
      if (currentVersion < 11) {
        db.execute('PRAGMA user_version = 11;');
      }
    }
    // Restart-safe lazy transition: apply any scheduled price revisions due on
    // or before the shared App Clock date without modifying historical payments.
    PriceRevisionsHandler.applyDuePriceRevisions(db);
  }

  /// Non-destructive v11 migration: adds `Announcements` for Admin-published
  /// community announcements targeted to Everyone, Specific People, or Specific
  /// Group (Block / Floor / Service Subscription). Admin UI & APIs remain gated
  /// by the existing `enableAdvertisementFeature` / `isAdsFeatureEnabled` flag.
  void _migrateV11Announcements(Database db) {
    db.execute('BEGIN IMMEDIATE;');
    try {
      db.execute('''
        CREATE TABLE IF NOT EXISTS Announcements (
          announcement_id INTEGER PRIMARY KEY AUTOINCREMENT,
          created_by_user_id INTEGER NOT NULL,
          title TEXT NOT NULL,
          description TEXT NOT NULL,
          audience_type TEXT NOT NULL CHECK (
            audience_type IN ('everyone', 'specific_people', 'specific_group')
          ),
          target_role TEXT NOT NULL DEFAULT 'ALL' CHECK (
            target_role IN ('RESIDENT', 'PROVIDER', 'ALL')
          ),
          target_user_ids_json TEXT,
          group_type TEXT CHECK (
            group_type IS NULL OR group_type IN ('block', 'floor', 'service')
          ),
          group_value TEXT,
          created_at TEXT NOT NULL,
          FOREIGN KEY (created_by_user_id) REFERENCES Users(user_id)
        );
      ''');
      db.execute(
        'CREATE INDEX IF NOT EXISTS idx_announcements_created '
        'ON Announcements(created_at DESC, announcement_id DESC);',
      );
      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    }
  }

  /// Non-destructive v10 migration: adds `AlternativeProductSuggestions` for
  /// generic same-category alternative product approval per `(request_id, delivery_date)`.
  /// Strictly Service Provider & Resident only (zero Admin involvement).
  void _migrateV10AlternativeProductSuggestions(Database db) {
    db.execute('BEGIN IMMEDIATE;');
    try {
      db.execute('''
        CREATE TABLE IF NOT EXISTS AlternativeProductSuggestions (
          suggestion_id INTEGER PRIMARY KEY AUTOINCREMENT,
          request_id INTEGER NOT NULL,
          delivery_date TEXT NOT NULL,
          provider_user_id INTEGER NOT NULL,
          resident_id INTEGER NOT NULL,
          service_category TEXT NOT NULL,
          original_sub_service_id INTEGER NOT NULL,
          original_product_name TEXT NOT NULL,
          alternative_sub_service_id INTEGER,
          alternative_product_name TEXT NOT NULL,
          quantity REAL NOT NULL,
          price_unit TEXT,
          original_price REAL NOT NULL,
          alternative_price REAL NOT NULL CHECK (alternative_price >= 0),
          price_difference REAL NOT NULL,
          explanation TEXT,
          status TEXT NOT NULL DEFAULT 'Pending' CHECK (
            status IN ('Pending', 'Approved', 'Rejected')
          ),
          created_at TEXT NOT NULL,
          responded_at TEXT,
          FOREIGN KEY (request_id) REFERENCES ServiceRequests(request_id),
          FOREIGN KEY (original_sub_service_id) REFERENCES SubService(Id),
          FOREIGN KEY (provider_user_id) REFERENCES Users(user_id),
          FOREIGN KEY (resident_id) REFERENCES Users(user_id)
        );
      ''');
      db.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_alt_prod_req_date '
        'ON AlternativeProductSuggestions(request_id, delivery_date) '
        "WHERE status IN ('Pending', 'Approved');",
      );
      db.execute(
        'CREATE INDEX IF NOT EXISTS idx_alt_prod_resident '
        'ON AlternativeProductSuggestions(resident_id, delivery_date DESC);',
      );
      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    }
  }

  /// Non-destructive v9 migration: adds `is_public INTEGER NOT NULL DEFAULT 1`
  /// to `DeliveryRatings` and `SubscriptionTerminationRequests` so written
  /// feedback supports Public/Private visibility while all existing records
  /// remain intact and default to Public. Numerical rating calculations are
  /// unchanged and always include all eligible ratings.
  void _migrateV9FeedbackVisibility(Database db) {
    db.execute('BEGIN IMMEDIATE;');
    try {
      if (_tableExists(db, 'DeliveryRatings') &&
          !_columnExists(db, 'DeliveryRatings', 'is_public')) {
        db.execute(
          'ALTER TABLE DeliveryRatings ADD COLUMN is_public INTEGER NOT NULL DEFAULT 1;',
        );
      }
      if (_tableExists(db, 'SubscriptionTerminationRequests') &&
          !_columnExists(
            db,
            'SubscriptionTerminationRequests',
            'is_public',
          )) {
        db.execute(
          'ALTER TABLE SubscriptionTerminationRequests ADD COLUMN is_public INTEGER NOT NULL DEFAULT 1;',
        );
      }
      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    }
  }

  /// Non-destructive v8 migration: adds `ServicePriceRevisions` for reusable
  /// effective-date price announcements across ALL service categories.
  /// Strictly Service Provider & Resident only (zero Admin involvement).
  void _migrateV8ServicePriceRevisions(Database db) {
    db.execute('BEGIN IMMEDIATE;');
    try {
      db.execute('''
        CREATE TABLE IF NOT EXISTS ServicePriceRevisions (
          revision_id INTEGER PRIMARY KEY AUTOINCREMENT,
          provider_user_id INTEGER NOT NULL,
          provider_offering_id INTEGER NOT NULL,
          subservice_id INTEGER NOT NULL,
          previous_price REAL NOT NULL,
          new_price REAL NOT NULL CHECK (new_price > 0),
          effective_date TEXT NOT NULL,
          status TEXT NOT NULL DEFAULT 'Scheduled' CHECK (
            status IN ('Scheduled', 'Applied', 'Superseded')
          ),
          note TEXT,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL,
          FOREIGN KEY (provider_user_id) REFERENCES Users(user_id),
          FOREIGN KEY (provider_offering_id) REFERENCES ServiceProviders(provider_id),
          FOREIGN KEY (subservice_id) REFERENCES SubService(Id)
        );
      ''');
      db.execute(
        'CREATE INDEX IF NOT EXISTS idx_price_rev_offering_date '
        'ON ServicePriceRevisions(provider_offering_id, effective_date DESC);',
      );
      db.execute(
        'CREATE INDEX IF NOT EXISTS idx_price_rev_provider '
        'ON ServicePriceRevisions(provider_user_id, effective_date DESC);',
      );
      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    }
  }

  /// Non-destructive v7 migration: adds `EmergencyContacts` (one primary
  /// alternative contact per Resident for assigned Service Providers only).
  /// Zero Admin involvement. Does NOT alter any existing tables or records.
  void _migrateV7EmergencyContacts(Database db) {
    db.execute('BEGIN IMMEDIATE;');
    try {
      db.execute('''
        CREATE TABLE IF NOT EXISTS EmergencyContacts (
          contact_id INTEGER PRIMARY KEY AUTOINCREMENT,
          resident_id INTEGER NOT NULL UNIQUE,
          contact_name TEXT NOT NULL,
          phone_number TEXT NOT NULL,
          relationship TEXT,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL,
          FOREIGN KEY (resident_id) REFERENCES Users(user_id) ON DELETE CASCADE
        );
      ''');
      db.execute(
        'CREATE INDEX IF NOT EXISTS idx_emergency_contacts_resident_id '
        'ON EmergencyContacts(resident_id);',
      );
      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    }
  }

  bool _columnExists(Database db, String tableName, String columnName) {
    final rows = db.select('PRAGMA table_info($tableName);');
    return rows.any(
      (r) =>
          (r['name'] ?? '').toString().toLowerCase() ==
          columnName.toLowerCase(),
    );
  }

  /// Non-destructive v6 migration: extends `Complaints` & `ComplaintStatusHistory`
  /// to support real subscription/service/provider assignment, `Accepted` status,
  /// provider remarks, rejection reason, and response timestamp while preserving
  /// all existing complaint rows and status history.
  void _migrateV6ComplaintsProviderWorkflow(Database db) {
    db.execute('PRAGMA foreign_keys = OFF;');
    db.execute('BEGIN IMMEDIATE;');
    try {
      db.execute('''
        CREATE TABLE IF NOT EXISTS Complaints_v6 (
          complaint_id INTEGER PRIMARY KEY AUTOINCREMENT,
          complaint_code TEXT NOT NULL UNIQUE,
          resident_id INTEGER NOT NULL,
          subscription_id INTEGER,
          service_id INTEGER,
          provider_id INTEGER,
          delivery_id INTEGER,
          complaint_type TEXT NOT NULL,
          description TEXT NOT NULL,
          photo_path TEXT NOT NULL,
          status TEXT NOT NULL DEFAULT 'Submitted' CHECK (
            status IN ('Submitted', 'Accepted', 'Under Review', 'In Progress', 'Resolved', 'Rejected')
          ),
          provider_remarks TEXT,
          rejection_reason TEXT,
          provider_responded_at TEXT,
          admin_remarks TEXT,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL,
          FOREIGN KEY (resident_id) REFERENCES Users(user_id),
          FOREIGN KEY (subscription_id) REFERENCES ServiceRequests(request_id),
          FOREIGN KEY (service_id) REFERENCES SubService(Id),
          FOREIGN KEY (provider_id) REFERENCES Users(user_id),
          FOREIGN KEY (delivery_id) REFERENCES DeliveryAttendances(attendance_id)
        );
      ''');

      if (_tableExists(db, 'Complaints')) {
        final hasSub = _columnExists(db, 'Complaints', 'subscription_id');
        final hasSvc = _columnExists(db, 'Complaints', 'service_id');
        final hasProv = _columnExists(db, 'Complaints', 'provider_id');
        final hasPrem = _columnExists(db, 'Complaints', 'provider_remarks');
        final hasRej = _columnExists(db, 'Complaints', 'rejection_reason');
        final hasResp =
            _columnExists(db, 'Complaints', 'provider_responded_at');
        db.execute('''
          INSERT OR IGNORE INTO Complaints_v6 (
            complaint_id, complaint_code, resident_id,
            subscription_id, service_id, provider_id,
            delivery_id, complaint_type, description, photo_path,
            status, provider_remarks, rejection_reason, provider_responded_at,
            admin_remarks, created_at, updated_at
          )
          SELECT
            complaint_id, complaint_code, resident_id,
            ${hasSub ? 'subscription_id' : 'NULL'},
            ${hasSvc ? 'service_id' : 'NULL'},
            ${hasProv ? 'provider_id' : 'NULL'},
            delivery_id, complaint_type, description, photo_path,
            status,
            ${hasPrem ? 'provider_remarks' : 'NULL'},
            ${hasRej ? 'rejection_reason' : 'NULL'},
            ${hasResp ? 'provider_responded_at' : 'NULL'},
            admin_remarks, created_at, updated_at
          FROM Complaints;
        ''');
        db.execute('DROP TABLE Complaints;');
      }
      db.execute('ALTER TABLE Complaints_v6 RENAME TO Complaints;');

      db.execute('''
        CREATE TABLE IF NOT EXISTS ComplaintStatusHistory_v6 (
          history_id INTEGER PRIMARY KEY AUTOINCREMENT,
          complaint_id INTEGER NOT NULL,
          previous_status TEXT,
          new_status TEXT NOT NULL CHECK (
            new_status IN ('Submitted', 'Accepted', 'Under Review', 'In Progress', 'Resolved', 'Rejected')
          ),
          remarks TEXT,
          updated_by INTEGER NOT NULL,
          created_at TEXT NOT NULL,
          FOREIGN KEY (complaint_id) REFERENCES Complaints(complaint_id) ON DELETE CASCADE,
          FOREIGN KEY (updated_by) REFERENCES Users(user_id)
        );
      ''');

      if (_tableExists(db, 'ComplaintStatusHistory')) {
        db.execute('''
          INSERT OR IGNORE INTO ComplaintStatusHistory_v6 (
            history_id, complaint_id, previous_status, new_status,
            remarks, updated_by, created_at
          )
          SELECT
            history_id, complaint_id, previous_status, new_status,
            remarks, updated_by, created_at
          FROM ComplaintStatusHistory;
        ''');
        db.execute('DROP TABLE ComplaintStatusHistory;');
      }
      db.execute(
        'ALTER TABLE ComplaintStatusHistory_v6 RENAME TO ComplaintStatusHistory;',
      );

      db.execute(
        'CREATE INDEX IF NOT EXISTS idx_complaints_resident_id '
        'ON Complaints(resident_id, created_at DESC);',
      );
      db.execute(
        'CREATE INDEX IF NOT EXISTS idx_complaints_provider_id '
        'ON Complaints(provider_id, created_at DESC);',
      );
      db.execute(
        'CREATE INDEX IF NOT EXISTS idx_complaints_status_type '
        'ON Complaints(status, complaint_type);',
      );
      db.execute(
        'CREATE INDEX IF NOT EXISTS idx_complaint_history_complaint_id '
        'ON ComplaintStatusHistory(complaint_id, history_id ASC);',
      );

      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    } finally {
      db.execute('PRAGMA foreign_keys = ON;');
    }
  }

  /// Non-destructive v5 migration: adds Resident Delivery Complaint Management
  /// tables (`Complaints` and `ComplaintStatusHistory`) with foreign keys and
  /// indexes. Does NOT modify, delete, or reset any existing tables or records.
  void _migrateV5Complaints(Database db) {
    db.execute('BEGIN IMMEDIATE;');
    try {
      db.execute('''
        CREATE TABLE IF NOT EXISTS Complaints (
          complaint_id INTEGER PRIMARY KEY AUTOINCREMENT,
          complaint_code TEXT NOT NULL UNIQUE,
          resident_id INTEGER NOT NULL,
          delivery_id INTEGER,
          complaint_type TEXT NOT NULL CHECK (
            complaint_type IN ('Spoiled Milk', 'Damaged Newspaper')
          ),
          description TEXT NOT NULL,
          photo_path TEXT NOT NULL,
          status TEXT NOT NULL DEFAULT 'Submitted' CHECK (
            status IN ('Submitted', 'Under Review', 'In Progress', 'Resolved', 'Rejected')
          ),
          admin_remarks TEXT,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL,
          FOREIGN KEY (resident_id) REFERENCES Users(user_id),
          FOREIGN KEY (delivery_id) REFERENCES DeliveryAttendances(attendance_id)
        );
      ''');

      db.execute('''
        CREATE TABLE IF NOT EXISTS ComplaintStatusHistory (
          history_id INTEGER PRIMARY KEY AUTOINCREMENT,
          complaint_id INTEGER NOT NULL,
          previous_status TEXT,
          new_status TEXT NOT NULL CHECK (
            new_status IN ('Submitted', 'Under Review', 'In Progress', 'Resolved', 'Rejected')
          ),
          remarks TEXT,
          updated_by INTEGER NOT NULL,
          created_at TEXT NOT NULL,
          FOREIGN KEY (complaint_id) REFERENCES Complaints(complaint_id) ON DELETE CASCADE,
          FOREIGN KEY (updated_by) REFERENCES Users(user_id)
        );
      ''');

      db.execute(
        'CREATE INDEX IF NOT EXISTS idx_complaints_resident_id '
        'ON Complaints(resident_id, created_at DESC);',
      );
      db.execute(
        'CREATE INDEX IF NOT EXISTS idx_complaints_status_type '
        'ON Complaints(status, complaint_type);',
      );
      db.execute(
        'CREATE INDEX IF NOT EXISTS idx_complaint_history_complaint_id '
        'ON ComplaintStatusHistory(complaint_id, history_id ASC);',
      );

      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    }
  }

  /// Non-destructive v4 migration: adds local offline Virtual Wallet tables
  /// for Provider advertisement payments. Does NOT alter or charge any existing
  /// users, service billing, advertisement requests, or older payment records.
  void _migrateV4VirtualWallet(Database db) {
    db.execute('PRAGMA foreign_keys = OFF;');
    db.execute('BEGIN IMMEDIATE;');
    try {
      db.execute('''
        CREATE TABLE IF NOT EXISTS VirtualWallets (
          wallet_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL UNIQUE,
          balance REAL NOT NULL DEFAULT 0 CHECK (balance >= 0),
          updated_at TEXT NOT NULL,
          FOREIGN KEY (user_id) REFERENCES Users(user_id)
        );
      ''');

      db.execute('''
        CREATE TABLE IF NOT EXISTS VirtualWalletTransactions (
          txn_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL,
          ad_request_id INTEGER,
          ad_payment_id INTEGER,
          txn_type TEXT NOT NULL CHECK (txn_type IN ('TOP_UP', 'AD_PAYMENT_HOLD', 'AD_PAYMENT_REFUND')),
          amount REAL NOT NULL CHECK (amount > 0),
          balance_after REAL NOT NULL CHECK (balance_after >= 0),
          note TEXT,
          created_at TEXT NOT NULL,
          FOREIGN KEY (user_id) REFERENCES Users(user_id),
          FOREIGN KEY (ad_request_id) REFERENCES AdvertisementRequests(ad_request_id),
          FOREIGN KEY (ad_payment_id) REFERENCES AdvertisementPayments(ad_payment_id)
        );
      ''');

      db.execute('''
        CREATE UNIQUE INDEX IF NOT EXISTS idx_wallet_txn_unique_payment_type
        ON VirtualWalletTransactions (ad_payment_id, txn_type)
        WHERE ad_payment_id IS NOT NULL;
      ''');

      final fkErrors = db.select('PRAGMA foreign_key_check;');
      if (fkErrors.isNotEmpty) {
        throw StateError('Foreign key violation during v4 migration: $fkErrors');
      }
      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    } finally {
      db.execute('PRAGMA foreign_keys = ON;');
    }
  }

  /// Non-destructive migration v3:
  /// 1. Expands Users.role CHECK constraint to allow 'ADMIN' (preserving all rows).
  /// 2. Expands Notifications.notification_type CHECK constraint for ad events (preserving all rows).
  /// 3. Creates AdSettings, AdvertisementRequests, AdvertisementPayments, AdvertisementDailyViews.
  /// 4. Seeds the single local FYP demo Admin account (idempotent).
  void _migrateV3AdvertisementsAndAdmin(Database db) {
    db.execute('PRAGMA foreign_keys = OFF;');
    db.execute('BEGIN IMMEDIATE;');
    try {
      // 1. Rebuild Users table to allow ADMIN role without losing any existing users.
      db.execute('''
        CREATE TABLE Users_v3 (
          user_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_name TEXT NOT NULL,
          user_email TEXT NOT NULL UNIQUE,
          user_password TEXT NOT NULL,
          gender TEXT,
          contact_no TEXT,
          role TEXT NOT NULL CHECK (UPPER(role) IN ('RESIDENT', 'PROVIDER', 'ADMIN')),
          service_name TEXT,
          user_image TEXT
        );
      ''');
      db.execute('''
        INSERT INTO Users_v3 (
          user_id, user_name, user_email, user_password, gender, contact_no, role, service_name, user_image
        )
        SELECT user_id, user_name, user_email, user_password, gender, contact_no, role, service_name, user_image
        FROM Users;
      ''');
      db.execute('DROP TABLE Users;');
      db.execute('ALTER TABLE Users_v3 RENAME TO Users;');

      // 2. Rebuild Notifications table to allow Advertisement notification types.
      db.execute('''
        CREATE TABLE Notifications_v3 (
          notification_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL,
          request_id INTEGER,
          friend_request_id INTEGER,
          notification_type TEXT NOT NULL CHECK (
            notification_type IN (
              'FriendAccepted', 'FriendRequest',
              'RequestPending', 'RequestAccepted', 'RequestRejected',
              'ExtraServiceDateCancelled', 'ExtraCancelled',
              'ServiceStarted', 'ServiceArrived', 'ServiceCompleted', 'ServiceUnable',
              'ServicePaused', 'ServiceResumed',
              'AlternativeCancelled', 'AlternativeRejected', 'AlternativeAccepted',
              'AlternativeAssigned', 'AlternativeProposed', 'AlternativeExpired',
              'ResidentMessage', 'ResidentMessageSent',
              'ProviderNear', 'ProviderLeft',
              'TerminationRequested', 'TerminationApproved', 'TerminationRejected',
              'AttendanceConfirmed', 'AttendanceDisputed', 'AttendanceAutoConfirmed',
              'AdRequestSubmitted', 'AdPaymentRequested', 'AdPaymentSubmitted',
              'AdActivated', 'AdRejected', 'AdPaymentRejected'
            )
          ),
          title TEXT NOT NULL,
          message TEXT NOT NULL,
          is_read INTEGER NOT NULL DEFAULT 0 CHECK (is_read IN (0, 1)),
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          service_date TEXT,
          sender_user_id INTEGER,
          related_notification_id INTEGER,
          FOREIGN KEY (user_id) REFERENCES Users(user_id)
        );
      ''');
      db.execute('''
        INSERT INTO Notifications_v3 (
          notification_id, user_id, request_id, friend_request_id, notification_type,
          title, message, is_read, created_at, service_date, sender_user_id, related_notification_id
        )
        SELECT
          notification_id, user_id, request_id, friend_request_id, notification_type,
          title, message, is_read, created_at, service_date, sender_user_id, related_notification_id
        FROM Notifications;
      ''');
      db.execute('DROP TABLE Notifications;');
      db.execute('ALTER TABLE Notifications_v3 RENAME TO Notifications;');

      // 3. New advertisement tables (kept strictly separate from normal Payments/billing).
      db.execute('''
        CREATE TABLE IF NOT EXISTS AdSettings (
          settings_id INTEGER PRIMARY KEY CHECK (settings_id = 1),
          price_per_day REAL,
          daily_display_limit INTEGER NOT NULL DEFAULT 2 CHECK (daily_display_limit >= 1),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          updated_by_admin_id INTEGER,
          FOREIGN KEY (updated_by_admin_id) REFERENCES Users(user_id)
        );
      ''');
      db.execute('''
        INSERT OR IGNORE INTO AdSettings (settings_id, price_per_day, daily_display_limit)
        VALUES (1, NULL, 2);
      ''');

      db.execute('''
        CREATE TABLE IF NOT EXISTS AdvertisementRequests (
          ad_request_id INTEGER PRIMARY KEY AUTOINCREMENT,
          provider_user_id INTEGER NOT NULL,
          provider_offering_id INTEGER NOT NULL,
          subservice_id INTEGER NOT NULL,
          duration_days INTEGER NOT NULL CHECK (duration_days >= 1),
          rate_per_day_snapshot REAL NOT NULL CHECK (rate_per_day_snapshot > 0),
          calculated_amount REAL NOT NULL CHECK (calculated_amount > 0),
          final_amount REAL,
          admin_message TEXT,
          status TEXT NOT NULL DEFAULT 'Pending Admin Review',
          activated_at TEXT,
          expires_at TEXT,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          FOREIGN KEY (provider_user_id) REFERENCES Users(user_id),
          FOREIGN KEY (provider_offering_id) REFERENCES ServiceProviders(provider_id),
          FOREIGN KEY (subservice_id) REFERENCES SubService(Id)
        );
      ''');

      db.execute('''
        CREATE TABLE IF NOT EXISTS AdvertisementPayments (
          ad_payment_id INTEGER PRIMARY KEY AUTOINCREMENT,
          ad_request_id INTEGER NOT NULL,
          provider_user_id INTEGER NOT NULL,
          amount REAL NOT NULL CHECK (amount > 0),
          payment_mode TEXT NOT NULL DEFAULT 'SIMULATED',
          status TEXT NOT NULL DEFAULT 'Submitted',
          admin_note TEXT,
          submitted_at TEXT NOT NULL DEFAULT (datetime('now')),
          reviewed_at TEXT,
          FOREIGN KEY (ad_request_id) REFERENCES AdvertisementRequests(ad_request_id),
          FOREIGN KEY (provider_user_id) REFERENCES Users(user_id)
        );
      ''');

      db.execute('''
        CREATE TABLE IF NOT EXISTS AdvertisementDailyViews (
          view_id INTEGER PRIMARY KEY AUTOINCREMENT,
          ad_request_id INTEGER NOT NULL,
          resident_user_id INTEGER NOT NULL,
          view_date TEXT NOT NULL,
          view_count INTEGER NOT NULL DEFAULT 0 CHECK (view_count >= 0),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          UNIQUE (ad_request_id, resident_user_id, view_date),
          FOREIGN KEY (ad_request_id) REFERENCES AdvertisementRequests(ad_request_id),
          FOREIGN KEY (resident_user_id) REFERENCES Users(user_id)
        );
      ''');

      // 4. Seed the fixed local FYP demo Admin account if not already present.
      final existingAdmin = db.select(
        'SELECT user_id FROM Users WHERE LOWER(user_email) = LOWER(?) LIMIT 1;',
        [kFypDemoAdminEmail],
      );
      if (existingAdmin.isEmpty) {
        final adminHash = PasswordHashHelper.hashPassword(kFypDemoAdminPassword);
        db.execute(
          '''
          INSERT INTO Users (user_name, user_email, user_password, gender, contact_no, role)
          VALUES ('Demo Admin', ?, ?, 'Other', '0000000000', 'ADMIN');
          ''',
          [kFypDemoAdminEmail, adminHash],
        );
      }

      // Verify foreign keys after table rebuilds before committing.
      final fkViolations = db.select('PRAGMA foreign_key_check;');
      if (fkViolations.isNotEmpty) {
        throw StateError('Foreign key check failed during v3 migration: $fkViolations');
      }

      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    } finally {
      db.execute('PRAGMA foreign_keys = ON;');
    }
  }

  void _migrateV2HashExistingPasswordsInTx(Database db) {
    final users = db.select('SELECT user_id, user_password FROM Users;');
    for (final row in users) {
      final uid = row['user_id'] as int;
      final rawPw = (row['user_password'] ?? '').toString();
      if (rawPw.isNotEmpty && !PasswordHashHelper.isHashed(rawPw)) {
        final hashed = PasswordHashHelper.hashPassword(rawPw);
        db.execute(
          'UPDATE Users SET user_password = ? WHERE user_id = ?;',
          [hashed, uid],
        );
      }
    }
  }

  void _migrateV2HashExistingPasswords(Database db) {
    final users = db.select('SELECT user_id, user_password FROM Users;');
    if (users.isEmpty) return;
    db.execute('BEGIN IMMEDIATE;');
    try {
      _migrateV2HashExistingPasswordsInTx(db);
      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    }
  }

  /// Executes [action] inside an atomic `BEGIN IMMEDIATE` transaction.
  T runInTransaction<T>(T Function(Database db) action) {
    final db = database;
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

  void _migrateV1(Database db) {
    db.execute('BEGIN IMMEDIATE;');
    try {
      // 1. Users
      db.execute('''
        CREATE TABLE IF NOT EXISTS Users (
          user_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_name TEXT NOT NULL,
          user_email TEXT NOT NULL UNIQUE,
          user_password TEXT NOT NULL,
          gender TEXT,
          contact_no TEXT,
          role TEXT NOT NULL CHECK (UPPER(role) IN ('RESIDENT', 'PROVIDER')),
          service_name TEXT,
          user_image TEXT
        );
      ''');

      // 2. Addresses
      db.execute('''
        CREATE TABLE IF NOT EXISTS Addresses (
          address_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL,
          latitude REAL,
          longitude REAL,
          country TEXT DEFAULT 'Pakistan',
          province TEXT DEFAULT 'Punjab',
          city TEXT DEFAULT 'Rawalpindi',
          area TEXT,
          location_type TEXT,
          title TEXT,
          created_at TEXT DEFAULT (datetime('now')),
          FOREIGN KEY (user_id) REFERENCES Users(user_id)
        );
      ''');

      // 3. Services
      db.execute('''
        CREATE TABLE IF NOT EXISTS Services (
          service_id INTEGER PRIMARY KEY AUTOINCREMENT,
          service_name TEXT NOT NULL UNIQUE
        );
      ''');

      // 4. SubService
      db.execute('''
        CREATE TABLE IF NOT EXISTS SubService (
          Id INTEGER PRIMARY KEY AUTOINCREMENT,
          name TEXT NOT NULL,
          service_name TEXT NOT NULL,
          unit TEXT
        );
      ''');

      // 5. ServiceProviders
      db.execute('''
        CREATE TABLE IF NOT EXISTS ServiceProviders (
          provider_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL,
          subservice_id INTEGER NOT NULL,
          service_radius_km INTEGER NOT NULL,
          unit_price REAL NOT NULL,
          is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
          FOREIGN KEY (user_id) REFERENCES Users(user_id),
          FOREIGN KEY (subservice_id) REFERENCES SubService(Id)
        );
      ''');
      db.execute('''
        CREATE UNIQUE INDEX IF NOT EXISTS UQ_ServiceProviders_ActiveOffering
        ON ServiceProviders(user_id, subservice_id)
        WHERE is_active = 1;
      ''');

      // 6. ProviderShift
      db.execute('''
        CREATE TABLE IF NOT EXISTS ProviderShift (
          shift_id INTEGER PRIMARY KEY AUTOINCREMENT,
          title TEXT NOT NULL,
          from_time TEXT NOT NULL,
          to_time TEXT NOT NULL,
          provider_id INTEGER NOT NULL,
          FOREIGN KEY (provider_id) REFERENCES Users(user_id)
        );
      ''');

      // 7. ServiceProviderDetail
      db.execute('''
        CREATE TABLE IF NOT EXISTS ServiceProviderDetail (
          detail_id INTEGER PRIMARY KEY AUTOINCREMENT,
          provider_id INTEGER NOT NULL,
          day_title TEXT NOT NULL,
          shift_id INTEGER NOT NULL,
          FOREIGN KEY (provider_id) REFERENCES ServiceProviders(provider_id),
          FOREIGN KEY (shift_id) REFERENCES ProviderShift(shift_id)
        );
      ''');

      // 8. ServiceRequests
      db.execute('''
        CREATE TABLE IF NOT EXISTS ServiceRequests (
          request_id INTEGER PRIMARY KEY AUTOINCREMENT,
          resident_id INTEGER NOT NULL,
          provider_id INTEGER NOT NULL,
          sub_service_id INTEGER NOT NULL,
          start_date TEXT,
          selected_days TEXT,
          from_time TEXT,
          to_time TEXT,
          status TEXT NOT NULL DEFAULT 'Pending',
          created_at TEXT DEFAULT (datetime('now')),
          service_price REAL,
          price_unit TEXT,
          FOREIGN KEY (resident_id) REFERENCES Users(user_id),
          FOREIGN KEY (sub_service_id) REFERENCES SubService(Id)
        );
      ''');

      // 9. Notifications
      db.execute('''
        CREATE TABLE IF NOT EXISTS Notifications (
          notification_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL,
          request_id INTEGER,
          friend_request_id INTEGER,
          notification_type TEXT NOT NULL CHECK (
            notification_type IN (
              'FriendAccepted', 'FriendRequest',
              'RequestPending', 'RequestAccepted', 'RequestRejected',
              'ExtraServiceDateCancelled', 'ExtraCancelled',
              'ServiceStarted', 'ServiceArrived', 'ServiceCompleted', 'ServiceUnable',
              'ServicePaused', 'ServiceResumed',
              'AlternativeCancelled', 'AlternativeRejected', 'AlternativeAccepted',
              'AlternativeAssigned', 'AlternativeProposed', 'AlternativeExpired',
              'ResidentMessage', 'ResidentMessageSent',
              'ProviderNear', 'ProviderLeft',
              'TerminationRequested', 'TerminationApproved', 'TerminationRejected',
              'AttendanceConfirmed', 'AttendanceDisputed', 'AttendanceAutoConfirmed'
            )
          ),
          title TEXT NOT NULL,
          message TEXT NOT NULL,
          is_read INTEGER NOT NULL DEFAULT 0 CHECK (is_read IN (0, 1)),
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          service_date TEXT,
          sender_user_id INTEGER,
          related_notification_id INTEGER,
          FOREIGN KEY (user_id) REFERENCES Users(user_id)
        );
      ''');

      // 10. DeliveryAttendances
      db.execute('''
        CREATE TABLE IF NOT EXISTS DeliveryAttendances (
          attendance_id INTEGER PRIMARY KEY AUTOINCREMENT,
          request_id INTEGER NOT NULL,
          resident_id INTEGER NOT NULL,
          provider_user_id INTEGER NOT NULL,
          sub_service_id INTEGER,
          service_name TEXT NOT NULL,
          delivery_date TEXT NOT NULL,
          billable_quantity REAL NOT NULL,
          unit_price REAL NOT NULL,
          price_unit TEXT,
          attendance_status TEXT NOT NULL CHECK (
            attendance_status IN (
              'Scheduled', 'Awaiting Resident', 'Confirmed', 'Auto-confirmed', 'Disputed'
            )
          ),
          provider_confirmed INTEGER NOT NULL DEFAULT 0 CHECK (provider_confirmed IN (0, 1)),
          provider_confirmed_at TEXT,
          resident_confirmed INTEGER CHECK (resident_confirmed IS NULL OR resident_confirmed IN (0, 1)),
          resident_confirmed_at TEXT,
          confirmation_deadline TEXT,
          auto_confirmed_at TEXT,
          dispute_reason TEXT,
          payment_id INTEGER,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          UNIQUE (request_id, delivery_date),
          CHECK (billable_quantity > 0 AND unit_price >= 0),
          FOREIGN KEY (request_id) REFERENCES ServiceRequests(request_id)
        );
      ''');
      db.execute('''
        CREATE INDEX IF NOT EXISTS IX_DeliveryAttendances_Deadline
        ON DeliveryAttendances (attendance_status, confirmation_deadline);
      ''');

      // 11. Payments
      db.execute('''
        CREATE TABLE IF NOT EXISTS Payments (
          payment_id INTEGER PRIMARY KEY AUTOINCREMENT,
          request_id INTEGER NOT NULL,
          payment_type TEXT NOT NULL,
          billing_period_start TEXT,
          service_date TEXT,
          quantity REAL NOT NULL,
          unit_price REAL NOT NULL,
          amount REAL NOT NULL,
          amount_paid REAL NOT NULL DEFAULT 0,
          status TEXT NOT NULL DEFAULT 'Pending',
          payment_method TEXT DEFAULT 'Manual',
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          FOREIGN KEY (request_id) REFERENCES ServiceRequests(request_id)
        );
      ''');

      // 12. DeliveryRatings
      db.execute('''
        CREATE TABLE IF NOT EXISTS DeliveryRatings (
          rating_id INTEGER PRIMARY KEY AUTOINCREMENT,
          attendance_id INTEGER NOT NULL,
          request_id INTEGER NOT NULL,
          rater_user_id INTEGER NOT NULL,
          ratee_user_id INTEGER NOT NULL,
          rater_role TEXT NOT NULL CHECK (rater_role IN ('RESIDENT', 'PROVIDER')),
          stars INTEGER NOT NULL CHECK (stars BETWEEN 1 AND 5),
          comment TEXT,
          is_public INTEGER NOT NULL DEFAULT 1,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          CHECK (rater_user_id <> ratee_user_id),
          UNIQUE (attendance_id, rater_user_id),
          FOREIGN KEY (attendance_id) REFERENCES DeliveryAttendances(attendance_id),
          FOREIGN KEY (request_id) REFERENCES ServiceRequests(request_id),
          FOREIGN KEY (rater_user_id) REFERENCES Users(user_id),
          FOREIGN KEY (ratee_user_id) REFERENCES Users(user_id)
        );
      ''');
      db.execute('''
        CREATE INDEX IF NOT EXISTS IX_DeliveryRatings_Ratee
        ON DeliveryRatings (ratee_user_id, created_at DESC);
      ''');

      // 13. SubscriptionTerminationRequests
      db.execute('''
        CREATE TABLE IF NOT EXISTS SubscriptionTerminationRequests (
          termination_id INTEGER PRIMARY KEY AUTOINCREMENT,
          request_id INTEGER NOT NULL,
          initiator_user_id INTEGER NOT NULL,
          initiator_role TEXT NOT NULL,
          recipient_user_id INTEGER NOT NULL,
          recipient_role TEXT NOT NULL,
          reason TEXT NOT NULL,
          comment TEXT,
          is_public INTEGER NOT NULL DEFAULT 1,
          status TEXT NOT NULL DEFAULT 'Pending',
          paused_from_date TEXT NOT NULL,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          responded_at TEXT,
          responded_by_user_id INTEGER,
          FOREIGN KEY (request_id) REFERENCES ServiceRequests(request_id),
          FOREIGN KEY (initiator_user_id) REFERENCES Users(user_id),
          FOREIGN KEY (recipient_user_id) REFERENCES Users(user_id)
        );
      ''');

      // 14. TemporaryServicePauses
      db.execute('''
        CREATE TABLE IF NOT EXISTS TemporaryServicePauses (
          pause_id INTEGER PRIMARY KEY AUTOINCREMENT,
          request_id INTEGER NOT NULL,
          resident_id INTEGER NOT NULL,
          provider_user_id INTEGER NOT NULL,
          provider_offering_id INTEGER,
          pause_source TEXT NOT NULL CHECK (pause_source IN ('Resident', 'Provider')),
          from_date TEXT NOT NULL,
          to_date TEXT NOT NULL,
          status TEXT NOT NULL DEFAULT 'Active' CHECK (status IN ('Active', 'Resumed', 'Completed', 'Cancelled')),
          reason TEXT,
          created_by_user_id INTEGER NOT NULL,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          resumed_by_user_id INTEGER,
          resumed_at TEXT,
          actual_resume_date TEXT,
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          CHECK (to_date >= from_date),
          FOREIGN KEY (request_id) REFERENCES ServiceRequests(request_id)
        );
      ''');
      db.execute('''
        CREATE INDEX IF NOT EXISTS IX_TemporaryServicePauses_Req_Status
        ON TemporaryServicePauses (request_id, status, from_date, to_date);
      ''');
      db.execute('''
        CREATE INDEX IF NOT EXISTS IX_TemporaryServicePauses_Provider_Status
        ON TemporaryServicePauses (provider_user_id, status, from_date, to_date);
      ''');

      // 15. ResidentFriendRequests
      db.execute('''
        CREATE TABLE IF NOT EXISTS ResidentFriendRequests (
          friend_request_id INTEGER PRIMARY KEY AUTOINCREMENT,
          requester_user_id INTEGER NOT NULL,
          recipient_user_id INTEGER NOT NULL,
          status TEXT NOT NULL DEFAULT 'Pending',
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          responded_at TEXT,
          FOREIGN KEY (requester_user_id) REFERENCES Users(user_id),
          FOREIGN KEY (recipient_user_id) REFERENCES Users(user_id)
        );
      ''');

      // 16. ResidentNeighbourArrangements
      db.execute('''
        CREATE TABLE IF NOT EXISTS ResidentNeighbourArrangements (
          arrangement_id INTEGER PRIMARY KEY AUTOINCREMENT,
          requester_user_id INTEGER NOT NULL,
          recipient_user_id INTEGER NOT NULL,
          service_request_id INTEGER NOT NULL,
          service_date TEXT NOT NULL,
          shift_title TEXT,
          status TEXT NOT NULL DEFAULT 'Pending',
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          responded_at TEXT,
          FOREIGN KEY (requester_user_id) REFERENCES Users(user_id),
          FOREIGN KEY (recipient_user_id) REFERENCES Users(user_id),
          FOREIGN KEY (service_request_id) REFERENCES ServiceRequests(request_id)
        );
      ''');

      // 17. VisitMessages
      db.execute('''
        CREATE TABLE IF NOT EXISTS VisitMessages (
          message_id INTEGER PRIMARY KEY AUTOINCREMENT,
          request_id INTEGER NOT NULL,
          service_date TEXT NOT NULL,
          sender_id INTEGER NOT NULL,
          receiver_id INTEGER NOT NULL,
          message_text TEXT NOT NULL,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          FOREIGN KEY (request_id) REFERENCES ServiceRequests(request_id),
          FOREIGN KEY (sender_id) REFERENCES Users(user_id),
          FOREIGN KEY (receiver_id) REFERENCES Users(user_id)
        );
      ''');

      // 18. CurrentLocation
      db.execute('''
        CREATE TABLE IF NOT EXISTS CurrentLocation (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          provider_user_id INTEGER NOT NULL,
          latitude REAL NOT NULL,
          longitude REAL NOT NULL,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          FOREIGN KEY (provider_user_id) REFERENCES Users(user_id)
        );
      ''');

      // 19. ProviderLiveLocation
      db.execute('''
        CREATE TABLE IF NOT EXISTS ProviderLiveLocation (
          provider_user_id INTEGER PRIMARY KEY,
          latitude REAL NOT NULL,
          longitude REAL NOT NULL,
          accuracy REAL,
          heading REAL,
          speed REAL,
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          FOREIGN KEY (provider_user_id) REFERENCES Users(user_id)
        );
      ''');

      // 20. ProviderGeofenceState
      db.execute('''
        CREATE TABLE IF NOT EXISTS ProviderGeofenceState (
          provider_user_id INTEGER NOT NULL,
          resident_user_id INTEGER NOT NULL,
          request_id INTEGER NOT NULL,
          service_date TEXT NOT NULL,
          is_inside INTEGER NOT NULL DEFAULT 0 CHECK (is_inside IN (0, 1)),
          last_distance_meters INTEGER,
          last_transition_time TEXT,
          created_at TEXT NOT NULL DEFAULT (datetime('now')),
          updated_at TEXT NOT NULL DEFAULT (datetime('now')),
          PRIMARY KEY (provider_user_id, resident_user_id, request_id, service_date)
        );
      ''');

      // 21. AppSettings
      db.execute('''
        CREATE TABLE IF NOT EXISTS AppSettings (
          setting_id INTEGER PRIMARY KEY CHECK (setting_id = 1),
          reference_app_datetime_utc TEXT NOT NULL,
          server_updated_at_utc TEXT NOT NULL,
          timezone TEXT NOT NULL DEFAULT 'Asia/Karachi',
          version INTEGER NOT NULL DEFAULT 1,
          updated_by_user_id INTEGER,
          updated_by_role TEXT,
          updated_at TEXT NOT NULL DEFAULT (datetime('now'))
        );
      ''');

      // 22. ResidentOutOfStation
      db.execute('''
        CREATE TABLE IF NOT EXISTS ResidentOutOfStation (
          availability_id INTEGER PRIMARY KEY AUTOINCREMENT,
          resident_id INTEGER NOT NULL,
          start_date TEXT NOT NULL,
          end_date TEXT NOT NULL,
          status TEXT NOT NULL DEFAULT 'Active',
          FOREIGN KEY (resident_id) REFERENCES Users(user_id)
        );
      ''');

      // 23. ResidentGarbageSkipRequests
      db.execute('''
        CREATE TABLE IF NOT EXISTS ResidentGarbageSkipRequests (
          skip_request_id INTEGER PRIMARY KEY AUTOINCREMENT,
          resident_id INTEGER NOT NULL,
          service_request_id INTEGER NOT NULL,
          service_date TEXT NOT NULL,
          status TEXT NOT NULL DEFAULT 'Active',
          FOREIGN KEY (resident_id) REFERENCES Users(user_id),
          FOREIGN KEY (service_request_id) REFERENCES ServiceRequests(request_id)
        );
      ''');

      _seedInitialData(db);
      db.execute('COMMIT;');
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    }
  }

  void _seedInitialData(Database db) {
    final svcCount = (db.select('SELECT COUNT(*) AS cnt FROM Services;').first['cnt'] as int?) ?? 0;
    if (svcCount == 0) {
      db.execute("INSERT INTO Services (service_name) VALUES ('Milkman'), ('Garbage Collector'), ('Newspaper');");
    }

    final subCount = (db.select('SELECT COUNT(*) AS cnt FROM SubService;').first['cnt'] as int?) ?? 0;
    if (subCount == 0) {
      db.execute('''
        INSERT INTO SubService (name, service_name, unit) VALUES
        ('Milk', 'Milkman', 'liter'),
        ('Yogurt', 'Milkman', 'kg'),
        ('Butter', 'Milkman', 'pack'),
        ('Cheese', 'Milkman', 'pack'),
        ('Eggs', 'Milkman', 'dozen'),
        ('Bread', 'Milkman', 'loaf'),
        ('Daily Waste Collection', 'Garbage Collector', 'bag'),
        ('Recyclable Waste', 'Garbage Collector', 'bag'),
        ('Bulk Waste', 'Garbage Collector', 'visit'),
        ('Daily Newspaper', 'Newspaper', 'copy'),
        ('Weekly Magazine', 'Newspaper', 'copy'),
        ('Sunday Edition', 'Newspaper', 'copy');
      ''');
    }

    final appSetCount = (db.select('SELECT COUNT(*) AS cnt FROM AppSettings WHERE setting_id = 1;').first['cnt'] as int?) ?? 0;
    if (appSetCount == 0) {
      final nowIso = DateTime.now().toUtc().toIso8601String();
      db.execute(
        '''
        INSERT INTO AppSettings (
          setting_id, reference_app_datetime_utc, server_updated_at_utc,
          timezone, version, updated_by_user_id, updated_by_role, updated_at
        ) VALUES (1, ?, ?, 'Asia/Karachi', 1, NULL, 'SYSTEM', ?);
        ''',
        [nowIso, nowIso, nowIso],
      );
    }
  }

  /// Table order for foreign-key-safe full backup export & restore.
  static const List<String> backupTableOrder = [
    'Users',
    'Addresses',
    'Services',
    'SubService',
    'ServiceProviders',
    'ProviderShift',
    'ServiceProviderDetail',
    'ServiceRequests',
    'Notifications',
    'Payments',
    'DeliveryAttendances',
    'DeliveryRatings',
    'SubscriptionTerminationRequests',
    'TemporaryServicePauses',
    'ResidentFriendRequests',
    'ResidentNeighbourArrangements',
    'VisitMessages',
    'CurrentLocation',
    'ProviderLiveLocation',
    'ProviderGeofenceState',
    'AppSettings',
    'ResidentOutOfStation',
    'ResidentGarbageSkipRequests',
    'AdSettings',
    'AdvertisementRequests',
    'AdvertisementPayments',
    'AdvertisementDailyViews',
    'VirtualWallets',
    'VirtualWalletTransactions',
    'Complaints',
    'ComplaintStatusHistory',
    'EmergencyContacts',
    'ServicePriceRevisions',
    'AlternativeProductSuggestions',
    'Announcements',
  ];

  /// Exports the entire SQLite database as a JSON string for external backup
  /// (survives app uninstall/reinstall when saved by user to external storage).
  String exportBackupJson() {
    final db = database;
    if (_dbPath != ':memory:') {
      try {
        db.execute('PRAGMA wal_checkpoint(PASSIVE);');
      } catch (_) {}
    }
    final tables = <String, List<Map<String, dynamic>>>{};
    final recordCounts = <String, int>{};
    for (final table in backupTableOrder) {
      final res = db.select('SELECT * FROM $table;');
      final list = res.map((r) => Map<String, dynamic>.from(r)).toList();
      tables[table] = list;
      recordCounts[table] = list.length;
    }
    final mediaFiles = <String, String>{};
    final usersList = tables['Users'] ?? const [];
    for (final u in usersList) {
      final imgPath = u['user_image']?.toString();
      if (imgPath == null || imgPath.trim().isEmpty) continue;
      final localPath = LocalMediaHelper.resolveLocalPathSync(imgPath);
      if (localPath == null) continue;
      final f = File(localPath);
      if (f.existsSync()) {
        try {
          mediaFiles[p.basename(localPath)] = base64Encode(f.readAsBytesSync());
        } catch (_) {}
      }
    }
    return jsonEncode({
      'format': 'daily_visitor_sqlite_backup',
      'schema_version': currentSchemaVersion,
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'record_counts': recordCounts,
      'tables': tables,
      if (mediaFiles.isNotEmpty) 'media_files': mediaFiles,
    });
  }

  /// Restores a full database backup from [backupJson] atomically, preserving
  /// foreign-key integrity and verifying `PRAGMA foreign_key_check`.
  void restoreBackupJson(String backupJson) {
    final decoded = jsonDecode(backupJson);
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != 'daily_visitor_sqlite_backup' ||
        decoded['tables'] is! Map) {
      throw const FormatException('Invalid Daily Visitor backup file.');
    }
    final tablesMap = Map<String, dynamic>.from(decoded['tables'] as Map);
    final db = database;

    db.execute('PRAGMA foreign_keys = OFF;');
    db.execute('BEGIN IMMEDIATE;');
    try {
      for (final table in backupTableOrder.reversed) {
        db.execute('DELETE FROM $table;');
      }
      for (final table in backupTableOrder) {
        final rows = tablesMap[table];
        if (rows is! List || rows.isEmpty) continue;
        for (final rawRow in rows) {
          if (rawRow is! Map) continue;
          final row = Map<String, dynamic>.from(rawRow);
          if (row.isEmpty) continue;
          final cols = row.keys.toList();
          final placeholders = List.filled(cols.length, '?').join(', ');
          final values = cols.map((c) => row[c]).toList();
          db.execute(
            'INSERT INTO $table (${cols.join(', ')}) VALUES ($placeholders);',
            values,
          );
        }
      }
      final fkViolations = db.select('PRAGMA foreign_key_check;');
      if (fkViolations.isNotEmpty) {
        throw StateError('Foreign key violation detected during backup restore.');
      }
      _migrateV2HashExistingPasswordsInTx(db);
      db.execute('COMMIT;');
      if (decoded['media_files'] is Map) {
        final mediaMap = Map<String, dynamic>.from(decoded['media_files'] as Map);
        for (final entry in mediaMap.entries) {
          final targetPath = LocalMediaHelper.resolveLocalPathSync(entry.key);
          if (targetPath == null) continue;
          try {
            final f = File(targetPath);
            if (!f.parent.existsSync()) f.parent.createSync(recursive: true);
            f.writeAsBytesSync(base64Decode(entry.value.toString()), flush: true);
          } catch (_) {}
        }
      }
    } catch (e) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
      rethrow;
    } finally {
      db.execute('PRAGMA foreign_keys = ON;');
    }
  }
}

class LocalBackupService {
  LocalBackupService._();
  static final LocalBackupService instance = LocalBackupService._();

  Future<Directory> getDefaultBackupDirectory() async {
    try {
      final downloads = await getDownloadsDirectory();
      if (downloads != null && downloads.existsSync()) {
        final dir = Directory(p.join(downloads.path, 'DailyVisitorBackups'));
        if (!dir.existsSync()) dir.createSync(recursive: true);
        return dir;
      }
    } catch (_) {}

    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'DailyVisitorBackups'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// Exports all SQLite tables to an external JSON backup file and returns its path.
  Future<String> exportBackup({String? customFilePath}) async {
    await LocalDatabaseManager.instance.getDatabase();
    final jsonString = LocalDatabaseManager.instance.exportBackupJson();

    final String targetPath;
    if (customFilePath != null && customFilePath.trim().isNotEmpty) {
      targetPath = customFilePath.trim();
    } else {
      final dir = await getDefaultBackupDirectory();
      final ts = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .split('.')
          .first;
      targetPath = p.join(dir.path, 'daily_visitor_backup_$ts.json');
    }

    final file = File(targetPath);
    if (!file.parent.existsSync()) {
      file.parent.createSync(recursive: true);
    }
    await file.writeAsString(jsonString, flush: true);
    return file.path;
  }

  /// Lists available `.json` backup files in the default backup directory,
  /// newest first.
  Future<List<File>> listAvailableBackups() async {
    final dir = await getDefaultBackupDirectory();
    if (!dir.existsSync()) return const [];
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.json'))
        .toList();
    files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    return files;
  }

  /// Restores all tables from a local JSON backup file into the active SQLite
  /// database atomically, preserving foreign keys.
  Future<Map<String, int>> restoreBackup(String sourceFilePath) async {
    final file = File(sourceFilePath);
    if (!file.existsSync()) {
      throw FileSystemException('Backup file not found', sourceFilePath);
    }
    final raw = await file.readAsString();
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic> || decoded['tables'] is! Map) {
      throw const FormatException('Invalid backup JSON format');
    }
    await LocalDatabaseManager.instance.getDatabase();
    LocalDatabaseManager.instance.restoreBackupJson(raw);
    final counts = <String, int>{};
    final tables = decoded['tables'] as Map;
    tables.forEach((k, v) {
      if (v is List) {
        counts[k.toString()] = v.length;
      }
    });
    return counts;
  }
}
