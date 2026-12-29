import 'dart:convert';
import 'dart:async';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:project/screens/booking/location_search_sheet.dart';
import 'package:project/core/data/places_service.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:project/core/services/city_ride_service.dart';
import 'package:project/core/services/booking_service.dart';
import 'package:project/core/services/socket_service.dart';
import 'package:project/core/theme/app_theme.dart';
import 'package:project/screens/city_ride/city_ride_entry.dart';
import 'package:project/screens/city_ride/city_ride_screen.dart';
import 'package:project/core/utils/live_route_progress.dart';
import 'package:project/core/data/ride_tracking_service.dart';
import 'package:project/routes/app_routes.dart';

void main() {
  test('cancellation notification is emitted once when a listener marks it again', () async {
    SharedPreferences.setMockInitialValues({});
    const bookingId = 'CANCEL-LOOP-TEST';
    var events = 0;
    final subscription = UserSocketService.onRideCancelled.listen((event) {
      if (event['bookingId'] != bookingId) return;
      events++;
      BookingService.markBookingCancelled(bookingId);
    });
    await BookingService.markBookingCancelled(bookingId);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(events, 1);
    await subscription.cancel();
  });
  test('live route trims passed road segments without moving the driver', () {
    const points = [LatLng(23, 72), LatLng(23, 72.001), LatLng(23, 72.002)];
    final early = LiveRouteProgress.project(points, const LatLng(23, 72.0003));
    final later = LiveRouteProgress.project(points, const LatLng(23, 72.0015));
    expect(later.remainingMeters, lessThan(early.remainingMeters));
    expect(later.remaining.first.longitude, closeTo(72.0015, 0.00001));
    expect(later.offRouteMeters, lessThan(2));
  });

  test('old tracking fixes are ignored', () {
    expect(RideLocationFix.fromJson({
      'latitude': 23.0, 'longitude': 72.0,
      'timestamp': DateTime.now().subtract(const Duration(minutes: 3)).toIso8601String(),
    }), isNull);
  });
  test('place search sends pickup bias and reports provider errors', () async {
    Uri? requestUrl;
    await http.runWithClient(() async {
      final results = await PlacesService.autocomplete('hospital',
          bias: const LatLng(23.04, 72.55), sessionToken: List.filled(32, 'a').join());
      expect(results.single.distanceMeters, 850);
      expect(requestUrl!.queryParameters['lat'], '23.04');
      expect(requestUrl!.queryParameters['lng'], '72.55');
      expect(requestUrl!.queryParameters['sessionToken'], List.filled(32, 'a').join());
    }, () => MockClient((request) async {
      requestUrl = request.url;
      return http.Response(jsonEncode({'data': {'suggestions': [
        {'placeId': 'place-1', 'mainText': 'Hospital',
          'secondaryText': 'Ahmedabad', 'distanceMeters': 850}
      ]}}), 200);
    }));
    await http.runWithClient(() async {
      await expectLater(PlacesService.autocomplete('hospital'),
          throwsA(isA<PlacesException>()));
    }, () => MockClient((_) async => http.Response(
        jsonEncode({'message': 'Place search unavailable: PERMISSION_DENIED'}), 503)));
  });

  test('nearby driver model contains only a temporary map identity', () {
    final driver = NearbyDriver.fromJson({
      'id': 'temporary-id', 'lat': 23.041, 'lng': 72.551,
      'heading': 90, 'vehicleType': 'Auto',
    }, 23.04, 72.55);
    expect(driver.category, 'Auto');
    expect(driver.distanceKm, greaterThan(0));
    expect(driver.id, 'temporary-id');
  });

  test('older server synthetic positions are hidden by the user app', () async {
    await http.runWithClient(() async {
      final drivers = await CityRideService.getNearbyDrivers(lat: 23.04, lng: 72.55);
      expect(drivers.map((driver) => driver.id), ['real']);
    }, () => MockClient((_) async => http.Response(jsonEncode({
      'data': {'drivers': [
        {'id': 'synthetic', 'lat': 23.04, 'lng': 72.55,
          'vehicleType': 'Sedan', 'hasLiveGps': false},
        {'id': 'real', 'lat': 23.041, 'lng': 72.551,
          'vehicleType': 'Auto', 'hasLiveGps': true},
      ]}
    }), 200)));
  });

  testWidgets('later place search wins over an older delayed response', (tester) async {
    final first = Completer<http.Response>();
    final second = Completer<http.Response>();
    http.Response suggestions(String name) => http.Response(jsonEncode({
      'data': {'suggestions': [
        {'placeId': name, 'mainText': name, 'secondaryText': 'Ahmedabad'}
      ]}
    }), 200);
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(
          body: LocationSearchSheet(locationBias: LatLng(23.04, 72.55)))));
      await tester.enterText(find.byType(TextField), 'hos');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.enterText(find.byType(TextField), 'hospital');
      await tester.pump(const Duration(milliseconds: 450));
      second.complete(suggestions('Nearby Hospital'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Nearby Hospital'), findsOneWidget);
      first.complete(suggestions('Old Result'));
      await tester.pump();
      expect(find.text('Old Result'), findsNothing);
    }, () => MockClient((request) => request.url.queryParameters['input'] == 'hos'
        ? first.future : second.future));
  });
  test('fallback city fares preserve Auto and Car fare tiers', () {
    final options = CityRideService.fallbackVehicleOptions(4);

    expect(options.map((option) => option.id).toList(),
        ['Auto', 'Hatchback', 'Sedan', 'SUV']);
    expect(options.map((option) => option.fare).toList(), [65, 92, 110, 146]);
    expect(options.map((option) => option.advanceAmount).toSet(), {0});
  });

  test('fallback city fares respect minimum fares on short trips', () {
    final options = CityRideService.fallbackVehicleOptions(0.1);

    expect(options.map((option) => option.fare).toList(), [35, 60, 80, 110]);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  setUpAll(() async {
    final loader = FontLoader('Inter')
      ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf'));
    await loader.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });
  Future<void> open(WidgetTester tester,
      {bool dark = false, double width = 390, double scale = 1}) async {
    tester.view.physicalSize = Size(width, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        theme: dark ? AppTheme.dark : AppTheme.light,
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!),
        home: const CityRideScreen()));
    await tester.pumpAndSettle();
  }

  testWidgets('City ride layout fits compact screens with larger text',
      (tester) async {
    await open(tester, dark: true, width: 320, scale: 1.3);

    expect(find.text('Short Distance City Ride'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.pump();
    expect(find.text(label), findsWidgets,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join(' | '));
    final target = find.text(label).last;
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> screenshot(WidgetTester tester, String name) async {
    if (!const bool.fromEnvironment('CAPTURE_UI')) return;
    final boundary = tester
        .firstRenderObject<RenderRepaintBoundary>(find.byType(RepaintBoundary));
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final directory = Directory('build/ui-preview')
        ..createSync(recursive: true);
      File('${directory.path}/$name.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  testWidgets('Home entry opens the isolated city ride route', (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light,
        onGenerateRoute: AppRoutes.generateRoute,
        home: const Scaffold(
            body: SingleChildScrollView(
                child: Padding(
                    padding: EdgeInsets.all(24), child: CityRideEntry())))));
    await tester.tap(find.text('Book a city ride'));
    await tester.pumpAndSettle();
    expect(find.byType(CityRideScreen), findsOneWidget);
    expect(find.text('Short Distance City Ride'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  Future<void> chooseDrop(
      WidgetTester tester, String address, LatLng point) async {
    if (find.text('Pickup shop').evaluate().isEmpty) {
      await tap(tester, 'PICKUP POINT');
      Navigator.of(tester.element(find.byType(LocationSearchSheet))).pop(
          const LocationSearchResult(
              address: 'Pickup shop', latLng: LatLng(23.0225, 72.5714)));
      await tester.pumpAndSettle();
    }
    await tap(tester, 'Where are you going nearby?');
    final sheet = find.byType(LocationSearchSheet);
    expect(sheet, findsOneWidget);
    await tester.enterText(find.byType(TextField), address);
    Navigator.of(tester.element(sheet))
        .pop(LocationSearchResult(address: address, latLng: point));
    await tester.pumpAndSettle();
  }

  const mall = LatLng(23.03, 72.55);
  Map<String, dynamic>? current;
  Map<String, dynamic>? booking;
  String? cancellation;
  void rideTest(String title, WidgetTesterCallback body) {
    testWidgets(title, (tester) async {
      current = null;
      booking = null;
      cancellation = null;
      await http.runWithClient(
          () => body(tester),
          () => MockClient((request) async {
                final path = request.url.path.replaceFirst('/api/v1', '');
                final data = <String, dynamic>{};
                switch (path) {
                  case '/city-rides/current':
                    data['ride'] = current;
                  case '/city-rides/nearby-drivers':
                    data['drivers'] = [];
                  case '/maps/route':
                    break;
                  case '/city-rides/estimate':
                    data['route'] = {
                      'distanceValueKm': 4,
                      'durationValueSec': 480
                    };
                    data['vehicles'] = [
                      {
                        'id': 'Auto',
                        'name': 'Auto',
                        'category': 'Auto',
                        'fare': 65
                      },
                      {
                        'id': 'Sedan',
                        'name': 'Sedan',
                        'category': 'Car',
                        'fare': 110
                      },
                      {
                        'id': 'SUV',
                        'name': 'SUV',
                        'category': 'Car',
                        'fare': 146
                      },
                    ];
                  case '/city-rides/book':
                    booking = jsonDecode(request.body);
                    data['booking'] = {'bookingId': 'CR-1', '_id': 'ride-1'};
                  case '/customer/bookings/ride-1/cancel':
                    cancellation = jsonDecode(request.body)['reason'];
                  case '/rides/ride-1':
                    data['booking'] = current;
                  default:
                    return http.Response('{}', 404);
                }
                return http.Response(
                    jsonEncode({'success': true, 'data': data}), 200);
              }));
    });
  }

  rideTest('Book a sedan online, keep the request, then cancel with a reason',
      (tester) async {
    await open(tester);
    await chooseDrop(tester, 'City Mall', mall);
    await tap(tester, 'Cars');
    await tap(tester, 'Sedan');
    expect(find.text('Online / Razorpay'), findsOneWidget);
    expect(find.text('Cash · Coming soon'), findsOneWidget);
    await tap(tester, 'Book Sedan · ₹110 (₹0 Advance)');
    expect(booking, containsPair('vehicleType', 'Sedan'));
    expect(booking, containsPair('estimatedDuration', 8));
    expect(booking, containsPair('estimatedDistance', 4));
    expect(booking, containsPair('paymentMethod', 'Online'));
    await tap(tester, 'Cancel Ride Request');
    await tap(tester, 'Keep Ride');
    expect(cancellation, isNull);
    await tap(tester, 'Cancel Ride Request');
    await tap(tester, 'My plans have changed.');
    await tap(tester, 'Confirm Cancel');
    expect(cancellation, 'My plans have changed.');
    expect(find.text('Short Distance City Ride'), findsOneWidget);
  });

  rideTest(
      'Address editing rejects identical endpoints and preserves a custom drop',
      (tester) async {
    await open(tester);
    await chooseDrop(tester, 'Pickup', const LatLng(23.0225, 72.5714));
    expect(find.text('Choose a different pickup and destination.'),
        findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await chooseDrop(tester, 'My local cafe', mall);
    expect(find.text('Choose Auto or Car'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pumpAndSettle();
    expect(find.text('My local cafe'), findsOneWidget);
  });

  rideTest('Compact dark layout supports larger text during vehicle selection',
      (tester) async {
    await open(tester, dark: true, width: 320, scale: 1.3);
    await chooseDrop(tester, 'City Mall', mall);
    await tap(tester, 'Cars');
    await tap(tester, 'SUV');
    expect(find.text('Book SUV · ₹146 (₹0 Advance)'), findsOneWidget);
    await screenshot(tester, 'city-dark-compact');
    expect(tester.takeException(), isNull);
  });

  rideTest('Rider UI follows arrival, active trip, receipt and rating',
      (tester) async {
    current = {
      '_id': 'ride-1',
      'bookingId': 'CR-1',
      'rideStatus': 'Driver Arrived',
      'finalFare': 110,
      'driver': {'fullName': 'Test Driver'},
      'rideOtp': '4821'
    };
    await open(tester);
    expect(find.text('Driver has arrived! Share OTP to start ride.'),
        findsOneWidget);
    current!['rideStatus'] = 'Trip Started';
    await tester.pump(const Duration(minutes: 1));
    await tester.pump();
    expect(find.text('Trip in Progress'), findsOneWidget);
    current!['rideStatus'] = 'Trip Completed';
    current!['paymentStatus'] = 'Paid';
    await tester.pump(const Duration(minutes: 1));
    await tester.pump();
    expect(find.text('City Ride Completed!'), findsOneWidget);
    expect(find.textContaining('Paid ₹110'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('3 stars'));
    await tester.tap(find.byTooltip('3 stars'));
    await tester.pump();
    expect(find.byIcon(Icons.star_rounded), findsNWidgets(3));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
