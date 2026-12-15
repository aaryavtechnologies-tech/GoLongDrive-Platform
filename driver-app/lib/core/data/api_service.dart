import 'package:http_parser/http_parser.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../config/env_config.dart';
import 'auth_service.dart';

class ApiService {
  static String get baseUrl => EnvConfig.apiUrl;
  static const Duration timeoutDuration = Duration(seconds: 30);
  static int _requestCounter = 0;

  static Future<Map<String, String>> _getHeaders({Map<String, String>? extraHeaders}) async {
    final started = AuthService.session.value;
    final token = await AuthService.getAccessTokenForRequest();
    if (started != AuthService.session.value) throw const FormatException("Session changed");
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    if (token != null) {
      headers['Authorization'] = 'Bearer $token';
    }
    if (extraHeaders != null) {
      headers.addAll(extraHeaders);
    }
    return headers;
  }

  static Future<http.Response> _sendWithTokenRefresh(
    Uri url,
    Map<String, String> headers,
    Future<http.Response> Function(Map<String, String>) send,
  ) async {
    final started = AuthService.session.value;
    void requireSameSession() {
      if (started != AuthService.session.value) throw const FormatException('Session changed');
    }

    var response = await send(headers).timeout(timeoutDuration);
    requireSameSession();
    if (response.statusCode != 401 ||
        headers['Authorization'] == null ||
        _isSensitiveAuthEndpoint(url)) {
      return response;
    }

    final token = await AuthService.refreshAccessToken();
    requireSameSession();
    if (token == null || token.isEmpty) {
      if (!await AuthService.hasRefreshToken()) {
        requireSameSession();
        await AuthService.clearAuth();
      }
      return response;
    }

    response = await send({
      ...headers,
      'Authorization': 'Bearer $token',
    }).timeout(timeoutDuration);
    requireSameSession();
    if (response.statusCode == 401) {
      await AuthService.clearAuth();
    }
    return response;
  }

  static Future<http.Response> uploadPortrait(Uint8List bytes, {String? registrationToken}) async {
    final url = Uri.parse('$baseUrl/driver/profile');
    Future<http.Response> send(Map<String, String> headers) async {
      final request = http.MultipartRequest('PUT', url)
        ..headers['Authorization'] = headers['Authorization']!
        ..files.add(http.MultipartFile.fromBytes('profileImage', bytes,
            filename: 'portrait.jpg', contentType: MediaType('image', 'jpeg')));
      return http.Response.fromStream(await request.send());
    }
    if (registrationToken != null) {
      return send({'Authorization': 'Bearer $registrationToken'}).timeout(timeoutDuration);
    }
    return _sendWithTokenRefresh(url, await _getHeaders(), send);
  }

  static String _prettyJson(dynamic data) {
    if (data == null) return 'null';
    try {
      if (data is String) {
        final decoded = jsonDecode(data);
        return const JsonEncoder.withIndent('  ').convert(decoded);
      }
      return const JsonEncoder.withIndent('  ').convert(data);
    } catch (_) {
      return data.toString();
    }
  }

  static String _maskToken(String? token) {
    if (token == null || token.isEmpty) return 'none';
    if (token.length <= 12) return '***';
    return '${token.substring(0, 6)}...${token.substring(token.length - 4)}';
  }

  static bool _isSensitiveAuthEndpoint(Uri url) {
    const endpoints = [
      '/driver/login',
      '/driver/register',
      '/driver/submit-registration',
      '/driver/forgot-password',
      '/driver/reset-password',
      '/auth/refresh-token',
    ];
    return endpoints.any(url.path.endsWith);
  }

