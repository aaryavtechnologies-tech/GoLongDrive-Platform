import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/data/api_service.dart';
import '../../core/data/auth_service.dart';
import 'city_ride_model.dart';

class CityRidesService {
  CityRidesService._();
  static CityRidesService? _instance;
  static CityRidesService get instance {
    if (_instance == null) {
      AuthService.session.addListener(_discardPreviousDriver);
      _instance = CityRidesService._();
    }
    return _instance!;
  }

  static void _discardPreviousDriver() {
    final previous = _instance!;
    _instance = CityRidesService._();
    previous.incomingRequests.value = [];
    previous.activeRide.value = null;
    previous.completedRides.value = [];
  }

  final ValueNotifier<List<CityRideRequest>> incomingRequests =
      ValueNotifier([]);
  final ValueNotifier<CityRideRequest?> activeRide = ValueNotifier(null);
  final ValueNotifier<List<CityRideRequest>> completedRides = ValueNotifier([]);

  bool _initialized = false;
  bool _refreshingCurrentRide = false;
  final int _session = AuthService.session.value;
  bool get _current => _session == AuthService.session.value;

  Future<void> initialize() async {
    if (!_current || _initialized) return;
    _initialized = true;
    // The old device-wide cache has no owner. Reload history from the
    // authenticated driver endpoint instead of guessing whose rides it held.
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(AuthService.legacyRideCache);
    if (!_current) return;
    await _loadLiveCompletedRides();
    await refreshCurrentActiveCityRide();
    // Always do a live fetch on first init — do NOT fall back to demo data here;
    // refreshIncomingRequests() will show empty list if authenticated with no rides.
    await refreshIncomingRequests();
  }

  /// Bypass the initialized guard and force a fresh fetch from the server.
  Future<void> forceRefresh() async {
    await refreshCurrentActiveCityRide();
    await refreshIncomingRequests();
  }

  // Keep the selected trip when a driver has more than one unfinished ride.
  bool selectActiveRide(Map<String, dynamic> booking) {
    if (!_current || !_isCityRide(booking) || booking['bookingType'] == null) return false;
    final ride = CityRideRequest.fromApiJson(booking);
    if (ride.id.isEmpty || ride.status == CityRideStatus.pending ||
        ride.status == CityRideStatus.cancelled || ride.status == CityRideStatus.completed) {
      return false;
    }
    activeRide.value = ride;
    return true;
  }

