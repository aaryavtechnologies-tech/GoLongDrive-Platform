import 'dart:convert';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'api_client.dart';

class RideLocationFix {
  final LatLng point;
  final double heading;
  final DateTime timestamp;

  const RideLocationFix(this.point, this.heading, this.timestamp);

  static RideLocationFix? fromJson(Map<String, dynamic> json) {
    final lat = (json['latitude'] as num?)?.toDouble();
    final lng = (json['longitude'] as num?)?.toDouble();
    final accuracy = (json['accuracy'] as num?)?.toDouble();
    final rawTime = json['timestamp'];
    final time = rawTime is num
        ? DateTime.fromMillisecondsSinceEpoch(rawTime.toInt())
        : DateTime.tryParse(rawTime?.toString() ?? '');
    if (lat == null || lng == null || time == null ||
        lat.abs() > 90 || lng.abs() > 180 || (lat == 0 && lng == 0) ||
        (accuracy != null && (accuracy < 0 || accuracy > 100)) ||
        DateTime.now().difference(time).inSeconds > 120 ||
        time.difference(DateTime.now()).inSeconds > 5) { return null; }
    return RideLocationFix(LatLng(lat, lng),
        (json['heading'] as num?)?.toDouble() ?? 0, time);
  }
}

class RideTrackingService {
  static Future<RideLocationFix?> latest(String bookingId) async {
    final response = await ApiClient.get('/customer/bookings/$bookingId/tracking');
    if (response.statusCode != 200) return null;
    final data = jsonDecode(response.body)['data'] as Map<String, dynamic>?;
    final raw = data?['location'];
    return raw is Map ? RideLocationFix.fromJson(Map<String, dynamic>.from(raw)) : null;
  }
}