  static void _logRequest(int id, String method, Uri url, Map<String, String> headers, dynamic body) {
    if (kReleaseMode) return;
    final authHeader = headers['Authorization'];
    final maskedAuth = authHeader != null ? 'Bearer ${_maskToken(authHeader.replaceFirst('Bearer ', ''))}' : 'None';

    final buffer = StringBuffer();
    buffer.writeln('╔══════════════════════════════════════════════════════════════════════');
    buffer.writeln('║ 🚀 [API REQUEST #$id] $method');
    buffer.writeln('║ 🌐 URL:     $url');
    buffer.writeln('║ 🔑 AUTH:    $maskedAuth');
    if (body != null) {
      if (_isSensitiveAuthEndpoint(url)) {
        buffer.writeln('║ 📦 BODY:    [redacted]');
      } else {
        buffer.writeln('║ 📦 BODY:');
        final lines = _prettyJson(body).split('\n');
        for (final line in lines) {
          buffer.writeln('║    $line');
        }
      }
    } else {
      buffer.writeln('║ 📦 BODY:    (empty)');
    }
    buffer.write('╚══════════════════════════════════════════════════════════════════════');

    final logMessage = buffer.toString();
    debugPrint(logMessage);
    developer.log(logMessage, name: 'ApiService');
  }

  static void _logResponse(int id, String method, Uri url, http.Response response, int durationMs) {
    if (kReleaseMode) return;
    final isSuccess = response.statusCode >= 200 && response.statusCode < 300;
    final icon = isSuccess ? '✅' : '⚠️';
    final statusText = '$icon ${response.statusCode} ${response.reasonPhrase ?? ''}';

    final buffer = StringBuffer();
    buffer.writeln('┌──────────────────────────────────────────────────────────────────────');
    buffer.writeln('│ $icon [API RESPONSE #$id] ($durationMs ms) -> $statusText');
    buffer.writeln('│ 🌐 URL:     $method $url');
    if (_isSensitiveAuthEndpoint(url)) {
      buffer.writeln('│ 📄 BODY:    [redacted]');
    } else {
      buffer.writeln('│ 📄 BODY:');
      try {
        final lines = _prettyJson(response.body).split('\n');
        for (final line in lines) {
          buffer.writeln('│    $line');
        }
      } catch (_) {
        buffer.writeln('│    ${response.body}');
      }
    }
    buffer.write('└──────────────────────────────────────────────────────────────────────');

    final logMessage = buffer.toString();
    debugPrint(logMessage);
    developer.log(logMessage, name: 'ApiService');
  }

  static void _logError(int id, String method, Uri url, Object error, StackTrace? stackTrace, int durationMs) {
    if (kReleaseMode) return;
    final buffer = StringBuffer();
    buffer.writeln('┌──────────────────────────────────────────────────────────────────────');
    buffer.writeln('│ ❌ [API ERROR #$id] ($durationMs ms)');
    buffer.writeln('│ 🌐 URL:     $method $url');
    buffer.writeln('│ 💥 ERROR:   $error');
    if (stackTrace != null) {
      buffer.writeln('│ 📍 TRACE:   $stackTrace');
    }
    buffer.write('└──────────────────────────────────────────────────────────────────────');

    final logMessage = buffer.toString();
    debugPrint(logMessage);
    developer.log(logMessage, name: 'ApiService', error: error, stackTrace: stackTrace);
  }

  static Uri _resolveUri(String endpoint) {
    if (endpoint.startsWith('http://') || endpoint.startsWith('https://')) {
      return Uri.parse(endpoint);
    }
    final cleanEndpoint = endpoint.startsWith('/') ? endpoint : '/$endpoint';
    return Uri.parse('$baseUrl$cleanEndpoint');
  }

  static Future<http.Response> get(String endpoint, {Map<String, String>? extraHeaders}) async {
    final id = ++_requestCounter;
    final url = _resolveUri(endpoint);
    final headers = await _getHeaders(extraHeaders: extraHeaders);
    _logRequest(id, 'GET', url, headers, null);

    final stopwatch = Stopwatch()..start();
    try {
      final response = await _sendWithTokenRefresh(
        url,
        headers,
        (requestHeaders) => http.get(url, headers: requestHeaders),
      );
      stopwatch.stop();
      _logResponse(id, 'GET', url, response, stopwatch.elapsedMilliseconds);
      return response;
    } catch (e, stack) {
      stopwatch.stop();
      _logError(id, 'GET', url, e, stack, stopwatch.elapsedMilliseconds);
      rethrow;
    }
  }

