import 'dart:io';

import 'package:flutter/foundation.dart';

import '../local_backend/api_router.dart';
import '../local_backend/helpers/app_helpers.dart';
import 'app_clock_service.dart';
import 'global.dart';

class ApiException implements Exception {
  final int statusCode;
  final String message;
  final dynamic data;

  ApiException({required this.statusCode, required this.message, this.data});

  @override
  String toString() => message;
}

class ApiService {
  /// Kept for backward compatibility with callers/tests referencing ApiService.baseUrl.
  /// All API traffic runs locally via [LocalBackendRouter] + SQLite without Node.js.
  static const String baseUrl = "local://sqlite";

  static Map<String, String> _buildHeaders(Map<String, String>? headers) {
    final reqHeaders = <String, String>{"Content-Type": "application/json"};
    if (currentUser?.userId != null) {
      reqHeaders['x-user-id'] = currentUser!.userId.toString();
    }
    if (headers != null) {
      reqHeaders.addAll(headers);
    }
    return reqHeaders;
  }

  static dynamic _handleLocalResponse(LocalResponse response) {
    AppClockService.instance.syncFromHeaders(response.headers);
    final data = response.body;

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return data;
    }

    final String message = data.containsKey("message")
        ? data["message"].toString()
        : "Request failed: ${response.statusCode}";

    throw ApiException(
      statusCode: response.statusCode,
      message: message,
      data: data,
    );
  }

  // ============================================
  // GET
  // ============================================

  static Future<dynamic> get(
    String endpoint, {
    Map<String, String>? queryParameters,
    Map<String, String>? headers,
  }) async {
    try {
      final response = await LocalBackendRouter.instance.dispatch(
        'GET',
        endpoint,
        queryParameters: queryParameters,
        headers: _buildHeaders(headers),
      );
      return _handleLocalResponse(response);
    } catch (e) {
      if (e is ApiException) rethrow;
      throw Exception("GET request failed: $e");
    }
  }

  // ============================================
  // PUT
  // ============================================

  static Future<dynamic> put(
    String endpoint, {
    Map<String, dynamic>? body,
    Map<String, String>? headers,
  }) async {
    try {
      final response = await LocalBackendRouter.instance.dispatch(
        'PUT',
        endpoint,
        headers: _buildHeaders(headers),
        body: body,
      );
      return _handleLocalResponse(response);
    } catch (e) {
      if (e is ApiException) rethrow;
      throw Exception("PUT request failed: $e");
    }
  }

  // ============================================
  // PATCH
  // ============================================

  static Future<dynamic> patch(
    String endpoint, {
    Map<String, dynamic>? body,
    Map<String, String>? headers,
  }) async {
    try {
      final response = await LocalBackendRouter.instance.dispatch(
        'PATCH',
        endpoint,
        headers: _buildHeaders(headers),
        body: body,
      );
      return _handleLocalResponse(response);
    } catch (e) {
      if (e is ApiException) rethrow;
      throw Exception("PATCH request failed: $e");
    }
  }

  // ============================================
  // POST
  // ============================================

  static Future<dynamic> post(
    String endpoint, {
    Map<String, dynamic>? body,
    Map<String, String>? headers,
  }) async {
    try {
      final response = await LocalBackendRouter.instance.dispatch(
        'POST',
        endpoint,
        headers: _buildHeaders(headers),
        body: body,
      );
      return _handleLocalResponse(response);
    } catch (e) {
      if (e is ApiException) rethrow;
      throw Exception("POST request failed: $e");
    }
  }

  static String? resolveMediaUrl(String? rawPath) {
    if (rawPath == null) return null;
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == 'null') return null;

    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }

    final normalized = trimmed.replaceAll('\\', '/');
    if (normalized.startsWith('/uploads/') || normalized.startsWith('uploads/')) {
      final localPath = LocalMediaHelper.resolveLocalPathSync(normalized);
      if (localPath != null && File(localPath).existsSync()) {
        return localPath;
      }
      return normalized.startsWith('/') ? '$baseUrl$normalized' : '$baseUrl/$normalized';
    }
    if (File(trimmed).existsSync()) {
      return trimmed;
    }
    return null;
  }

  // ============================================
  // DELETE
  // ============================================

  static Future<dynamic> delete(
    String endpoint, {
    Map<String, String>? headers,
  }) async {
    try {
      final response = await LocalBackendRouter.instance.dispatch(
        'DELETE',
        endpoint,
        headers: _buildHeaders(headers),
      );
      return _handleLocalResponse(response);
    } catch (e) {
      if (e is ApiException) rethrow;
      throw Exception("DELETE request failed: $e");
    }
  }

  // ============================================
  // POST - WITH IMAGE
  // ============================================

  static Future<dynamic> postWithImage(
    String endpoint, {
    Map<String, String>? fields,
    File? image,
    Uint8List? imageBytes,
    String? imageFilename,
    String imageFieldName = "user_image",
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    try {
      final response = await LocalBackendRouter.instance.dispatch(
        'POST',
        endpoint,
        headers: _buildHeaders(headers),
        fields: fields,
        imageFile: image,
        imageBytes: imageBytes,
        imageFilename: imageFilename,
      );
      return _handleLocalResponse(response);
    } catch (e) {
      if (e is ApiException) rethrow;
      throw Exception("POST image request failed: $e");
    }
  }
}
