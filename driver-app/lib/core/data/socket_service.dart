import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;
import '../config/env_config.dart';
import 'auth_service.dart';

/// SocketService — manages the persistent WebSocket connection for the driver app.
///
/// Key events:
///   ride:request       → A new ride request has been broadcast to this driver
///   ride:request_taken → Another driver accepted the same request (dismiss screen)
///
/// Usage:
///   await SocketService.init();   // call from dashboard on login / go-online
///   SocketService.disconnect();   // call on logout / go-offline (optional)
class SocketService {
  static io.Socket? _socket;

  // ── Streams ─────────────────────────────────────────────────────────────────

  /// Emits the booking Map when a new ride request is received for this driver
  static final StreamController<Map<String, dynamic>> _rideRequestController =
      StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onRideRequest =>
      _rideRequestController.stream;

  /// Emits the booking Map when a new CITY ride request arrives (city:request event)
  static final StreamController<Map<String, dynamic>>
      _cityRideRequestController = StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onCityRideRequest =>
      _cityRideRequestController.stream;

  /// Emits a bookingId string when another driver takes the same broadcasted ride
  static final StreamController<String> _rideTakenController =
      StreamController.broadcast();
  static Stream<String> get onRideTaken => _rideTakenController.stream;

  /// FCM can deliver a taken event when the socket is disconnected.
  static void notifyRideTaken(String bookingId) {
    _rideTakenController.add(bookingId);
  }

  /// Emits when payment is received from the user
  static final StreamController<Map<String, dynamic>>
      _paymentReceivedController = StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onPaymentReceived =>
      _paymentReceivedController.stream;

  /// Emits when trip is completed
  static final StreamController<Map<String, dynamic>> _rideCompletedController =
      StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onRideCompleted =>
      _rideCompletedController.stream;

  /// Emits when a ride/booking is cancelled
  static final StreamController<Map<String, dynamic>> _rideCancelledController =
      StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onRideCancelled =>
      _rideCancelledController.stream;

  static void notifyRideCancelled(String bookingId) {
    _rideCancelledController.add({'bookingId': bookingId});
  }

  /// Emits when a customer selects a payment mode after a city ride ends.
  static final StreamController<Map<String, dynamic>>
      _cityPaymentModeController = StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onCityPaymentModeSelected =>
      _cityPaymentModeController.stream;

  // ── Reconnect state ──────────────────────────────────────────────────────────
  static bool _intentionalDisconnect = false;
  static int _reconnectDelaySeconds = 2;
  static Timer? _reconnectTimer;
  static int? _initializingSession;
  static bool _watchingSession = false;

  // ── Public API ───────────────────────────────────────────────────────────────

  static bool get isConnected => _socket?.connected ?? false;

