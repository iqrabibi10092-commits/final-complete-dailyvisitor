import 'package:flutter/foundation.dart';

import '../models/user_model.dart';

UserModel? currentUser;

/// Incremented whenever the signed-in user's profile (including profile image) changes,
/// allowing Resident and Provider dashboards to refresh immediately without re-login.
final ValueNotifier<int> profileUpdateNotifier = ValueNotifier<int>(0);

void updateCurrentUserImage(String? newImagePath) {
  if (currentUser != null) {
    currentUser!.userImage = newImagePath;
  }
  profileUpdateNotifier.value++;
}