  static Future<http.Response> post(String endpoint, {Map<String, dynamic>? body, Map<String, String>? extraHeaders}) async {
    final id = ++_requestCounter;
    final url = _resolveUri(endpoint);
    final headers = await _getHeaders(extraHeaders: extraHeaders);
    _logRequest(id, 'POST', url, headers, body);

    final stopwatch = Stopwatch()..start();
    try {
      final encodedBody = body != null ? jsonEncode(body) : null;
      final response = await _sendWithTokenRefresh(
        url,
        headers,
        (requestHeaders) => http.post(
          url,
          headers: requestHeaders,
          body: encodedBody,
        ),
      );
      stopwatch.stop();
      _logResponse(id, 'POST', url, response, stopwatch.elapsedMilliseconds);
      return response;
    } catch (e, stack) {
      stopwatch.stop();
      _logError(id, 'POST', url, e, stack, stopwatch.elapsedMilliseconds);
      rethrow;
    }
  }

  static Future<http.Response> patch(String endpoint, {Map<String, dynamic>? body, Map<String, String>? extraHeaders}) async {
    final id = ++_requestCounter;
    final url = _resolveUri(endpoint);
    final headers = await _getHeaders(extraHeaders: extraHeaders);
    _logRequest(id, 'PATCH', url, headers, body);

    final stopwatch = Stopwatch()..start();
    try {
      final encodedBody = body != null ? jsonEncode(body) : null;
      final response = await _sendWithTokenRefresh(
        url,
        headers,
        (requestHeaders) => http.patch(
          url,
          headers: requestHeaders,
          body: encodedBody,
        ),
      );
      stopwatch.stop();
      _logResponse(id, 'PATCH', url, response, stopwatch.elapsedMilliseconds);
      return response;
    } catch (e, stack) {
      stopwatch.stop();
      _logError(id, 'PATCH', url, e, stack, stopwatch.elapsedMilliseconds);
      rethrow;
    }
  }

  static Future<http.Response> put(String endpoint, {Map<String, dynamic>? body, Map<String, String>? extraHeaders}) async {
    final id = ++_requestCounter;
    final url = _resolveUri(endpoint);
    final headers = await _getHeaders(extraHeaders: extraHeaders);
    _logRequest(id, 'PUT', url, headers, body);

    final stopwatch = Stopwatch()..start();
    try {
      final encodedBody = body != null ? jsonEncode(body) : null;
      final response = await _sendWithTokenRefresh(
        url,
        headers,
        (requestHeaders) => http.put(
          url,
          headers: requestHeaders,
          body: encodedBody,
        ),
      );
      stopwatch.stop();
      _logResponse(id, 'PUT', url, response, stopwatch.elapsedMilliseconds);
      return response;
    } catch (e, stack) {
      stopwatch.stop();
      _logError(id, 'PUT', url, e, stack, stopwatch.elapsedMilliseconds);
      rethrow;
    }
  }

  static Future<http.Response> delete(String endpoint, {Map<String, dynamic>? body, Map<String, String>? extraHeaders}) async {
    final id = ++_requestCounter;
    final url = _resolveUri(endpoint);
    final headers = await _getHeaders(extraHeaders: extraHeaders);
    _logRequest(id, 'DELETE', url, headers, body);

    final stopwatch = Stopwatch()..start();
    try {
      final encodedBody = body != null ? jsonEncode(body) : null;
      final response = await _sendWithTokenRefresh(
        url,
        headers,
        (requestHeaders) => http.delete(
          url,
          headers: requestHeaders,
          body: encodedBody,
        ),
      );
      stopwatch.stop();
      _logResponse(id, 'DELETE', url, response, stopwatch.elapsedMilliseconds);
      return response;
    } catch (e, stack) {
      stopwatch.stop();
      _logError(id, 'DELETE', url, e, stack, stopwatch.elapsedMilliseconds);
      rethrow;
    }
  }
}
