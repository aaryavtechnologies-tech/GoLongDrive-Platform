import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:golongdrive_push/golongdrive_push.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../app/router.dart';
import '../../app/theme.dart';
import '../../core/data/api_service.dart';
import '../../core/data/auth_service.dart';
import '../../core/data/socket_service.dart';
import '../../core/data/ride_overlay_bridge.dart';
import '../city_rides/city_rides_service.dart';
import '../dashboard/dashboard_screen.dart';
import '../rides/rides_screen.dart';
import '../earnings/earnings_screen.dart';
import '../profile/profile_screen.dart';

/// Bottom tab shell matching app/(tabs)/_layout.tsx.
/// Navigation rule: this is the ONLY screen reachable after login/register
/// success. Back button on Android should NOT pop past this into auth
/// screens — handled by using context.go('/tabs') (go_router, Phase 6)
/// when entering, which replaces the whole stack.
class TabShell extends StatefulWidget {
  const TabShell({super.key, this.initialTab = 0});

  /// Which tab to show first (0=Home, 1=My Rides, 2=Earnings, 3=Profile).
  /// Set by the router from the `?tab=` query param, e.g. when the
  /// dashboard's profile icon does `context.push('/tabs?tab=3')`.
  final int initialTab;

  @override
  State<TabShell> createState() => _TabShellState();
}

