// lib/core/services/socket_service.dart
//
// User-app Socket.io service.
// Connects to the backend, registers the customer, and streams real-time
// booking events (driver assignment, cancellations, etc.) to the UI.
//
// Usage:
//   await UserSocketService.init(customerId);   // call after login
//   UserSocketService.onDriverAssigned.listen(…); // subscribe in a widget
//   UserSocketService.dispose();                // call on logout

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;
import 'auth_service.dart';

class UserSocketService {
  static const String _socketUrl = 'https://api.golongdrive.online';

  static io.Socket? _socket;
  static bool _intentionalDisconnect = false;
  static int _reconnectDelay = 2;
  static Timer? _reconnectTimer;
  static final Set<String> _joinedRides = {};

  // ── Event streams ──────────────────────────────────────────────────────────

  /// Emits when a driver is assigned to the user's booking.
  /// Payload: { bookingId, rideStatus, driver: { id, fullName, phoneNumber, profileImage, vehicle } }
  static final StreamController<Map<String, dynamic>> _driverAssignedCtrl =
      StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onDriverAssigned =>
      _driverAssignedCtrl.stream;

  /// Emits when no driver is available.
  /// Payload: { bookingId, message }
  static final StreamController<Map<String, dynamic>> _noDriverCtrl =
      StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onNoDriver => _noDriverCtrl.stream;

  /// Emits when the booking status changes (general purpose).
  /// Payload: { bookingId, status, ... }
  static final StreamController<Map<String, dynamic>> _statusUpdateCtrl =
      StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onStatusUpdate =>
      _statusUpdateCtrl.stream;

  static final StreamController<Map<String, dynamic>> _rideStartedCtrl =
      StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onRideStarted =>
      _rideStartedCtrl.stream;

  static final StreamController<Map<String, dynamic>> _rideCompletedCtrl =
      StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onRideCompleted =>
      _rideCompletedCtrl.stream;

  static final StreamController<Map<String, dynamic>> _rideAwaitingPaymentCtrl =
      StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onRideAwaitingPayment =>
      _rideAwaitingPaymentCtrl.stream;

  static final StreamController<Map<String, dynamic>> _driverArrivedCtrl =
      StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onDriverArrived =>
      _driverArrivedCtrl.stream;

  static final StreamController<Map<String, dynamic>> _driverLocationCtrl =
      StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onDriverLocation =>
      _driverLocationCtrl.stream;

  static final StreamController<void> _nearbyChangedCtrl = StreamController.broadcast();
  static Stream<void> get onNearbyChanged => _nearbyChangedCtrl.stream;
  static final StreamController<void> _connectedCtrl = StreamController.broadcast();
  static Stream<void> get onConnected => _connectedCtrl.stream;

  static final StreamController<Map<String, dynamic>> _rideCancelledCtrl =
      StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onRideCancelled =>
      _rideCancelledCtrl.stream;

  static final StreamController<Map<String, dynamic>> _cityDriverRejectedCtrl =
      StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onCityDriverRejected =>
      _cityDriverRejectedCtrl.stream;

  static final StreamController<Map<String, dynamic>> _cityDriverAssignedCtrl =
      StreamController.broadcast();
  static Stream<Map<String, dynamic>> get onCityDriverAssigned =>
      _cityDriverAssignedCtrl.stream;

  // ── Public API ─────────────────────────────────────────────────────────────

  static bool get isConnected => _socket?.connected ?? false;

