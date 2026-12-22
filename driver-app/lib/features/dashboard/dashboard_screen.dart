import 'package:golongdrive_push/golongdrive_push.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import '../../app/theme.dart';
import '../../app/router.dart';
import '../../core/config/env_config.dart';
import '../../core/data/api_service.dart';
import '../../core/data/auth_service.dart';
import '../../core/data/socket_service.dart';
import '../../core/widgets/error_state.dart';
import '../../core/widgets/card_decoration.dart';
import '../../core/widgets/skeleton_loader.dart';
import '../../core/widgets/location_disclosure_dialog.dart';
import '../city_rides/city_rides_service.dart';
import '../../screens/tour_packages/available_tour_packages_screen.dart';

/// Dashboard Screen - Main hub for the driver.
class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with SingleTickerProviderStateMixin {
  final CityRidesService _cityRidesService = CityRidesService.instance;
  late final AnimationController _cityRideAlertController;
  late final Animation<double> _cityRideShake;
  Set<String> _knownCityRideIds = {};
  int _cityRideRequestCount = 0;
  bool _online = false;
  bool _refreshing = false;
  bool _loading = true;
  String _errorMsg = '';

  String _driverName = 'Driver';
  String? _profileImg;
  int _todayEarnings = 0;
  int _tripsToday = 0;
  int _completedTrips = 0;
  int _lifetimeEarnings = 0;
  dynamic _ongoingRide;
  dynamic _nextRide;
  List<dynamic> _recentTxns = [];

  StreamSubscription<Map<String, dynamic>>? _rideRequestSub;
  StreamSubscription<Map<String, dynamic>>? _cityRideRequestSub;
  Timer? _locationHeartbeatTimer;

  /// Booking IDs this driver has already declined — suppress re-broadcasts
  final Set<String> _declinedBookingIds = {};

