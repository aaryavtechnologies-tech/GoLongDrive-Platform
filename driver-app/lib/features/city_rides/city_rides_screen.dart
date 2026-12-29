import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../app/theme.dart';
import '../../core/data/auth_service.dart';
import '../../core/data/api_service.dart';
import '../../core/data/socket_service.dart';
import '../../core/utils/maps_launcher_util.dart';
import '../../core/widgets/ride_route_map.dart';
import 'city_ride_model.dart';
import 'city_rides_service.dart';

class CityRidesScreen extends StatefulWidget {
  const CityRidesScreen({super.key});

  @override
  State<CityRidesScreen> createState() => _CityRidesScreenState();
}

/// Active-trip summary with wrapping text for long destination addresses.
class CityRideTripProgressCard extends StatelessWidget {
  final String dropAddress;
  final double tripDistanceKm;

  const CityRideTripProgressCard({
    super.key,
    required this.dropAddress,
    required this.tripDistanceKm,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isDark ? AppColors.borderSubtleDark : AppColors.borderSubtleLight,
        ),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Expanded(child: Text('Trip in Progress',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.success.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(20),
            ),
            child: const Text('EN ROUTE', style: TextStyle(
                fontSize: 11, fontWeight: FontWeight.w800,
                color: AppColors.success)),
          ),
        ]),
        const SizedBox(height: 16),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.location_on_rounded, color: AppColors.gold, size: 22),
          const SizedBox(width: 10),
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('DESTINATION', style: TextStyle(
                  fontSize: 11, fontWeight: FontWeight.w800,
                  color: AppColors.textSecondary)),
              const SizedBox(height: 5),
              Text(dropAddress, softWrap: true,
                  style: const TextStyle(fontSize: 14, height: 1.35,
                      fontWeight: FontWeight.w600)),
            ],
          )),
        ]),
        if (tripDistanceKm > 0) ...[
          const SizedBox(height: 14),
          Text('Trip distance · ${tripDistanceKm.toStringAsFixed(1)} km',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12)),
        ],
      ]),
    );
  }
}

