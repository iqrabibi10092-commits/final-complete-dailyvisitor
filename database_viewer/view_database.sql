-- =============================================================================
-- Daily Visitor – SQLite Database Inspection & Query File
-- =============================================================================
-- Target Database:
--   - Windows Desktop App : C:\Users\<USER>\Documents\daily_visitor.db
--   - Android App (pulled): database_viewer\daily_visitor.db (via refresh_db.ps1)
--
-- How to run in VS Code (using alexcvzz.vscode-sqlite):
--   1. Open Command Palette (Ctrl+Shift+P) -> "SQLite: Open Database"
--   2. Choose your live daily_visitor.db file.
--   3. Highlight any query below -> Right-click -> "Run Selected Query"
--      (or "Run Query" to run the query under the cursor).
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. DATABASE INTEGRITY & VERSION CHECKS
-- -----------------------------------------------------------------------------
PRAGMA foreign_keys;
SELECT * FROM pragma_user_version;
SELECT * FROM pragma_integrity_check;
SELECT * FROM pragma_foreign_key_check;

-- -----------------------------------------------------------------------------
-- 2. LIST ALL SQLITE TABLES & INDEXES
-- -----------------------------------------------------------------------------
SELECT type, name, tbl_name
FROM sqlite_master
WHERE type IN ('table', 'index')
  AND name NOT LIKE 'sqlite_%'
ORDER BY type, name;

-- -----------------------------------------------------------------------------
-- 3. VIEW ALL TABLE NAMES AND FULL CREATE SCHEMAS
-- -----------------------------------------------------------------------------
SELECT name AS table_name, sql AS create_statement
FROM sqlite_master
WHERE type = 'table'
  AND name NOT LIKE 'sqlite_%'
ORDER BY name;

-- -----------------------------------------------------------------------------
-- 4. TOTAL RECORD COUNTS IN EVERY TABLE (ALL 23 TABLES)
-- -----------------------------------------------------------------------------
SELECT 'Users' AS table_name, COUNT(*) AS record_count FROM Users
UNION ALL SELECT 'Addresses', COUNT(*) FROM Addresses
UNION ALL SELECT 'Services', COUNT(*) FROM Services
UNION ALL SELECT 'SubService', COUNT(*) FROM SubService
UNION ALL SELECT 'ServiceProviders', COUNT(*) FROM ServiceProviders
UNION ALL SELECT 'ProviderShift', COUNT(*) FROM ProviderShift
UNION ALL SELECT 'ServiceProviderDetail', COUNT(*) FROM ServiceProviderDetail
UNION ALL SELECT 'ServiceRequests', COUNT(*) FROM ServiceRequests
UNION ALL SELECT 'Notifications', COUNT(*) FROM Notifications
UNION ALL SELECT 'Payments', COUNT(*) FROM Payments
UNION ALL SELECT 'DeliveryAttendances', COUNT(*) FROM DeliveryAttendances
UNION ALL SELECT 'DeliveryRatings', COUNT(*) FROM DeliveryRatings
UNION ALL SELECT 'SubscriptionTerminationRequests', COUNT(*) FROM SubscriptionTerminationRequests
UNION ALL SELECT 'TemporaryServicePauses', COUNT(*) FROM TemporaryServicePauses
UNION ALL SELECT 'ResidentFriendRequests', COUNT(*) FROM ResidentFriendRequests
UNION ALL SELECT 'ResidentNeighbourArrangements', COUNT(*) FROM ResidentNeighbourArrangements
UNION ALL SELECT 'VisitMessages', COUNT(*) FROM VisitMessages
UNION ALL SELECT 'CurrentLocation', COUNT(*) FROM CurrentLocation
UNION ALL SELECT 'ProviderLiveLocation', COUNT(*) FROM ProviderLiveLocation
UNION ALL SELECT 'ProviderGeofenceState', COUNT(*) FROM ProviderGeofenceState
UNION ALL SELECT 'AppSettings', COUNT(*) FROM AppSettings
UNION ALL SELECT 'ResidentOutOfStation', COUNT(*) FROM ResidentOutOfStation
UNION ALL SELECT 'ResidentGarbageSkipRequests', COUNT(*) FROM ResidentGarbageSkipRequests;

