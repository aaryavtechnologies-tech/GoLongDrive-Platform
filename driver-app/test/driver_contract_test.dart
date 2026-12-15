import 'package:golongdrive/features/city_rides/city_rides_service.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:golongdrive/features/earnings/earnings_screen.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:golongdrive/core/data/driver_response.dart';
import 'package:golongdrive/core/models/ride.dart';

void main() {
  test('a payment poll cannot switch the selected active ride', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    dotenv.loadFromString(
        envString: 'API_BASE_URL=https://example.invalid/api/v1');
    SharedPreferences.setMockInitialValues({'driver_auth_token': 'test'});
    final service = CityRidesService.instance;
    addTearDown(service.clearActiveRide);
    expect(
        service.selectActiveRide({
          '_id': 'second',
          'bookingType': 'local',
          'rideStatus': 'Driver Accepted'
        }),
        isTrue);
    await http.runWithClient(
        () => service.refreshCurrentActiveCityRide(),
        () => MockClient((request) async {
              expect(request.url.queryParameters['bookingId'], 'second');
              return http.Response(
                  '{"data":{"ride":{"_id":"first","bookingType":"local","rideStatus":"Awaiting Payment"}}}',
                  200);
            }));
    expect(service.activeRide.value?.id, 'second');
  });

  testWidgets('failed earnings retry never shows an unverified zero balance',
      (tester) async {
    dotenv.loadFromString(
        envString: 'API_BASE_URL=https://example.invalid/api/v1');
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final retry = Completer<http.Response>();
    var calls = 0;
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: EarningsScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Unable to Load Earnings'), findsOneWidget);
      await tester.tap(find.text('Try Again'));
      await tester.pump();
      expect(find.text('₹0.00'), findsNothing);
      retry.complete(http.Response(
          '{"success":true,"data":{"wallet":{"balance":"42.25"},"today":{},"lifetime":{}}}',
          200));
      await tester.pumpAndSettle();
      expect(find.text('₹42.25'), findsOneWidget);
      expect(calls, 2);
    },
        () => MockClient((request) async {
              expect(request.url.path, '/api/v1/earnings/driver/dashboard');
              if (++calls == 1) return http.Response('{}', 503);
              return retry.future;
            }));
  });

  test('an unpaid trip remains ongoing in My Rides', () {
    expect(Ride.fromJson({'rideStatus': 'Awaiting Payment'}).status,
        RideStatus.ongoing);
  });

  test('long routes keep kilometres and minutes', () {
    final ride = Ride.fromJson({
      'bookingId': 'CAB-1',
      'rideStatus': 'Searching Driver',
      'estimatedDistance': 1205.5,
      'estimatedDuration': 900,
    });
    expect(ride.status, RideStatus.available);
    expect(ride.distanceKm, 1205.5);
    expect(ride.durationMin, 900);
  });

  test('normalizes dashboard amounts, including string values', () {
    final data = parseEarnings(
        '{"data":{"wallet":{"balance":"40.25"},"today":{"ridesCount":0},"lifetime":{},"recentTransactions":[{"amount":"12"}],"distanceGraph":[{"distanceKm":"0.2"}]}}');
    expect(data['wallet']['balance'], 40.25);
    expect(data['recentTransactions'][0]['amount'], 12);
    expect(data['distanceGraph'][0]['distanceKm'], 0.2);
  });

  test('missing or invalid earnings must not display a zero balance', () {
    for (final body in [
      '{}',
      '<html>',
      '{"data":{"wallet":{"balance":"NaN"},"today":{},"lifetime":{}}}'
    ]) {
      expect(() => parseEarnings(body), throwsFormatException);
    }
  });

  test('shows ride conflicts without exposing server failures', () {
    expect(
        driverFailure(409, '{"message":"Ride taken"}', action: 'accept ride'),
        'Ride taken');
    expect(driverFailure(500, 'internal details', action: 'load earnings'),
        isNot(contains('internal details')));
    expect(
        driverFailure(401, '', action: 'load earnings'), contains('sign in'));
    expect(driverFailure(429, '', action: 'load earnings'), contains('wait'));
  });
}
