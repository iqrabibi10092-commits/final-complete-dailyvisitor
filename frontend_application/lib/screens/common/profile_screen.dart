import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../local_backend/db_manager.dart';
import '../../models/user_model.dart';
import '../../services/api_service.dart';
import '../../services/global.dart';
import '../../widgets/emergency_contact_card.dart';
import '../../widgets/profile_avatar.dart';
import '../../widgets/user_reputation_sheet.dart';

const int maxProfileImageBytes = 5 * 1024 * 1024; // 5 MB
const List<String> allowedProfileImageExtensions = ['.jpg', '.jpeg', '.png'];

class PickedProfileImageData {
  final XFile file;
  final Uint8List bytes;
  final String filename;

  const PickedProfileImageData({
    required this.file,
    required this.bytes,
    required this.filename,
  });
}

String? validateProfileImageExtension(String fileNameOrPath, {String? mimeType}) {
  final lower = fileNameOrPath.trim().toLowerCase();
  if (lower.isNotEmpty) {
    final hasAllowedExt = allowedProfileImageExtensions.any(lower.endsWith);
    if (hasAllowedExt) return null;
    // Allow if extension is absent (e.g. content/blob URI) and mimeType is image/jpeg or image/png
    final mime = (mimeType ?? '').toLowerCase();
    if (!lower.contains('.') &&
        (mime == 'image/jpeg' || mime == 'image/jpg' || mime == 'image/png')) {
      return null;
    }
    return 'Please select a valid JPG, JPEG, or PNG image.';
  }

  final mime = (mimeType ?? '').toLowerCase();
  if (mime == 'image/jpeg' || mime == 'image/jpg' || mime == 'image/png') {
    return null;
  }
  return 'Please select a valid JPG, JPEG, or PNG image.';
}

Future<PickedProfileImageData> readAndValidateProfileImage(XFile picked) async {
  final nameToValidate = picked.name.isNotEmpty ? picked.name : picked.path;
  final extError = validateProfileImageExtension(
    nameToValidate,
    mimeType: picked.mimeType,
  );
  if (extError != null) {
    throw Exception(extError);
  }

  final bytes = await picked.readAsBytes();
  if (bytes.isEmpty) {
    throw Exception('Selected image file appears empty.');
  }
  if (bytes.length > maxProfileImageBytes) {
    throw Exception('Image size exceeds the 5 MB limit. Please choose a smaller image.');
  }

  final filename = picked.name.isNotEmpty
      ? picked.name
      : 'profile_${DateTime.now().millisecondsSinceEpoch}.jpg';

  return PickedProfileImageData(
    file: picked,
    bytes: bytes,
    filename: filename,
  );
}

Future<XFile?> pickCompressedProfileImage(
  ImageSource source, {
  ImagePicker? picker,
}) async {
  final activePicker = picker ?? ImagePicker();
  return activePicker.pickImage(
    source: source,
    imageQuality: 80,
    maxWidth: 1024,
    maxHeight: 1024,
  );
}

typedef ProfileFetchFn = Future<dynamic> Function(String endpoint);
typedef ProfileUploadFn = Future<dynamic> Function({
  required int userId,
  required XFile file,
  required Uint8List bytes,
  required String filename,
});
typedef ProfileDeleteFn = Future<dynamic> Function(int userId);
typedef ProfilePickImageFn = Future<XFile?> Function(ImageSource source);

/// Unified Profile & Profile Picture management screen shared by Residents and Providers.
class ProfileScreen extends StatefulWidget {
  final ProfileFetchFn? apiGet;
  final ProfileUploadFn? uploadImageFn;
  final ProfileDeleteFn? deleteImageFn;
  final ProfilePickImageFn? pickImageFn;

