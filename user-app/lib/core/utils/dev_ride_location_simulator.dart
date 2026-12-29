import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import '../data/ride_tracking_service.dart';

/// Local visual check only. Enable with --dart-define=SIMULATE_RIDE_LOCATION=true.
/// Never sends locations to the server and is excluded from release behavior.
class DevRideLocationSimulator {
  Timer? _timer;

  void start(List<LatLng> roadPoints, void Function(RideLocationFix) onFix) {
    if (!kDebugMode || !const bool.fromEnvironment('SIMULATE_RIDE_LOCATION') ||
        roadPoints.length < 2) { return; }
    var index = 0;
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (index >= roadPoints.length) { stop(); return; }
      onFix(RideLocationFix(roadPoints[index++], 0, DateTime.now()));
    });
  }

  void stop() { _timer?.cancel(); _timer = null; }
}
