import 'dart:math' as math;
import 'package:google_maps_flutter/google_maps_flutter.dart';

class LiveRouteProgress {
  final List<LatLng> remaining;
  final double remainingMeters;
  final double offRouteMeters;

  const LiveRouteProgress(this.remaining, this.remainingMeters, this.offRouteMeters);

  static double distance(LatLng a, LatLng b) {
    const radius = 6371000.0;
    final lat1 = a.latitude * math.pi / 180;
    final lat2 = b.latitude * math.pi / 180;
    final dLat = lat2 - lat1;
    final dLng = (b.longitude - a.longitude) * math.pi / 180;
    final h = math.pow(math.sin(dLat / 2), 2) +
        math.cos(lat1) * math.cos(lat2) * math.pow(math.sin(dLng / 2), 2);
    return 2 * radius * math.atan2(math.sqrt(h), math.sqrt(1 - h));
  }

  static LiveRouteProgress project(List<LatLng> route, LatLng driver) {
    if (route.length < 2) return const LiveRouteProgress([], 0, double.infinity);
    var nearest = double.infinity;
    var segment = 0;
    var fraction = 0.0;
    for (var i = 0; i < route.length - 1; i++) {
      final a = route[i];
      final b = route[i + 1];
      final scale = math.cos(driver.latitude * math.pi / 180);
      final dx = (b.longitude - a.longitude) * scale;
      final dy = b.latitude - a.latitude;
      final lengthSquared = dx * dx + dy * dy;
      final t = lengthSquared == 0 ? 0.0 :
          (((driver.longitude - a.longitude) * scale * dx +
              (driver.latitude - a.latitude) * dy) / lengthSquared)
              .clamp(0.0, 1.0);
      final point = LatLng(a.latitude + (b.latitude - a.latitude) * t,
          a.longitude + (b.longitude - a.longitude) * t);
      final gap = distance(driver, point);
      if (gap < nearest) { nearest = gap; segment = i; fraction = t; }
    }
    final a = route[segment];
    final b = route[segment + 1];
    final snapped = LatLng(a.latitude + (b.latitude - a.latitude) * fraction,
        a.longitude + (b.longitude - a.longitude) * fraction);
    final remaining = [snapped, ...route.skip(segment + 1)];
    var meters = 0.0;
    for (var i = 0; i < remaining.length - 1; i++) {
      meters += distance(remaining[i], remaining[i + 1]);
    }
    return LiveRouteProgress(remaining, meters, nearest);
  }
}
