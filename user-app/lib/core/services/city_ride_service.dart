import 'dart:convert';
import '../data/api_client.dart';

class CityRideServiceException implements Exception {
  final int statusCode;
  final String message;

  const CityRideServiceException(this.statusCode, this.message);

  @override
  String toString() => message;
}

class NearbyDriver {
  final String id;
  final String fullName;
  final String phoneNumber;
  final String? profileImage;
  final double rating;
  final String vehicleType;
  final String category; // 'Auto' or 'Car'
  final String vehicleBrand;
  final String vehicleModel;
  final String registrationNumber;
  final double? lat;
  final double? lng;
  final double heading;
  final double distanceKm;
  final int etaMin;
  final bool hasLiveGps;

  const NearbyDriver({
    required this.id,
    required this.fullName,
    required this.phoneNumber,
    this.profileImage,
    required this.rating,
    required this.vehicleType,
    required this.category,
    required this.vehicleBrand,
    required this.vehicleModel,
    required this.registrationNumber,
    this.lat,
    this.lng,
    this.heading = 0,
    required this.distanceKm,
    required this.etaMin,
    this.hasLiveGps = false,
  });

  factory NearbyDriver.fromJson(Map<String, dynamic> json) {
    return NearbyDriver(
      id: (json['id'] ?? json['_id'] ?? '').toString(),
      fullName: (json['fullName'] ?? 'Driver').toString(),
      phoneNumber: (json['phoneNumber'] ?? '').toString(),
      profileImage: json['profileImage']?.toString(),
      rating: (json['rating'] as num?)?.toDouble() ?? 4.8,
      vehicleType: (json['vehicleType'] ?? 'Sedan').toString(),
      category: (json['category'] ?? 'Car').toString(),
      vehicleBrand: (json['vehicleBrand'] ?? '').toString(),
      vehicleModel: (json['vehicleModel'] ?? '').toString(),
      registrationNumber: (json['registrationNumber'] ?? '').toString(),
      lat: (json['lat'] as num?)?.toDouble(),
      lng: (json['lng'] as num?)?.toDouble(),
      heading: (json['heading'] as num?)?.toDouble() ?? 0,
      distanceKm: (json['distanceKm'] as num?)?.toDouble() ?? 1.5,
      etaMin: (json['etaMin'] as num?)?.toInt() ?? 4,
      hasLiveGps: json['hasLiveGps'] == true,
    );
  }

  String get displayVehicle => [vehicleBrand, vehicleModel]
          .where((s) => s.trim().isNotEmpty)
          .join(' ')
          .trim()
          .isEmpty
      ? vehicleType
      : [vehicleBrand, vehicleModel]
          .where((s) => s.trim().isNotEmpty)
          .join(' ');
}

class CityVehicleOption {
  final String id;
  final String name;
  final String subtitle;
  final String category; // 'Auto' or 'Car'
  final int seats;
  final int baseFare;
  final int perKm;
  final int distanceCharge;
  final int fare;
  final int advanceAmount;

  const CityVehicleOption({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.category,
    required this.seats,
    required this.baseFare,
    required this.perKm,
    required this.distanceCharge,
    required this.fare,
    required this.advanceAmount,
  });

  factory CityVehicleOption.fromJson(Map<String, dynamic> json) {
    return CityVehicleOption(
      id: (json['id'] ?? 'Sedan').toString(),
      name: (json['name'] ?? 'Sedan').toString(),
      subtitle: (json['subtitle'] ?? '').toString(),
      category: (json['category'] ?? 'Car').toString(),
      seats: (json['seats'] as num?)?.toInt() ?? 4,
      baseFare: (json['baseFare'] as num?)?.toInt() ?? 40,
      perKm: (json['perKm'] as num?)?.toInt() ?? 14,
      distanceCharge: (json['distanceCharge'] as num?)?.toInt() ?? 0,
      fare: (json['fare'] as num?)?.toInt() ?? 80,
      advanceAmount: (json['advanceAmount'] as num?)?.toInt() ?? 0,
    );
  }
}

class CityRideService {
  static const _fallbackVehicleTiers = <({
    String id,
    String name,
    String subtitle,
    String category,
    int seats,
    int baseFare,
    int perKm,
    int minFare,
  })>[
    (
      id: 'Auto',
      name: 'Auto',
      subtitle: 'Quick 3-wheeler · Beat traffic',
      category: 'Auto',
      seats: 3,
      baseFare: 25,
      perKm: 10,
      minFare: 35,
    ),
    (
      id: 'Hatchback',
      name: 'Mini Car',
      subtitle: 'Affordable AC hatchback',
      category: 'Car',
      seats: 4,
      baseFare: 40,
      perKm: 13,
      minFare: 60,
    ),
    (
      id: 'Sedan',
      name: 'Sedan',
      subtitle: 'Comfortable city sedan',
      category: 'Car',
      seats: 4,
      baseFare: 50,
      perKm: 15,
      minFare: 80,
    ),
    (
      id: 'SUV',
      name: 'SUV',
      subtitle: 'Spacious 6-seater AC cab',
      category: 'Car',
      seats: 6,
      baseFare: 70,
      perKm: 19,
      minFare: 110,
    ),
  ];