class _CityRidesScreenState extends State<CityRidesScreen>
    with WidgetsBindingObserver {
  final CityRidesService _service = CityRidesService.instance;
  final Set<String> _animatingOutIds = {};
  String _enteredPin = '';
  String? _pinError;
  bool _isVerifyingPin = false;
  bool _actionLoading = false;

  StreamSubscription<Map<String, dynamic>>? _cityRideSocketSub;
  StreamSubscription<Map<String, dynamic>>? _cancelSub;
  StreamSubscription<String>? _takenSub;
  StreamSubscription<Map<String, dynamic>>? _paymentSub;
  StreamSubscription<Map<String, dynamic>>? _completeSub;
  StreamSubscription<Map<String, dynamic>>? _paymentModeSub;
  StreamSubscription<Position>? _gpsSub;
  Timer? _syncTimer;
  DateTime? _lastGpsEmit;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _service.forceRefresh();
    _service.activeRide.addListener(_onActiveRideChanged);
    SocketService.init().then((_) {
      if (!mounted) return;
      _cityRideSocketSub = SocketService.onCityRideRequest.listen((booking) {
        if (!mounted) return;
        _service.ingestSocketRequest(booking, forceAccept: true);
      });

      _cancelSub = SocketService.onRideCancelled.listen((data) {
        final incId = (data['bookingId'] ?? data['_id'])?.toString();
        if (incId != null) _service.removeIncomingRequest(incId);
        final active = _service.activeRide.value;
        if (!mounted || active == null) return;
        if (incId == active.id || incId == active.bookingId) {
          _service.simulateRiderCancel(
            reason: data['reason']?.toString() ?? 'Passenger cancelled the ride.',
            fee: 0,
          );
        }
      });

      _takenSub = SocketService.onRideTaken.listen((bookingId) {
        if (!mounted) return;
        final offered = _service.incomingRequests.value.any(
          (ride) => ride.id == bookingId || ride.bookingId == bookingId,
        );
        if (!offered) return;
        _service.removeIncomingRequest(bookingId);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Someone already accepted this ride.'),
        ));
      });

      _paymentSub = SocketService.onPaymentReceived.listen((data) {
        final active = _service.activeRide.value;
        if (!mounted || active == null) return;
        final incId = (data['bookingId'] ?? data['_id'])?.toString();
        if (incId == active.id || incId == active.bookingId) {
          _service.markPaymentReceivedFromSocket();
        }
      });

      _completeSub = SocketService.onRideCompleted.listen((data) {
        final active = _service.activeRide.value;
        if (!mounted || active == null) return;
        final incId = (data['bookingId'] ?? data['_id'])?.toString();
        if (incId == active.id || incId == active.bookingId) {
          _service.markCompletedFromSocket(
            paymentMethod: data['paymentMethod']?.toString(),
          );
        }
      });

      _paymentModeSub = SocketService.onCityPaymentModeSelected.listen((data) {
        final active = _service.activeRide.value;
        if (!mounted || active == null) return;
        final incId = (data['bookingId'] ?? data['_id'])?.toString();
        if (incId == active.id || incId == active.bookingId) {
          final paymentMethod =
              data['paymentMethod']?.toString() ?? 'Online';
          _service.updatePaymentModeFromSocket(
            paymentMethod,
          );
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  paymentMethod.toLowerCase() == 'cash'
                      ? 'Cash payments are coming soon. The passenger must pay online.'
                      : 'Passenger selected online payment.',
                ),
                backgroundColor: AppColors.gold,
              ),
            );
          }
        }
      });
    });
    _onActiveRideChanged();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _service.forceRefresh();
  }

  void _onActiveRideChanged() {
    final active = _service.activeRide.value;
    if (active != null &&
        active.status != CityRideStatus.completed &&
        active.status != CityRideStatus.cancelled) {
      SocketService.joinRide(active.id);
      if (active.bookingId.isNotEmpty) SocketService.joinRide(active.bookingId);
      _startGpsStream(active);
      if (active.status == CityRideStatus.awaitingPayment) {
        _syncTimer ??= Timer.periodic(const Duration(minutes: 1), (_) {
          _service.refreshCurrentActiveCityRide();
        });
      } else {
        _syncTimer?.cancel();
        _syncTimer = null;
      }
    } else {
      _stopGpsStream();
      _syncTimer?.cancel();
      _syncTimer = null;
    }
  }

  Future<void> _startGpsStream(CityRideRequest ride) async {
    // Android's existing online foreground service owns active-ride GPS,
    // including while a navigation app is in front.
    if (Platform.isAndroid) return;
    if (_gpsSub != null) return;
    try {
      final perm = await Geolocator.checkPermission();
      if (perm != LocationPermission.always && perm != LocationPermission.whileInUse) {
        return;
      }
      final driverId = await AuthService.getUserId();
      if (!mounted || _service.activeRide.value?.id != ride.id || _gpsSub != null) return;
      _gpsSub = Geolocator.getPositionStream(
        locationSettings: Platform.isIOS
            ? AppleSettings(accuracy: LocationAccuracy.high,
                distanceFilter: 15, allowBackgroundLocationUpdates: true,
                showBackgroundLocationIndicator: true)
            : const LocationSettings(accuracy: LocationAccuracy.high,
                distanceFilter: 15),
      ).listen((pos) {
        final now = DateTime.now();
        if (_lastGpsEmit != null &&
            now.difference(_lastGpsEmit!).inSeconds < 4) {
          return;
        }
        _lastGpsEmit = now;
        final current = _service.activeRide.value;
        if (current == null || pos.accuracy > 100 ||
            now.difference(pos.timestamp).inSeconds > 60) { return; }
        final bookingId = current.bookingId.isNotEmpty ? current.bookingId : current.id;
        if (SocketService.isConnected) {
          SocketService.emitDriverLocation(
          bookingId: bookingId,
          customerId: current.customerId,
          driverId: driverId,
          latitude: pos.latitude,
          longitude: pos.longitude,
          heading: pos.heading,
          speed: pos.speed,
          accuracy: pos.accuracy,
          timestamp: pos.timestamp,
          );
        } else {
          unawaited(ApiService.post('/driver/bookings/rides/$bookingId/location', body: {
            'latitude': pos.latitude, 'longitude': pos.longitude,
            'heading': pos.heading, 'accuracy': pos.accuracy,
            'timestamp': pos.timestamp.toUtc().toIso8601String(),
          }).then((_) {}).catchError((Object _) {}));
        }
      }, onError: (Object _) => _stopGpsStream(), cancelOnError: true);
    } catch (_) {}
  }

  void _stopGpsStream() {
    _gpsSub?.cancel();
    _gpsSub = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _service.activeRide.removeListener(_onActiveRideChanged);
    _cityRideSocketSub?.cancel();
    _cancelSub?.cancel();
    _takenSub?.cancel();
    _paymentSub?.cancel();
    _completeSub?.cancel();
    _paymentModeSub?.cancel();
    _stopGpsStream();
    _syncTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<CityRideRequest?>(
      valueListenable: _service.activeRide,
      builder: (context, activeRide, child) {
        if (activeRide != null) {
          return _buildActiveRideScaffold(context, activeRide);
        }
        return _buildFeedScaffold(context);
      },
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // FEED VIEW (All Ongoing/Incoming User Ride Requests)
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildFeedScaffold(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceColor =
        isDark ? AppColors.surfaceDark : AppColors.surfaceLight;
    final bgColor =
        isDark ? AppColors.backgroundDark : AppColors.backgroundLight;

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        backgroundColor: surfaceColor,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: const Text(
          'City Rides',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 20),
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh requests',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () {
              setState(() {
                _animatingOutIds.clear();
              });
              _service.refreshIncomingRequests();
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Refreshed nearby city ride requests'),
                  duration: Duration(seconds: 1),
                ),
              );
            },
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Status bar
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                color: AppColors.gold.withValues(alpha: isDark ? 0.15 : 0.08),
                border: Border(
                  bottom: BorderSide(
                    color: AppColors.gold.withValues(alpha: 0.2),
                  ),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: AppColors.success,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.success.withValues(alpha: 0.5),
                          blurRadius: 6,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Online · Looking for passenger ride requests nearby',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.gold,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Scrollable Requests List
            Expanded(
              child: ValueListenableBuilder<List<CityRideRequest>>(
                valueListenable: _service.incomingRequests,
                builder: (context, requests, child) {
                  final visibleRequests = requests
                      .where((r) => !_animatingOutIds.contains(r.id))
                      .toList();

                  if (visibleRequests.isEmpty) {
                    return _buildEmptyFeedState();
                  }

                  return ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                    itemCount: requests.length,
                    itemBuilder: (context, index) {
                      final req = requests[index];
                      final isIgnored = _animatingOutIds.contains(req.id);

                      return AnimatedSize(
                        duration: const Duration(milliseconds: 350),
                        curve: Curves.easeInOutCubic,
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 250),
                          opacity: isIgnored ? 0.0 : 1.0,
                          child: isIgnored
                              ? const SizedBox.shrink()
                              : AnimatedSlide(
                                  duration: const Duration(milliseconds: 300),
                                  curve: Curves.easeOutCubic,
                                  offset: isIgnored
                                      ? const Offset(-1.0, 0)
                                      : Offset.zero,
                                  child: Padding(
                                    padding: const EdgeInsets.only(bottom: 16),
                                    child: _buildRequestCard(req),
                                  ),
                                ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyFeedState() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: isDark
                    ? AppColors.surfaceAltDark
                    : AppColors.surfaceAltLight,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.directions_car_filled_outlined,
                size: 48,
                color: AppColors.gold,
              ),
            ),
            const SizedBox(height: 20),
            const Text(
              'No active requests nearby',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            Text(
              'All current passenger requests have been handled. Stay online or tap below to reload requests.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppColors.textSecondary,
                fontSize: 14,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: () {
                setState(() => _animatingOutIds.clear());
                _service.refreshIncomingRequests();
              },
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Reload Sample Requests'),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.gold,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRequestCard(CityRideRequest req) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceColor =
        isDark ? AppColors.surfaceDark : AppColors.surfaceLight;
    final borderColor =
        isDark ? AppColors.borderSubtleDark : AppColors.borderSubtleLight;

    return Container(
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: borderColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Rider header & fare bar
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: isDark
                    ? AppColors.surfaceAltDark
                    : AppColors.surfaceAltLight,
                border: Border(
                  bottom: BorderSide(
                    color:
                        isDark ? AppColors.dividerDark : AppColors.dividerLight,
                  ),
                ),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 22,
                    backgroundColor: AppColors.gold.withValues(alpha: 0.15),
                    child: const Icon(Icons.person,
                        color: AppColors.gold, size: 24),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          req.riderName,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            const Icon(Icons.star_rounded,
                                color: Colors.amber, size: 16),
                            const SizedBox(width: 3),
                            Text(
                              '${req.riderRating} · ${req.riderRidesCount} rides',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  // Fare Pill
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '₹${req.estimatedFare.toStringAsFixed(0)}',
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                          color: AppColors.gold,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.gold.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          req.paymentMethod.toLowerCase() == 'cash'
                              ? 'CASH · COMING SOON'
                              : req.paymentMethod.toUpperCase(),
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: AppColors.gold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // Route points
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  // Pickup
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        margin: const EdgeInsets.only(top: 3),
                        width: 12,
                        height: 12,
                        decoration: const BoxDecoration(
                          color: AppColors.success,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'PICKUP · ${req.pickupDistanceKm} km away (${req.pickupEtaMin} min)',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textSecondary,
                                letterSpacing: 0.5,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              req.pickupAddress,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),

                  // Route link
                  Container(
                    margin: const EdgeInsets.only(left: 5, top: 4, bottom: 4),
                    height: 20,
                    width: 2,
                    color:
                        isDark ? AppColors.dividerDark : AppColors.dividerLight,
                  ),

                  // Destination
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        margin: const EdgeInsets.only(top: 3),
                        width: 12,
                        height: 12,
                        decoration: const BoxDecoration(
                          color: AppColors.error,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'DROP-OFF · ${req.tripDistanceKm} km (${req.tripDurationMin} min)',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textSecondary,
                                letterSpacing: 0.5,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              req.dropAddress,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // Action Buttons: Ignore & Accept
            Container(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Row(
                children: [
                  // Ignore Button
                  Expanded(
                    flex: 1,
                    child: OutlinedButton(
                      onPressed: () => _handleIgnore(req.id),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.textSecondary,
                        side: BorderSide(
                          color: isDark
                              ? AppColors.borderSubtleDark
                              : AppColors.borderSubtleLight,
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: const Text(
                        'Ignore',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  // Accept Button
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      onPressed: () => _handleAccept(req),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.gold,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        elevation: 0,
                      ),
                      child: const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.check_circle_outline, size: 18),
                          SizedBox(width: 8),
                          Text(
                            'Accept Ride',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 15,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _handleIgnore(String id) {
    HapticFeedback.lightImpact();
    setState(() {
      _animatingOutIds.add(id);
    });
    Future.delayed(const Duration(milliseconds: 300), () {
      if (mounted) {
        _service.ignoreRequest(id);
        setState(() {
          _animatingOutIds.remove(id);
        });
      }
    });
  }

  Future<void> _handleAccept(CityRideRequest req) async {
    HapticFeedback.mediumImpact();
    setState(() {
      _enteredPin = '';
      _pinError = null;
    });
    final accepted = await _service.acceptRequest(req);
    if (!accepted && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          backgroundColor: AppColors.error,
          content: Text(
            'This ride could not be accepted. It may no longer be available.',
          ),
        ),
      );
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // ACTIVE RIDE FLOW (Accepted, Arrived, In Progress, Completed, Cancelled)
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildActiveRideScaffold(
      BuildContext context, CityRideRequest activeRide) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceColor =
        isDark ? AppColors.surfaceDark : AppColors.surfaceLight;
    final bgColor =
        isDark ? AppColors.backgroundDark : AppColors.backgroundLight;

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        backgroundColor: surfaceColor,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          tooltip: 'Exit City Ride View',
          onPressed: () {
            if (activeRide.status == CityRideStatus.completed ||
                activeRide.status == CityRideStatus.cancelled) {
              _service.clearActiveRide();
            } else {
              _showExitConfirmationDialog();
            }
          },
        ),
        title: Text(
          _getActiveTitle(activeRide.status),
          style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 18,
              color: AppColors.textPrimary),
        ),
        actions: [
          if (activeRide.status == CityRideStatus.accepted ||
              activeRide.status == CityRideStatus.arrived)
            TextButton.icon(
              onPressed: () => _showDriverCancelSheet(activeRide),
              icon: const Icon(Icons.cancel_outlined, color: AppColors.error, size: 18),
              label: const Text(
                'Cancel',
                style: TextStyle(color: AppColors.error, fontWeight: FontWeight.w700),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildActiveStatusBanner(activeRide),
                    const SizedBox(height: 14),

                    // Cancelled State UI
                    if (activeRide.status == CityRideStatus.cancelled)
                      _buildCancelledStateUI(activeRide)
                    // Completed State UI
                    else if (activeRide.status == CityRideStatus.completed)
                      _buildCompletedStateUI(activeRide)
                    // Active Ride Stages
                    else ...[
                      // Real Google Maps Route View
                      RideRouteMap(
                        ride: activeRide.toRide(),
                        height: 185,
                        borderRadius: 20,
                        showDriverLocation: true,
                      ),
                      const SizedBox(height: 16),
                      _buildRiderCard(activeRide),
                      const SizedBox(height: 16),
                      _buildRouteCard(activeRide),
                      const SizedBox(height: 16),

                      // Step 1: Heading to Pickup
                      if (activeRide.status == CityRideStatus.accepted)
                        _buildHeadingToPickupSection(activeRide),

                      // Step 2: Arrived & Enter PIN
                      if (activeRide.status == CityRideStatus.arrived)
                        _buildArrivedAndPinSection(activeRide),

                      // Step 3: Ongoing Ride
                      if (activeRide.status == CityRideStatus.inProgress)
                        _buildOngoingRideSection(activeRide),

                      // Step 4: Awaiting Online Payment
                      if (activeRide.status == CityRideStatus.awaitingPayment)
                        _buildAwaitingPaymentSection(activeRide),
                    ],
                  ],
                ),
              ),
            ),

            // Bottom Action Bar
            _buildBottomActionBar(activeRide),
          ],
        ),
      ),
    );
  }

  String _getActiveTitle(CityRideStatus status) {
    return switch (status) {
      CityRideStatus.pending => 'Ride Request',
      CityRideStatus.accepted => 'Heading to Pickup',
      CityRideStatus.arrived => 'Arrived at Pickup',
      CityRideStatus.inProgress => 'Trip in Progress',
      CityRideStatus.awaitingPayment => 'Awaiting Online Payment',
      CityRideStatus.completed => 'Trip Completed',
      CityRideStatus.cancelled => 'Trip Cancelled',
    };
  }

  Widget _buildActiveStatusBanner(CityRideRequest ride) {
    Color bg;
    Color fg;
    IconData icon;
    String text;

    switch (ride.status) {
      case CityRideStatus.accepted:
        bg = AppColors.gold.withValues(alpha: 0.12);
        fg = AppColors.gold;
        icon = Icons.navigation_rounded;
        text = 'Ride Accepted · Navigate to passenger pickup';
        break;
      case CityRideStatus.arrived:
        bg = Colors.amber.withValues(alpha: 0.15);
        fg = Colors.amber.shade800;
        icon = Icons.pin_drop_rounded;
        text = 'At Pickup · Verify 4-digit OTP to start trip';
        break;
      case CityRideStatus.inProgress:
        bg = AppColors.success.withValues(alpha: 0.12);
        fg = AppColors.success;
        icon = Icons.directions_car_rounded;
        text = 'Ongoing Ride · Navigating to destination';
        break;
      case CityRideStatus.awaitingPayment:
        bg = Colors.amber.withValues(alpha: 0.15);
        fg = Colors.amber.shade900;
        icon = Icons.payments_rounded;
        text = 'Trip Ended · Waiting for online payment';
        break;
      case CityRideStatus.completed:
        bg = AppColors.success.withValues(alpha: 0.12);
        fg = AppColors.success;
        icon = Icons.check_circle_rounded;
        text = 'Trip successfully completed';
        break;
      case CityRideStatus.cancelled:
        bg = AppColors.error.withValues(alpha: 0.12);
        fg = AppColors.error;
        icon = Icons.cancel_rounded;
        text = 'Ride cancelled by passenger';
        break;
      default:
        bg = AppColors.gold.withValues(alpha: 0.1);
        fg = AppColors.gold;
        icon = Icons.info_outline;
        text = 'City Ride Active';
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: fg.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(icon, color: fg, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: fg,
                fontWeight: FontWeight.w700,
                fontSize: 13,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRiderCard(CityRideRequest ride) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceColor =
        isDark ? AppColors.surfaceDark : AppColors.surfaceLight;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color:
              isDark ? AppColors.borderSubtleDark : AppColors.borderSubtleLight,
        ),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 26,
            backgroundColor: AppColors.gold.withValues(alpha: 0.15),
            child: const Icon(Icons.person, color: AppColors.gold, size: 28),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  ride.riderName,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    const Icon(Icons.star_rounded,
                        color: Colors.amber, size: 16),
                    const SizedBox(width: 4),
                    Text(
                      '${ride.riderRating} · ${ride.riderRidesCount} city rides',
                      style: TextStyle(
                        fontSize: 13,
                        color: AppColors.textSecondary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () async {
              final uri = Uri.parse('tel:${ride.riderPhone}');
              if (await canLaunchUrl(uri)) {
                await launchUrl(uri);
              } else {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Could not launch phone app for ${ride.riderPhone}')),
                  );
                }
              }
            },
            icon: const Icon(Icons.call_rounded, color: AppColors.gold),
            tooltip: 'Call rider',
          ),
          IconButton(
            onPressed: () {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('Chat with ${ride.riderName}')),
              );
            },
            icon: const Icon(Icons.chat_bubble_outline_rounded,
                color: AppColors.gold),
            tooltip: 'Message rider',
          ),
        ],
      ),
    );
  }

  Widget _buildRouteCard(CityRideRequest ride) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceColor =
        isDark ? AppColors.surfaceDark : AppColors.surfaceLight;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color:
              isDark ? AppColors.borderSubtleDark : AppColors.borderSubtleLight,
        ),
      ),
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.radio_button_checked,
                  color: AppColors.success, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'PICKUP LOCATION',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textSecondary,
                        letterSpacing: 0.6,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      ride.pickupAddress,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 9, top: 4, bottom: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                width: 2,
                height: 18,
                color: isDark ? AppColors.dividerDark : AppColors.dividerLight,
              ),
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.location_on, color: AppColors.error, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'DESTINATION',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textSecondary,
                        letterSpacing: 0.6,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      ride.dropAddress,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Divider(
              color: isDark ? AppColors.dividerDark : AppColors.dividerLight),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Total Estimated Fare',
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                '₹${ride.estimatedFare.toStringAsFixed(0)} '
                '(${ride.paymentMethod.toLowerCase() == 'cash' ? 'Cash · Coming soon' : ride.paymentMethod})',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppColors.gold,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── Heading to Pickup Section ─────────────────────────────────────────────
  Widget _buildHeadingToPickupSection(CityRideRequest ride) {
    return Column(
      children: [
        // Launch Google Maps navigation to pickup
        SizedBox(
          width: double.infinity,
          height: 52,
          child: OutlinedButton.icon(
            onPressed: () => _openMapsToPickup(ride),
            icon: const Icon(Icons.map_rounded, color: AppColors.gold),
            label: const Text(
              'Navigate to Pickup in Google Maps',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
            ),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.gold,
              side: const BorderSide(color: AppColors.gold, width: 1.5),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          'Tap above to launch driving directions to ${ride.pickupAddress}',
          style: TextStyle(
            fontSize: 12,
            color: AppColors.textSecondary,
            fontStyle: FontStyle.italic,
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  // ── Arrived & Enter PIN Section ────────────────────────────────────────────
  Widget _buildArrivedAndPinSection(CityRideRequest ride) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceColor =
        isDark ? AppColors.surfaceDark : AppColors.surfaceLight;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: AppColors.gold.withValues(alpha: 0.4),
          width: 1.5,
        ),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.gold.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.lock_clock_outlined,
                color: AppColors.gold, size: 30),
          ),
          const SizedBox(height: 12),
          const Text(
            'Enter Rider\'s Ride PIN',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            'Ask the passenger for their 4-digit PIN to verify and start the trip.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              color: AppColors.textSecondary,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 8),

          // Demo rides expose a sample PIN. Live ride PINs are only verified
          // by the backend and are never displayed to the driver.
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color:
                  isDark ? AppColors.surfaceAltDark : AppColors.surfaceAltLight,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              ride.isDemo
                  ? 'Passenger PIN: ${ride.ridePin}'
                  : 'Enter the PIN shown by the passenger',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppColors.gold,
                letterSpacing: 2,
              ),
            ),
          ),
          const SizedBox(height: 20),

          // 4-Digit Boxes
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(4, (index) {
              final digit =
                  index < _enteredPin.length ? _enteredPin[index] : '';
              final isFocused = index == _enteredPin.length;

              return Container(
                margin: const EdgeInsets.symmetric(horizontal: 6),
                width: 50,
                height: 56,
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.inputFillDark
                      : AppColors.inputFillLight,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: isFocused
                        ? AppColors.gold
                        : (_pinError != null
                            ? AppColors.error
                            : (digit.isNotEmpty
                                ? AppColors.gold.withValues(alpha: 0.5)
                                : (isDark
                                    ? AppColors.dividerDark
                                    : AppColors.dividerLight))),
                    width: isFocused ? 2 : 1.2,
                  ),
                ),
                child: Center(
                  child: Text(
                    digit,
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w900,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
              );
            }),
          ),

          if (_pinError != null) ...[
            const SizedBox(height: 12),
            Text(
              _pinError!,
              style: const TextStyle(
                color: AppColors.error,
                fontWeight: FontWeight.w700,
                fontSize: 13,
              ),
            ),
          ],

          const SizedBox(height: 20),

          // Custom Keypad
          _buildNumericKeypad(ride),
        ],
      ),
    );
  }

  Widget _buildNumericKeypad(CityRideRequest ride) {
    return Column(
      children: [
        for (var row in [
          ['1', '2', '3'],
          ['4', '5', '6'],
          ['7', '8', '9'],
          ['clear', '0', 'back'],
        ])
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: row.map((key) {
                return Container(
                  margin: const EdgeInsets.symmetric(horizontal: 8),
                  width: 68,
                  height: 48,
                  child: TextButton(
                    onPressed: () => _handleKeypadPress(key, ride),
                    style: TextButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: key == 'back'
                        ? const Icon(Icons.backspace_outlined, size: 20)
                        : (key == 'clear'
                            ? const Text('CLR',
                                style: TextStyle(
                                    fontWeight: FontWeight.bold, fontSize: 12))
                            : Text(
                                key,
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.textPrimary,
                                ),
                              )),
                  ),
                );
              }).toList(),
            ),
          ),
      ],
    );
  }

  void _handleKeypadPress(String key, CityRideRequest ride) {
    HapticFeedback.lightImpact();
    setState(() {
      _pinError = null;
      if (key == 'back') {
        if (_enteredPin.isNotEmpty) {
          _enteredPin = _enteredPin.substring(0, _enteredPin.length - 1);
        }
      } else if (key == 'clear') {
        _enteredPin = '';
      } else {
        if (_enteredPin.length < 4) {
          _enteredPin += key;
          if (_enteredPin.length == 4) {
            _verifyAndStartTrip(ride);
          }
        }
      }
    });
  }

  Future<void> _verifyAndStartTrip(CityRideRequest ride) async {
    setState(() => _isVerifyingPin = true);
    await Future.delayed(const Duration(milliseconds: 400));

    final success = await _service.verifyPinAndStartRide(_enteredPin);
    if (!mounted) return;

    setState(() => _isVerifyingPin = false);

    if (success) {
      HapticFeedback.heavyImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          backgroundColor: AppColors.success,
          content: Text('PIN Verified! Starting trip to destination.'),
        ),
      );

      // Launch Google Maps navigation from pickup to destination!
      _openMapsToDestination(ride);
    } else {
      HapticFeedback.vibrate();
      setState(() {
        _pinError = 'Incorrect PIN. Ask passenger or check sample PIN.';
      });
    }
  }

  // ── Ongoing Ride Section ──────────────────────────────────────────────────
  Widget _buildOngoingRideSection(CityRideRequest ride) {
    return Column(
      children: [
        // Live Navigation Button
        SizedBox(
          width: double.infinity,
          height: 52,
          child: FilledButton.icon(
            onPressed: () => _openMapsToDestination(ride),
            icon: const Icon(Icons.navigation_rounded),
            label: const Text(
              'Open Google Maps Navigation',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
            ),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.gold,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
        ),
        const SizedBox(height: 18),

        // Live Trip Stats
        CityRideTripProgressCard(
          dropAddress: ride.dropAddress,
          tripDistanceKm: ride.tripDistanceKm,
        ),
      ],
    );
  }

  // ── Completed State UI ───────────────────────────────────────────────────
  Widget _buildCompletedStateUI(CityRideRequest ride) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceColor =
        isDark ? AppColors.surfaceDark : AppColors.surfaceLight;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: AppColors.success.withValues(alpha: 0.4),
          width: 1.5,
        ),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.success.withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.check_circle_rounded,
                color: AppColors.success, size: 48),
          ),
          const SizedBox(height: 16),
          const Text(
            'City Ride Completed!',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 8),
          Text(
            'The fare has been credited to your driver balance.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 24),

          // Fare Summary Box
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color:
                  isDark ? AppColors.surfaceAltDark : AppColors.surfaceAltLight,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              children: [
                Text(
                  '₹${ride.estimatedFare.toStringAsFixed(0)}',
                  style: const TextStyle(
                    fontSize: 36,
                    fontWeight: FontWeight.w900,
                    color: AppColors.gold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  ride.paymentStatus.toLowerCase() == 'paid'
                      ? 'PAID ONLINE / UPI'
                      : ride.paymentMethod.toLowerCase() == 'cash'
                          ? 'CASH · COMING SOON'
                          : 'ONLINE PAYMENT PENDING',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: ride.paymentStatus.toLowerCase() == 'paid'
                        ? AppColors.success
                        : Colors.amber.shade800,
                    letterSpacing: 0.8,
                  ),
                ),
                const SizedBox(height: 12),
                Divider(
                    color: isDark
                        ? AppColors.dividerDark
                        : AppColors.dividerLight),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Passenger',
                        style: TextStyle(color: AppColors.textSecondary)),
                    Text(ride.riderName,
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary)),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Distance',
                        style: TextStyle(color: AppColors.textSecondary)),
                    Text('${ride.tripDistanceKm} km',
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary)),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Duration',
                        style: TextStyle(color: AppColors.textSecondary)),
                    Text('${ride.tripDurationMin} mins',
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Cancelled State UI ───────────────────────────────────────────────────
  Widget _buildCancelledStateUI(CityRideRequest ride) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceColor =
        isDark ? AppColors.surfaceDark : AppColors.surfaceLight;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: AppColors.error.withValues(alpha: 0.4),
          width: 1.5,
        ),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.error.withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.cancel_rounded,
                color: AppColors.error, size: 48),
          ),
          const SizedBox(height: 16),
          const Text(
            'Ride Cancelled by Rider',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 8),
          Text(
            ride.cancellationReason ??
                'The passenger decided to cancel the ride while you were en route.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              color: AppColors.textSecondary,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 20),

          // Cancellation Fee Credited Badge
          if (ride.cancellationFee != null && ride.cancellationFee! > 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: AppColors.success.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: AppColors.success.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.account_balance_wallet_rounded,
                      color: AppColors.success, size: 20),
                  const SizedBox(width: 8),
                  Text(
                    '₹${ride.cancellationFee!.toStringAsFixed(0)} Cancellation Fee Credited',
                    style: const TextStyle(
                      color: AppColors.success,
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // ── Bottom Action Bar ────────────────────────────────────────────────────
  Widget _buildBottomActionBar(CityRideRequest ride) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceColor =
        isDark ? AppColors.surfaceDark : AppColors.surfaceLight;

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
      decoration: BoxDecoration(
        color: surfaceColor,
        border: Border(
          top: BorderSide(
            color: isDark ? AppColors.dividerDark : AppColors.dividerLight,
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          width: double.infinity,
          height: 52,
          child: _getBottomButton(ride),
        ),
      ),
    );
  }

  Widget _buildAwaitingPaymentSection(CityRideRequest ride) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.5)),
      ),
      child: Column(
        children: [
          const Icon(Icons.payments_rounded, color: Colors.amber, size: 36),
          const SizedBox(height: 10),
          Text(
            'Fare ₹${ride.estimatedFare.toStringAsFixed(0)}',
            style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 6),
          Text(
            ride.paymentStatus.toLowerCase() == 'paid'
                ? 'Razorpay payment received. Complete the ride below.'
                : 'Waiting for passenger to pay online via Razorpay. Cash payments are coming soon.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
          ),
        ],
      ),
    );
  }

  void _showDriverCancelSheet(CityRideRequest ride) {
    final reasons = [
      'Unable to contact the passenger.',
      'Passenger is not available at pickup location.',
      'Passenger requested cancellation.',
      'Incorrect pickup location.',
      'Vehicle issue.',
      'Emergency or personal reason.',
      'Other.',
    ];
    String selected = reasons.first;
    final customCtrl = TextEditingController();
    bool submitting = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? AppColors.surfaceDark : AppColors.surfaceLight,
      constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85),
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
                const Row(children: [
                  Icon(Icons.cancel_outlined, color: AppColors.error, size: 24),
                  SizedBox(width: 10),
                  Expanded(child: Text('Cancel City Ride',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
                ]),
                const SizedBox(height: 10),
                Text('Tell us why you need to cancel this trip.',
                    style: TextStyle(color: AppColors.textSecondary, fontSize: 13)),
                const SizedBox(height: 8),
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
                          activeColor: AppColors.gold,
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(reason, style: const TextStyle(fontSize: 13)),
                        ),
                    ],
                  ),
                ),
                if (selected == 'Other.')
                  TextField(
                    controller: customCtrl,
                    decoration: const InputDecoration(
                      hintText: 'Enter cancellation details...',
                      border: OutlineInputBorder(),
                    ),
                  ),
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
                      child: FilledButton(
                        onPressed: submitting
                            ? null
                            : () async {
                                setModalState(() => submitting = true);
                                final ok = await _service.cancelActiveRide(
                                  selected,
                                  details: selected == 'Other.'
                                      ? customCtrl.text.trim()
                                      : null,
                                );
                                if (!mounted) return;
                                if (!ok && ctx.mounted) {
                                  setModalState(() => submitting = false);
                                }
                                if (ok && ctx.mounted) Navigator.pop(ctx);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(ok
                                        ? 'City ride cancelled.'
                                        : 'Failed to cancel ride.'),
                                  ),
                                );
                              },
                        style: FilledButton.styleFrom(backgroundColor: AppColors.error),
                        child: submitting
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white),
                              )
                            : const Text('Cancel Ride'),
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

  Widget _getBottomButton(CityRideRequest ride) {
    switch (ride.status) {
      case CityRideStatus.accepted:
        return FilledButton(
          onPressed: _actionLoading
              ? null
              : () async {
                  HapticFeedback.mediumImpact();
                  setState(() => _actionLoading = true);
                  final ok = await _service.markArrivedAtPickup();
                  if (!mounted) return;
                  setState(() => _actionLoading = false);
                  if (!ok) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Could not mark arrived. Retry.')),
                    );
                  }
                },
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.gold,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
          ),
          child: const Text(
            'I Have Arrived',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
          ),
        );

      case CityRideStatus.arrived:
        return FilledButton(
          onPressed: _isVerifyingPin
              ? null
              : () {
                  if (_enteredPin.length == 4) {
                    _verifyAndStartTrip(ride);
                  } else {
                    setState(() {
                      _pinError = 'Please enter all 4 digits of the OTP';
                    });
                  }
                },
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.gold,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
          ),
          child: _isVerifyingPin
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: Colors.white,
                  ),
                )
              : const Text(
                  'Verify OTP & Start Ride',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                ),
        );

      case CityRideStatus.inProgress:
        return FilledButton(
          onPressed: _actionLoading
              ? null
              : () async {
                  HapticFeedback.heavyImpact();
                  setState(() => _actionLoading = true);
                  final ok = await _service.endCurrentRide();
                  if (!mounted) return;
                  setState(() => _actionLoading = false);
                  if (!ok) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        backgroundColor: AppColors.error,
                        content: Text('Could not end ride. Check connection.'),
                      ),
                    );
                  }
                },
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.gold,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
          ),
          child: const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.flag_rounded, size: 20),
              SizedBox(width: 8),
              Text(
                'End Ride & Request Online Payment',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
              ),
            ],
          ),
        );

      case CityRideStatus.awaitingPayment:
        return FilledButton(
          onPressed: _actionLoading ||
                  ride.paymentStatus.toLowerCase() != 'paid'
              ? null
              : () async {
                  HapticFeedback.heavyImpact();
                  setState(() => _actionLoading = true);
                  final completed = await _service.completeCurrentRide();
                  if (!mounted) return;
                  setState(() => _actionLoading = false);
                  if (completed == null) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        backgroundColor: AppColors.error,
                        content: Text(
                          'Could not complete this ride. Check your connection and try again.',
                        ),
                      ),
                    );
                  }
                },
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.success,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.payments_rounded, size: 20),
              const SizedBox(width: 8),
              Text(
                ride.paymentStatus.toLowerCase() == 'paid'
                    ? 'Payment Received · Complete Ride'
                    : 'Waiting for Online Payment · Cash Coming Soon',
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
              ),
            ],
          ),
        );

      case CityRideStatus.completed:
      case CityRideStatus.cancelled:
        return FilledButton(
          onPressed: () {
            _service.clearActiveRide();
          },
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.gold,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
          ),
          child: const Text(
            'Return to Available Requests',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
          ),
        );

      default:
        return const SizedBox.shrink();
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // NAVIGATION HELPERS
  // ─────────────────────────────────────────────────────────────────────────

  void _openMapsToPickup(CityRideRequest ride) {
    HapticFeedback.lightImpact();
    MapsLauncherUtil.launchNavigation(
      destLat: ride.pickupLat,
      destLng: ride.pickupLng,
      destinationLabel: ride.pickupAddress,
    );
  }

  void _openMapsToDestination(CityRideRequest ride) {
    HapticFeedback.lightImpact();
    MapsLauncherUtil.launchNavigation(
      originLat: ride.pickupLat,
      originLng: ride.pickupLng,
      destLat: ride.dropLat,
      destLng: ride.dropLng,
      destinationLabel: ride.dropAddress,
    );
  }

  void _showExitConfirmationDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(children: [
          Icon(Icons.info_outline_rounded, color: AppColors.gold),
          SizedBox(width: 10),
          Expanded(child: Text('Leave ride view?')),
        ]),
        content: const Text(
          'You have an active city ride in progress. You can return to it anytime from the City Rides menu.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Stay'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              Navigator.of(context).pop();
            },
            child: const Text('Leave View'),
          ),
        ],
      ),
    );
  }
}
