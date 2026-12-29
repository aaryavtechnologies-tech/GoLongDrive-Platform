import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:golongdrive/features/rides/incoming_request_screen.dart';

void main() {
  testWidgets('10-second alert closes without rejecting a live offer', (tester) async {
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const Scaffold(body: Text('Rides'))),
      GoRoute(path: '/incoming',
          builder: (_, __) => const IncomingRequestScreen()),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    router.push('/incoming', extra: {
      'booking': {
        '_id': 'ride-1',
        'bookingId': 'CAB-1',
        'rideStatus': 'Searching Driver',
        'estimatedFare': 80,
        'estimatedDistance': 2,
        'pickupAddress': 'Pickup',
        'dropAddress': 'Drop',
        'offerExpiresAt': DateTime.now().add(const Duration(minutes: 10)).toIso8601String(),
      },
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('New Ride Request'), findsOneWidget);
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    expect(find.text('Rides'), findsOneWidget);
  });
}
