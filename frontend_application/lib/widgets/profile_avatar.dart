import 'dart:io';

import 'package:flutter/material.dart';

import '../services/api_service.dart';

/// Shared circular avatar for Residents, Providers, Friends, and Contacts.
/// Resolves relative backend `/uploads/profiles/...` paths, renders a loading state,
/// and safely falls back to initials or a person icon if no image exists or loading fails.
class ProfileAvatar extends StatelessWidget {
  final String? imageUrl;
  final String? name;
  final double radius;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final IconData fallbackIcon;
  final VoidCallback? onTap;
  final bool showEditBadge;
  final BorderSide? border;

  const ProfileAvatar({
    super.key,
    this.imageUrl,
    this.name,
    this.radius = 24,
    this.backgroundColor,
    this.foregroundColor,
    this.fallbackIcon = Icons.person,
    this.onTap,
    this.showEditBadge = false,
    this.border,
  });

  String? get _initials {
    final trimmed = (name ?? '').trim();
    if (trimmed.isEmpty) return null;
    final parts = trimmed.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return null;
    if (parts.length == 1) {
      return parts.first.substring(0, 1).toUpperCase();
    }
    return '${parts.first.substring(0, 1)}${parts.last.substring(0, 1)}'.toUpperCase();
  }

  Widget _buildFallback(Color bg, Color fg) {
    final initials = _initials;
    return Container(
      width: radius * 2,
      height: radius * 2,
      color: bg,
      alignment: Alignment.center,
      child: initials != null
          ? Text(
              initials,
              style: TextStyle(
                color: fg,
                fontWeight: FontWeight.bold,
                fontSize: radius * 0.72,
              ),
            )
          : Icon(
              fallbackIcon,
              color: fg,
              size: radius * 1.1,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final resolvedUrl = ApiService.resolveMediaUrl(imageUrl);
    final bg = backgroundColor ?? Colors.blue.shade50;
    final fg = foregroundColor ?? Colors.blue.shade700;
    final diameter = radius * 2;

    Widget avatarContent = ClipOval(
      child: SizedBox(
        width: diameter,
        height: diameter,
        child: resolvedUrl != null
            ? (resolvedUrl.startsWith('http://') ||
                    resolvedUrl.startsWith('https://'))
                ? Image.network(
                    resolvedUrl,
                    width: diameter,
                    height: diameter,
                    fit: BoxFit.cover,
                    loadingBuilder: (context, child, loadingProgress) {
                      if (loadingProgress == null) return child;
                      return Container(
                        width: diameter,
                        height: diameter,
                        color: bg,
                        alignment: Alignment.center,
                        child: SizedBox(
                          width: radius * 0.7,
                          height: radius * 0.7,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: fg,
                          ),
                        ),
                      );
                    },
                    errorBuilder: (_, __, ___) => _buildFallback(bg, fg),
                  )
                : Image.file(
                    File(resolvedUrl),
                    width: diameter,
                    height: diameter,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => _buildFallback(bg, fg),
                  )
            : _buildFallback(bg, fg),
      ),
    );

    if (border != null && border != BorderSide.none) {
      avatarContent = Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.fromBorderSide(border!),
        ),
        child: avatarContent,
      );
    }

    if (showEditBadge) {
      final badgeSize = (radius * 0.65).clamp(18.0, 32.0);
      avatarContent = Stack(
        clipBehavior: Clip.none,
        children: [
          avatarContent,
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: badgeSize,
              height: badgeSize,
              decoration: BoxDecoration(
                color: Colors.blue,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 1.8),
              ),
              child: Icon(
                Icons.camera_alt_rounded,
                color: Colors.white,
                size: badgeSize * 0.56,
              ),
            ),
          ),
        ],
      );
    }

    if (onTap == null) {
      return avatarContent;
    }

    return Material(
      color: Colors.transparent,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: avatarContent,
      ),
    );
  }
}
