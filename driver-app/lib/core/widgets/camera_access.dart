import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

bool cameraPermissionDenied(PlatformException error) =>
    error.code == 'camera_access_denied' ||
    error.code == 'camera_access_denied_without_prompt';

String cameraErrorMessage(PlatformException error) {
  if (cameraPermissionDenied(error)) {
    return 'Camera permission is off. Allow camera access in Settings, then tap Take photo again.';
  }
  if (error.code == 'camera_access_restricted') {
    return 'Camera access is restricted on this device.';
  }
  if (error.code == 'no_available_camera') {
    return 'No camera is available. Check that your camera app is enabled.';
  }
  return 'Could not open the camera or check your photo. Please retry.';
}

Future<void> openCameraSettings(BuildContext context) async {
  try {
    if (await Geolocator.openAppSettings()) return;
  } catch (_) {
    // Some devices cannot open the settings page directly.
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text(
          'Open Settings → Apps → GoLongDrive Driver → Permissions → Camera.'),
    ));
  }
}