  /// Connect and register the customer on the backend socket.
  static Future<void> init() async {
    if (_socket != null && _socket!.connected) return;

    final token = await AuthService.getAccessTokenForRequest();
    final customerId = await AuthService.getUserId();

    if (token == null || customerId == null) {
      debugPrint('UserSocketService: No auth — skipping socket init');
      return;
    }

    _intentionalDisconnect = false;

    _socket = io.io(
      _socketUrl,
      io.OptionBuilder()
          .setTransports(['websocket'])
          .disableAutoConnect()
          .setExtraHeaders({'Authorization': 'Bearer $token'})
          .build(),
    );

    _socket!.connect();

    _socket!.onConnect((_) {
      debugPrint('✅ UserSocketService connected: ${_socket!.id}');
      _reconnectDelay = 2;
      // Register this customer so backend can target them
      _socket!.emit('customer:join', {'customerId': customerId});
      for (final ride in _joinedRides) {
        _socket!.emit('ride:join', {'bookingId': ride});
      }
      _connectedCtrl.add(null);
    });

    _socket!.onDisconnect((_) {
      debugPrint('❌ UserSocketService disconnected');
      if (!_intentionalDisconnect) _scheduleReconnect();
    });

    _socket!.onConnectError((err) {
      debugPrint('⚠️  UserSocketService connect error: $err');
      if (!_intentionalDisconnect) _scheduleReconnect();
    });

    // ── Events ───────────────────────────────────────────────────────────────

    /// Driver successfully assigned — update the UI immediately
    _socket!.on('booking:driver_assigned', (data) {
      debugPrint('📥 booking:driver_assigned: $data');
      if (data is Map) {
        _driverAssignedCtrl.add(Map<String, dynamic>.from(data));
      }
    });

    /// No driver found — tell user to wait
    _socket!.on('booking:no_driver', (data) {
      debugPrint('📥 booking:no_driver: $data');
      if (data is Map) {
        _noDriverCtrl.add(Map<String, dynamic>.from(data));
      }
    });

    /// General booking status updates (started, completed, cancelled)
    _socket!.on('booking:status_update', (data) {
      debugPrint('📥 booking:status_update: $data');
      if (data is Map) {
        _statusUpdateCtrl.add(Map<String, dynamic>.from(data));
      }
    });

    /// Specific trip lifecycle events
    _socket!.on('ride:started', (data) {
      debugPrint('📥 ride:started: $data');
      if (data is Map) {
        _rideStartedCtrl.add(Map<String, dynamic>.from(data));
      }
    });

    _socket!.on('ride:completed', (data) {
      debugPrint('📥 ride:completed: $data');
      if (data is Map) {
        _rideCompletedCtrl.add(Map<String, dynamic>.from(data));
      }
    });

    _socket!.on('ride:awaiting_payment', (data) {
      debugPrint('📥 ride:awaiting_payment: $data');
      if (data is Map) {
        _rideAwaitingPaymentCtrl.add(Map<String, dynamic>.from(data));
      }
    });

    _socket!.on('ride:driver_arrived', (data) {
      debugPrint('📥 ride:driver_arrived: $data');
      if (data is Map) {
        _driverArrivedCtrl.add(Map<String, dynamic>.from(data));
      }
    });

    _socket!.on('driver:location', (data) {
      if (data is Map) {
        _driverLocationCtrl.add(Map<String, dynamic>.from(data));
      }
    });

    _socket!.on('nearby:changed', (_) => _nearbyChangedCtrl.add(null));

    _socket!.on('ride:cancelled', (data) {
      debugPrint('📥 ride:cancelled: $data');
      if (data is Map) {
        _rideCancelledCtrl.add(Map<String, dynamic>.from(data));
      }
    });

    _socket!.on('booking:cancelled', (data) {
      debugPrint('📥 booking:cancelled: $data');
      if (data is Map) {
        _rideCancelledCtrl.add(Map<String, dynamic>.from(data));
      }
    });

    _socket!.on('city:driver_rejected', (data) {
      debugPrint('📥 city:driver_rejected: $data');
      if (data is Map) {
        _cityDriverRejectedCtrl.add(Map<String, dynamic>.from(data));
      }
    });

    _socket!.on('city:driver_assigned', (data) {
      debugPrint('📥 city:driver_assigned: $data');
      if (data is Map) {
        final mapped = Map<String, dynamic>.from(data);
        _cityDriverAssignedCtrl.add(mapped);
        _driverAssignedCtrl.add(mapped);
      }
    });
  }

  /// Join a ride socket room
  static void joinRide(String bookingId) {
    _joinedRides.add(bookingId);
    if (_socket != null && _socket!.connected) {
      _socket!.emit('ride:join', {'bookingId': bookingId});
    }
  }

  /// Notify local listeners that a ride was cancelled
  static void notifyRideCancelled(String bookingId, {String? cancelledBy, String? reason}) {
    final payload = {
      'bookingId': bookingId,
      'tripId': bookingId,
      'status': 'cancelled',
      'cancelledBy': cancelledBy ?? 'Customer',
      'reason': reason ?? 'Ride cancelled',
    };
    _rideCancelledCtrl.add(payload);
  }

  /// Disconnect cleanly (on logout)
  static void dispose() {
    _intentionalDisconnect = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _socket?.disconnect();
    _socket = null;
    _joinedRides.clear();
    debugPrint('UserSocketService: disposed');
  }

  // ── Private ────────────────────────────────────────────────────────────────

  static void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(seconds: _reconnectDelay), () {
      debugPrint('🔄 UserSocketService: reconnecting...');
      _reconnectDelay = (_reconnectDelay * 2).clamp(2, 30);
      _socket?.connect();
    });
  }
}
