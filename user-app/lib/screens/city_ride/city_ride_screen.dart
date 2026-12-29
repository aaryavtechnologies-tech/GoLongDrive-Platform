import '../../core/widgets/driver_avatar.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/data/directions_service.dart';
import '../../core/data/places_service.dart';
import '../../core/services/booking_service.dart';
import '../../core/services/city_ride_service.dart';
import '../../core/services/socket_service.dart';
import '../../core/services/user_scope.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text_styles.dart';
import '../../core/utils/polyline_decoder.dart';
import '../../widgets/primary_button.dart';
import '../booking/location_search_sheet.dart';

enum _CityStep {
  locations,
  selectRide,
  searching,
  assigned,
  arrived,
  inProgress,
  awaitingPayment,
  completed,
}

class CityRideScreen extends StatefulWidget {
  final bool showBackButton;
  const CityRideScreen({super.key, this.showBackButton = true});

  @override
  State<CityRideScreen> createState() => _CityRideScreenState();
}

class _CityRideScreenState extends State<CityRideScreen> {
  static const _offerExpiredMessage =
      'No driver accepted this request. Try all nearby drivers or cancel and book again.';
  GoogleMapController? _mapController;
  late Razorpay _razorpay;

  _CityStep _step = _CityStep.locations;

  // Locations
  String _pickupAddress = 'Detecting your pickup location...';
  LatLng _pickupLatLng = const LatLng(23.0225, 72.5714);
  bool _hasPickup = false;
  LatLng? _candidatePickup;
  String _candidateAddress = 'Finding your address...';
  bool _pickupAddressLoading = true;
  bool _candidateAddressValid = false;
  bool _mapDragging = false;
  bool _locationPermissionGranted = false;
  String? _locationError;
  int _geocodeGeneration = 0;
  int _pickupInteractionGeneration = 0;
  Timer? _geocodeDebounce;
  int _nearbyFetchGeneration = 0;
  BitmapDescriptor? _carIcon;
  BitmapDescriptor? _autoIcon;
  final Map<String, LatLng> _animatedDriverPositions = {};
  Timer? _markerAnimation;

  String? _dropAddress;
  LatLng? _dropLatLng;

  // Route & Pricing
  List<LatLng> _routePoints = [];
  double _distanceKm = 0;
  int _durationMin = 0;
  String _distanceText = '';
  String _durationText = '';
  bool _loadingEstimate = false;
  String? _estimateFallbackMessage;

  // Vehicles & Drivers
  List<CityVehicleOption> _vehicles = [];
  String _selectedVehicleId = 'Auto';
  String _vehicleCategory = 'Auto';
  List<NearbyDriver> _nearbyDrivers = [];
  bool _loadingDrivers = false;
  String? _driverLoadError;
  bool _driverEndpointUnavailable = false;
  String? _selectedDriverId; // null => Auto-match nearest driver
  final String _preferredPayment = 'Online';

  // Active Booking State
  String? _activeBookingId;
  String? _activeMongoId;
  Map<String, dynamic>? _activeBooking;
  Map<String, dynamic>? _assignedDriver;
  String _rideOtp = '';
  LatLng? _liveDriverLatLng;
  bool _isSubmitting = false;
  bool _isSyncingRide = false;
  bool _cancellationInProgress = false;
  bool _onlinePaymentReceived = false;
  bool _isProcessingOnlinePay = false;
  String? _paymentRecordId;
  String? _razorpayOrderId;
  String? _rejectedBannerMsg;
  int _rating = 5;

  // Subscriptions & Timers
  Timer? _nearbyDriversTimer;
  Timer? _ridePollTimer;
  StreamSubscription? _driverAssignedSub;
  StreamSubscription? _driverRejectedSub;
  StreamSubscription? _noDriverSub;
  StreamSubscription? _driverArrivedSub;
  StreamSubscription? _rideStartedSub;
  StreamSubscription? _rideAwaitingPaymentSub;
  StreamSubscription? _rideCompletedSub;
  StreamSubscription? _rideCancelledSub;
  StreamSubscription? _statusUpdateSub;
  StreamSubscription? _driverLocationSub;
  StreamSubscription? _nearbyChangedSub;

