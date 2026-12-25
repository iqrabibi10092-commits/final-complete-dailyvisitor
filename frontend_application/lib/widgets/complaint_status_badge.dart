import 'dart:io';

import 'package:flutter/material.dart';

import '../local_backend/helpers/app_helpers.dart';

class ComplaintStatusBadge extends StatelessWidget {
  final String status;

  const ComplaintStatusBadge({super.key, required this.status});

  @override
  Widget build(BuildContext context) {
    final s = status.trim();
    final Color bg;
    final Color fg;
    final Color border;
    switch (s) {
      case 'Accepted':
        bg = const Color(0xFFE0E7FF);
        fg = const Color(0xFF3730A3);
        border = const Color(0xFFA5B4FC);
        break;
      case 'Under Review':
        bg = const Color(0xFFFEF3C7);
        fg = const Color(0xFFB45309);
        border = const Color(0xFFFDE68A);
        break;
      case 'In Progress':
        bg = const Color(0xFFFFEDD5);
        fg = const Color(0xFFC2410C);
        border = const Color(0xFFFDBA74);
        break;
      case 'Resolved':
        bg = const Color(0xFFDCFCE7);
        fg = const Color(0xFF15803D);
        border = const Color(0xFF86EFAC);
        break;
      case 'Rejected':
        bg = const Color(0xFFFEE2E2);
        fg = const Color(0xFFB91C1C);
        border = const Color(0xFFFCA5A5);
        break;
      default: // Submitted
        bg = const Color(0xFFDBEAFE);
        fg = const Color(0xFF1D4ED8);
        border = const Color(0xFF93C5FD);
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border),
      ),
      child: Text(
        s.isEmpty ? 'Submitted' : s,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: fg),
      ),
    );
  }
}

class ComplaintPhotoView extends StatelessWidget {
  final String? photoPath;
  final double height;

  const ComplaintPhotoView({
    super.key,
    required this.photoPath,
    this.height = 220,
  });

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File?>(
      future: LocalMediaHelper.resolveComplaintFile(photoPath),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Container(
            height: height,
            width: double.infinity,
            decoration: BoxDecoration(
              color: Colors.grey.shade100,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Center(
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          );
        }
        final file = snapshot.data;
        if (file == null || !file.existsSync()) {
          return Container(
            height: 120,
            width: double.infinity,
            decoration: BoxDecoration(
              color: Colors.grey.shade100,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.grey.shade300),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.broken_image_outlined, color: Colors.grey.shade500),
                const SizedBox(height: 6),
                Text(
                  'Photo evidence unavailable',
                  style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600),
                ),
              ],
            ),
          );
        }
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Image.file(
            file,
            height: height,
            width: double.infinity,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => Container(
              height: 120,
              color: Colors.grey.shade100,
              child: const Center(child: Text('Could not display image')),
            ),
          ),
        );
      },
    );
  }
}

String formatComplaintDate(String? raw) {
  if (raw == null || raw.trim().isEmpty) return '';
  final dt = DateTime.tryParse(raw.trim());
  if (dt == null) {
    return raw.length >= 10 ? raw.substring(0, 10) : raw;
  }
  final local = dt.isUtc ? dt.toLocal() : dt;
  final mm = local.month.toString().padLeft(2, '0');
  final dd = local.day.toString().padLeft(2, '0');
  final hh = local.hour % 12 == 0 ? 12 : local.hour % 12;
  final min = local.minute.toString().padLeft(2, '0');
  final amPm = local.hour >= 12 ? 'PM' : 'AM';
  return '${local.year}-$mm-$dd $hh:$min $amPm';
}
