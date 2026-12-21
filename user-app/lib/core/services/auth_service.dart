import 'package:golongdrive_push/golongdrive_push.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../data/api_client.dart';

class AuthServiceException implements Exception {
  const AuthServiceException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => message;
}

class AuthService {
  static String get baseUrl => ApiClient.baseUrl;
  static const String _tokenKey = 'auth_token';
  static const String _refreshTokenKey = 'auth_refresh_token';
  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage();
  static Future<String?>? _refreshInProgress;
  static DateTime? _refreshUnavailableUntil;

  /// Saves the token to local storage
  static Future<void> _saveToken(String token) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tokenKey, token);
    await _secureStorage.write(key: _tokenKey, value: token);
    _refreshUnavailableUntil = null;
  }

  static Future<void> saveRefreshTokenFromCookie(String? cookieHeader) async {
    if (cookieHeader == null) return;
    final match = RegExp(
      r'(?:^|[,;]\s*)refreshToken=([^;,\s]+)',
    ).firstMatch(cookieHeader);
    final token = match?.group(1);
    if (token != null && token.isNotEmpty) {
      await _secureStorage.write(key: _refreshTokenKey, value: token);
    }
  }

  /// Retrieves the stored token
  static Future<String?> getToken() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(_tokenKey);
    if (token != null && token.isNotEmpty) return token;

    final secureToken = await _secureStorage.read(key: _tokenKey);
    if (secureToken != null && secureToken.isNotEmpty) {
      await prefs.setString(_tokenKey, secureToken);
      return secureToken;
    }
    return null;
  }

  static Future<String?> getAccessTokenForRequest() async {
    final token = await getToken();
    if (token == null) return null;

    final expiry = _tokenExpiry(token);
    if (expiry == null ||
        expiry.isAfter(DateTime.now().add(const Duration(minutes: 1)))) {
      return token;
    }

    final now = DateTime.now();
    if (_refreshUnavailableUntil?.isAfter(now) ?? false) return token;

    final refreshedToken = await refreshAccessToken();
    if (refreshedToken == null) {
      if (_refreshUnavailableUntil == null ||
          !_refreshUnavailableUntil!.isAfter(now)) {
        _refreshUnavailableUntil = now.add(const Duration(seconds: 30));
      }
      return token;
    }
    return refreshedToken;
  }

  static DateTime? _tokenExpiry(String token) {
    try {
      final parts = token.split('.');
      if (parts.length < 2) return null;
      var payload = parts[1];
      while (payload.length % 4 != 0) {
        payload += '=';
      }
      final decoded = jsonDecode(utf8.decode(base64Url.decode(payload)));
      final expiry = (decoded as Map<String, dynamic>)['exp'];
      if (expiry is! num) return null;
      return DateTime.fromMillisecondsSinceEpoch(
        expiry.toInt() * 1000,
        isUtc: true,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<String?> refreshAccessToken() {
    final currentRefresh = _refreshInProgress;
    if (currentRefresh != null) return currentRefresh;
    if (_refreshUnavailableUntil?.isAfter(DateTime.now()) ?? false) {
      return Future.value(null);
    }

    final refreshFuture = _performTokenRefresh();
    _refreshInProgress = refreshFuture;
    return refreshFuture.whenComplete(() {
      if (identical(_refreshInProgress, refreshFuture)) {
        _refreshInProgress = null;
      }
    });
  }

  static Future<String?> _performTokenRefresh() async {
    final refreshToken = await _secureStorage.read(key: _refreshTokenKey);
    if (refreshToken == null || refreshToken.isEmpty) {
      _refreshUnavailableUntil =
          DateTime.now().add(const Duration(seconds: 30));
      return null;
    }

    final response = await http
        .post(
          Uri.parse('$baseUrl/auth/refresh-token'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({'refreshToken': refreshToken}),
        )
        .timeout(const Duration(seconds: 30));

    if (response.statusCode == 200) {
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      final data = body['data'];
      final token = data is Map ? data['accessToken'] : body['accessToken'];
      if (token is! String || token.isEmpty) {
        throw const FormatException(
          'Token refresh response did not contain an access token.',
        );
      }
      await _saveToken(token);
      _refreshUnavailableUntil = null;
      return token;
    }

    if (response.statusCode == 401 || response.statusCode == 403) {
      await logout();
    } else if (response.statusCode == 429) {
      final retryAfter = int.tryParse(response.headers['retry-after'] ?? '') ??
          int.tryParse(response.headers['ratelimit-reset'] ?? '') ??
          60;
      _refreshUnavailableUntil = DateTime.now().add(
        Duration(seconds: retryAfter.clamp(1, 900).toInt()),
      );
    }
    debugPrint('Access token refresh failed with status ${response.statusCode}.');
    return null;
  }

  /// Extracts the user's _id from the stored JWT token.
  /// JWT payload is base64url encoded — we decode it without a library.
  static Future<String?> getUserId() async {
    final token = await getToken();
    if (token == null) return null;
    try {
      final parts = token.split('.');
      if (parts.length < 2) return null;
      // Pad base64 string to a valid length
      String payload = parts[1];
      while (payload.length % 4 != 0) {
        payload += '=';
      }
      final decoded = utf8.decode(base64Url.decode(payload));
      final Map<String, dynamic> json = jsonDecode(decoded);
      return json['id']?.toString() ?? json['_id']?.toString() ?? json['userId']?.toString();
    } catch (_) {
      return null;
    }
  }

  /// Clears the stored token
  static Future<void> logout() async {
    RidePush.instance.signOut(await getToken());
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
    await _secureStorage.delete(key: _tokenKey);
    await _secureStorage.delete(key: _refreshTokenKey);
    _refreshUnavailableUntil = null;
  }

  /// Extracts error message from response or generic text
  static String _extractErrorMessage(http.Response response) {
    try {
      final body = jsonDecode(response.body);
      if (body is Map<String, dynamic>) {
        if (body['message'] != null && body['message'].toString().isNotEmpty) {
          return body['message'].toString();
        }
        if (body['error'] != null && body['error'].toString().isNotEmpty) {
          return body['error'].toString();
        }
        if (body['errors'] != null) {
          if (body['errors'] is List && (body['errors'] as List).isNotEmpty) {
            final firstErr = (body['errors'] as List).first;
            if (firstErr is Map && firstErr['msg'] != null) {
              return firstErr['msg'].toString();
            }
            return firstErr.toString();
          }
          return body['errors'].toString();
        }
      }
      return 'Request failed with status ${response.statusCode}';
    } catch (_) {
      return 'Server error (${response.statusCode})';
    }
  }

  /// Get the current user's profile
  static Future<Map<String, dynamic>> getUserProfile() async {
    final response = await ApiClient.get('/customer/profile');
    
    if (response.statusCode == 200) {
      final body = jsonDecode(response.body);
      final data = body['data'] ?? body;
      if (data is Map<String, dynamic>) {
        if (data['customer'] != null && data['customer'] is Map) {
          return Map<String, dynamic>.from(data['customer']);
        }
        return Map<String, dynamic>.from(data);
      }
      return {};
    } else {
      final errorMsg = _extractErrorMessage(response);
      throw AuthServiceException(response.statusCode, errorMsg);
    }
  }

  /// Login a user
  static Future<Map<String, dynamic>?> login(
      String email, String password) async {
    final response = await ApiClient.post('/customer/login', body: {
      'email': email,
      'password': password,
    });
    
    if (response.statusCode == 200 || response.statusCode == 201) {
      final body = jsonDecode(response.body);
      final data = body['data'] is Map<String, dynamic>
          ? body['data'] as Map<String, dynamic>
          : body as Map<String, dynamic>;
      final token = data['accessToken'];
      if (token is! String || token.isEmpty) {
        throw const FormatException('Login response did not contain an access token.');
      }
      await _saveToken(token);
      await saveRefreshTokenFromCookie(response.headers['set-cookie']);
      final customer = data['customer'];
      return customer is Map
          ? Map<String, dynamic>.from(customer)
          : null;
    } else {
      final errorMsg = _extractErrorMessage(response);
      throw Exception(errorMsg);
    }
  }

  /// Register a new user
  static Future<void> register(String fullName, String email, String phoneNumber, String password) async {
    final response = await ApiClient.post('/customer/register', body: {
      'fullName': fullName,
      'email': email,
      'phoneNumber': phoneNumber,
      'password': password,
    });

    if (response.statusCode == 200 || response.statusCode == 201) {
      final body = jsonDecode(response.body);
      final data = body['data'] is Map<String, dynamic>
          ? body['data'] as Map<String, dynamic>
          : body as Map<String, dynamic>;
      final token = data['accessToken'];
      if (token is String && token.isNotEmpty) await _saveToken(token);
      await saveRefreshTokenFromCookie(response.headers['set-cookie']);
    } else {
      final errorMsg = _extractErrorMessage(response);
      throw Exception(errorMsg);
    }
  }

  /// Update user profile
  static Future<Map<String, dynamic>> updateProfile(Map<String, dynamic> data) async {
    final response = await ApiClient.put('/customer/profile', body: data);

    if (response.statusCode == 200) {
      final body = jsonDecode(response.body);
      final resData = body['data'] ?? body;
      if (resData is Map<String, dynamic>) {
        if (resData['customer'] != null && resData['customer'] is Map) {
          return Map<String, dynamic>.from(resData['customer']);
        }
        return Map<String, dynamic>.from(resData);
      }
      return {};
    } else {
      final errorMsg = _extractErrorMessage(response);
      throw Exception(errorMsg);
    }
  }

  /// Send OTP (requires auth token)
  static Future<void> sendOtp() async {
    final response = await ApiClient.post('/customer/send-otp');
    
    if (response.statusCode != 200 && response.statusCode != 201) {
      final errorMsg = _extractErrorMessage(response);
      throw Exception(errorMsg);
    }
  }

  /// Verify OTP (requires auth token)
  static Future<void> verifyOtp(String otp) async {
    final response = await ApiClient.post('/customer/verify-otp', body: {'otp': otp});

    if (response.statusCode != 200 && response.statusCode != 201) {
      final errorMsg = _extractErrorMessage(response);
      throw Exception(errorMsg);
    }
  }
}