  const ProfileScreen({
    super.key,
    this.apiGet,
    this.uploadImageFn,
    this.deleteImageFn,
    this.pickImageFn,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  PickedProfileImageData? _pendingImage;
  bool _isLoadingProfile = false;
  bool _isSaving = false;
  String? _errorMessage;
  double _avgRating = 0.0;
  int _totalRatings = 0;
  String? _latestReviewComment;
  int _discontinuationCount = 0;

  @override
  void initState() {
    super.initState();
    _refreshUserProfile();
    _loadReputationSummary();
  }

  Future<void> _loadReputationSummary() async {
    final userId = currentUser?.userId;
    if (userId == null) return;
    try {
      final getter = widget.apiGet ??
          (String endpoint) => ApiService.get(endpoint);
      final res = await getter('/api/ratings/user/$userId');
      if (!mounted || res is! Map) return;
      final rep = res['reputation'] is Map ? res['reputation'] as Map : const {};
      final reviews = res['reviews'] is List ? res['reviews'] as List : const [];
      final discont = res['discontinuation_feedback'] is List
          ? res['discontinuation_feedback'] as List
          : const [];
      String? latestComment;
      for (final r in reviews) {
        if (r is Map && (r['comment'] ?? '').toString().trim().isNotEmpty) {
          latestComment = r['comment'].toString().trim();
          break;
        }
      }
      setState(() {
        _avgRating =
            double.tryParse(rep['average_rating']?.toString() ?? '0') ?? 0.0;
        _totalRatings =
            int.tryParse(rep['total_ratings']?.toString() ?? '0') ?? 0;
        _latestReviewComment = latestComment;
        _discontinuationCount = discont.length;
      });
    } catch (_) {
      // Keep default summary if offline/mocked
    }
  }

  Future<void> _refreshUserProfile() async {
    final userId = currentUser?.userId;
    if (userId == null) return;

    setState(() {
      _isLoadingProfile = true;
    });

    try {
      final getter = widget.apiGet ??
          (String endpoint) => ApiService.get(endpoint);
      final res = await getter('/api/auth/profile/$userId');
      if (!mounted) return;
      if (res is Map && res['user'] is Map) {
        final userMap = Map<String, dynamic>.from(res['user'] as Map);
        final fetched = UserModel.fromJson(userMap);
        final savedFlag = currentUser?.hasSavedLocation;
        fetched.hasSavedLocation = fetched.hasSavedLocation ?? savedFlag;
        currentUser = fetched;
        profileUpdateNotifier.value++;
      }
    } catch (_) {
      // Keep cached currentUser cleanly if offline/transient error
    } finally {
      if (mounted) {
        setState(() {
          _isLoadingProfile = false;
        });
      }
    }
  }

  Future<void> _pickImage(ImageSource source) async {
    if (_isSaving) return;
    setState(() {
      _errorMessage = null;
    });

    try {
      final XFile? picked = widget.pickImageFn != null
          ? await widget.pickImageFn!(source)
          : await pickCompressedProfileImage(source);

      if (picked == null) return;

      final validated = await readAndValidateProfileImage(picked);
      if (!mounted) return;

      setState(() {
        _pendingImage = validated;
      });
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().replaceFirst('Exception: ', '');
      setState(() {
        _errorMessage = msg;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: Colors.red.shade700),
      );
    }
  }

  Future<void> _savePendingImage() async {
    final userId = currentUser?.userId;
    final pending = _pendingImage;
    if (userId == null || pending == null || _isSaving) return;

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      dynamic res;
      if (widget.uploadImageFn != null) {
        res = await widget.uploadImageFn!(
          userId: userId,
          file: pending.file,
          bytes: pending.bytes,
          filename: pending.filename,
        );
      } else {
        res = await ApiService.postWithImage(
          '/api/auth/profile/$userId/image',
          fields: {'user_id': userId.toString()},
          headers: {'x-user-id': userId.toString()},
          image: kIsWeb ? null : File(pending.file.path),
          imageBytes: pending.bytes,
          imageFilename: pending.filename,
          imageFieldName: 'user_image',
        );
      }

      String? updatedUrl;
      if (res is Map) {
        updatedUrl = res['user_image']?.toString();
        if ((updatedUrl == null || updatedUrl.isEmpty) && res['user'] is Map) {
          updatedUrl = res['user']['user_image']?.toString();
        }
      }

      updateCurrentUserImage(updatedUrl);

      if (!mounted) return;
      setState(() {
        _pendingImage = null;
        _isSaving = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Profile picture updated successfully.'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().replaceFirst('Exception: ', '');
      setState(() {
        _isSaving = false;
        _errorMessage = msg;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: Colors.red.shade700),
      );
    }
  }

  Future<void> _removeCurrentImage() async {
    final userId = currentUser?.userId;
    if (userId == null || _isSaving) return;

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      if (widget.deleteImageFn != null) {
        await widget.deleteImageFn!(userId);
      } else {
        await ApiService.delete(
          '/api/auth/profile/$userId/image',
          headers: {'x-user-id': userId.toString()},
        );
      }

      updateCurrentUserImage(null);
      if (!mounted) return;
      setState(() {
        _pendingImage = null;
        _isSaving = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Profile picture removed.'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().replaceFirst('Exception: ', '');
      setState(() {
        _isSaving = false;
        _errorMessage = msg;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: Colors.red.shade700),
      );
    }
  }

  Widget _buildAvatarPreview() {
    if (_pendingImage != null) {
      return Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: Colors.blue, width: 3),
        ),
        child: ClipOval(
          child: Image.memory(
            _pendingImage!.bytes,
            width: 120,
            height: 120,
            fit: BoxFit.cover,
          ),
        ),
      );
    }

    return ProfileAvatar(
      imageUrl: currentUser?.userImage,
      name: currentUser?.userName,
      radius: 60,
      border: BorderSide(color: Colors.blue.shade200, width: 2.5),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = currentUser;
    final roleUpper = (user?.role ?? '').toUpperCase();
    final roleLabel = roleUpper == 'PROVIDER' ? 'Service Provider' : 'Resident';
    final hasExistingImage =
        ApiService.resolveMediaUrl(user?.userImage) != null;

    return Scaffold(
      backgroundColor: Colors.grey.shade50,
      appBar: AppBar(
        title: const Text(
          'My Profile',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
      ),
      body: ValueListenableBuilder<int>(
        valueListenable: profileUpdateNotifier,
        builder: (context, _, __) {
          final current = currentUser;
          return SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_isLoadingProfile)
                  const LinearProgressIndicator(minHeight: 2),
                Card(
                  elevation: 1,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      children: [
                        Stack(
                          alignment: Alignment.center,
                          children: [
                            _buildAvatarPreview(),
                            if (_isSaving)
                              Container(
                                width: 120,
                                height: 120,
                                decoration: BoxDecoration(
                                  color: Colors.black38,
                                  shape: BoxShape.circle,
                                ),
                                child: const Center(
                                  child: CircularProgressIndicator(
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        if (_pendingImage != null) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.blue.shade50,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              'Preview — tap Save Picture to apply',
                              style: TextStyle(
                                color: Colors.blue.shade800,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: _isSaving
                                      ? null
                                      : () {
                                          setState(() {
                                            _pendingImage = null;
                                            _errorMessage = null;
                                          });
                                        },
                                  child: const Text('Cancel'),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: ElevatedButton.icon(
                                  onPressed: _isSaving ? null : _savePendingImage,
                                  icon: _isSaving
                                      ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                      : const Icon(Icons.check_rounded),
                                  label: Text(
                                    _isSaving ? 'Saving...' : 'Save Picture',
                                  ),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.blue,
                                    foregroundColor: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ] else ...[
                          Text(
                            current?.userName ?? 'Daily Visitor User',
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.blue.shade50,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              roleUpper == 'PROVIDER' &&
                                      (current?.serviceName ?? '').isNotEmpty
                                  ? '$roleLabel • ${current!.serviceName}'
                                  : roleLabel,
                              style: TextStyle(
                                color: Colors.blue.shade700,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Expanded(
                                child: ElevatedButton.icon(
                                  onPressed: _isSaving
                                      ? null
                                      : () => _pickImage(ImageSource.gallery),
                                  icon: const Icon(Icons.photo_library_outlined),
                                  label: const Text('Gallery'),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.blue,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 12,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: _isSaving
                                      ? null
                                      : () => _pickImage(ImageSource.camera),
                                  icon: const Icon(Icons.camera_alt_outlined),
                                  label: const Text('Camera'),
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 12,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (hasExistingImage) ...[
                            const SizedBox(height: 8),
                            TextButton.icon(
                              onPressed:
                                  _isSaving ? null : _removeCurrentImage,
                              icon: Icon(
                                Icons.delete_outline,
                                color: Colors.red.shade600,
                                size: 18,
                              ),
                              label: Text(
                                'Remove Profile Picture',
                                style: TextStyle(color: Colors.red.shade600),
                              ),
                            ),
                          ],
                        ],
                        if (_errorMessage != null) ...[
                          const SizedBox(height: 10),
                          Text(
                            _errorMessage!,
                            style: TextStyle(
                              color: Colors.red.shade700,
                              fontSize: 13,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Card(
                  elevation: 1,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Account Information',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 12),
                        _infoTile(
                          Icons.person_outline,
                          'Full Name',
                          current?.userName ?? '-',
                        ),
                        const Divider(height: 16),
                        _infoTile(
                          Icons.email_outlined,
                          'Email',
                          current?.userEmail ?? '-',
                        ),
                        const Divider(height: 16),
                        _infoTile(
                          Icons.phone_outlined,
                          'Contact No',
                          current?.contactNo ?? '-',
                        ),
                        if ((current?.gender ?? '').isNotEmpty) ...[
                          const Divider(height: 16),
                          _infoTile(
                            Icons.badge_outlined,
                            'Gender',
                            current!.gender!,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Card(
                  elevation: 1,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.star_rounded, color: Colors.amber.shade700),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'My Reputation & Feedback',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.amber.shade50,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.amber.shade200),
                              ),
                              child: Text(
                                _totalRatings > 0
                                    ? '★ ${_avgRating.toStringAsFixed(1)} ($_totalRatings)'
                                    : 'No ratings yet',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.amber.shade900,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if ((_latestReviewComment ?? '').isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text(
                            'Latest review: "$_latestReviewComment"',
                            style: TextStyle(
                              fontSize: 13,
                              fontStyle: FontStyle.italic,
                              color: Colors.grey.shade700,
                            ),
                          ),
                        ],
                        if (_discontinuationCount > 0) ...[
                          const SizedBox(height: 6),
                          Text(
                            'Discontinuation feedback records: $_discontinuationCount (separate from star rating)',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.red.shade700,
                            ),
                          ),
                        ],
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: current?.userId == null
                                ? null
                                : () => showUserReputationSheet(
                                      context,
                                      userId: current!.userId!,
                                      userName: current.userName,
                                      userImage: current.userImage,
                                      roleLabel: roleLabel,
                                    ),
                            icon: const Icon(Icons.reviews_outlined, size: 18),
                            label: const Text(
                              'View All Reviews & Discontinuation Feedback',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (roleUpper == 'RESIDENT') ...[
                  const SizedBox(height: 16),
                  const ResidentEmergencyContactCard(),
                ],
                const SizedBox(height: 16),
                Card(
                  elevation: 1,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Local Database Backup & Restore',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Export an offline JSON backup of all tables before uninstalling, or restore from a saved backup file.',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade600,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: ElevatedButton.icon(
                                onPressed: _exportLocalBackup,
                                icon: const Icon(Icons.download, size: 18),
                                label: const Text('Export Backup'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: _restoreLocalBackup,
                                icon: const Icon(Icons.restore, size: 18),
                                label: const Text('Restore'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _exportLocalBackup() async {
    try {
      final path = await LocalBackupService.instance.exportBackup();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Backup saved to:\n$path')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Backup export failed: $e')),
      );
    }
  }

  Future<void> _restoreLocalBackup() async {
    try {
      final files = await LocalBackupService.instance.listAvailableBackups();
      if (!mounted) return;
      if (files.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No backup files found in DailyVisitorBackups.')),
        );
        return;
      }
      final selected = await showDialog<File>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Select Backup to Restore'),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: files.length,
              itemBuilder: (_, index) {
                final f = files[index];
                final name = f.path.split(Platform.pathSeparator).last;
                return ListTile(
                  leading: const Icon(Icons.insert_drive_file_outlined),
                  title: Text(name, style: const TextStyle(fontSize: 13)),
                  onTap: () => Navigator.of(ctx).pop(f),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
          ],
        ),
      );
      if (selected == null) return;
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Warning: Replace Database?'),
          content: const Text(
            'Restoring this backup will permanently overwrite ALL current local data (users, addresses, services, attendance, payments, and local profile images). Export a fresh backup first if you want to keep current records. Continue?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Restore Backup'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      final counts = await LocalBackupService.instance.restoreBackup(selected.path);
      final totalRows = counts.values.fold<int>(0, (a, b) => a + b);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Restored $totalRows records across ${counts.length} tables.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Restore failed: $e')),
      );
    }
  }

  Widget _infoTile(IconData icon, String label, String value) {
    return Row(
      children: [
        Icon(icon, color: Colors.blue.shade700, size: 20),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
              ),
              const SizedBox(height: 2),
              Text(
                value,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