  Future<void> _openPushOffer(String bookingId) async {
    try {
      final response = await ApiService.get(
        '/driver/bookings/rides/${Uri.encodeComponent(bookingId)}',
      );
      if (response.statusCode != 200) {
        RidePush.instance.messenger.currentState?.showSnackBar(
          const SnackBar(
              content: Text('This ride request is no longer available.')),
        );
        return;
      }
      final body = jsonDecode(response.body);
      final data = body is Map ? body['data'] : null;
      final booking = data is Map ? data['booking'] : null;
      if (booking is! Map) return;
      appRouter.push('/rides/incoming', extra: {
        'booking': Map<String, dynamic>.from(booking),
      });
    } catch (_) {
      RidePush.instance.messenger.currentState?.showSnackBar(
        const SnackBar(content: Text('Could not load this ride request.')),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      RidePush.instance
          .bind(ApiService.baseUrl, AuthService.getAccessTokenForRequest,
              (event, bookingId) {
        if (event == 'offer' && bookingId != null) {
          _openPushOffer(bookingId);
        } else if (event == 'offer') {
          appRouter.push('/rides/available');
        } else if (event == 'taken') {
          RidePush.instance.messenger.currentState?.showSnackBar(
            const SnackBar(
                content: Text('Someone already accepted this ride.')),
          );
        } else if (event == 'broadcast') {
          appRouter.push('/profile/notifications');
        } else {
          appRouter.go(
              '/tabs?tab=${event == 'approved' || event == 'account' ? 3 : 1}&push=${DateTime.now().microsecondsSinceEpoch}');
        }
      });
    });
    _cityRideAlertController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 620),
    );
    _cityRideShake = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 0, end: -7), weight: 1),
      TweenSequenceItem(tween: Tween(begin: -7, end: 7), weight: 2),
      TweenSequenceItem(tween: Tween(begin: 7, end: -5), weight: 2),
      TweenSequenceItem(tween: Tween(begin: -5, end: 5), weight: 2),
      TweenSequenceItem(tween: Tween(begin: 5, end: 0), weight: 1),
    ]).animate(CurvedAnimation(
      parent: _cityRideAlertController,
      curve: Curves.easeInOut,
    ));
    _cityRidesService.incomingRequests.addListener(_onCityRideRequestsChanged);
    _cityRidesService.initialize().then((_) {
      if (mounted) _onCityRideRequestsChanged();
    });
    ThemeService.instance.themeMode.addListener(_onThemeUpdated);
    _fetchData();
    _initSocket();
  }

  void _onThemeUpdated() {
    if (mounted) setState(() {});
  }

  void _onCityRideRequestsChanged() {
    if (!mounted) return;
    final requests = _cityRidesService.incomingRequests.value;
    final ids = requests.map((request) => request.id).toSet();
    final hasNewRequest = ids.difference(_knownCityRideIds).isNotEmpty;
    setState(() {
      _knownCityRideIds = ids;
      _cityRideRequestCount = requests.length;
    });
    if (hasNewRequest) {
      _cityRideAlertController.forward(from: 0);
      HapticFeedback.mediumImpact();
    }
  }

  String get _greeting {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good Morning';
    if (hour < 17) return 'Good Afternoon';
    if (hour < 21) return 'Good Evening';
    return 'Good Night';
  }

  int _readInt(dynamic value) {
    if (value is num) return value.round();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  /// Initialise socket and listen for incoming ride requests.
  Future<void> _initSocket() async {
    await SocketService.init();
    if (!mounted) return;
    _rideRequestSub = SocketService.onRideRequest.listen((booking) {
      if (!mounted) return;

      if (_cityRidesService.ingestSocketRequest(booking)) {
        return;
      }

      // Get the booking ID to check against declined set
      final bookingId =
          (booking['_id'] ?? booking['bookingId'])?.toString() ?? '';

      // Suppress re-broadcasts for rides this driver already declined
      if (bookingId.isNotEmpty && _declinedBookingIds.contains(bookingId)) {
        debugPrint(
            'Dashboard: suppressing re-broadcast for declined booking $bookingId');
        return;
      }

      // Navigate to IncomingRequestScreen; capture returned declined ID
      context.push<String>('/rides/incoming', extra: {'booking': booking}).then(
          (declinedId) {
        if (mounted && declinedId != null && declinedId.isNotEmpty) {
          setState(() => _declinedBookingIds.add(declinedId));
          debugPrint('Dashboard: added $declinedId to declined set');
        }
      });
    });

    _cityRideRequestSub = SocketService.onCityRideRequest.listen((booking) {
      if (!mounted) return;
      _cityRidesService.ingestSocketRequest(booking, forceAccept: true);
      context.push('/rides/incoming', extra: {'booking': booking});
    });
  }

  void _syncIdleLocationHeartbeat() {
    _locationHeartbeatTimer?.cancel();
    _locationHeartbeatTimer = null;
    if (!_online) return;

    _pushDriverLocationOnce();
    _locationHeartbeatTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _pushDriverLocationOnce(),
    );
  }

  Future<void> _pushDriverLocationOnce() async {
    if (!_online) return;
    try {
      final perm = await Geolocator.checkPermission();
      if (perm != LocationPermission.always &&
          perm != LocationPermission.whileInUse) {
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 6),
        ),
      );
      final driverId = await AuthService.getUserId();
      if (driverId != null) {
        SocketService.emitIdleLocation(
          driverId: driverId,
          latitude: pos.latitude,
          longitude: pos.longitude,
          heading: pos.heading,
        );
      }
      if (!SocketService.isConnected) {
        await ApiService.patch('/driver/location', body: {
          'lat': pos.latitude,
          'lng': pos.longitude,
          'heading': pos.heading,
        });
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _rideRequestSub?.cancel();
    _cityRideRequestSub?.cancel();
    _locationHeartbeatTimer?.cancel();
    _cityRidesService.incomingRequests
        .removeListener(_onCityRideRequestsChanged);
    _cityRideAlertController.dispose();
    ThemeService.instance.themeMode.removeListener(_onThemeUpdated);
    super.dispose();
  }

  Future<void> _fetchData() async {
    if (!mounted) return;
    setState(() {
      if (!_refreshing) _loading = true;
      _errorMsg = '';
    });

    try {
      // Use separate try-catch for critical profile data so it doesn't block the whole screen
      try {
        final profileRes = await ApiService.get('/driver/profile');
        if (profileRes.statusCode == 200) {
          final rawData = jsonDecode(profileRes.body)['data'];
          final d = rawData['driver'] ?? rawData;
          setState(() {
            _driverName = d['fullName'] ?? 'Driver';
            String? imgPath = d['profileImage'] ??
                (d['documents'] != null ? d['documents']['selfiePhoto'] : null);
            if (imgPath != null && imgPath.isNotEmpty) {
              _profileImg = imgPath.startsWith('http')
                  ? imgPath
                  : '${EnvConfig.socketUrl}/$imgPath';
            } else {
              _profileImg = null;
            }
            _online = d['onlineStatus'] == 'online';
          });
          _syncIdleLocationHeartbeat();
        }
      } catch (e) {
        debugPrint('Dashboard Profile Error: $e');
      }

      final futures = await Future.wait([
        ApiService.get('/earnings/driver/dashboard'),
        ApiService.get('/driver/bookings/rides/current'),
      ]);

      final earningsRes = futures[0];
      final currentRideRes = futures[1];

      if (earningsRes.statusCode == 200) {
        final d = jsonDecode(earningsRes.body)['data'];
        setState(() {
          _todayEarnings = _readInt(
            d['today']?['earnings'] ?? d['todayEarnings'],
          );
          _tripsToday = _readInt(d['today']?['ridesCount']);
          _completedTrips = _readInt(
            d['lifetime']?['ridesCount'] ?? _completedTrips,
          );
          _lifetimeEarnings = _readInt(
            d['lifetime']?['netEarnings'] ?? d['lifetime']?['totalEarnings'],
          );
          final recentTransactions = d['recentTransactions'];
          _recentTxns = recentTransactions is List ? recentTransactions : [];
        });
      }

      if (currentRideRes.statusCode == 200) {
        final d = jsonDecode(currentRideRes.body)['data'];
        setState(() {
          if (d != null && d['ride'] != null) {
            _ongoingRide = d['ride'];
          } else {
            _ongoingRide = null;
          }
        });
      }
    } catch (e) {
      debugPrint('Dashboard Data Error: $e');
      if (mounted) {
        setState(() => _errorMsg =
            'Failed to load some dashboard data. Tap refresh to retry.');
      }
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _refreshing = false;
        });
      }
    }
  }

  Future<void> _toggleStatus(bool val) async {
    if (val) {
      final accepted = await LocationDisclosureDialog.hasAcceptedDisclosure();
      if (!accepted && mounted) {
        final agreed =
            await LocationDisclosureDialog.showProminentDisclosure(context);
        if (!agreed) return;
      }
    }
    final original = _online;
    setState(() => _online = val);
    try {
      final res = await ApiService.patch('/driver/bookings/status',
          body: {'onlineStatus': val ? 'online' : 'offline'});
      if (res.statusCode != 200) throw Exception();
      _syncIdleLocationHeartbeat();
    } catch (e) {
      setState(() => _online = original);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to update status')),
        );
      }
    }
  }

  Future<void> _onRefresh() async {
    _refreshing = true;
    await _fetchData();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && !_refreshing) {
      return SafeArea(child: _dashboardSkeleton());
    }

    if (_errorMsg.isNotEmpty && !_refreshing) {
      return Scaffold(
        body: ErrorStateWidget(
          title: 'Oops!',
          message: _errorMsg,
          onRetry: _onRefresh,
        ),
      );
    }

    return SafeArea(
      child: RefreshIndicator(
        color: AppColors.gold,
        backgroundColor: AppColors.surface,
        onRefresh: _onRefresh,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 100),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // --- Header Section ---
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _greeting,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            color: AppColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _driverName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.cardHeadline,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Refresh dashboard',
                    icon: Icon(Icons.refresh, color: AppColors.textSecondary),
                    onPressed: _onRefresh,
                  ),
                  Tooltip(
                    message: 'Open profile',
                    child: InkWell(
                      onTap: () => context.push('/tabs?tab=3'),
                      borderRadius: BorderRadius.circular(22),
                      child: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: AppColors.gold, width: 2),
                          image: _profileImg != null
                              ? DecorationImage(
                                  image: NetworkImage(_profileImg!),
                                  fit: BoxFit.cover,
                                )
                              : null,
                        ),
                        child: _profileImg == null
                            ? const Icon(Icons.person, color: AppColors.gold)
                            : null,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),

              // --- Online/Offline Toggle ---
              Container(
                padding: const EdgeInsets.all(20),
                decoration: cardDecoration(radius: 24, context: context),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Container(
                            width: 12,
                            height: 12,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: _online
                                  ? AppColors.success
                                  : AppColors.textMuted,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              _online ? "You're Online" : "You're Offline",
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: _online,
                      activeThumbColor: Colors.white,
                      activeTrackColor: AppColors.gold,
                      inactiveTrackColor: AppColors.divider,
                      onChanged: _toggleStatus,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // --- Stat Cards ---
              Row(
                children: [
                  Expanded(
                    child: _statCard(
                      Icons.trending_up,
                      AppColors.gold,
                      "Today's Earnings",
                      '₹$_todayEarnings',
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: _statCard(
                      Icons.local_taxi,
                      AppColors.info,
                      'Completed Today',
                      '$_tripsToday',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),

              Row(
                children: [
                  Expanded(
                    child: _statCard(
                      Icons.account_balance_wallet_outlined,
                      AppColors.success,
                      'Lifetime Earnings',
                      '₹$_lifetimeEarnings',
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: _statCard(
                      Icons.verified_outlined,
                      AppColors.info,
                      'Completed Rides',
                      '$_completedTrips',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),

              if (_ongoingRide != null || _nextRide != null) ...[
                Text(
                  _ongoingRide != null ? 'Active Ride' : 'Upcoming Ride',
                  style: AppText.sectionTitle,
                ),
                const SizedBox(height: 12),
                InkWell(
                  onTap: () {
                    if (_ongoingRide != null) {
                      final isCity = _ongoingRide!['isShortRide'] == true ||
                          _ongoingRide!['tripType'] == 'City Ride' ||
                          _ongoingRide!['bookingType'] == 'local';
                      context.push(isCity ? '/city-rides' : '/rides/current');
                    } else {
                      context.push('/rides/details', extra: {
                        'rideId': _nextRide!['_id'],
                        'ride': _nextRide
                      });
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.all(20),
                    decoration:
                        rideCardDecoration(radius: 24, context: context),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Icon(
                            _ongoingRide != null
                                ? Icons.directions_car
                                : Icons.access_time,
                            size: 16,
                            color: AppColors.gold,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            _ongoingRide != null
                                ? 'Trip in progress'
                                : 'Pickup expected soon',
                            style: TextStyle(
                                color: AppColors.textSecondary, fontSize: 13),
                          ),
                        ]),
                        const SizedBox(height: 12),
                        Text(
                          (_ongoingRide ?? _nextRide)!['pickupAddress'] ??
                              (_ongoingRide ?? _nextRide)!['pickupLocation']
                                  ?['address'] ??
                              'Unknown',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '→  ${(_ongoingRide ?? _nextRide)!['dropAddress'] ?? (_ongoingRide ?? _nextRide)!['dropoffLocation']?['address'] ?? 'Unknown'}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: AppColors.textMuted, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
              ],

              // --- City rides ---
              AnimatedBuilder(
                animation: _cityRideAlertController,
                builder: (context, child) => Transform.translate(
                  offset: Offset(_cityRideShake.value, 0),
                  child: child,
                ),
                child: InkWell(
                  onTap: () => context.push('/city-rides'),
                  borderRadius: BorderRadius.circular(24),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [AppColors.gold, AppColors.goldDark],
                      ),
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 50,
                          height: 50,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: .16),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: const Icon(Icons.local_taxi_rounded,
                              color: Colors.white, size: 28),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('City rides',
                                  style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 19,
                                      fontWeight: FontWeight.w900)),
                              const SizedBox(height: 4),
                              Text(
                                  _cityRideRequestCount > 0
                                      ? '$_cityRideRequestCount new ${_cityRideRequestCount == 1 ? 'request' : 'requests'} nearby'
                                      : 'Short local trips, built for drivers',
                                  style: const TextStyle(
                                      color: Color(0xE6FFFFFF), fontSize: 13)),
                            ],
                          ),
                        ),
                        if (_cityRideRequestCount > 0)
                          Container(
                            constraints: const BoxConstraints(minWidth: 28),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 9, vertical: 5),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              '$_cityRideRequestCount',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: AppColors.goldDark,
                                fontWeight: FontWeight.w900,
                                fontSize: 12,
                              ),
                            ),
                          )
                        else
                          const Icon(Icons.arrow_forward_rounded,
                              color: Colors.white),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 24),

              // --- Tour Packages ---
              InkWell(
                onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const AvailableTourPackagesScreen())),
                borderRadius: BorderRadius.circular(24),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? AppColors.surfaceAlt
                        : AppColors.surfaceAltLight,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                        color: AppColors.gold.withValues(alpha: 0.5)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 50,
                        height: 50,
                        decoration: BoxDecoration(
                          color: AppColors.goldTint,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: const Icon(Icons.landscape_rounded,
                            color: AppColors.gold, size: 28),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Tour Packages',
                                style: TextStyle(
                                    fontSize: 19,
                                    fontWeight: FontWeight.w900,
                                    color: AppColors.textPrimary)),
                            const SizedBox(height: 4),
                            Text('Multi-day outstation packages',
                                style: TextStyle(
                                    color: AppColors.textSecondary,
                                    fontSize: 13)),
                          ],
                        ),
                      ),
                      const Icon(Icons.arrow_forward_rounded,
                          color: AppColors.gold),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 24),

              // --- Quick Actions ---
              Text('Quick Actions', style: AppText.sectionTitle),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) {
                  final actionWidth = (constraints.maxWidth - 12) / 2;
                  return Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      SizedBox(
                        width: actionWidth,
                        child: _quickAction(
                          Icons.list_alt_rounded,
                          'Requests',
                          () => context.push('/rides/available'),
                        ),
                      ),
                      SizedBox(
                        width: actionWidth,
                        child: _quickAction(
                          Icons.support_agent,
                          'Support',
                          () => context.push('/profile/help'),
                        ),
                      ),
                      SizedBox(
                        width: actionWidth,
                        child: _quickAction(
                          Icons.receipt_long,
                          'History',
                          () => context.push('/tabs?tab=1'),
                        ),
                      ),
                      SizedBox(
                        width: actionWidth,
                        child: _quickAction(
                          Icons.settings,
                          'Settings',
                          () => context.push('/tabs?tab=3'),
                        ),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 24),

              // --- Recent Activity Feed ---
              Text('Recent Activity', style: AppText.sectionTitle),
              const SizedBox(height: 12),
              if (_recentTxns.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24.0),
                  child: Text('No recent activity',
                      style: TextStyle(color: AppColors.textMuted)),
                )
              else
                Container(
                  decoration: cardDecoration(
                      bg: Theme.of(context).brightness == Brightness.dark
                          ? AppColors.surfaceAlt
                          : AppColors.surfaceAltLight,
                      radius: 24,
                      context: context),
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    children: List.generate(_recentTxns.length, (i) {
                      final txn = _recentTxns[i];
                      return Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          border: i < _recentTxns.length - 1
                              ? Border(
                                  bottom: BorderSide(
                                      color: Theme.of(context).brightness ==
                                              Brightness.dark
                                          ? AppColors.borderSubtle
                                          : AppColors.borderSubtleLight))
                              : null,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 36,
                              height: 36,
                              decoration: const BoxDecoration(
                                  color: AppColors.goldTint,
                                  shape: BoxShape.circle),
                              child: const Icon(Icons.check,
                                  color: AppColors.gold, size: 18),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                txn['route'] ??
                                    txn['bookingId'] ??
                                    txn['type'] ??
                                    'Ride Payment',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ),
                            Text(
                              '₹${(txn['amount'] ?? 0).toInt()}',
                              style: const TextStyle(
                                  color: AppColors.gold,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13),
                            ),
                          ],
                        ),
                      );
                    }),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dashboardSkeleton() {
    return const SingleChildScrollView(
      physics: NeverScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(24, 16, 24, 100),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SkeletonBox(width: 90, height: 12),
                  SizedBox(height: 8),
                  SkeletonBox(width: 140, height: 20),
                ],
              ),
              SkeletonBox(width: 44, height: 44, radius: 22),
            ],
          ),
          SizedBox(height: 24),
          SkeletonCard(),
          SizedBox(height: 16),
          Row(
            children: [
              Expanded(child: SkeletonCard()),
              SizedBox(width: 16),
              Expanded(child: SkeletonCard()),
            ],
          ),
          SizedBox(height: 24),
          Row(
            children: [
              Expanded(child: SkeletonCard()),
              SizedBox(width: 16),
              Expanded(child: SkeletonCard()),
            ],
          ),
          SizedBox(height: 24),
          SkeletonCard(),
        ],
      ),
    );
  }

  Widget _statCard(IconData icon, Color color, String label, String value) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: rideCardDecoration(context: context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppColors.goldTint,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                value,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _quickAction(IconData icon, String label, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 16),
        decoration: cardDecoration(radius: 16, context: context),
        child: Column(
          children: [
            Icon(icon, color: AppColors.gold, size: 22),
            const SizedBox(height: 8),
            Text(
              label,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