  /// Initialise and connect the socket. Safe to call multiple times.
  static Future<void> init() async {
    if (!_watchingSession) {
      AuthService.session.addListener(disconnect);
      _watchingSession = true;
    }
    final session = AuthService.session.value;
    if (_initializingSession == session) return;
    // Only skip if socket exists AND is actively connected
    if (_socket != null && _socket!.connected) return;
    // Clean up any stale disconnected socket before reiniting
    if (_socket != null && !_socket!.connected) {
      _socket!.dispose();
      _socket = null;
    }
    _initializingSession = session;

    try {
      final token = await AuthService.getAccessTokenForRequest();
      final driverId = await AuthService.getUserId();
      if (session != AuthService.session.value) return;

      if (token == null || driverId == null) {
        debugPrint('SocketService: No auth token or driverId — skipping init');
        return;
      }

      _intentionalDisconnect = false;

      _socket = io.io(
        EnvConfig.socketUrl,
        io.OptionBuilder()
            .setTransports(['websocket'])
            .enableForceNew()
            .disableAutoConnect()
            .setExtraHeaders({'Authorization': 'Bearer $token'})
            .build(),
      );

      _socket!.connect();

      // ── Connection events ──────────────────────────────────────────────────────

      _socket!.onConnect((_) {
        if (session != AuthService.session.value) return;
        debugPrint('✅ SocketService connected: ${_socket!.id}');
        _reconnectDelaySeconds = 2; // reset back-off on successful connect
        // Register this driver so the server can target them
        _socket!.emit('driver:join', {'driverId': driverId});
      });

      _socket!.onDisconnect((_) {
        if (session != AuthService.session.value) return;
        debugPrint('❌ SocketService disconnected');
        if (!_intentionalDisconnect) _scheduleReconnect();
      });

      _socket!.onConnectError((err) {
        if (session != AuthService.session.value) return;
        debugPrint('⚠️  SocketService connect error: $err');
        if (!_intentionalDisconnect) _scheduleReconnect();
      });

      // ── Ride events ────────────────────────────────────────────────────────────

      /// New city ride request (city:request) — goes to CityRidesScreen directly
      _socket!.on('city:request', (data) {
        if (session != AuthService.session.value) return;
        final booking = data is Map ? (data['booking'] ?? data) : null;
        if (booking != null) {
          _cityRideRequestController.add(Map<String, dynamic>.from(booking));
        }
      });

      /// New ride request broadcast — show IncomingRequestScreen + play sound
      _socket!.on('ride:request', (data) {
        if (session != AuthService.session.value) return;
        final booking = data is Map ? (data['booking'] ?? data) : null;
        if (booking != null) {
          _rideRequestController.add(Map<String, dynamic>.from(booking));
        }
      });

      /// Another driver accepted the same ride — dismiss IncomingRequestScreen
      _socket!.on('ride:request_taken', (data) {
        if (session != AuthService.session.value) return;
        final bookingId = data is Map ? data['bookingId']?.toString() : null;
        if (bookingId != null) {
          _rideTakenController.add(bookingId);
        }
      });

      _socket!.on('payment:received', (data) {
        if (session != AuthService.session.value) return;
        if (data is Map) {
          _paymentReceivedController.add(Map<String, dynamic>.from(data));
        }
      });

      _socket!.on('ride:completed', (data) {
        if (session != AuthService.session.value) return;
        if (data is Map) {
          _rideCompletedController.add(Map<String, dynamic>.from(data));
        }
      });

      _socket!.on('ride:cancelled', (data) {
        if (session != AuthService.session.value) return;
        if (data is Map) {
          _rideCancelledController.add(Map<String, dynamic>.from(data));
        }
      });

      _socket!.on('booking:cancelled', (data) {
        if (session != AuthService.session.value) return;
        if (data is Map) {
          _rideCancelledController.add(Map<String, dynamic>.from(data));
        }
      });

      _socket!.on('city:payment_mode_selected', (data) {
        if (session != AuthService.session.value) return;
        if (data is Map) {
          _cityPaymentModeController.add(Map<String, dynamic>.from(data));
        }
      });
    } finally {
      if (_initializingSession == session) _initializingSession = null;
    }
  }

  /// Gracefully disconnect — call on logout or going offline
  static void disconnect() {
    _intentionalDisconnect = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _socket?.dispose();
    _socket = null;
    debugPrint('SocketService: intentionally disconnected');
  }

  /// Force a full reconnect — useful when the driver toggles back online.
  static Future<void> reconnect() async {
    _intentionalDisconnect = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    if (_socket != null) {
      _socket!.dispose();
      _socket = null;
    }
    await init();
  }

  /// Broadcast real-time driver coordinates to customer & ride room
  static void emitDriverLocation({
    required String bookingId,
    String? customerId,
    String? driverId,
    required double latitude,
    required double longitude,
    double heading = 0,
    double speed = 0,
    required double accuracy,
    required DateTime timestamp,
  }) {
    if (_socket != null && _socket!.connected) {
      _socket!.emit('driver:location_update', {
        'bookingId': bookingId,
        'customerId': customerId,
        if (driverId != null) 'driverId': driverId,
        'latitude': latitude,
        'longitude': longitude,
        'heading': heading,
        'speed': speed,
        'accuracy': accuracy,
        'timestamp': timestamp.toUtc().toIso8601String(),
      });
    }
  }

  /// Update idle driver coordinates when online so nearby users see them on the map
  static void emitIdleLocation({
    required String driverId,
    required double latitude,
    required double longitude,
    double heading = 0,
  }) {
    if (_socket != null && _socket!.connected) {
      _socket!.emit('driver:update_location', {
        'driverId': driverId,
        'latitude': latitude,
        'longitude': longitude,
        'heading': heading,
      });
    }
  }

  /// Join a ride-specific socket room
  static void joinRide(String bookingId) {
    if (_socket != null && _socket!.connected) {
      _socket!.emit('ride:join', {'bookingId': bookingId});
    }
  }

  // ── Private helpers ──────────────────────────────────────────────────────────

  /// Exponential back-off reconnect (2s → 4s → 8s → max 30s)
  static void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer =
        Timer(Duration(seconds: _reconnectDelaySeconds), () async {
      debugPrint('🔄 SocketService: reconnecting...');
      _reconnectDelaySeconds = (_reconnectDelaySeconds * 2).clamp(2, 30);
      _socket?.connect();
    });
  }
}