  static CityRideServiceException _responseException(
    int statusCode,
    String responseBody,
    String fallback,
  ) {
    try {
      final body = jsonDecode(responseBody) as Map<String, dynamic>;
      return CityRideServiceException(
        statusCode,
        (body['message'] ?? fallback).toString(),
      );
    } on FormatException {
      return CityRideServiceException(statusCode, fallback);
    } on TypeError {
      return CityRideServiceException(statusCode, fallback);
    }
  }

  static List<CityVehicleOption> fallbackVehicleOptions(double distanceKm) {
    final safeDistanceKm =
        distanceKm.isFinite && distanceKm > 0 ? distanceKm : 0.8;
    return _fallbackVehicleTiers.map((tier) {
      final distanceCharge = (safeDistanceKm * tier.perKm).round();
      final fare = tier.baseFare + distanceCharge;
      return CityVehicleOption(
        id: tier.id,
        name: tier.name,
        subtitle: tier.subtitle,
        category: tier.category,
        seats: tier.seats,
        baseFare: tier.baseFare,
        perKm: tier.perKm,
        distanceCharge: distanceCharge,
        fare: fare < tier.minFare ? tier.minFare : fare,
        advanceAmount: 0,
      );
    }).toList();
  }

  static Future<List<NearbyDriver>> getNearbyDrivers({
    required double lat,
    required double lng,
    String? vehicleType,
    double radiusKm = 25,
  }) async {
    try {
      final params = <String, String>{
        'lat': lat.toString(),
        'lng': lng.toString(),
        'radiusKm': radiusKm.toString(),
        if (vehicleType != null && vehicleType.isNotEmpty)
          'vehicleType': vehicleType,
      };
      final query = Uri(queryParameters: params).query;
      final res = await ApiClient.get('/city-rides/nearby-drivers?$query');
      if (res.statusCode == 200) {
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        final list = body['data']?['drivers'] as List? ?? [];
        return list
            .whereType<Map<String, dynamic>>()
            .map(NearbyDriver.fromJson)
            .toList();
      }
      throw _responseException(
        res.statusCode,
        res.body,
        'Failed to load nearby drivers (${res.statusCode})',
      );
    } catch (error) {
      if (error is CityRideServiceException) rethrow;
      throw CityRideServiceException(
          0, 'Failed to load nearby drivers: $error');
    }
  }

  static Future<Map<String, dynamic>> estimateCityRide({
    required String pickupAddress,
    required String dropAddress,
    required double pickupLat,
    required double pickupLng,
    required double destinationLat,
    required double destinationLng,
  }) async {
    final res = await ApiClient.post(
      '/city-rides/estimate',
      body: {
        'pickupAddress': pickupAddress,
        'dropAddress': dropAddress,
        'pickupLat': pickupLat,
        'pickupLng': pickupLng,
        'destinationLat': destinationLat,
        'destinationLng': destinationLng,
      },
    );

    if (res.statusCode >= 200 && res.statusCode < 300) {
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      return body['data'] as Map<String, dynamic>? ?? {};
    }
    throw _responseException(
      res.statusCode,
      res.body,
      'Failed to estimate city ride (${res.statusCode})',
    );
  }

  static Future<Map<String, dynamic>> bookCityRide({
    required String pickupAddress,
    required String dropAddress,
    required double pickupLat,
    required double pickupLng,
    required double destinationLat,
    required double destinationLng,
    required String vehicleType,
    String? selectedDriverId,
    required String paymentMethod,
    required double estimatedDistance,
    required int estimatedDuration,
    required int estimatedFare,
  }) async {
    final res = await ApiClient.post(
      '/city-rides/book',
      body: {
        'pickupAddress': pickupAddress,
        'dropAddress': dropAddress,
        'pickupLat': pickupLat,
        'pickupLng': pickupLng,
        'destinationLat': destinationLat,
        'destinationLng': destinationLng,
        'vehicleType': vehicleType,
        if (selectedDriverId != null && selectedDriverId.isNotEmpty)
          'selectedDriverId': selectedDriverId,
        'paymentMethod': paymentMethod,
        'estimatedDistance': estimatedDistance,
        'estimatedDuration': estimatedDuration,
        'estimatedFare': estimatedFare,
      },
    );

    if (res.statusCode >= 200 && res.statusCode < 300) {
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      return body['data']?['booking'] as Map<String, dynamic>? ?? body;
    }
    final err = jsonDecode(res.body);
    throw Exception(err['message'] ?? 'Failed to book city ride');
  }

  static Future<Map<String, dynamic>?> getCurrentCityRide() async {
    try {
      final res = await ApiClient.get('/city-rides/current');
      if (res.statusCode == 200) {
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        final ride = body['data']?['ride'];
        if (ride is Map<String, dynamic>) return ride;
      }
    } catch (_) {}
    return null;
  }

  static Future<Map<String, dynamic>> selectDriver({
    required String bookingId,
    String? driverId,
  }) async {
    final res = await ApiClient.post(
      '/city-rides/$bookingId/select-driver',
      body: {
        if (driverId != null && driverId.isNotEmpty) 'driverId': driverId,
      },
    );
    if (res.statusCode >= 200 && res.statusCode < 300) {
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      return body['data'] as Map<String, dynamic>? ?? body;
    }
    throw Exception('Failed to re-request driver');
  }

  static Future<void> selectCashPayment(String bookingId) async {
    final res = await ApiClient.post('/city-rides/$bookingId/pay-cash');
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Failed to select cash payment');
    }
  }
}
