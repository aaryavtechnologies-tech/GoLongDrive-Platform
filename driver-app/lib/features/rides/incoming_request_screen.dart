import '../../core/data/driver_response.dart';
import 'dart:async';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../app/theme.dart';
import '../../core/data/api_service.dart';
import '../../core/data/socket_service.dart';
import '../../core/widgets/card_decoration.dart';
import '../../core/widgets/app_button.dart';

/// The "New Ride Request" screen — shown when a ride request comes in for
/// this driver (both broadcast and fallback-assigned).
///
/// Behaviour:
///  • Countdown from the server offer deadline.
///  • [ride:request_taken] socket event → shows "Another Driver Accepted" state.
///  • Sound is played when this screen opens (caller passes sound-already-played
///    flag if the dashboard already played it, but we play it here too for safety).
class IncomingRequestScreen extends StatefulWidget {
  const IncomingRequestScreen({super.key});

  @override
  State<IncomingRequestScreen> createState() => _IncomingRequestScreenState();
}

class _IncomingRequestScreenState extends State<IncomingRequestScreen>
    with SingleTickerProviderStateMixin {
  static const _requestTotalSeconds = 10 * 60;
  int _requestSeconds = _requestTotalSeconds;
  late final AnimationController _timerController;
  final AudioPlayer _audioPlayer = AudioPlayer();
  bool _resolved = false;
  bool _loading = false;
  StreamSubscription? _rideTakenSub;
  StreamSubscription? _rideCancelledSub;
  dynamic _booking;

  bool _showMissedState = false;
  String _missedReason = '';

  @override
  void initState() {
    super.initState();
    // Animation controller will be initialized in didChangeDependencies

    // Play notification sound
    _playSound();

    // Close screen if another driver accepted this same ride
    _rideTakenSub = SocketService.onRideTaken.listen((takenBookingId) {
      if (_booking != null) {
        final myBookingId =
            (_booking['bookingId'] ?? _booking['_id'])?.toString();
        if (myBookingId == takenBookingId && mounted) {
          if (!_resolved) _showMissed('Someone already accepted this ride.');
        }
      }
    });
    _rideCancelledSub = SocketService.onRideCancelled.listen((data) {
      final cancelledId = (data['bookingId'] ?? data['_id'])?.toString();
      final myBookingId = (_booking?['bookingId'] ?? _booking?['_id'])?.toString();
      if (mounted && cancelledId != null && cancelledId == myBookingId) {
        _showMissed('This ride was cancelled.');
      }
    });
  }

  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      final args = GoRouterState.of(context).extra as Map<String, dynamic>?;
      _booking = args?['booking'];

      int initialSeconds = _requestTotalSeconds;
      final expiresAt = DateTime.tryParse(
        _booking?['offerExpiresAt']?.toString() ?? '',
      );
      if (expiresAt != null) {
        initialSeconds = expiresAt.difference(DateTime.now()).inSeconds;
      }

      if (initialSeconds <= 0) {
        initialSeconds = 1;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showMissed('Request Expired');
        });
      }

      _requestSeconds = initialSeconds;

      _timerController = AnimationController(
        vsync: this,
        duration: Duration(seconds: _requestSeconds),
      )..addStatusListener((status) {
          if (status == AnimationStatus.completed) {
            _showMissed('Request Expired');
          }
        });
      _timerController.forward();
    }
  }

  Future<void> _playSound() async {
    try {
      await _audioPlayer.play(AssetSource('sounds/ride_request.mp3'));
    } catch (e) {
      debugPrint('IncomingRequest: sound error: $e');
    }
  }

  void _showMissed(String reason) {
    if (_resolved) return;
    _resolved = true;
    _timerController.stop();
    _audioPlayer.stop();
    if (mounted) {
      setState(() {
        _showMissedState = true;
        _missedReason = reason;
      });
    }
  }

  @override
  void dispose() {
    _timerController.dispose();
    _rideTakenSub?.cancel();
    _rideCancelledSub?.cancel();
    _audioPlayer.dispose();
    super.dispose();
  }

  Future<void> _accept(dynamic booking) async {
    if (_resolved) return;
    // Mark resolved immediately to prevent timer race condition
    // (timer could fire _showMissed while the HTTP call is in flight)
    _resolved = true;
    _timerController.stop();
    _audioPlayer.stop();

    setState(() => _loading = true);

    // Use _id (MongoDB ObjectId) for the API call
    final bookingMongoId = booking['_id']?.toString() ?? '';

    try {
      final res = await ApiService.post(
          '/driver/bookings/rides/$bookingMongoId/accept');

      if (!mounted) return;
      setState(() => _loading = false);

      if (res.statusCode == 200) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Ride accepted successfully!')),
          );
          // Navigate to current ride / dashboard
          context.go('/tabs?tab=1');
        }
      } else {
        // Accept failed (e.g. another driver was faster) — show missed state
        if (mounted) {
          setState(() {
            _showMissedState = true;
            _missedReason =
                driverFailure(res.statusCode, res.body, action: 'accept ride');
          });
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      // On network error, re-allow the user to retry by resetting resolved
      _resolved = false;
      _timerController.forward();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Network error. Please try again.')),
      );
    }
  }

  Future<void> _decline(dynamic booking) async {
    if (_resolved) return;
    _resolved = true;
    _timerController.stop();
    _audioPlayer.stop();

    // Fire-and-forget reject API call
    final bookingMongoId = booking?['_id']?.toString();
    if (bookingMongoId != null) {
      ApiService.post('/driver/bookings/rides/$bookingMongoId/reject',
              body: {'reason': 'Driver declined'})
          .then((_) {}, onError: (e) => debugPrint('Reject API error: $e'));
    }

    // Pass back the declined booking ID so the dashboard can suppress re-shows
    if (mounted) context.pop(bookingMongoId ?? '');
  }

  @override
  Widget build(BuildContext context) {
    final args = GoRouterState.of(context).extra as Map<String, dynamic>?;
    _booking = args?['booking'];

    if (_booking == null) {
      return Scaffold(
        backgroundColor: AppColors.background,
        body: SafeArea(
          child: Center(
            child: Text('No ride request found',
                style: TextStyle(color: AppColors.textMuted)),
          ),
        ),
      );
    }

    if (_showMissedState) {
      return Scaffold(
        backgroundColor: AppColors.background,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 80,
                  height: 80,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppColors.error.withValues(alpha: 0.1),
                  ),
                  child: const Icon(Icons.timer_off_outlined,
                      color: AppColors.error, size: 40),
                ),
                const SizedBox(height: 24),
                Text('Missed Ride',
                    style: AppText.cardHeadline.copyWith(fontSize: 24)),
                const SizedBox(height: 12),
                Text(
                  _missedReason,
                  style:
                      TextStyle(color: AppColors.textSecondary, fontSize: 16),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 48),
                SizedBox(
                  width: double.infinity,
                  child: AppButton(
                    label: 'Back to Dashboard',
                    onPressed: () => context.pop(),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final b = _booking!;
    final customer = b['customer'] is Map ? b['customer'] : {};

    // ── FIXED BUG 8: Backend sends pickupAddress / dropAddress directly ─────
    final pickupAddress = b['pickupAddress'] ??
        b['pickupLocation']?['address'] ??
        'Unknown Pickup';
    final dropAddress =
        b['dropAddress'] ?? b['dropoffLocation']?['address'] ?? 'Unknown Drop';

    final estimatedFare = b['estimatedFare'] ?? b['finalFare'] ?? 0;
    final customerName = customer['fullName'] ?? 'Customer';

    // ── FIXED BUG 8b: Backend sends estimatedDistance in km already ─────────
    final distanceKm = (b['estimatedDistance'] ?? 0).toDouble();

    final paymentMethod = b['paymentMethod'] ?? 'Online';
    final vehicleType = b['vehicleType'] ?? 'N/A';
    final pickupDate = b['pickupDate'] != null
        ? DateTime.tryParse(b['pickupDate'].toString())
        : null;
    final pickupTime = b['pickupTime'] ?? '';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        // Call _decline which handles the pop with the booking ID
        if (!_loading && !_resolved) _decline(b);
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
            child: Column(
              children: [
                // ── Header row with countdown ──────────────────────────────
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          decoration: const BoxDecoration(
                              shape: BoxShape.circle, color: AppColors.gold),
                        ),
                        const SizedBox(width: 10),
                        Text('New Ride Request', style: AppText.cardHeadline),
                      ],
                    ),
                    AnimatedBuilder(
                      animation: _timerController,
                      builder: (context, _) {
                        final remaining =
                            (_requestSeconds * (1 - _timerController.value))
                                .ceil();
                        return Stack(
                          alignment: Alignment.center,
                          children: [
                            SizedBox(
                              width: 54,
                              height: 54,
                              child: CircularProgressIndicator(
                                value: 1 - _timerController.value,
                                strokeWidth: 3,
                                backgroundColor: AppColors.surfaceAlt2,
                                valueColor: AlwaysStoppedAnimation(
                                  remaining <= 10
                                      ? AppColors.error
                                      : AppColors.gold,
                                ),
                              ),
                            ),
                            Text(
                                '${(remaining ~/ 60).toString().padLeft(2, '0')}:${(remaining % 60).toString().padLeft(2, '0')}',
                                style: TextStyle(
                                    color: AppColors.textPrimary,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700)),
                          ],
                        );
                      },
                    ),
                  ],
                ),

                Expanded(
                  child: Center(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(height: 8),
                          // Price Breakdown Container
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 12),
                            decoration: BoxDecoration(
                              color: AppColors.surfaceAlt2,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                  color:
                                      AppColors.divider.withValues(alpha: 0.5)),
                            ),
                            child: Column(
                              children: [
                                // Show base fare row only for long rides (baseFare > 0)
                                if ((b['baseFare'] ?? 0) > 0) ...[
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text('Base Fare',
                                          style: TextStyle(
                                              color: AppColors.textSecondary,
                                              fontSize: 13)),
                                      Text('₹${b['baseFare']}',
                                          style: TextStyle(
                                              color: AppColors.textPrimary,
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600)),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                ] else ...[
                                  Container(
                                    width: double.infinity,
                                    margin: const EdgeInsets.only(bottom: 8),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 4),
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.teal.withValues(alpha: 0.10),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: const Text(
                                        '⚡ Short Ride — KM charge only',
                                        style: TextStyle(
                                            color: Colors.teal,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600)),
                                  ),
                                ],
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text('Distance Charge',
                                        style: TextStyle(
                                            color: AppColors.textSecondary,
                                            fontSize: 13)),
                                    Text('₹${b['distanceCharge'] ?? 0}',
                                        style: TextStyle(
                                            color: AppColors.textPrimary,
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600)),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Divider(height: 1, color: AppColors.divider),
                                const SizedBox(height: 8),
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    const Text('Total Estimated Fare',
                                        style: TextStyle(
                                            color: AppColors.gold,
                                            fontSize: 14,
                                            fontWeight: FontWeight.bold)),
                                    Text('₹${estimatedFare.toString()}',
                                        style: const TextStyle(
                                            color: AppColors.gold,
                                            fontSize: 16,
                                            fontWeight: FontWeight.bold)),
                                  ],
                                ),
                              ],
                            ),
                          ),

                          const SizedBox(height: 8),
                          // Vehicle type badge
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 4),
                            decoration: BoxDecoration(
                              color: AppColors.goldTint,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(vehicleType,
                                style: const TextStyle(
                                    color: AppColors.gold,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600)),
                          ),
                          const SizedBox(height: 24),

                          // ── Customer card ─────────────────────────────────
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: cardDecoration(radius: 20),
                            child: Row(
                              children: [
                                Container(
                                  width: 44,
                                  height: 44,
                                  decoration: const BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: AppColors.goldTint),
                                  child: const Icon(Icons.person,
                                      color: AppColors.gold, size: 22),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(customerName,
                                          style: TextStyle(
                                              color: AppColors.textPrimary,
                                              fontSize: 14,
                                              fontWeight: FontWeight.w700)),
                                      if (pickupDate != null ||
                                          pickupTime.isNotEmpty)
                                        Text(
                                          pickupDate != null
                                              ? '${pickupDate.day}/${pickupDate.month}/${pickupDate.year} $pickupTime'
                                              : pickupTime,
                                          style: TextStyle(
                                              color: AppColors.textSecondary,
                                              fontSize: 12),
                                        ),
                                    ],
                                  ),
                                ),
                                _tripStat(Icons.route,
                                    '${distanceKm.toStringAsFixed(1)} km'),
                                const SizedBox(width: 14),
                                _tripStat(Icons.people,
                                    '${b['numberOfPassengers'] ?? 1}'),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),

                          // ── Pickup / drop ─────────────────────────────────
                          Container(
                            padding: const EdgeInsets.all(20),
                            decoration: cardDecoration(radius: 20),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Column(
                                  children: [
                                    const Icon(Icons.circle,
                                        size: 10, color: AppColors.gold),
                                    Container(
                                        width: 1.5,
                                        height: 36,
                                        color: AppColors.divider),
                                    Icon(Icons.location_on,
                                        size: 12, color: AppColors.textMuted),
                                  ],
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text('Pickup', style: AppText.smallLabel),
                                      const SizedBox(height: 4),
                                      Text(pickupAddress,
                                          style: TextStyle(
                                              color: AppColors.textPrimary,
                                              fontSize: 14,
                                              height: 1.3)),
                                      const SizedBox(height: 20),
                                      Text('Drop', style: AppText.smallLabel),
                                      const SizedBox(height: 4),
                                      Text(dropAddress,
                                          style: TextStyle(
                                              color: AppColors.textPrimary,
                                              fontSize: 14,
                                              height: 1.3)),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Icon(Icons.account_balance_wallet_outlined,
                                  size: 14, color: AppColors.textMuted),
                              const SizedBox(width: 6),
                              Text(
                                  paymentMethod.toString().toLowerCase() ==
                                          'cash'
                                      ? 'Cash · Coming soon'
                                      : paymentMethod.toString(),
                                  style: TextStyle(
                                      color: AppColors.textMuted,
                                      fontSize: 13)),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                // ── Action buttons ─────────────────────────────────────────
                Row(
                  children: [
                    Expanded(
                      child: AppButton(
                        label: 'Decline',
                        variant: AppButtonVariant.secondary,
                        onPressed: _loading ? null : () => _decline(b),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: AppButton(
                        label: _loading ? 'Accepting...' : 'Accept',
                        onPressed: _loading ? null : () => _accept(b),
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

  Widget _tripStat(IconData icon, String value) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: AppColors.gold),
        const SizedBox(height: 3),
        Text(value,
            style: TextStyle(
                color: AppColors.textPrimary,
                fontSize: 11,
                fontWeight: FontWeight.w600)),
      ],
    );
  }
}