  /// Check if the driver already has an active city ride on the backend
  Future<void> refreshCurrentActiveCityRide() async {
    if (_refreshingCurrentRide) return;
    _refreshingCurrentRide = true;
    try {
      if (!_current) return;
      final token = await AuthService.getToken();
      if (!_current) return;
      if (token == null || token.isEmpty) return;

      final previous = activeRide.value;
      final selected = previous != null && !previous.isDemo &&
          previous.status != CityRideStatus.completed &&
          previous.status != CityRideStatus.cancelled ? previous.id : null;
      final query = selected == null ? '' : '?bookingId=${Uri.encodeQueryComponent(selected)}';
      final response = await ApiService.get('/driver/bookings/rides/current$query');
      if (!identical(previous, activeRide.value)) return;
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final rawRide = decoded['data']?['ride'];
        if (rawRide is Map<String, dynamic> && _isCityRide(rawRide)) {
          final parsed = CityRideRequest.fromApiJson(rawRide);
          if (selected != null && selected != parsed.id) return;
          if (parsed.id.isNotEmpty &&
              parsed.status != CityRideStatus.completed &&
              parsed.status != CityRideStatus.cancelled) {
            activeRide.value = parsed;
            return;
          }
        }
        // If current active ride became null (e.g. completed/cancelled remotely)
        if (rawRide == null &&
            activeRide.value != null &&
            !activeRide.value!.isDemo &&
            activeRide.value!.status != CityRideStatus.completed &&
            activeRide.value!.status != CityRideStatus.cancelled) {
          activeRide.value = null;
        }
      }
    } catch (e) {
      debugPrint('Could not fetch current city ride: $e');
    } finally {
      _refreshingCurrentRide = false;
    }
  }

  /// Adds a socket-delivered city request to the feed.
  ///
  /// [forceAccept] — set true when called from a `city:request` socket event,
  /// since the backend already classified it as a city ride by choosing that event.
  /// When false (default), checks bookingType/tripType to filter city vs long-distance.
  /// Returns false for non-city bookings so the dashboard keeps its intercity flow.
  bool ingestSocketRequest(Map<String, dynamic> payload, {bool forceAccept = false}) {
    if (!_current) return false;
    if (!forceAccept) {
      final bookingType = payload['bookingType']?.toString().toLowerCase();
      final tripType = payload['tripType']?.toString().toLowerCase();
      final isExplicitCityRide = bookingType == 'local' ||
          bookingType == 'city' ||
          tripType == 'local' ||
          tripType == 'city';
      if (!isExplicitCityRide) return false;
    }

    final ride = CityRideRequest.fromApiJson(payload);
    if (ride.id.isEmpty) return false;
    final requests = List<CityRideRequest>.from(incomingRequests.value)
      ..removeWhere((request) => request.id == ride.id)
      ..add(ride)
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    incomingRequests.value = requests;
    return true;
  }

  @visibleForTesting
  void populateDemoRequests() {
    final now = DateTime.now();
    incomingRequests.value = [
      CityRideRequest(
        id: 'cr_req_01',
        bookingId: 'CR-8821',
        riderName: 'Priya Sharma',
        riderRating: 4.9,
        riderRidesCount: 42,
        riderPhone: '+91 98251 23456',
        pickupAddress: 'Prahlad Nagar Garden, SG Highway',
        pickupLat: 23.0125,
        pickupLng: 72.5085,
        pickupDistanceKm: 0.9,
        pickupEtaMin: 3,
        dropAddress: 'AlphaOne Mall, Vastrapur Lake',
        dropLat: 23.0410,
        dropLng: 72.5320,
        tripDistanceKm: 4.2,
        tripDurationMin: 14,
        estimatedFare: 165.0,
        paymentMethod: 'UPI',
        ridePin: '4821',
        createdAt: now.subtract(const Duration(seconds: 40)),
      ),
      CityRideRequest(
        id: 'cr_req_02',
        bookingId: 'CR-8822',
        riderName: 'Aarav Patel',
        riderRating: 4.8,
        riderRidesCount: 89,
        riderPhone: '+91 97240 87654',
        pickupAddress: 'Navrangpura Bus Stand, CG Road',
        pickupLat: 23.0360,
        pickupLng: 72.5610,
        pickupDistanceKm: 1.4,
        pickupEtaMin: 5,
        dropAddress: 'Sabarmati Riverfront West, Paldi',
        dropLat: 23.0180,
        dropLng: 72.5710,
        tripDistanceKm: 5.6,
        tripDurationMin: 18,
        estimatedFare: 195.0,
        paymentMethod: 'Online',
        ridePin: '3159',
        createdAt: now.subtract(const Duration(minutes: 2)),
      ),
      CityRideRequest(
        id: 'cr_req_03',
        bookingId: 'CR-8823',
        riderName: 'Sneha Dave',
        riderRating: 5.0,
        riderRidesCount: 16,
        riderPhone: '+91 99099 11223',
        pickupAddress: 'Law Garden Khau Gali, Ellisbridge',
        pickupLat: 23.0238,
        pickupLng: 72.5564,
        pickupDistanceKm: 2.1,
        pickupEtaMin: 6,
        dropAddress: 'Kalupur Railway Station, Platform 1',
        dropLat: 23.0270,
        dropLng: 72.6010,
        tripDistanceKm: 6.8,
        tripDurationMin: 22,
        estimatedFare: 240.0,
        paymentMethod: 'Online',
        ridePin: '7724',
        createdAt: now.subtract(const Duration(minutes: 4)),
      ),
      CityRideRequest(
        id: 'cr_req_04',
        bookingId: 'CR-8824',
        riderName: 'Vikram Mehta',
        riderRating: 4.7,
        riderRidesCount: 128,
        riderPhone: '+91 98980 55443',
        pickupAddress: 'Iskcon Cross Roads, SG Highway',
        pickupLat: 23.0275,
        pickupLng: 72.5070,
        pickupDistanceKm: 2.8,
        pickupEtaMin: 8,
        dropAddress: 'Gujarat University Convention Hall',
        dropLat: 23.0378,
        dropLng: 72.5480,
        tripDistanceKm: 5.1,
        tripDurationMin: 16,
        estimatedFare: 180.0,
        paymentMethod: 'UPI',
        ridePin: '9042',
        createdAt: now.subtract(const Duration(minutes: 6)),
      ),
      CityRideRequest(
        id: 'cr_req_05',
        bookingId: 'CR-8825',
        riderName: 'Neha Joshi',
        riderRating: 4.9,
        riderRidesCount: 67,
        riderPhone: '+91 98790 22334',
        pickupAddress: 'Thaltej Metro Station, Thaltej',
        pickupLat: 23.0497,
        pickupLng: 72.5116,
        pickupDistanceKm: 1.1,
        pickupEtaMin: 4,
        dropAddress: 'Science City, Sola',
        dropLat: 23.0808,
        dropLng: 72.4936,
        tripDistanceKm: 5.9,
        tripDurationMin: 19,
        estimatedFare: 215.0,
        paymentMethod: 'UPI',
        ridePin: '6218',
        createdAt: now.subtract(const Duration(minutes: 8)),
      ),
      CityRideRequest(
        id: 'cr_req_06',
        bookingId: 'CR-8826',
        riderName: 'Rohan Shah',
        riderRating: 4.6,
        riderRidesCount: 31,
        riderPhone: '+91 90164 77882',
        pickupAddress: 'Maninagar Railway Station',
        pickupLat: 22.9988,
        pickupLng: 72.6118,
        pickupDistanceKm: 3.2,
        pickupEtaMin: 9,
        dropAddress: 'Kankaria Lake Gate 3',
        dropLat: 23.0063,
        dropLng: 72.6026,
        tripDistanceKm: 3.4,
        tripDurationMin: 12,
        estimatedFare: 145.0,
        paymentMethod: 'Online',
        ridePin: '5307',
        createdAt: now.subtract(const Duration(minutes: 11)),
      ),
      CityRideRequest(
        id: 'cr_req_07',
        bookingId: 'CR-8827',
        riderName: 'Ishita Desai',
        riderRating: 5.0,
        riderRidesCount: 24,
        riderPhone: '+91 94286 11990',
        pickupAddress: 'Bopal Cross Road, Bopal',
        pickupLat: 23.0330,
        pickupLng: 72.4652,
        pickupDistanceKm: 2.4,
        pickupEtaMin: 7,
        dropAddress: 'Prahlad Nagar Corporate Road',
        dropLat: 23.0120,
        dropLng: 72.5101,
        tripDistanceKm: 6.2,
        tripDurationMin: 21,
        estimatedFare: 230.0,
        paymentMethod: 'UPI',
        ridePin: '1946',
        createdAt: now.subtract(const Duration(minutes: 14)),
      ),
    ];
  }

  Future<void> ignoreRequest(String id) async {
    if (!_current) return;
    final list = List<CityRideRequest>.from(incomingRequests.value);
    final request = list.where((ride) => ride.id == id).firstOrNull;
    list.removeWhere((req) => req.id == id);
    incomingRequests.value = list;

    if (request != null && !request.isDemo) {
      try {
        await ApiService.post(
          '/driver/bookings/rides/$id/reject',
          body: {'reason': 'Ignored by driver'},
        );
      } catch (e) {
        debugPrint('Backend reject error (request hidden locally): $e');
      }
    }
  }

  void removeIncomingRequest(String bookingId) {
    if (!_current || bookingId.isEmpty) return;
    incomingRequests.value = incomingRequests.value
        .where((ride) => ride.id != bookingId && ride.bookingId != bookingId)
        .toList();
  }

  Future<bool> acceptRequest(CityRideRequest request) async {
    if (!_current) return false;
    try {
      if (!request.isDemo) {
        final response = await ApiService.post(
          '/driver/bookings/rides/${request.id}/accept',
        );
        if (response.statusCode < 200 || response.statusCode >= 300) {
          return false;
        }
      }
    } catch (e) {
      debugPrint('Backend accept error: $e');
      return false;
    }

    final list = List<CityRideRequest>.from(incomingRequests.value)
      ..removeWhere((ride) => ride.id == request.id);
    incomingRequests.value = list;
    activeRide.value = request.copyWith(status: CityRideStatus.accepted);
    return true;
  }

  Future<bool> markArrivedAtPickup() async {
    final current = activeRide.value;
    if (current == null) return false;
    try {
      if (!current.isDemo) {
        final res = await ApiService.post('/driver/bookings/rides/${current.id}/arrive');
        if (res.statusCode < 200 || res.statusCode >= 300) {
          return false;
        }
      }
    } catch (e) {
      debugPrint('Backend arrive error: $e');
      return false;
    }
    activeRide.value = current.copyWith(status: CityRideStatus.arrived);
    return true;
  }

  Future<bool> verifyPinAndStartRide(String pin, {double? lat, double? lng}) async {
    final current = activeRide.value;
    if (current == null) return false;

    if (current.isDemo && pin.trim() != current.ridePin.trim()) {
      return false;
    }

    try {
      if (!current.isDemo) {
        final response = await ApiService.post(
          '/driver/bookings/rides/${current.id}/start',
          body: {
            'otp': pin.trim(),
            'startLat': lat ?? current.pickupLat,
            'startLng': lng ?? current.pickupLng,
          },
        );
        if (response.statusCode < 200 || response.statusCode >= 300) {
          return false;
        }
      }
    } catch (e) {
      debugPrint('Backend start ride error: $e');
      return false;
    }

    activeRide.value = current.copyWith(status: CityRideStatus.inProgress);
    return true;
  }

  Future<bool> endCurrentRide() async {
    final current = activeRide.value;
    if (current == null) return false;

    try {
      if (!current.isDemo) {
        final response = await ApiService.post(
          '/driver/bookings/rides/${current.id}/end',
          body: {
            'actualDistance': current.tripDistanceKm > 0 ? current.tripDistanceKm : 2.0,
            'actualDuration': current.tripDurationMin > 0 ? current.tripDurationMin : 10,
            'finalFare': current.estimatedFare.round(),
          },
        );
        if (response.statusCode < 200 || response.statusCode >= 300) {
          return false;
        }
      }
    } catch (e) {
      debugPrint('Backend end ride error: $e');
      return false;
    }

    activeRide.value = current.copyWith(status: CityRideStatus.awaitingPayment);
    return true;
  }

  Future<CityRideRequest?> completeCurrentRide() async {
    final current = activeRide.value;
    if (current == null || current.paymentStatus.toLowerCase() != 'paid') {
      return null;
    }

    final completed = current.copyWith(
      status: CityRideStatus.completed,
      paymentMethod: 'Online',
      paymentStatus: 'Paid',
      completedAt: DateTime.now(),
    );

    // Call backend API if real ID
    try {
      if (!current.isDemo) {
        final response = await ApiService.post(
          '/driver/bookings/rides/${current.id}/complete',
          body: {'cashCollected': false},
        );
        if (response.statusCode < 200 || response.statusCode >= 300) {
          return null;
        }
      }
    } catch (e) {
      debugPrint('Backend complete ride error: $e');
      return null;
    }

    // Add to completed list
    final history = List<CityRideRequest>.from(completedRides.value);
    history.insert(0, completed);
    completedRides.value = history;

    activeRide.value = completed;
    return completed;
  }

  Future<void> markCompletedFromSocket({String? paymentMethod}) async {
    final current = activeRide.value;
    if (current == null || current.status == CityRideStatus.completed) return;

    final completed = current.copyWith(
      status: CityRideStatus.completed,
      paymentMethod: paymentMethod ?? 'Online',
      paymentStatus: 'Paid',
      completedAt: DateTime.now(),
    );
    final history = List<CityRideRequest>.from(completedRides.value)
      ..removeWhere((r) => r.id == completed.id)
      ..insert(0, completed);
    completedRides.value = history;
    activeRide.value = completed;
  }

  void markPaymentReceivedFromSocket() {
    final current = activeRide.value;
    if (current == null || current.status != CityRideStatus.awaitingPayment) {
      return;
    }
    activeRide.value = current.copyWith(
      paymentMethod: 'Online',
      paymentStatus: 'Paid',
    );
  }

  void updatePaymentModeFromSocket(String method) {
    final current = activeRide.value;
    if (current == null) return;
    activeRide.value = current.copyWith(paymentMethod: method);
  }

  Future<bool> cancelActiveRide(String reason, {String? details}) async {
    final current = activeRide.value;
    if (current == null) return false;
    try {
      if (!current.isDemo) {
        final res = await ApiService.post(
          '/driver/bookings/rides/${current.id}/cancel',
          body: {
            'reason': reason,
            if (details != null && details.trim().isNotEmpty) 'details': details.trim(),
          },
        );
        if (res.statusCode < 200 || res.statusCode >= 300) {
          return false;
        }
      }
    } catch (e) {
      debugPrint('Backend cancel city ride error: $e');
      return false;
    }
    activeRide.value = null;
    return true;
  }

  Future<void> simulateRiderCancel({
    String reason = 'Passenger cancelled the ride request',
    double fee = 50.0,
  }) async {
    final current = activeRide.value;
    if (current == null) return;

    final cancelled = current.copyWith(
      status: CityRideStatus.cancelled,
      cancellationReason: reason,
      cancellationFee: fee,
      completedAt: DateTime.now(),
    );

    final history = List<CityRideRequest>.from(completedRides.value);
    history.insert(0, cancelled);
    completedRides.value = history;

    activeRide.value = cancelled;
  }

  void clearActiveRide() {
    activeRide.value = null;
  }

  Future<void> refreshIncomingRequests() async {
    try {
      if (!_current) return;
      final token = await AuthService.getToken();
      if (!_current) return;
      if (token == null || token.isEmpty) {
        incomingRequests.value = incomingRequests.value.where((ride) => ride.isDemo).toList();
        return;
      }

      final response =
          await ApiService.get('/driver/bookings/rides/available');
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final data = decoded['data'];
        final rawRides = data is Map<String, dynamic> ? data['rides'] : null;
        if (rawRides is List) {
          final rides = rawRides
              .whereType<Map<String, dynamic>>()
              .where(_isCityRide)
              .map(CityRideRequest.fromApiJson)
              .where((ride) => ride.id.isNotEmpty)
              .toList()
            ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

          // Always update the list with live data (may be empty — that's fine).
          // Do NOT fall back to demo rides when authenticated; empty = no real requests.
          incomingRequests.value = rides;
          return;
        }
      }
    } catch (e) {
      debugPrint('Could not load live city rides: $e');
    }
    // Only reach here on network error — keep existing list (don't overwrite with demos)
  }

  bool _isCityRide(Map<String, dynamic> ride) {
    final bookingType = ride['bookingType']?.toString().toLowerCase();
    final tripType = ride['tripType']?.toString().toLowerCase();
    final isShortRide = ride['isShortRide'] == true;
    return bookingType == null ||
        bookingType == 'local' ||
        bookingType == 'city_ride' ||
        tripType == 'city ride' ||
        tripType == 'local' ||
        tripType == 'city' ||
        isShortRide;
  }

  void replaceCompletedHistory(List<dynamic> rides) {
    if (!_current) return;
    final completed = <String, CityRideRequest>{};
    for (final data in rides.whereType<Map<String, dynamic>>()) {
      if (!_isCityRide(data)) continue;
      final ride = CityRideRequest.fromApiJson(data);
      if (ride.id.isNotEmpty && ride.status == CityRideStatus.completed) {
        completed[ride.id] = ride;
      }
    }
    completedRides.value = completed.values.toList()
      ..sort((a, b) => (b.completedAt ?? b.createdAt)
          .compareTo(a.completedAt ?? a.createdAt));
  }

  Future<void> _loadLiveCompletedRides() async {
    try {
      if (!_current) return;
      final token = await AuthService.getToken();
      if (!_current) return;
      if (token == null || token.isEmpty) return;

      final response = await ApiService.get('/driver/bookings/rides/history');
      if (response.statusCode < 200 || response.statusCode >= 300) return;

      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final data = decoded['data'];
      final rawRides = data is Map<String, dynamic> ? data['rides'] : null;
      if (rawRides is! List) return;

      replaceCompletedHistory(rawRides);
    } catch (e) {
      debugPrint('Could not load live city ride history: $e');
    }
  }

}