-- -----------------------------------------------------------------------------
-- 5. VIEW FOREIGN KEY RELATIONSHIPS
-- -----------------------------------------------------------------------------
PRAGMA foreign_key_list('Addresses');
SELECT * FROM pragma_foreign_key_list('ServiceProviders');
PRAGMA foreign_key_list('ProviderShift');
PRAGMA foreign_key_list('ServiceProviderDetail');
PRAGMA foreign_key_list('ServiceRequests');
PRAGMA foreign_key_list('Notifications');
PRAGMA foreign_key_list('Payments');
PRAGMA foreign_key_list('DeliveryAttendances');
PRAGMA foreign_key_list('DeliveryRatings');
PRAGMA foreign_key_list('SubscriptionTerminationRequests');
PRAGMA foreign_key_list('TemporaryServicePauses');
PRAGMA foreign_key_list('ResidentFriendRequests');
PRAGMA foreign_key_list('ResidentNeighbourArrangements');
PRAGMA foreign_key_list('VisitMessages');
PRAGMA foreign_key_list('CurrentLocation');
PRAGMA foreign_key_list('ProviderLiveLocation');
PRAGMA foreign_key_list('ProviderGeofenceState');
PRAGMA foreign_key_list('ResidentOutOfStation');
PRAGMA foreign_key_list('ResidentGarbageSkipRequests');

-- -----------------------------------------------------------------------------
-- 6. VIEW ACTUAL RECORDS FROM EVERY TABLE
-- -----------------------------------------------------------------------------
SELECT * FROM Users ORDER BY user_id DESC;
SELECT * FROM Addresses ORDER BY address_id DESC;
SELECT * FROM Services ORDER BY service_id;
SELECT * FROM SubService ORDER BY Id;
SELECT * FROM ServiceProviders ORDER BY provider_id DESC;
SELECT * FROM ProviderShift ORDER BY provider_id, shift_id;
SELECT * FROM ServiceProviderDetail ORDER BY detail_id DESC;
SELECT * FROM ServiceRequests ORDER BY request_id DESC;
SELECT * FROM Notifications ORDER BY notification_id DESC;
SELECT * FROM Payments ORDER BY payment_id DESC;
SELECT * FROM DeliveryAttendances ORDER BY attendance_id DESC;
SELECT * FROM DeliveryRatings ORDER BY rating_id DESC;
SELECT * FROM SubscriptionTerminationRequests ORDER BY termination_id DESC;
SELECT * FROM TemporaryServicePauses ORDER BY pause_id DESC;
SELECT * FROM ResidentFriendRequests ORDER BY friend_request_id DESC;
SELECT * FROM ResidentNeighbourArrangements ORDER BY arrangement_id DESC;
SELECT * FROM VisitMessages ORDER BY message_id DESC;
SELECT * FROM CurrentLocation ORDER BY id DESC;
SELECT * FROM ProviderLiveLocation ORDER BY updated_at DESC;
SELECT * FROM ProviderGeofenceState ORDER BY updated_at DESC;
SELECT * FROM AppSettings;
SELECT * FROM ResidentOutOfStation ORDER BY availability_id DESC;
SELECT * FROM ResidentGarbageSkipRequests ORDER BY skip_request_id DESC;

-- -----------------------------------------------------------------------------
-- 7. USEFUL JOINED INSPECTION QUERIES
-- -----------------------------------------------------------------------------

-- Active Subscriptions with Resident & Provider names
SELECT
  sr.request_id,
  sr.status,
  sr.start_date,
  u_res.user_name AS resident_name,
  u_prov.user_name AS provider_name,
  sub.name AS service_item,
  sr.service_price,
  sr.price_unit
FROM ServiceRequests sr
JOIN Users u_res ON sr.resident_id = u_res.user_id
JOIN ServiceProviders sp ON (sr.provider_id = sp.provider_id OR sr.provider_id = sp.user_id)
JOIN Users u_prov ON sp.user_id = u_prov.user_id
JOIN SubService sub ON sr.sub_service_id = sub.Id
ORDER BY sr.request_id DESC;

-- Attendance & Payment Summary
SELECT
  da.attendance_id,
  da.delivery_date,
  da.service_name,
  da.attendance_status,
  da.billable_quantity,
  da.unit_price,
  p.status AS payment_status,
  p.amount AS total_amount
FROM DeliveryAttendances da
LEFT JOIN Payments p ON da.payment_id = p.payment_id
ORDER BY da.delivery_date DESC, da.attendance_id DESC;





SELECT * FROM Addresses;
SELECT * FROM Services;
SELECT * FROM SubService;
SELECT * FROM ServiceProviders;
SELECT * FROM ServiceRequests;
SELECT * FROM Notifications;
SELECT * FROM Payments;
SELECT * FROM DeliveryAttendances;
SELECT * FROM Users;