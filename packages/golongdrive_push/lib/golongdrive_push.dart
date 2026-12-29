import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

FirebaseOptions? pushOptions(
  Map<String, String> env,
  String platform,
  String bundleId,
) {
  final prefix = 'FIREBASE_${platform.toUpperCase()}';
  String read(String key) => env[key]?.trim() ?? '';
  final project = read('FIREBASE_PROJECT_ID');
  final sender = read('FIREBASE_MESSAGING_SENDER_ID');
  final app = read('${prefix}_APP_ID');
  final key = read('${prefix}_API_KEY');
  if ([project, sender, app, key].any((value) => value.isEmpty) ||
      !app.startsWith('1:$sender:$platform:')) {
    return null;
  }
  return FirebaseOptions(
    apiKey: key,
    appId: app,
    messagingSenderId: sender,
    projectId: project,
    iosBundleId: platform == 'ios' ? bundleId : null,
  );
}

/// FCM notification payloads are displayed by Android/APNs while suspended.
/// The client opens fresh, authenticated ride data from an event and booking ID.
class RidePush with WidgetsBindingObserver {
  RidePush._();
  static final instance = RidePush._();
  final messenger = GlobalKey<ScaffoldMessengerState>();
  static const _storage = FlutterSecureStorage();
  static const _key = 'registered_fcm_token';
  FirebaseMessaging? _fcm;
  String? _bundleId;
  ({String event, String? bookingId})? _pending;
  String? _base;
  Future<String?> Function()? _access;
  void Function(String, String?)? _open;
  Timer? _retry;
  bool _requested = false;

  Future<bool?> notificationsAllowed() async {
    final fcm = _fcm;
    if (fcm == null) return null;
    final status = (await fcm.getNotificationSettings()).authorizationStatus;
    return status == AuthorizationStatus.authorized ||
        status == AuthorizationStatus.provisional;
  }

  Future<bool?> requestNotifications() async {
    final fcm = _fcm;
    if (fcm == null) return null;
    final settings = await fcm.requestPermission(alert: true, badge: true, sound: true);
    _requested = true;
    _sync();
    return settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;
  }
  int _generation = 0;
  int _attempt = 0;
  Future<void> _queue = Future.value();

  Future<void> initialize(Map<String, String> env, String bundleId) async {
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS) || _fcm != null) {
      return;
    }
    final options = pushOptions(env, Platform.operatingSystem, bundleId);
    if (options == null) return;
    _bundleId = bundleId;
    try {
      await Firebase.initializeApp(options: options);
      final fcm = FirebaseMessaging.instance;
      _fcm = fcm;
      WidgetsBinding.instance.addObserver(this);
      FirebaseMessaging.onMessageOpenedApp.listen(_opened);
      FirebaseMessaging.onMessage.listen(_foreground);
      fcm.onTokenRefresh.listen(
        (_) => _sync(),
        onError: (Object _) => _later(),
      );
      final initial = await fcm.getInitialMessage();
      if (initial != null) _opened(initial);
      _sync();
    } catch (e) {
      debugPrint('Push initialization unavailable: ${e.runtimeType}');
    }
  }

  void bind(
    String base,
    Future<String?> Function() access,
    void Function(String, String?) open,
  ) {
    _base = base;
    _access = access;
    _open = open;
    final pending = _pending;
    if (pending != null) {
      _pending = null;
      open(pending.event, pending.bookingId);
    }
    _sync();
  }

  void _opened(RemoteMessage message) {
    final event = message.data['event']?.toString() ?? 'broadcast';
    final bookingId = message.data['bookingId']?.toString();
    if (_open == null) {
      _pending = (event: event, bookingId: bookingId);
    } else {
      _open!(event, bookingId);
    }
  }

  void _foreground(RemoteMessage message) {
    if (_access == null) return;
    final event = message.data['event'];
    if (event == 'offer' || event == 'taken' ||
        (event == 'cancelled' && _bundleId == 'com.golongdrive.driver')) {
      _opened(message);
      return;
    }
    if (message.notification == null) return;
    final n = message.notification!;
    messenger.currentState?.showSnackBar(
      SnackBar(
        content: Text([n.title, n.body].whereType<String>().join('\n')),
        action: message.data['event'] == 'tip'
            ? null
            : SnackBarAction(label: 'View', onPressed: () => _opened(message)),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _sync();
  }

  void _later() {
    if (_access == null || _attempt >= 5) return;
    _retry?.cancel();
    _retry = Timer(Duration(seconds: 2 << _attempt++), _sync);
  }

  // Serialize refreshes and account transitions so a stale request cannot
  // register the previous account after a new login.
  void _sync() {
    final fcm = _fcm, access = _access, base = _base;
    if (fcm == null || access == null || base == null) return;
    final generation = _generation;
    _queue = _queue
        .then((_) async {
          if (generation != _generation) return;
          final auth = await access();
          if (auth == null || generation != _generation) return;
          final settings = _requested
              ? await fcm.getNotificationSettings()
              : await fcm.requestPermission(
                  alert: true,
                  badge: true,
                  sound: true,
                );
          _requested = true;
          if (generation != _generation) return;
          if (settings.authorizationStatus == AuthorizationStatus.denied) {
            await _remove(base, auth, fcm);
            return;
          }
          if (Platform.isIOS && await fcm.getAPNSToken() == null) {
            _later();
            return;
          }
          final token = await fcm.getToken();
          if (token == null) {
            _later();
            return;
          }
          final old = await _storage.read(key: _key);
          if (generation != _generation) return;
          await _storage.write(key: _key, value: token);
          final res = await deviceRequest(
            base,
            auth,
            token,
            Platform.operatingSystem,
            previous: old,
          );
          if (res.statusCode != 204) {
            _later();
            return;
          }
          _attempt = 0;
          _retry?.cancel();
        })
        .catchError((Object e) {
          debugPrint('Push sync unavailable: ${e.runtimeType}');
          if (generation == _generation) _later();
        });
  }

  static Future<http.Response> deviceRequest(
    String base,
    String auth,
    String token,
    String platform, {
    String? previous,
    bool remove = false,
  }) {
    final url = Uri.parse('$base/notifications/device');
    final headers = {
      'Authorization': 'Bearer $auth',
      'Content-Type': 'application/json',
    };
    final body = jsonEncode({
      'token': token,
      if (!remove) 'platform': platform,
      if (!remove && previous != null && previous != token)
        'previousToken': previous,
    });
    return (remove
            ? http.delete(url, headers: headers, body: body)
            : http.put(url, headers: headers, body: body))
        .timeout(const Duration(seconds: 8));
  }

  Future<void> _remove(String base, String? auth, FirebaseMessaging fcm) async {
    final old = await _storage.read(key: _key);
    if (old == null) return;
    bool removed = false;
    if (auth != null) {
      try {
        removed =
            (await deviceRequest(
              base,
              auth,
              old,
              Platform.operatingSystem,
              remove: true,
            )).statusCode ==
            204;
      } catch (_) {}
    }
    try {
      await fcm.deleteToken().timeout(const Duration(seconds: 6));
      removed = true;
    } catch (_) {}
    if (removed) await _storage.delete(key: _key);
  }

  void signOut(String? token) {
    _generation++;
    _retry?.cancel();
    _attempt = 0;
    _pending = null;
    _access = null;
    _open = null;
    messenger.currentState?.clearSnackBars();
    final base = _base, fcm = _fcm;
    if (base == null || fcm == null) return;
    _queue = _queue
        .then((_) async => _remove(base, token, fcm))
        .catchError((Object _) {});
  }
}