class _TabShellState extends State<TabShell> with WidgetsBindingObserver {
  late int _tabIndex = widget.initialTab;
  StreamSubscription<Map<String, dynamic>>? _rideOffers;
  StreamSubscription<Map<String, dynamic>>? _cityOffers;
  StreamSubscription<String>? _takenOffers;
  StreamSubscription<Map<String, dynamic>>? _cancelledOffers;
  Timer? _offerCheck;
  bool _checkingOffers = false;
  bool _resumed = true;
  bool _driverOnline = false;
  bool _alertOpen = false;
  final Set<String> _seenOffers = {};
  final List<Map<String, dynamic>> _queuedOffers = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    RideOverlayBridge.initialize();
    _rideOffers = SocketService.onRideRequest.listen(_receiveOffer);
    _cityOffers = SocketService.onCityRideRequest.listen(_receiveOffer);
    _takenOffers = SocketService.onRideTaken.listen((id) {
      _removeQueuedOffer(id);
      RideOverlayBridge.taken(id);
    });
    _cancelledOffers = SocketService.onRideCancelled.listen((data) {
      final id = (data['bookingId'] ?? data['_id'])?.toString();
      if (id != null) {
        _removeQueuedOffer(id);
        RideOverlayBridge.cancelled(id);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      RidePush.instance.bind(ApiService.baseUrl,
          AuthService.getAccessTokenForRequest, _openPushEvent);
      RideOverlayBridge.checkInitialRoute();
      SocketService.init();
      _checkForOffers();
      _offerCheck = Timer.periodic(const Duration(seconds: 20), (_) {
        if (_resumed) _checkForOffers();
      });
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    if (_resumed) _checkForOffers();
  }

  void _openPushEvent(String event, String? bookingId) {
    if (!mounted) return;
    if (event == 'offer') {
      if (bookingId != null) {
        if (Platform.isAndroid) {
          RideOverlayBridge.offer(bookingId);
        } else {
          _loadOffer(bookingId);
        }
      }
      return;
    }
    if (event == 'taken') {
      if (bookingId != null) {
        SocketService.notifyRideTaken(bookingId);
      }
      RidePush.instance.messenger.currentState?.showSnackBar(const SnackBar(
        content: Text('Someone already accepted this ride.'),
      ));
    } else if (event == 'cancelled' && bookingId != null) {
      SocketService.notifyRideCancelled(bookingId);
    } else if (event == 'broadcast') {
      appRouter.push('/profile/notifications');
    } else {
      appRouter.go(
          '/tabs?tab=${event == 'approved' || event == 'account' ? 3 : 1}&push=${DateTime.now().microsecondsSinceEpoch}');
    }
  }

  Future<void> _loadOffer(String bookingId) async {
    try {
      final response = await ApiService.get(
        '/driver/bookings/rides/${Uri.encodeComponent(bookingId)}',
      );
      if (!mounted || response.statusCode != 200) return;
      final data = jsonDecode(response.body)['data'];
      final booking = data?['booking'];
      if (booking is Map) _receiveOffer(Map<String, dynamic>.from(booking));
    } catch (_) {}
  }

  void _receiveOffer(Map<String, dynamic> booking) {
    if (!mounted || !_driverOnline) return;
    final id = (booking['_id'] ?? booking['bookingId'])?.toString() ?? '';
    if (id.isEmpty || !_seenOffers.add(id)) return;
    final expiry = DateTime.tryParse(booking['offerExpiresAt']?.toString() ?? '');
    if (expiry != null && !expiry.isAfter(DateTime.now())) return;
    CityRidesService.instance.ingestSocketRequest(booking);
    if (Platform.isAndroid) {
      RideOverlayBridge.offer(
          (booking['bookingId'] ?? booking['_id']).toString());
      return;
    }
    _queuedOffers.add(booking);
    _showNextOffer();
  }

  void _removeQueuedOffer(String bookingId) {
    _queuedOffers.removeWhere((booking) =>
        booking['_id']?.toString() == bookingId ||
        booking['bookingId']?.toString() == bookingId);
    CityRidesService.instance.removeIncomingRequest(bookingId);
  }

  Future<void> _showNextOffer() async {
    if (!mounted || _alertOpen || _queuedOffers.isEmpty) return;
    _alertOpen = true;
    final booking = _queuedOffers.removeAt(0);
    HapticFeedback.mediumImpact();
    try {
      await appRouter.push<String>('/rides/incoming', extra: {'booking': booking});
    } finally {
      _alertOpen = false;
      if (mounted) _showNextOffer();
    }
  }

  Future<void> _checkForOffers() async {
    if (!mounted || _checkingOffers || !_resumed) return;
    _checkingOffers = true;
    try {
      final profile = await ApiService.get('/driver/profile');
      if (!mounted || profile.statusCode != 200) return;
      final profileData = jsonDecode(profile.body)['data'];
      final driver = profileData['driver'] ?? profileData;
      _driverOnline = driver['onlineStatus'] == 'online';
      if (_driverOnline) await AuthService.syncNativeTokens();
      await RideOverlayBridge.setOnline(_driverOnline);
      if (driver['onlineStatus'] != 'online' ||
          driver['availabilityStatus'] != 'available') {
        return;
      }
      final response = await ApiService.get('/driver/bookings/rides/available');
      if (!mounted || response.statusCode != 200) return;
      final rides = jsonDecode(response.body)['data']?['rides'];
      if (rides is! List) return;
      for (final ride in rides.reversed) {
        if (ride is Map) _receiveOffer(Map<String, dynamic>.from(ride));
      }
    } catch (_) {
      // The socket and FCM remain the primary alert paths while offline.
    } finally {
      _checkingOffers = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _rideOffers?.cancel();
    _cityOffers?.cancel();
    _takenOffers?.cancel();
    _cancelledOffers?.cancel();
    _offerCheck?.cancel();
    super.dispose();
  }

  static const _tabs = [
    (icon: Icons.home_outlined, activeIcon: Icons.home, label: 'Home'),
    (icon: Icons.directions_car_outlined, activeIcon: Icons.directions_car, label: 'My Rides'),
    (icon: Icons.account_balance_wallet_outlined, activeIcon: Icons.account_balance_wallet, label: 'Earnings'),
    (icon: Icons.person_outline, activeIcon: Icons.person, label: 'Profile'),
  ];

  Widget _screenFor(int index) {
    // NOTE: these are intentionally NOT `const`. A `const DashboardScreen()`
    // (etc.) gets canonicalized by Dart, so Flutter's element diffing sees
    // the exact same widget instance on every rebuild and skips calling
    // build() on it again — which meant these tabs silently kept rendering
    // with whatever theme was active when they first mounted, never
    // picking up a later theme toggle. Removing `const` here lets the
    // ValueListenableBuilder below force all four tabs to actually
    // rebuild with fresh colors when the theme changes.
    switch (index) {
      case 0:
        return const DashboardScreen();
      case 1:
        return const RidesScreen();
      case 2:
        // The dashboard already fetches earnings. Load the full wallet only
        // when opened so a startup failure cannot persist in a hidden tab.
        return _tabIndex == 2 ? const EarningsScreen() : const SizedBox.shrink();
      case 3:
        return const ProfileScreen();
      default:
        return const SizedBox();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Rebuilding on ThemeService's notifier directly (rather than relying on
    // the theme change cascading down from MaterialApp through the router)
    // guarantees this whole shell — background, bottom bar, and every tab —
    // repaints the moment Light/Dark is toggled, no matter where in the
    // widget tree the toggle happened.
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.instance.themeMode,
      builder: (context, _, __) {
        return Scaffold(
          backgroundColor: AppColors.background,
          body: IndexedStack(
            key: ValueKey(ThemeService.instance.isDarkMode),
            index: _tabIndex,
            children: List.generate(_tabs.length, (i) => _screenFor(i)),
          ),
          bottomNavigationBar: DecoratedBox(
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              border: Border(top: BorderSide(color: AppColors.borderSubtle)),
            ),
            child: SafeArea(
              top: false,
              child: SizedBox(
                height: 64,
                child: Row(
                  children: List.generate(_tabs.length, (i) {
                    final tab = _tabs[i];
                    final active = i == _tabIndex;
                    return Expanded(
                      child: InkWell(
                        onTap: () => setState(() => _tabIndex = i),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              active ? tab.activeIcon : tab.icon,
                              color: active ? AppColors.gold : AppColors.textMuted,
                              size: 24,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              tab.label,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: active ? AppColors.gold : AppColors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

