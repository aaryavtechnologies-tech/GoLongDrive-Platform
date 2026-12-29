import 'package:golongdrive_push/golongdrive_push.dart';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../config/env_config.dart';
import 'ride_overlay_bridge.dart';

class AuthService {
  static const String _tokenKey = 'driver_auth_token';
  static const String _userIdKey = 'driver_id';
  static const String _seenOnboardingKey = 'driver_seen_onboarding';
  static const String _refreshTokenKey = 'driver_refresh_token';
  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage();
  static final ValueNotifier<bool?> authState = ValueNotifier<bool?>(null);
  // Changes only on account transitions, not access-token renewal.
  static final session = ValueNotifier<int>(0);
  static const legacyRideCache = 'golongdrive_completed_city_rides';

  static bool photoReady = false;

  static void _resetSession() {
    photoReady = false;
    _refreshInProgress = null;
    _refreshUnavailableUntil = null;
    session.value++;
  }

  static Future<void> signIn(String userId, String token, String? cookie) async {
    if (userId.isEmpty || token.isEmpty) throw const FormatException('Missing driver identity');
    _resetSession();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(legacyRideCache);
    await _secureStorage.delete(key: _refreshTokenKey);
    await saveUserId(userId);
    await saveRefreshTokenFromCookie(cookie);
    await saveToken(token);
  }

  static Future<String?>? _refreshInProgress;
  static DateTime? _refreshUnavailableUntil;
  
  static Future<void> saveToken(String token) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tokenKey, token);
    await _secureStorage.write(key: _tokenKey, value: token);
    try { await RideOverlayBridge.setTokens(access: token); } catch (_) {}
    _refreshUnavailableUntil = null;
    authState.value = true;
  }

  static Future<void> saveRefreshTokenFromCookie(String? cookieHeader) async {
    if (cookieHeader == null) return;
    final match = RegExp(
      r'(?:^|[,;]\s*)refreshToken=([^;,\s]+)',
    ).firstMatch(cookieHeader);
    final token = match?.group(1);
    if (token != null && token.isNotEmpty) {
      await _secureStorage.write(key: _refreshTokenKey, value: token);
      try { await RideOverlayBridge.setTokens(refresh: token); } catch (_) {}
    }
  }

  static Future<void> syncNativeTokens() async {
    try {
      await RideOverlayBridge.setTokens(
        access: await getToken(),
        refresh: await _secureStorage.read(key: _refreshTokenKey),
      );
    } catch (_) {}
  }

  static Future<void> saveUserId(String? userId) async {
    if (userId == null || userId.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_userIdKey, userId);
    try {
      await _secureStorage.write(key: _userIdKey, value: userId);
    } catch (_) {}
  }

  static Future<String?> getToken() async {
    final prefs = await SharedPreferences.getInstance();
    String? token = prefs.getString(_tokenKey);
    if (token != null && token.isNotEmpty) return token;

    token = await _secureStorage.read(key: _tokenKey);
    if (token != null && token.isNotEmpty) {
      await prefs.setString(_tokenKey, token);
      return token;
    }
    return null;
  }

  static Future<bool> hasRefreshToken() async {
    final token = await _secureStorage.read(key: _refreshTokenKey);
    return token != null && token.isNotEmpty;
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
    final started = session.value;
    final refreshToken = await _secureStorage.read(key: _refreshTokenKey);
    if (started != session.value) return null;
    if (refreshToken == null || refreshToken.isEmpty) {
      _refreshUnavailableUntil =
          DateTime.now().add(const Duration(seconds: 30));
      return null;
    }

    final response = await http
        .post(
          Uri.parse('${EnvConfig.apiUrl}/auth/refresh-token'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({'refreshToken': refreshToken}),
        )
        .timeout(const Duration(seconds: 30));

    if (started != session.value) return null;
    if (response.statusCode == 200) {
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      final data = body['data'];
      final token = data is Map ? data['accessToken'] : body['accessToken'];
      if (token is! String || token.isEmpty) {
        throw const FormatException(
          'Token refresh response did not contain an access token.',
        );
      }
      await saveToken(token);
      _refreshUnavailableUntil = null;
      return token;
    }

    if (response.statusCode == 401 || response.statusCode == 403) {
      await clearAuth();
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
  
  static Future<String?> getUserId() async {
    final prefs = await SharedPreferences.getInstance();
    String? userId = prefs.getString(_userIdKey);
    if (userId != null && userId.isNotEmpty) return userId;

    try {
      userId = await _secureStorage.read(key: _userIdKey);
      if (userId != null && userId.isNotEmpty) {
        await prefs.setString(_userIdKey, userId);
        return userId;
      }
    } catch (_) {}
    return null;
  }

  static Future<void> markOnboardingSeen() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_seenOnboardingKey, true);
  }

  static Future<bool> hasSeenOnboarding() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_seenOnboardingKey) ?? false;
  }

  static Future<void> clearAuth() async {
    try {
      await RideOverlayBridge.setOnline(false);
    } catch (_) {
      // The session must still be cleared if Android is tearing down.
    }
    final token = await getToken();
    if (token != null) {
      try {
        await http.patch(
          Uri.parse('${EnvConfig.apiUrl}/driver/bookings/status'),
          headers: {'Authorization': 'Bearer $token',
            'Content-Type': 'application/json'},
          body: jsonEncode({'onlineStatus': 'offline'}),
        ).timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
    try { await RideOverlayBridge.clearTokens(); } catch (_) {}
    RidePush.instance.signOut(await getToken());
    _resetSession();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(legacyRideCache);
    await prefs.remove(_tokenKey);
    await prefs.remove(_userIdKey);
    await _secureStorage.delete(key: _tokenKey);
    await _secureStorage.delete(key: _userIdKey);
    await _secureStorage.delete(key: _refreshTokenKey);
    _refreshUnavailableUntil = null;
    authState.value = false;
  }

  static Future<bool> isLoggedIn() async {
    final token = await getToken();
    final loggedIn = token != null && token.isNotEmpty;
    if (authState.value != loggedIn) {
      authState.value = loggedIn;
    }
    return loggedIn;
  }
}
