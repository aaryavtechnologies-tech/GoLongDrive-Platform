import 'dart:io';
import 'package:flutter/services.dart';
import '../../app/router.dart';
import 'api_service.dart';

/// Small bridge to the Android online service and system overlay.
class RideOverlayBridge {
  RideOverlayBridge._();
  static const _channel = MethodChannel('golongdrive/ride_overlay');

  static void initialize() {
    if (!Platform.isAndroid) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openRoute') _openRoute(call.arguments?.toString());
    });
  }

  static Future<void> checkInitialRoute() async {
    if (!Platform.isAndroid) return;
    _openRoute(await _channel.invokeMethod<String>('takeRoute'));
  }

  static void _openRoute(String? route) {
    if (route == 'active') appRouter.go('/rides/current');
    if (route?.startsWith('offer:') == true) {
      appRouter.go('/rides/available');
    }
  }

  static Future<void> setOnline(bool online) async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod('setOnline',
        {'online': online, 'api': ApiService.baseUrl});
  }

  static Future<void> setTokens({String? access, String? refresh}) async {
    if (Platform.isAndroid) {
      await _channel.invokeMethod('setTokens', {
        if (access != null) 'access': access,
        if (refresh != null) 'refresh': refresh,
      });
    }
  }

  static Future<void> clearTokens() async {
    if (Platform.isAndroid) await _channel.invokeMethod('clearTokens');
  }

  static Future<Map<String, bool>> permissions() async {
    if (!Platform.isAndroid) return {};
    final raw = await _channel.invokeMapMethod<String, bool>('permissions');
    return raw ?? {};
  }

  static Future<void> openSetting(String kind) async {
    if (Platform.isAndroid) {
      await _channel.invokeMethod('openSetting', {'kind': kind});
    }
  }

  static Future<void> offer(String bookingId) async {
    if (Platform.isAndroid) {
      await _channel.invokeMethod('offer', {'bookingId': bookingId});
    }
  }

  static Future<void> taken(String bookingId) async {
    if (Platform.isAndroid) {
      await _channel.invokeMethod('taken', {'bookingId': bookingId});
    }
  }

  static Future<void> cancelled(String bookingId) async {
    if (Platform.isAndroid) {
      await _channel.invokeMethod('cancelled', {'bookingId': bookingId});
    }
  }
}
