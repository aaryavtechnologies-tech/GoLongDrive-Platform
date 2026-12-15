import 'dart:async';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:golongdrive/core/data/auth_service.dart';
import 'package:golongdrive/features/city_rides/city_rides_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    dotenv.loadFromString(
        envString: 'API_BASE_URL=https://example.invalid/api/v1');
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      AuthService.legacyRideCache: '[{"id":"unowned"}]',
    });
    await AuthService.signIn('driver-a', 'first', 'refreshToken=first-cookie');
  });

  test('logout discards ride lists, selections and legacy unowned history',
      () async {
    final first = CityRidesService.instance;
    first.replaceCompletedHistory([
      {'_id': 'done', 'bookingType': 'local', 'rideStatus': 'Trip Completed'}
    ]);
    first.selectActiveRide({
      '_id': 'busy',
      'bookingType': 'local',
      'rideStatus': 'Driver Accepted'
    });
    first.ingestSocketRequest({'_id': 'new', 'bookingType': 'local'});
    expect(first.completedRides.value.single.id, 'done');
    expect(first.incomingRequests.value.single.id, 'new');
    expect(first.activeRide.value?.id, 'busy');

    await AuthService.clearAuth();
    expect(first.completedRides.value, isEmpty);
    expect(first.activeRide.value, isNull);
    expect(first.incomingRequests.value, isEmpty);
    await AuthService.signIn('driver-b', 'second', null);
    final second = CityRidesService.instance;
    expect(second, isNot(same(first)));
    expect(await AuthService.getUserId(), 'driver-b');
    expect(await AuthService.hasRefreshToken(), isFalse);
    expect(
        (await SharedPreferences.getInstance())
            .containsKey(AuthService.legacyRideCache),
        isFalse);
    expect(second.completedRides.value, isEmpty);
    expect(second.incomingRequests.value, isEmpty);
    expect(second.activeRide.value, isNull);
    expect(first.ingestSocketRequest({'_id': 'late', 'bookingType': 'local'}),
        isFalse);
  });

  test('a delayed response cannot populate another driver’s history', () async {
    final old = CityRidesService.instance;
    final started = Completer<void>();
    final pending = Completer<http.Response>();
    await http.runWithClient(() async {
      final load = old.initialize();
      await started.future;
      await AuthService.signIn('driver-b', 'second', null);
      pending.complete(http.Response(
          '{"data":{"rides":[{"_id":"old","bookingType":"local","rideStatus":"Trip Completed"}]}}',
          200));
      await load;
      expect(old.completedRides.value, isEmpty);
      expect(CityRidesService.instance.completedRides.value, isEmpty);
      expect(await AuthService.getToken(), 'second');
    },
        () => MockClient((request) async {
              expect(request.url.path, endsWith('/rides/history'));
              started.complete();
              return pending.future;
            }));
  });
}
