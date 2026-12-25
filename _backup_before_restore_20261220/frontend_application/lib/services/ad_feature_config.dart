import 'package:flutter/foundation.dart';

/// FYP Advertisement Task:
/// true  = Enable Admin and Advertisement features.
/// false = Disable Admin and Advertisement features.
/// Existing Resident/Provider features remain unchanged.
///
/// Note: This is a compile-time code switch (no in-app toggle button).
/// After changing this value, rebuild/restart the app for it to take effect.
///
/// Turning this false does NOT delete any database records, and active
/// campaign expiry dates continue naturally.
const bool enableAdvertisementFeature = false;

/// NOTE: These credentials are strictly for local offline FYP demonstration only.
/// Do NOT use real/personal passwords or commit production secrets here.
const String kFypDemoAdminEmail = 'admin@dailyvisitor.demo';
const String kFypDemoAdminPassword = 'AdminDemo@123';

bool? _testOverrideEnableAdvertisementFeature;

/// Effective flag used across the app and local backend.
/// In production this always equals [enableAdvertisementFeature].
bool get isAdsFeatureEnabled =>
    _testOverrideEnableAdvertisementFeature ?? enableAdvertisementFeature;

/// For automated tests ONLY so both `true` and `false` configurations can be
/// verified without modifying source code on disk.
@visibleForTesting
void debugSetAdvertisementFeatureOverride(bool? enabled) {
  _testOverrideEnableAdvertisementFeature = enabled;
}
