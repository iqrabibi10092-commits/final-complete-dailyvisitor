-- ============================================================================
-- Daily Visitor - Single SQLite Query File
-- ============================================================================
-- Run from frontend_application terminal:
--   .\database_viewer\database_manager.ps1
--
-- Add your own SELECT / INSERT / UPDATE / DELETE queries in Section 5 below.
-- Note: INSERT / UPDATE / DELETE require explicit confirmation before modifying
-- the live phone database (pass -PushToPhone to apply to the phone).
-- ============================================================================

-- 1. LIST ALL TABLES
SELECT name AS table_name
FROM sqlite_master
WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
ORDER BY name;

-- 2. SCHEMA & FOREIGN KEYS (examples - edit table name as needed)
PRAGMA table_info(Users);
PRAGMA foreign_key_list(ServiceProviders);

-- 3. ROW COUNTS (ALL 23 TABLES)
SELECT 'Addresses' AS table_name, COUNT(*) AS row_count FROM Addresses
UNION ALL SELECT 'AppSettings', COUNT(*) FROM AppSettings
UNION ALL SELECT 'CurrentLocation', COUNT(*) FROM CurrentLocation
UNION ALL SELECT 'DeliveryAttendances', COUNT(*) FROM DeliveryAttendances
UNION ALL SELECT 'DeliveryRatings', COUNT(*) FROM DeliveryRatings
UNION ALL SELECT 'Notifications', COUNT(*) FROM Notifications
UNION ALL SELECT 'Payments', COUNT(*) FROM Payments
UNION ALL SELECT 'ProviderGeofenceState', COUNT(*) FROM ProviderGeofenceState
UNION ALL SELECT 'ProviderLiveLocation', COUNT(*) FROM ProviderLiveLocation
UNION ALL SELECT 'ProviderShift', COUNT(*) FROM ProviderShift
UNION ALL SELECT 'ResidentFriendRequests', COUNT(*) FROM ResidentFriendRequests
UNION ALL SELECT 'ResidentGarbageSkipRequests', COUNT(*) FROM ResidentGarbageSkipRequests
UNION ALL SELECT 'ResidentNeighbourArrangements', COUNT(*) FROM ResidentNeighbourArrangements
UNION ALL SELECT 'ResidentOutOfStation', COUNT(*) FROM ResidentOutOfStation
UNION ALL SELECT 'ServiceProviderDetail', COUNT(*) FROM ServiceProviderDetail
UNION ALL SELECT 'ServiceProviders', COUNT(*) FROM ServiceProviders
UNION ALL SELECT 'ServiceRequests', COUNT(*) FROM ServiceRequests
UNION ALL SELECT 'Services', COUNT(*) FROM Services
UNION ALL SELECT 'SubService', COUNT(*) FROM SubService
UNION ALL SELECT 'SubscriptionTerminationRequests', COUNT(*) FROM SubscriptionTerminationRequests
UNION ALL SELECT 'TemporaryServicePauses', COUNT(*) FROM TemporaryServicePauses
UNION ALL SELECT 'Users', COUNT(*) FROM Users
UNION ALL SELECT 'VisitMessages', COUNT(*) FROM VisitMessages;

-- 4. INTEGRITY & FOREIGN KEY CHECK
PRAGMA integrity_check;
PRAGMA foreign_key_check;

-- 5. ACTUAL RECORDS & CUSTOM QUERIES (Add your own queries below)
SELECT user_id, user_name, user_email, contact_no, role, service_name FROM Users ORDER BY user_id;
SELECT address_id, user_id, title, area, city, latitude, longitude FROM Addresses ORDER BY address_id;
SELECT provider_id, user_id, subservice_id, unit_price, service_radius_km, is_active FROM ServiceProviders ORDER BY provider_id;
SELECT shift_id, provider_id, title, from_time, to_time FROM ProviderShift ORDER BY shift_id;
SELECT detail_id, provider_id, day_title, shift_id FROM ServiceProviderDetail ORDER BY detail_id;
SELECT request_id, resident_id, provider_id, sub_service_id, status, from_time, to_time FROM ServiceRequests ORDER BY request_id;