  @override
  void initState() {
    super.initState();
    _razorpay = Razorpay();
    _razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, _handleRazorpaySuccess);
    _razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, _handleRazorpayError);
    _razorpay.on(Razorpay.EVENT_EXTERNAL_WALLET, (_) {});

    _loadVehicleIcons();

    _initFlow();
  }

  Future<void> _initFlow() async {
    await UserSocketService.init();
    if (!mounted) return;
    _bindSocketListeners();
    await _restoreActiveCityRideIfAny();
    if (!mounted) return;
    if (_step == _CityStep.locations) await _detectCurrentPickup();
    if (!mounted) return;
    _nearbyDriversTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted &&
          !_driverEndpointUnavailable &&
          (_step == _CityStep.locations || _step == _CityStep.selectRide)) {
        _fetchNearbyDrivers();
      }
    });
  }

  void _bindSocketListeners() {
    _nearbyChangedSub = UserSocketService.onNearbyChanged.listen((_) {
      if (mounted && (_step == _CityStep.locations || _step == _CityStep.selectRide)) {
        _fetchNearbyDrivers();
      }
    });
    _driverAssignedSub = UserSocketService.onDriverAssigned.listen((data) {
      if (!mounted || !_matchesBooking(data)) return;
      _onDriverAssignedPayload(data);
    });

    _driverRejectedSub = UserSocketService.onCityDriverRejected.listen((data) {
      if (!mounted || !_matchesBooking(data)) return;
      setState(() {
        _rejectedBannerMsg = data['reason']?.toString() ??
            'Selected driver could not accept. Choose another driver or broadcast to all nearby drivers.';
      });
      _fetchNearbyDrivers();
    });

    _noDriverSub = UserSocketService.onNoDriver.listen((data) {
      if (!mounted || !_matchesBooking(data) || _step != _CityStep.searching) {
        return;
      }
      setState(() => _rejectedBannerMsg = _offerExpiredMessage);
    });

    _driverArrivedSub = UserSocketService.onDriverArrived.listen((data) {
      if (!mounted || !_matchesBooking(data)) return;
      final pin = data['ridePin']?.toString();
      setState(() {
        if (pin != null && pin.isNotEmpty) _rideOtp = pin;
        _step = _CityStep.arrived;
      });
    });

    _rideStartedSub = UserSocketService.onRideStarted.listen((data) {
      if (!mounted || !_matchesBooking(data)) return;
      setState(() => _step = _CityStep.inProgress);
      _fitActiveRoute();
    });

    _rideAwaitingPaymentSub =
        UserSocketService.onRideAwaitingPayment.listen((data) {
      if (!mounted || !_matchesBooking(data)) return;
      setState(() {
        if (data['finalFare'] != null && _activeBooking != null) {
          _activeBooking!['finalFare'] = data['finalFare'];
        }
        _step = _CityStep.awaitingPayment;
      });
    });

    _rideCompletedSub = UserSocketService.onRideCompleted.listen((data) {
      if (!mounted || !_matchesBooking(data)) return;
      _stopRidePolling();
      setState(() => _step = _CityStep.completed);
    });

    _rideCancelledSub = UserSocketService.onRideCancelled.listen((data) {
      if (!mounted || !_matchesBooking(data)) return;
      final by = (data['cancelledBy'] ?? 'Driver').toString();
      if (by.toLowerCase() != 'customer') {
        _onRemoteCancelled(by, (data['reason'] ?? 'Ride cancelled').toString());
      }
    });

    _statusUpdateSub = UserSocketService.onStatusUpdate.listen((data) {
      if (!mounted || !_matchesBooking(data)) return;
      _syncRideFromBackend();
    });

    _driverLocationSub = UserSocketService.onDriverLocation.listen((data) {
      if (!mounted || !_matchesBooking(data)) return;
      final lat = (data['latitude'] as num?)?.toDouble();
      final lng = (data['longitude'] as num?)?.toDouble();
      if (lat != null && lng != null) {
        setState(() => _liveDriverLatLng = LatLng(lat, lng));
      }
    });
  }

  bool _matchesBooking(Map<String, dynamic> data) {
    if (_activeBookingId == null && _activeMongoId == null) return false;
    final incBooking = data['bookingId']?.toString();
    final incId = (data['_id'] ?? data['id'])?.toString();
    if (incBooking == null && incId == null) return true;
    return (incBooking != null &&
            (incBooking == _activeBookingId || incBooking == _activeMongoId)) ||
        (incId != null &&
            (incId == _activeBookingId || incId == _activeMongoId));
  }

  Future<void> _restoreActiveCityRideIfAny() async {
    final current = await CityRideService.getCurrentCityRide();
    if (current == null || !mounted) return;
    _applyBackendRide(current);
    if (_step != _CityStep.completed && _step != _CityStep.locations) {
      _startRidePolling();
    }
  }

  void _applyBackendRide(Map<String, dynamic> ride) {
    final status = (ride['rideStatus'] ?? '').toString().toLowerCase().trim();
    if (status.contains('cancel')) {
      _resetToBooking();
      return;
    }
    if (status == 'trip completed') {
      _stopRidePolling();
    }

    _activeBooking = ride;
    _activeBookingId = ride['bookingId']?.toString();
    _activeMongoId = ride['_id']?.toString();
    _onlinePaymentReceived =
        (ride['paymentStatus'] ?? '').toString().toLowerCase() == 'paid';

    if (_activeBookingId != null) UserSocketService.joinRide(_activeBookingId!);
    if (_activeMongoId != null) UserSocketService.joinRide(_activeMongoId!);

    final otp = (ride['rideOtp'] ??
            (ride['customer'] is Map ? ride['customer']['ridePin'] : null) ??
            '')
        .toString();
    if (otp.isNotEmpty) _rideOtp = otp;

    if (ride['driver'] is Map<String, dynamic>) {
      _assignedDriver = ride['driver'] as Map<String, dynamic>;
      final loc = _assignedDriver!['currentLocation'];
      if (loc is Map && loc['lat'] != null && loc['lng'] != null) {
        _liveDriverLatLng = LatLng(
          (loc['lat'] as num).toDouble(),
          (loc['lng'] as num).toDouble(),
        );
      }
    }

    _pickupAddress = (ride['pickupAddress'] ?? _pickupAddress).toString();
    _dropAddress = (ride['dropAddress'] ?? _dropAddress)?.toString();
    if (ride['pickupLat'] != null && ride['pickupLng'] != null) {
      _pickupLatLng = LatLng(
        (ride['pickupLat'] as num).toDouble(),
        (ride['pickupLng'] as num).toDouble(),
      );
      _hasPickup = true;
    }
    if (ride['destinationLat'] != null && ride['destinationLng'] != null) {
      _dropLatLng = LatLng(
        (ride['destinationLat'] as num).toDouble(),
        (ride['destinationLng'] as num).toDouble(),
      );
    }
    _distanceKm =
        (ride['estimatedDistance'] as num?)?.toDouble() ?? _distanceKm;
    _durationMin = (ride['estimatedDuration'] as num?)?.toInt() ?? _durationMin;

    _CityStep mapped = _CityStep.searching;
    if (status == 'trip completed') {
      mapped = _CityStep.completed;
    } else if (status == 'awaiting payment' || status == 'awaitingpayment') {
      mapped = _CityStep.awaitingPayment;
    } else if (status == 'trip started' || status == 'in progress') {
      mapped = _CityStep.inProgress;
    } else if (status == 'driver arrived') {
      mapped = _CityStep.arrived;
    } else if (status == 'driver accepted' ||
        status == 'driver assigned' ||
        status == 'driver arriving' ||
        status == 'confirmed') {
      mapped = _CityStep.assigned;
    }

    setState(() {
      _step = mapped;
      if (mapped == _CityStep.searching) {
        final expiresAt = DateTime.tryParse(
          ride['offerExpiresAt']?.toString() ?? '',
        );
        if (expiresAt != null && !expiresAt.isAfter(DateTime.now())) {
          _rejectedBannerMsg = _offerExpiredMessage;
        } else if (_rejectedBannerMsg == _offerExpiredMessage) {
          _rejectedBannerMsg = null;
        }
      }
    });
    _loadRoutePolyline();
  }

  Future<void> _detectCurrentPickup({bool recenter = false}) async {
    final interaction = _pickupInteractionGeneration;
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (serviceEnabled &&
          (permission == LocationPermission.always ||
              permission == LocationPermission.whileInUse)) {
        if (mounted) setState(() => _locationPermissionGranted = true);
        final pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 6),
          ),
        );
        final latLng = LatLng(pos.latitude, pos.longitude);
        if (!mounted || (_hasPickup && !recenter) || _step != _CityStep.locations ||
            (!recenter && interaction != _pickupInteractionGeneration)) {
          return;
        }
        setState(() {
          _candidatePickup = latLng;
          _candidateAddress = 'Finding your address...';
          _pickupAddressLoading = true;
          _candidateAddressValid = false;
          _locationError = null;
        });
        _mapController?.animateCamera(CameraUpdate.newLatLngZoom(latLng, 14.5));
        _lookupCandidateAddress(latLng);
        return;
      }
      _locationError = serviceEnabled ? 'Location permission denied. Search for pickup or open settings.'
          : 'Device location is off. Search for pickup or turn it on.';
    } catch (_) {}

    if (!mounted) return;
    if (!_hasPickup) {
      setState(() {
        _pickupAddress = 'Choose your pickup point';
        _pickupAddressLoading = false;
        _locationError ??= 'Could not get your location. Search for pickup or try My location.';
      });
    }
  }

  void _lookupCandidateAddress(LatLng point) {
    _geocodeDebounce?.cancel();
    final generation = ++_geocodeGeneration;
    if (mounted) {
      setState(() {
        _candidatePickup = point;
        _candidateAddress = 'Finding your address...';
        _pickupAddressLoading = true;
        _candidateAddressValid = false;
      });
    }
    _geocodeDebounce = Timer(const Duration(milliseconds: 450), () async {
      try {
        final address = await PlacesService.reverseGeocode(point);
        if (!mounted || generation != _geocodeGeneration) return;
        setState(() {
          _candidateAddress = address?.isNotEmpty == true ? address! : 'No address found at this point';
          _pickupAddressLoading = false;
          _candidateAddressValid = address?.isNotEmpty == true;
          if (address?.isNotEmpty == true) {
            _locationError = null;
            if (!_hasPickup) _pickupAddress = address!;
          }
        });
      } catch (error) {
        if (!mounted || generation != _geocodeGeneration) return;
        setState(() {
          _candidateAddress = error.toString();
          _pickupAddressLoading = false;
          _candidateAddressValid = false;
        });
      }
    });
  }

  Future<void> _confirmPickup() async {
    final point = _candidatePickup;
    if (point == null || _pickupAddressLoading || !_candidateAddressValid) return;
    setState(() {
      _pickupLatLng = point;
      _pickupAddress = _candidateAddress;
      _hasPickup = true;
      _locationError = null;
    });
    await _fetchNearbyDrivers();
    if (mounted && _dropLatLng != null) {
      await _calculateEstimateAndRoute();
    }
  }

  Future<void> _loadVehicleIcons() async {
    try {
      final icons = await Future.wait([
        BitmapDescriptor.asset(const ImageConfiguration(),
            'assets/images/map_vehicles/car_top.png', width: 64, height: 64),
        BitmapDescriptor.asset(const ImageConfiguration(),
            'assets/images/map_vehicles/auto_top.png', width: 64, height: 64),
      ]);
      if (mounted) {
        setState(() {
          _carIcon = icons[0];
          _autoIcon = icons[1];
        });
      }
    } catch (_) {}
  }

  Future<void> _fetchNearbyDrivers({bool force = false}) async {
    if (!_hasPickup || (_driverEndpointUnavailable && !force)) return;
    if (!mounted) return;
    final generation = ++_nearbyFetchGeneration;
    setState(() {
      _loadingDrivers = true;
      _driverLoadError = null;
    });
    try {
      final drivers = await CityRideService.getNearbyDrivers(
        lat: _pickupLatLng.latitude,
        lng: _pickupLatLng.longitude,
        vehicleType: _step == _CityStep.selectRide ? _selectedVehicleId : 'all',
        radiusKm: 20,
      );
      if (!mounted || generation != _nearbyFetchGeneration) return;
      setState(() {
        _nearbyDrivers = drivers;
        _loadingDrivers = false;
        _driverEndpointUnavailable = false;
        if (_selectedDriverId != null &&
            !_nearbyDrivers.any((d) => d.id == _selectedDriverId)) {
          _selectedDriverId = null;
        }
      });
      _animateNearbyDrivers(drivers);
    } catch (error) {
      if (!mounted || generation != _nearbyFetchGeneration) return;
      final missingEndpoint =
          error is CityRideServiceException && error.statusCode == 404;
      setState(() {
        _nearbyDrivers = [];
        _loadingDrivers = false;
        _driverEndpointUnavailable = missingEndpoint;
        _driverLoadError = missingEndpoint
            ? 'Live driver availability is unavailable right now.'
            : 'Could not load nearby drivers: $error';
      });
      _markerAnimation?.cancel();
      _animatedDriverPositions.clear();
    }
  }

  void _animateNearbyDrivers(List<NearbyDriver> drivers) {
    _markerAnimation?.cancel();
    final old = Map<String, LatLng>.from(_animatedDriverPositions);
    final targets = {for (final driver in drivers)
      driver.id: LatLng(driver.lat, driver.lng)};
    _animatedDriverPositions.removeWhere((id, _) => !targets.containsKey(id));
    for (final entry in targets.entries) {
      _animatedDriverPositions.putIfAbsent(entry.key, () => entry.value);
    }
    var frame = 0;
    _markerAnimation = Timer.periodic(const Duration(milliseconds: 50), (timer) {
      if (!mounted) { timer.cancel(); return; }
      frame++;
      final t = (frame / 12).clamp(0.0, 1.0);
      setState(() {
        for (final entry in targets.entries) {
          final start = old[entry.key] ?? entry.value;
          _animatedDriverPositions[entry.key] = LatLng(
            start.latitude + (entry.value.latitude - start.latitude) * t,
            start.longitude + (entry.value.longitude - start.longitude) * t,
          );
        }
      });
      if (frame >= 12) timer.cancel();
    });
  }

  Future<void> _pickLocation({required bool isPickup}) async {
    final result = await showLocationSearchSheet(
      context,
      initialQuery: isPickup ? '' : (_dropAddress ?? ''),
      hintText: isPickup ? 'Enter pickup point' : 'Enter nearby drop point',
      locationBias: _hasPickup ? _pickupLatLng : _candidatePickup,
    );
    if (result == null || !mounted) return;
    final opposite = isPickup ? _dropLatLng : (_hasPickup ? _pickupLatLng : null);
    if (opposite != null && result.latLng == opposite) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose a different pickup and destination.')),
      );
      return;
    }

    setState(() {
      if (isPickup) {
        _geocodeDebounce?.cancel();
        _geocodeGeneration++;
        _pickupAddress = result.address;
        _pickupLatLng = result.latLng;
        _candidatePickup = result.latLng;
        _candidateAddress = result.address;
        _pickupAddressLoading = false;
        _candidateAddressValid = true;
        _hasPickup = true;
      } else {
        _dropAddress = result.address;
        _dropLatLng = result.latLng;
      }
    });

    if (isPickup) {
      await _fetchNearbyDrivers();
      _mapController
          ?.animateCamera(CameraUpdate.newLatLngZoom(_pickupLatLng, 14.5));
    }

    if (_hasPickup && _dropLatLng != null) {
      await _calculateEstimateAndRoute();
    }
  }

  Future<void> _calculateEstimateAndRoute() async {
    if (!mounted || !_hasPickup || _dropLatLng == null) return;
    if (_pickupLatLng == _dropLatLng) {
      setState(() {
        _dropAddress = null;
        _dropLatLng = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose a different pickup and destination.')),
      );
      return;
    }
    setState(() {
      _vehicles = [];
      _loadingEstimate = true;
      _estimateFallbackMessage = null;
      _step = _CityStep.selectRide;
    });
    _fetchNearbyDrivers();

    try {
      final routeFuture = DirectionsService.fetchRoute(
        origin: _pickupLatLng,
        destination: _dropLatLng!,
      );
      Map<String, dynamic> est = {};
      var estimateEndpointMissing = false;
      try {
        est = await CityRideService.estimateCityRide(
          pickupAddress: _pickupAddress,
          dropAddress: _dropAddress!,
          pickupLat: _pickupLatLng.latitude,
          pickupLng: _pickupLatLng.longitude,
          destinationLat: _dropLatLng!.latitude,
          destinationLng: _dropLatLng!.longitude,
        );
      } on CityRideServiceException catch (error) {
        if (error.statusCode != 404) rethrow;
        estimateEndpointMissing = true;
      }
      final dirRoute = await routeFuture;

      final routeInfo = est['route'] as Map<String, dynamic>? ?? {};
      final rawVehicles = est['vehicles'] as List? ?? [];
      final parsedVehicles = rawVehicles
          .whereType<Map<String, dynamic>>()
          .map(CityVehicleOption.fromJson)
          .toList();
      final straightLineKm = _straightLineDistanceKm(
        _pickupLatLng,
        _dropLatLng!,
      );
      final mapDistanceKm =
          dirRoute == null ? null : dirRoute.distanceMeters / 1000;
      final estimatedRouteKm =
          (routeInfo['distanceValueKm'] as num?)?.toDouble();
      final distanceKm = estimatedRouteKm != null && estimatedRouteKm > 0
          ? estimatedRouteKm
          : (mapDistanceKm != null && mapDistanceKm > 0
              ? mapDistanceKm
              : (straightLineKm * 1.28).clamp(0.8, double.infinity).toDouble());
      final routeDurationSeconds =
          (routeInfo['durationValueSec'] as num?)?.toDouble() ??
              dirRoute?.durationSeconds;
      final reportedDurationMin = (routeInfo['durationMin'] as num?)?.toInt();
      final durationMin = reportedDurationMin != null && reportedDurationMin > 0
          ? reportedDurationMin
          : (routeDurationSeconds != null && routeDurationSeconds > 0
              ? (routeDurationSeconds / 60).round().clamp(1, 100000)
              : (distanceKm * 2.6).round().clamp(1, 100000));
      final encodedEstimateRoute = routeInfo['polyline'] as String?;
      final estimateRoutePoints =
          encodedEstimateRoute == null || encodedEstimateRoute.isEmpty
              ? <LatLng>[]
              : decodePolyline(encodedEstimateRoute);
      final routePoints = dirRoute?.points.isNotEmpty == true
          ? dirRoute!.points
          : (estimateRoutePoints.length > 1
              ? estimateRoutePoints
              : <LatLng>[_pickupLatLng, _dropLatLng!]);

      if (!mounted) return;
      setState(() {
        _vehicles = estimateEndpointMissing || parsedVehicles.isEmpty
            ? CityRideService.fallbackVehicleOptions(distanceKm)
            : parsedVehicles;
        _distanceKm = distanceKm;
        _durationMin = durationMin;
        _distanceText = (routeInfo['distanceText'] ??
                dirRoute?.distanceText ??
                '${_distanceKm.toStringAsFixed(1)} km')
            .toString();
        _durationText = (routeInfo['durationText'] ??
                dirRoute?.durationText ??
                '$_durationMin mins')
            .toString();
        _routePoints = routePoints;
        _estimateFallbackMessage = estimateEndpointMissing
            ? 'Live fare estimate is unavailable. Fares shown are approximate and may change at booking.'
            : parsedVehicles.isEmpty
                ? 'Live vehicle prices were not returned. Showing approximate prices.'
                : null;
        _loadingEstimate = false;
      });
      _fitActiveRoute();
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingEstimate = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not calculate route estimate: $e')),
      );
    }
  }

  Future<void> _loadRoutePolyline() async {
    if (_dropLatLng == null) return;
    final dir = await DirectionsService.fetchRoute(
      origin: _pickupLatLng,
      destination: _dropLatLng!,
    );
    if (!mounted) return;
    final points = dir?.points.isNotEmpty == true
        ? dir!.points
        : <LatLng>[_pickupLatLng, _dropLatLng!];
    setState(() {
      _routePoints = points;
    });
    _fitActiveRoute();
  }

  double _straightLineDistanceKm(LatLng from, LatLng to) {
    const earthRadiusKm = 6371.0;
    final lat1 = from.latitude * (3.141592653589793 / 180);
    final lat2 = to.latitude * (3.141592653589793 / 180);
    final deltaLat = (to.latitude - from.latitude) * (3.141592653589793 / 180);
    final deltaLng =
        (to.longitude - from.longitude) * (3.141592653589793 / 180);
    final haversine = (1 - math.cos(deltaLat)) / 2 +
        math.cos(lat1) * math.cos(lat2) * (1 - math.cos(deltaLng)) / 2;
    return earthRadiusKm *
        2 *
        math.asin(math.sqrt(haversine.clamp(0.0, 1.0).toDouble()));
  }

  void _fitActiveRoute() {
    if (_mapController == null || _dropLatLng == null) return;
    final points = _routePoints.isEmpty
        ? <LatLng>[_pickupLatLng, _dropLatLng!]
        : _routePoints;
    final minLat =
        points.map((point) => point.latitude).reduce((a, b) => a < b ? a : b);
    final maxLat =
        points.map((point) => point.latitude).reduce((a, b) => a > b ? a : b);
    final minLng =
        points.map((point) => point.longitude).reduce((a, b) => a < b ? a : b);
    final maxLng =
        points.map((point) => point.longitude).reduce((a, b) => a > b ? a : b);
    final sw = LatLng(minLat, minLng);
    final ne = LatLng(maxLat, maxLng);
    Future.delayed(const Duration(milliseconds: 250), () {
      _mapController?.animateCamera(
        CameraUpdate.newLatLngBounds(
          LatLngBounds(southwest: sw, northeast: ne),
          72,
        ),
      );
    });
  }

  CityVehicleOption get _selectedVehicle {
    if (_vehicles.isEmpty) {
      return const CityVehicleOption(
        id: 'Auto',
        name: 'Auto',
        subtitle: 'Quick 3-wheeler',
        category: 'Auto',
        seats: 3,
        baseFare: 25,
        perKm: 10,
        distanceCharge: 30,
        fare: 55,
        advanceAmount: 0,
      );
    }
    return _vehicles.firstWhere(
      (v) => v.id.toLowerCase() == _selectedVehicleId.toLowerCase(),
      orElse: () => _vehicles.first,
    );
  }

  void _selectDriver(NearbyDriver driver) {
    final category = driver.category == 'Auto' ? 'Auto' : 'Car';
    final options =
        _vehicles.where((option) => option.category == category).toList();
    final matchingOption = options
        .where((option) =>
            option.id.toLowerCase() == driver.vehicleType.toLowerCase())
        .firstOrNull;
    setState(() {
      _selectedDriverId = driver.id;
      _vehicleCategory = category;
      _selectedVehicleId = matchingOption?.id ??
          (options.isNotEmpty ? options.first.id : 'Auto');
    });
    _fetchNearbyDrivers();
  }

  Future<void> _bookCityRide() async {
    if (_dropAddress == null || _dropLatLng == null) return;
    setState(() {
      _isSubmitting = true;
      _rejectedBannerMsg = null;
    });

    try {
      final vehicle = _selectedVehicle;
      final booking = await CityRideService.bookCityRide(
        pickupAddress: _pickupAddress,
        dropAddress: _dropAddress!,
        pickupLat: _pickupLatLng.latitude,
        pickupLng: _pickupLatLng.longitude,
        destinationLat: _dropLatLng!.latitude,
        destinationLng: _dropLatLng!.longitude,
        vehicleType: vehicle.id,
        selectedDriverId: _selectedDriverId,
        paymentMethod: _preferredPayment,
        estimatedDistance: _distanceKm,
        estimatedDuration: _durationMin,
        estimatedFare: vehicle.fare,
      );

      if (!mounted) return;
      _activeBooking = booking;
      _activeBookingId = booking['bookingId']?.toString();
      _activeMongoId = booking['_id']?.toString();
      _rideOtp = (booking['rideOtp'] ?? '').toString();

      if (_activeBookingId != null) {
        UserSocketService.joinRide(_activeBookingId!);
      }
      if (_activeMongoId != null) UserSocketService.joinRide(_activeMongoId!);

      setState(() {
        _isSubmitting = false;
        _step = _CityStep.searching;
      });
      _startRidePolling();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSubmitting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Booking failed: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  void _onDriverAssignedPayload(Map<String, dynamic> data) {
    final otp = data['rideOtp']?.toString();
    final driver = data['driver'] is Map<String, dynamic>
        ? data['driver'] as Map<String, dynamic>
        : null;
    LatLng? dLoc;
    if (driver?['currentLocation'] is Map) {
      final loc = driver!['currentLocation'] as Map;
      if (loc['lat'] != null && loc['lng'] != null) {
        dLoc = LatLng(
          (loc['lat'] as num).toDouble(),
          (loc['lng'] as num).toDouble(),
        );
      }
    }
    setState(() {
      if (otp != null && otp.isNotEmpty) _rideOtp = otp;
      if (driver != null) _assignedDriver = driver;
      if (dLoc != null) _liveDriverLatLng = dLoc;
      _rejectedBannerMsg = null;
      _step = _CityStep.assigned;
    });
    _syncRideFromBackend();
  }

  void _startRidePolling() {
    _stopRidePolling();
    _ridePollTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      _syncRideFromBackend();
    });
  }

  void _stopRidePolling() {
    _ridePollTimer?.cancel();
    _ridePollTimer = null;
  }

  Future<void> _syncRideFromBackend() async {
    if (_isSyncingRide || _cancellationInProgress) return;
    final id = _activeMongoId ?? _activeBookingId;
    if (id == null) return;
    _isSyncingRide = true;
    try {
      final details = await BookingService.getRideDetails(id);
      if (!mounted || _cancellationInProgress ||
          id != (_activeMongoId ?? _activeBookingId)) {
        return;
      }
      final status = (details['rideStatus'] ?? '').toString().toLowerCase();
      if (status.contains('cancel')) {
        final by = (details['cancelledBy'] ?? 'Driver').toString();
        final reason =
            (details['cancellationReason'] ?? 'Ride cancelled').toString();
        _onRemoteCancelled(by, reason);
        return;
      }
      _applyBackendRide(details);
    } catch (_) {
      // Socket updates remain the primary source; the next poll can retry.
    } finally {
      _isSyncingRide = false;
    }
  }

  void _onRemoteCancelled(String by, String reason) {
    if (_cancellationInProgress) return;
    _stopRidePolling();
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text('Ride Cancelled'),
        content: Text('Cancelled by $by.\nReason: $reason'),
        actions: [
          ElevatedButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _resetToBooking();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primaryYellow,
              foregroundColor: Colors.black,
            ),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _selectAnotherDriverOrBroadcast(String? driverId) async {
    final id = _activeMongoId ?? _activeBookingId;
    if (id == null) return;
    setState(() {
      _isSubmitting = true;
      _rejectedBannerMsg = null;
    });
    try {
      await CityRideService.selectDriver(bookingId: id, driverId: driverId);
      if (!mounted) return;
      setState(() {
        _selectedDriverId = driverId;
        _isSubmitting = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(driverId == null
              ? 'Request sent to all nearby drivers!'
              : 'Request sent to selected driver!'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSubmitting = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Error: $e')));
    }
  }

  void _showCancelSheet() {
    final reasons = [
      'Driver is taking too long to arrive.',
      'I booked the ride by mistake.',
      'I found another ride.',
      'My plans have changed.',
      'Incorrect pickup or drop location.',
      'Driver asked me to cancel.',
      'Other.',
    ];
    String selected = reasons.first;
    final customCtrl = TextEditingController();
    bool cancelling = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            16,
            20,
            MediaQuery.of(ctx).viewInsets.bottom + 24,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Cancel City Ride',
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Please tell us why you want to cancel',
                  style: TextStyle(color: Colors.grey, fontSize: 13),
                ),
                const SizedBox(height: 12),
                RadioGroup<String>(
                  groupValue: selected,
                  onChanged: (value) {
                    if (value != null) setModalState(() => selected = value);
                  },
                  child: Column(
                    children: [
                      for (final reason in reasons)
                        RadioListTile<String>(
                          value: reason,
                          activeColor: AppColors.primaryYellow,
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: Text(reason, style: const TextStyle(fontSize: 14)),
                        ),
                    ],
                  ),
                ),
                if (selected == 'Other.') ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: customCtrl,
                    decoration: InputDecoration(
                      hintText: 'Enter reason...',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Keep Ride'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: cancelling
                            ? null
                            : () async {
                                setModalState(() => cancelling = true);
                                _cancellationInProgress = true;
                                _stopRidePolling();
                                try {
                                  final targetId =
                                      _activeMongoId ?? _activeBookingId;
                                  if (targetId == null || targetId.isEmpty) {
                                    throw StateError('City ride ID is missing.');
                                  }
                                  await BookingService.cancelBooking(
                                    targetId,
                                    reason: selected,
                                    details: selected == 'Other.'
                                        ? customCtrl.text.trim()
                                        : null,
                                  );
                                  if (!mounted) return;
                                  if (ctx.mounted) Navigator.pop(ctx);
                                  _resetToBooking();
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('City ride cancelled.'),
                                    ),
                                  );
                                } catch (e) {
                                  _cancellationInProgress = false;
                                  if (_activeBookingId != null) _startRidePolling();
                                  if (!ctx.mounted) return;
                                  setModalState(() => cancelling = false);
                                  if (mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                          content: Text('Cancel failed: $e')),
                                    );
                                  }
                                }
                                _cancellationInProgress = false;
                              },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.error,
                          foregroundColor: Colors.white,
                        ),
                        child: cancelling
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white),
                              )
                            : const Text('Confirm Cancel'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _payOnlineWithRazorpay() async {
    final id = _activeMongoId ?? _activeBookingId;
    if (id == null) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _isProcessingOnlinePay = true);

    try {
      final userProfile = UserScope.of(context, listen: false).userProfile;
      final res = await BookingService.initiatePayment(
        bookingId: id,
        paymentMethod: 'Online',
      );
      _paymentRecordId =
          (res['paymentId'] ?? res['payment']?['paymentId'])?.toString();
      _razorpayOrderId =
          (res['order']?['id'] ?? res['order']?['orderId'])?.toString();

      final rzpKey = (res['keyId'] ??
              (dotenv.isInitialized ? dotenv.env['RAZORPAY_KEY_ID'] : null))
          ?.toString();
      final bool isRealKey = rzpKey != null &&
          !rzpKey.contains('xyz') &&
          (rzpKey.startsWith('rzp_test_') || rzpKey.startsWith('rzp_live_'));

      final fare = ((_activeBooking?['finalFare'] ??
              _activeBooking?['estimatedFare'] ??
              _selectedVehicle.fare) as num)
          .toInt();

      if (isRealKey) {
        if (_razorpayOrderId == null ||
            !_razorpayOrderId!.startsWith('order_')) {
          throw StateError('Payment order unavailable. Please try again.');
        }
        _razorpay.open({
          'key': rzpKey,
          'amount': fare * 100,
          'name': 'GoLongDrive City Ride',
          'description': 'City Ride Payment - $_activeBookingId',
          'order_id': _razorpayOrderId,
          'prefill': {
            'contact': userProfile?['phoneNumber'] ?? '9876543210',
            'email': userProfile?['email'] ?? 'customer@golongdrive.online',
          },
        });
        return;
      }

      // Test/fallback handshake
      await BookingService.verifyPayment({
        'paymentId': _paymentRecordId,
        'gatewayOrderId': _razorpayOrderId ??
            'order_city_${DateTime.now().millisecondsSinceEpoch}',
        'gatewayPaymentId': 'pay_city_${DateTime.now().millisecondsSinceEpoch}',
        'gatewaySignature':
            'sig_verified_city_${DateTime.now().millisecondsSinceEpoch}',
      });

      if (!context.mounted) return;
      setState(() {
        _isProcessingOnlinePay = false;
        _onlinePaymentReceived = true;
        _activeBooking?['paymentStatus'] = 'Paid';
      });
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Payment received. The driver will complete the ride.'),
          backgroundColor: AppColors.success,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isProcessingOnlinePay = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text('Payment error: $e'),
            backgroundColor: AppColors.error),
      );
    }
  }

  Future<void> _handleRazorpaySuccess(PaymentSuccessResponse response) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await BookingService.verifyPayment({
        'paymentId': _paymentRecordId,
        'gatewayOrderId': response.orderId ?? _razorpayOrderId ?? '',
        'gatewayPaymentId': response.paymentId ?? '',
        'gatewaySignature': response.signature ?? '',
      });
      if (!context.mounted) return;
      setState(() {
        _isProcessingOnlinePay = false;
        _onlinePaymentReceived = true;
        _activeBooking?['paymentStatus'] = 'Paid';
      });
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Payment received. The driver will complete the ride.'),
          backgroundColor: AppColors.success,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isProcessingOnlinePay = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Verification failed: $e')),
      );
    }
  }

  void _handleRazorpayError(PaymentFailureResponse response) {
    if (!mounted) return;
    setState(() => _isProcessingOnlinePay = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Payment cancelled/failed: ${response.message ?? ''}'),
        backgroundColor: AppColors.error,
      ),
    );
  }

  void _resetToBooking() {
    _stopRidePolling();
    setState(() {
      _step = _CityStep.locations;
      _dropAddress = null;
      _dropLatLng = null;
      _routePoints = [];
      _vehicles = [];
      _selectedDriverId = null;
      _activeBookingId = null;
      _activeMongoId = null;
      _activeBooking = null;
      _assignedDriver = null;
      _rideOtp = '';
      _liveDriverLatLng = null;
      _onlinePaymentReceived = false;
      _rejectedBannerMsg = null;
    });
    _fetchNearbyDrivers();
  }

  @override
  void dispose() {
    _geocodeDebounce?.cancel();
    _markerAnimation?.cancel();
    _nearbyChangedSub?.cancel();
    _nearbyDriversTimer?.cancel();
    _stopRidePolling();
    _driverAssignedSub?.cancel();
    _driverRejectedSub?.cancel();
    _noDriverSub?.cancel();
    _driverArrivedSub?.cancel();
    _rideStartedSub?.cancel();
    _rideAwaitingPaymentSub?.cancel();
    _rideCompletedSub?.cancel();
    _rideCancelledSub?.cancel();
    _statusUpdateSub?.cancel();
    _driverLocationSub?.cancel();
    _razorpay.clear();
    _mapController?.dispose();
    super.dispose();
  }

  Set<Marker> _buildMarkers() {
    final markers = <Marker>{};

    if (_hasPickup && _step != _CityStep.locations) {
      markers.add(
        Marker(
          markerId: const MarkerId('pickup'),
          position: _pickupLatLng,
          icon:
              BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen),
          infoWindow: InfoWindow(title: 'Pickup', snippet: _pickupAddress),
        ),
      );
    }

    if (_dropLatLng != null) {
      markers.add(
        Marker(
          markerId: const MarkerId('drop'),
          position: _dropLatLng!,
          icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed),
          infoWindow: InfoWindow(title: 'Drop', snippet: _dropAddress ?? ''),
        ),
      );
    }

    // Nearby available drivers on map (locations / selectRide / searching)
    if (_step == _CityStep.locations ||
        _step == _CityStep.selectRide ||
        _step == _CityStep.searching) {
      for (final d in _nearbyDrivers) {
        final isSelected = _selectedDriverId == d.id;
        markers.add(
          Marker(
            markerId: MarkerId('driver_${d.id}'),
            position: _animatedDriverPositions[d.id] ?? LatLng(d.lat, d.lng),
            icon: d.category == 'Auto' ? (_autoIcon ?? BitmapDescriptor.defaultMarker)
                : (_carIcon ?? BitmapDescriptor.defaultMarker),
            rotation: d.heading,
            flat: true,
            anchor: const Offset(0.5, 0.5),
            infoWindow: InfoWindow(
              title: '${d.displayVehicle}${isSelected ? ' · Selected' : ''}',
              snippet:
                  '${d.distanceKm} km away (${d.etaMin} min) · Tap to select',
              onTap: () => _selectDriver(d),
            ),
            onTap: () => _selectDriver(d),
          ),
        );
      }
    }

    // Live assigned driver marker
    if (_liveDriverLatLng != null &&
        (_step == _CityStep.assigned ||
            _step == _CityStep.arrived ||
            _step == _CityStep.inProgress)) {
      markers.add(
        Marker(
          markerId: const MarkerId('active_driver'),
          position: _liveDriverLatLng!,
          icon:
              (_assignedDriver?['vehicle']?['type']?.toString().toLowerCase() == 'auto')
                  ? (_autoIcon ?? BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure))
                  : (_carIcon ?? BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure)),
          infoWindow: InfoWindow(
            title: _assignedDriver?['fullName']?.toString() ?? 'Your Driver',
          ),
        ),
      );
    }

    return markers;
  }

  Set<Polyline> _buildPolylines() {
    if (_routePoints.length < 2) return {};
    return {
      Polyline(
        polylineId: const PolylineId('city_route'),
        points: _routePoints,
        color: AppColors.textPrimary,
        width: 5,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final bottomPadding = widget.showBackButton ? 0.0 : 84.0;

    return Scaffold(
      backgroundColor: colors.background,
      body: Stack(
        children: [
          // 1. Live Interactive Google Map (Top 48%)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: MediaQuery.of(context).size.height * 0.46,
            child: GoogleMap(
              initialCameraPosition: CameraPosition(
                target: _pickupLatLng,
                zoom: 14.5,
              ),
              myLocationEnabled: _locationPermissionGranted,
              myLocationButtonEnabled: false,
              zoomControlsEnabled: false,
              markers: _buildMarkers(),
              polylines: _buildPolylines(),
              onMapCreated: (c) {
                _mapController = c;
                if (_step == _CityStep.locations && _candidatePickup != null) {
                  c.animateCamera(CameraUpdate.newLatLngZoom(_candidatePickup!, 14.5));
                }
                if (_dropLatLng != null) _fitActiveRoute();
              },
              onCameraMoveStarted: () {
                if (_step != _CityStep.locations) return;
                _pickupInteractionGeneration++;
                _geocodeDebounce?.cancel();
                _geocodeGeneration++;
                setState(() {
                  _mapDragging = true;
                  _pickupAddressLoading = true;
                  _candidateAddressValid = false;
                  _candidateAddress = 'Finding your address...';
                });
              },
              onCameraMove: (camera) {
                if (_step == _CityStep.locations) _candidatePickup = camera.target;
              },
              onCameraIdle: () {
                if (_step != _CityStep.locations) return;
                setState(() => _mapDragging = false);
                if (_candidatePickup != null) _lookupCandidateAddress(_candidatePickup!);
              },
            ),
          ),

          if (_step == _CityStep.locations)
            Positioned(
              top: MediaQuery.of(context).size.height * 0.23 - 44,
              left: 0, right: 0,
              child: IgnorePointer(child: AnimatedSlide(
                duration: const Duration(milliseconds: 140),
                offset: _mapDragging ? const Offset(0, -0.35) : Offset.zero,
                child: const Icon(Icons.location_pin, size: 50, color: AppColors.primaryGold),
              )),
            ),

          if (_step == _CityStep.locations)
            Positioned(
              top: MediaQuery.of(context).padding.top + 80,
              right: 16,
              child: FloatingActionButton.small(
                heroTag: 'city_my_location',
                backgroundColor: Colors.white,
                tooltip: 'My location',
                onPressed: () => _detectCurrentPickup(recenter: true),
                child: const Icon(Icons.my_location_rounded, color: Colors.black87),
              ),
            ),

          // Top Floating Bar
          Positioned(
            top: MediaQuery.of(context).padding.top + 10,
            left: 16,
            right: 16,
            child: Row(
              children: [
                if (widget.showBackButton)
                  CircleAvatar(
                    backgroundColor: Colors.white,
                    child: IconButton(
                      icon: const Icon(Icons.arrow_back, color: Colors.black),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  )
                else
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(24),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.12),
                          blurRadius: 10,
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.electric_rickshaw_rounded,
                            size: 18, color: Colors.black),
                        const SizedBox(width: 6),
                        const Text(
                          'City Ride',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 14,
                            color: Colors.black,
                          ),
                        ),
                      ],
                    ),
                  ),
                const Spacer(),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: _driverLoadError == null
                              ? AppColors.success
                              : AppColors.error,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _driverLoadError == null
                            ? '${_nearbyDrivers.length} nearby'
                            : 'Drivers unavailable',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                CircleAvatar(
                  backgroundColor: Colors.white,
                  child: IconButton(
                    icon: const Icon(Icons.my_location,
                        color: Colors.black, size: 20),
                    onPressed: _detectCurrentPickup,
                  ),
                ),
              ],
            ),
          ),

          // 2. Bottom Interactive Sheet
          Positioned(
            top: MediaQuery.of(context).size.height * 0.42,
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(28)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.14),
                    blurRadius: 20,
                    offset: const Offset(0, -4),
                  ),
                ],
              ),
              child: ListView(
                padding: EdgeInsets.fromLTRB(20, 14, 20, bottomPadding + 24),
                children: [
                  Center(
                    child: Container(
                      width: 42,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.grey.shade300,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (_step == _CityStep.locations) _buildLocationsStep(colors),
                  if (_step == _CityStep.selectRide)
                    _buildSelectRideStep(colors),
                  if (_step == _CityStep.searching) _buildSearchingStep(colors),
                  if (_step == _CityStep.assigned || _step == _CityStep.arrived)
                    _buildAssignedStep(colors),
                  if (_step == _CityStep.inProgress)
                    _buildInProgressStep(colors),
                  if (_step == _CityStep.awaitingPayment)
                    _buildAwaitingPaymentStep(colors),
                  if (_step == _CityStep.completed) _buildCompletedStep(colors),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLocationsStep(AppColorPalette colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Short Distance City Ride',
          style: AppTextStyles.mediumHeading.copyWith(
            color: colors.textPrimary,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Auto & Cars · ₹0 Advance · Pay online after the ride',
          style: AppTextStyles.caption.copyWith(color: colors.textSecondary),
        ),
        const SizedBox(height: 16),

        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: colors.divider),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('SET PICKUP ON MAP', style: AppTextStyles.caption.copyWith(
                color: colors.textSecondary, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Text(_candidateAddress, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: AppTextStyles.body.copyWith(color: colors.textPrimary)),
            if (_pickupAddressLoading)
              const Padding(padding: EdgeInsets.only(top: 8),
                  child: Text('Loading address…', style: TextStyle(fontSize: 12))),
            if (_locationError != null)
              Padding(padding: const EdgeInsets.only(top: 6),
                  child: Text(_locationError!, style: const TextStyle(
                      fontSize: 12, color: AppColors.error))),
            const SizedBox(height: 10),
            SizedBox(width: double.infinity, child: FilledButton(
              onPressed: _candidatePickup != null && !_pickupAddressLoading &&
                  _candidateAddressValid ? _confirmPickup : null,
              child: const Text('Confirm pickup'),
            )),
          ]),
        ),
        const SizedBox(height: 12),

        // Pickup Tile
        _locationField(
          icon: Icons.circle,
          iconColor: AppColors.success,
          label: 'PICKUP POINT',
          value: _pickupAddress,
          onTap: () => _pickLocation(isPickup: true),
        ),
        const SizedBox(height: 10),

        // Drop Tile
        _locationField(
          icon: Icons.location_on_rounded,
          iconColor: AppColors.error,
          label: 'DROP POINT',
          value: _dropAddress ?? 'Where are you going nearby?',
          isPlaceholder: _dropAddress == null,
          onTap: () => _pickLocation(isPickup: false),
        ),
        const SizedBox(height: 18),

        // Nearby Drivers Preview Strip
        Row(
          children: [
            Expanded(
              child: Text(
                'NEAREST AVAILABLE DRIVERS (${_nearbyDrivers.length})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.7,
                  color: colors.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: () => _fetchNearbyDrivers(force: true),
              child: const Text(
                'Refresh',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppColors.primaryGold,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_loadingDrivers && _nearbyDrivers.isEmpty)
          const Center(
              child: Padding(
                  padding: EdgeInsets.all(12),
                  child: CircularProgressIndicator()))
        else if (_driverLoadError != null)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.inputBackground,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.error.withValues(alpha: 0.3)),
            ),
            child: Text(
              _driverLoadError!,
              style: TextStyle(
                fontSize: 13,
                color: _driverEndpointUnavailable
                    ? Colors.black54
                    : AppColors.error,
              ),
            ),
          )
        else if (_nearbyDrivers.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.inputBackground,
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Text(
              'No drivers nearby',
              style: TextStyle(fontSize: 13, color: Colors.black54),
            ),
          )
        else
          SizedBox(
            height: 92,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _nearbyDrivers.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (_, i) {
                final d = _nearbyDrivers[i];
                final isSelected = _selectedDriverId == d.id;
                return GestureDetector(
                  onTap: () {
                    if (isSelected) {
                      setState(() => _selectedDriverId = null);
                    } else {
                      _selectDriver(d);
                    }
                  },
                  child: Container(
                    width: 190,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? AppColors.primaryYellow.withValues(alpha: 0.2)
                          : AppColors.inputBackground,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: isSelected
                            ? AppColors.primaryYellow
                            : const Color(0xFFE5E5E5),
                        width: isSelected ? 1.8 : 1,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(d.category == 'Auto' ? Icons.electric_rickshaw_rounded
                            : Icons.directions_car_rounded, size: 30),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Nearby ${d.category.toLowerCase()}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                '${d.displayVehicle} · ${d.etaMin} min',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Colors.black54,
                                ),
                              ),
                              Text(
                              '${d.distanceKm.toStringAsFixed(1)} km away',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.success,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _buildSelectRideStep(AppColorPalette colors) {
    final vehicle = _selectedVehicle;
    final categoryVehicles = _vehicles
        .where((option) => option.category == _vehicleCategory)
        .toList();
    final selectedDriver = _selectedDriverId == null
        ? null
        : _nearbyDrivers.where((d) => d.id == _selectedDriverId).firstOrNull;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              onPressed: () => setState(() => _step = _CityStep.locations),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Choose Auto or Car',
                style: AppTextStyles.mediumHeading.copyWith(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            if (_distanceText.isNotEmpty)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: AppColors.primaryYellow.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '$_distanceText · $_durationText',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Colors.black87,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (_loadingEstimate)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(child: CircularProgressIndicator()),
          )
        else ...[
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(
                value: 'Auto',
                icon: Icon(Icons.electric_rickshaw_rounded),
                label: Text('Auto'),
              ),
              ButtonSegment(
                value: 'Car',
                icon: Icon(Icons.directions_car_rounded),
                label: Text('Cars'),
              ),
            ],
            selected: {_vehicleCategory},
            showSelectedIcon: false,
            onSelectionChanged: (selection) {
              final category = selection.first;
              final options = _vehicles
                  .where((option) => option.category == category)
                  .toList();
              setState(() {
                _vehicleCategory = category;
                if (options.isNotEmpty &&
                    !options.any((option) =>
                        option.id.toLowerCase() ==
                        _selectedVehicleId.toLowerCase())) {
                  _selectedVehicleId = options.first.id;
                }
              });
              _fetchNearbyDrivers();
            },
          ),
          const SizedBox(height: 12),

          if (_estimateFallbackMessage != null)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.primaryYellow.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AppColors.primaryYellow.withValues(alpha: 0.55),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.info_outline_rounded, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _estimateFallbackMessage!,
                      style: const TextStyle(fontSize: 12, height: 1.35),
                    ),
                  ),
                ],
              ),
            ),

          // Filtered vehicle cards keep Auto and car choices easy to compare.
          for (final v in categoryVehicles)
            InkWell(
              onTap: () {
                setState(() => _selectedVehicleId = v.id);
                _fetchNearbyDrivers();
              },
              borderRadius: BorderRadius.circular(16),
              child: Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: _selectedVehicleId.toLowerCase() == v.id.toLowerCase()
                      ? AppColors.primaryYellow.withValues(alpha: 0.16)
                      : AppColors.inputBackground,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color:
                        _selectedVehicleId.toLowerCase() == v.id.toLowerCase()
                            ? AppColors.primaryYellow
                            : const Color(0xFFE6E6E6),
                    width:
                        _selectedVehicleId.toLowerCase() == v.id.toLowerCase()
                            ? 1.8
                            : 1,
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        v.category == 'Auto'
                            ? Icons.electric_rickshaw_rounded
                            : Icons.directions_car_rounded,
                        color: v.category == 'Auto'
                            ? Colors.orange
                            : Colors.black87,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                v.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 15,
                                ),
                              ),
                              Text(
                                '${v.seats} seats',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Colors.black54,
                                ),
                              ),
                            ],
                          ),
                          Text(
                            v.subtitle,
                            style: const TextStyle(
                                fontSize: 12, color: Colors.black54),
                          ),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          '₹${v.fare}',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const Text(
                          '₹0 Advance',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: AppColors.success,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      _selectedVehicleId.toLowerCase() == v.id.toLowerCase()
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      color:
                          _selectedVehicleId.toLowerCase() == v.id.toLowerCase()
                              ? AppColors.primaryGold
                              : colors.textSecondary,
                      size: 22,
                    ),
                  ],
                ),
              ),
            ),

          if (categoryVehicles.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                'No ${_vehicleCategory == 'Auto' ? 'auto' : 'car'} options are available for this route.',
                style: TextStyle(color: colors.textSecondary, fontSize: 13),
              ),
            ),

          const SizedBox(height: 8),
          // Driver Picker
          Text(
            'SELECT DRIVER FROM MAP (${_nearbyDrivers.length} ONLINE)',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          if (_driverLoadError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                _driverLoadError!,
                style: TextStyle(
                  color: _driverEndpointUnavailable
                      ? colors.textSecondary
                      : AppColors.error,
                  fontSize: 12,
                ),
              ),
            ),
          if (_nearbyDrivers.isEmpty && _driverLoadError == null)
            Padding(padding: const EdgeInsets.only(bottom: 8),
              child: Text('No drivers nearby',
                style: TextStyle(color: colors.textSecondary, fontSize: 12))),
          SizedBox(
            height: 76,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                GestureDetector(
                  onTap: () => setState(() => _selectedDriverId = null),
                  child: Container(
                    margin: const EdgeInsets.only(right: 10),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: _selectedDriverId == null
                          ? Colors.black
                          : AppColors.inputBackground,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.bolt_rounded,
                          color: _selectedDriverId == null
                              ? AppColors.primaryYellow
                              : Colors.black87,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Auto-Match',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: _selectedDriverId == null
                                ? Colors.white
                                : Colors.black87,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                for (final d in _nearbyDrivers)
                  GestureDetector(
                    onTap: () => _selectDriver(d),
                    child: Container(
                      width: 175,
                      margin: const EdgeInsets.only(right: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: _selectedDriverId == d.id
                            ? AppColors.primaryYellow.withValues(alpha: 0.25)
                            : AppColors.inputBackground,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: _selectedDriverId == d.id
                              ? AppColors.primaryYellow
                              : const Color(0xFFE5E5E5),
                        ),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Icon(d.category == 'Auto' ? Icons.electric_rickshaw_rounded
                                : Icons.directions_car_rounded, size: 18),
                            const SizedBox(width: 5),
                            Expanded(child: Text('Nearby ${d.category.toLowerCase()}', maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
                          ]),
                          Text(
                            '${d.displayVehicle} · ${d.etaMin} min',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 11, color: Colors.black54),
                          ),
                          Text(
                            '${d.distanceKm.toStringAsFixed(1)} km away',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 10, color: AppColors.success),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // Payment Preference Row (Pay after ride)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Payment',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  Semantics(
                    label: 'Online / Razorpay, selected payment method',
                    selected: true,
                    enabled: false,
                    child: Chip(
                      avatar: const Icon(Icons.check_circle_rounded),
                      label: const Text('Online / Razorpay'),
                      backgroundColor: AppColors.primaryYellow,
                    ),
                  ),
                  Semantics(
                    label: 'Cash payment, coming soon',
                    enabled: false,
                    child: const Chip(
                      label: Text('Cash · Coming soon'),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),

          PrimaryButton(
            label: _isSubmitting
                ? 'Requesting...'
                : (selectedDriver != null
                    ? 'Request selected ${selectedDriver.category.toLowerCase()} · ₹${vehicle.fare}'
                    : 'Book ${vehicle.name} · ₹${vehicle.fare} (₹0 Advance)'),
            onPressed: _isSubmitting || categoryVehicles.isEmpty || !_hasPickup
                ? null
                : _bookCityRide,
          ),
        ],
      ],
    );
  }

  Widget _buildSearchingStep(AppColorPalette colors) {
    return Column(
      children: [
        const SizedBox(height: 8),
        const LinearProgressIndicator(
          color: AppColors.primaryYellow,
          backgroundColor: Color(0xFFEEEEEE),
        ),
        const SizedBox(height: 18),
        Text(
          _selectedDriverId != null
              ? 'Waiting for selected driver to accept...'
              : 'Finding nearest driver...',
          style:
              AppTextStyles.mediumHeading.copyWith(fontWeight: FontWeight.w800),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 6),
        Text(
          'Booking ID: ${_activeBookingId ?? ''}',
          style: const TextStyle(fontSize: 12, color: Colors.black54),
        ),
        if (_rejectedBannerMsg != null) ...[
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.error.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.error.withValues(alpha: 0.3)),
            ),
            child: Column(
              children: [
                Text(
                  _rejectedBannerMsg!,
                  style: const TextStyle(
                    color: AppColors.error,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton(
                        onPressed: _isSubmitting
                            ? null
                            : () => _selectAnotherDriverOrBroadcast(null),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primaryYellow,
                          foregroundColor: Colors.black,
                        ),
                        child: const Text('Try All Nearby Drivers'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 18),
        OutlinedButton.icon(
          onPressed: _showCancelSheet,
          icon: const Icon(Icons.cancel_outlined, color: AppColors.error),
          label: const Text(
            'Cancel Ride Request',
            style:
                TextStyle(color: AppColors.error, fontWeight: FontWeight.bold),
          ),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(double.infinity, 48),
            side: const BorderSide(color: AppColors.error),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
        ),
      ],
    );
  }

  Widget _buildAssignedStep(AppColorPalette colors) {
    final driverName = (_assignedDriver?['fullName'] ?? 'Driver').toString();
    final driverPhone = (_assignedDriver?['phoneNumber'] ?? '').toString();
    final vehicle = _assignedDriver?['vehicle'] is Map
        ? _assignedDriver!['vehicle'] as Map
        : {};
    final vehicleLabel =
        '${vehicle['brand'] ?? ''} ${vehicle['model'] ?? _activeBooking?['vehicleType'] ?? ''}'
            .trim();
    final regNo =
        (vehicle['registrationNumber'] ?? 'Vehicle Assigned').toString();
    final paymentMethod =
        (_activeBooking?['paymentMethod'] ?? _preferredPayment).toString();
    final paymentLabel = paymentMethod.toLowerCase() == 'cash'
        ? 'Cash · Coming soon'
        : paymentMethod;
    final fare = (_activeBooking?['finalFare'] ??
            _activeBooking?['estimatedFare'] ??
            _selectedVehicle.fare)
        .toString();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.success.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              const Icon(Icons.check_circle_rounded,
                  color: AppColors.success, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _step == _CityStep.arrived
                      ? 'Driver has arrived! Share OTP to start ride.'
                      : 'Driver is on the way to your pickup point.',
                  style: const TextStyle(
                    color: AppColors.success,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // 4-Digit Start OTP Banner
        if (_rideOtp.isNotEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: Colors.black,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'START RIDE OTP',
                      style: TextStyle(
                        color: AppColors.primaryYellow,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.2,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Share this PIN with driver',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ],
                ),
                Row(
                  children: _rideOtp.split('').map((ch) {
                    return Container(
                      margin: const EdgeInsets.only(left: 6),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: AppColors.primaryYellow,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        ch,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                          color: Colors.black,
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        const SizedBox(height: 14),

        // Driver Card
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.inputBackground,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              DriverAvatar(_assignedDriver?['profileImage'], size: 48),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      driverName,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                      ),
                    ),
                    Text(
                      '$vehicleLabel · $regNo',
                      style:
                          const TextStyle(fontSize: 12, color: Colors.black54),
                    ),
                    Text(
                      'Fare: ₹$fare ($paymentLabel)',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.success,
                      ),
                    ),
                  ],
                ),
              ),
              if (driverPhone.isNotEmpty)
                IconButton(
                  onPressed: () async {
                    final uri = Uri.parse('tel:$driverPhone');
                    if (await canLaunchUrl(uri)) await launchUrl(uri);
                  },
                  icon: const CircleAvatar(
                    backgroundColor: Colors.white,
                    child: Icon(Icons.call, color: Colors.black, size: 20),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        OutlinedButton.icon(
          onPressed: _showCancelSheet,
          icon: const Icon(Icons.cancel_outlined, color: AppColors.error),
          label: const Text(
            'Cancel Ride',
            style:
                TextStyle(color: AppColors.error, fontWeight: FontWeight.bold),
          ),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(double.infinity, 48),
            side: const BorderSide(color: AppColors.error),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
        ),
      ],
    );
  }

  Widget _buildInProgressStep(AppColorPalette colors) {
    final driverName = (_assignedDriver?['fullName'] ?? 'Driver').toString();
    final fare = (_activeBooking?['finalFare'] ??
            _activeBooking?['estimatedFare'] ??
            _selectedVehicle.fare)
        .toString();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.primaryYellow.withValues(alpha: 0.2),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              const Icon(Icons.navigation_rounded, color: Colors.black),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Trip in Progress',
                      style:
                          TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                    ),
                    Text(
                      'Heading to ${_dropAddress ?? 'Destination'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          const TextStyle(fontSize: 12, color: Colors.black87),
                    ),
                  ],
                ),
              ),
              Text(
                '₹$fare',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Text(
          'Driver: $driverName · Pay online once the ride finishes',
          style: const TextStyle(fontSize: 13, color: Colors.black54),
        ),
      ],
    );
  }

  Widget _buildAwaitingPaymentStep(AppColorPalette colors) {
    final fare = ((_activeBooking?['finalFare'] ??
            _activeBooking?['estimatedFare'] ??
            _selectedVehicle.fare) as num)
        .toInt();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _onlinePaymentReceived
              ? 'Payment Received'
              : 'Ride Ended · Complete Payment',
          style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w900),
        ),
        const SizedBox(height: 4),
        Text(
          _onlinePaymentReceived
              ? 'Payment confirmed. Waiting for the driver to complete the ride.'
              : 'Complete your payment online to finish the ride.',
          style: TextStyle(color: colors.textSecondary, fontSize: 13),
        ),
        const SizedBox(height: 16),

        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.inputBackground,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Total Fare',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              Text(
                '₹$fare',
                style: const TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w900,
                  color: Colors.black,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        if (_onlinePaymentReceived)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            margin: const EdgeInsets.only(bottom: 14),
            decoration: BoxDecoration(
              color: AppColors.success.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.success),
            ),
            child: const Row(
              children: [
                Icon(Icons.check_circle_rounded, color: AppColors.success),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Razorpay payment received. Your driver will now finish the ride.',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),

        if (!_onlinePaymentReceived)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            margin: const EdgeInsets.only(bottom: 14),
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.amber),
            ),
            child: Row(
              children: [
                const Icon(Icons.info_outline_rounded, color: Colors.amber),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Cash payments are coming soon. Please pay online to complete your ride.',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),

        if (!_onlinePaymentReceived) ...[
          ElevatedButton.icon(
            onPressed: (_isSubmitting || _isProcessingOnlinePay)
                ? null
                : _payOnlineWithRazorpay,
            icon: const Icon(Icons.bolt_rounded),
            label: Text(
              _isProcessingOnlinePay
                  ? 'Opening Razorpay...'
                  : 'Pay ₹$fare Online (Razorpay / UPI)',
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primaryYellow,
              foregroundColor: Colors.black,
              minimumSize: const Size(double.infinity, 50),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildCompletedStep(AppColorPalette colors) {
    final fare = ((_activeBooking?['finalFare'] ??
            _activeBooking?['estimatedFare'] ??
            _selectedVehicle.fare) as num)
        .toInt();

    return Column(
      children: [
        const Icon(Icons.check_circle_rounded,
            color: AppColors.success, size: 54),
        const SizedBox(height: 10),
        const Text(
          'City Ride Completed!',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
        ),
        const SizedBox(height: 4),
        Text(
          'Paid ₹$fare · Thank you for riding with GoLongDrive',
          style: const TextStyle(fontSize: 13, color: Colors.black54),
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(5, (i) {
            return IconButton(
              tooltip: i == 0 ? '1 star' : '${i + 1} stars',
              onPressed: () => setState(() => _rating = i + 1),
              icon: Icon(
                i < _rating ? Icons.star_rounded : Icons.star_border_rounded,
                color: Colors.amber,
                size: 32,
              ),
            );
          }),
        ),
        const SizedBox(height: 14),
        PrimaryButton(
          label: 'Book Another City Ride',
          onPressed: _resetToBooking,
        ),
      ],
    );
  }

  Widget _locationField({
    required IconData icon,
    required Color iconColor,
    required String label,
    required String value,
    bool isPlaceholder = false,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: AppColors.inputBackground,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFEEEEEE)),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: iconColor),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                      color: Colors.black54,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight:
                          isPlaceholder ? FontWeight.w400 : FontWeight.w600,
                      color: isPlaceholder ? Colors.black45 : Colors.black87,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(Icons.search_rounded, size: 18, color: Colors.black45),
          ],
        ),
      ),
    );
  }
}
