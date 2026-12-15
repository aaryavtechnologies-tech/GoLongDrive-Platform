import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

String? faceProblem(List<Face> faces, int width, int height) {
  if (faces.isEmpty) return 'No face detected. Face the camera in even light.';
  if (faces.length != 1) return 'Only you should be in the photo.';
  final face = faces.single;
  final box = face.boundingBox;
  final side = math.min(width, height);
  if (side < 400 || box.width < math.max(180, side * .32)) {
    return 'Move closer so your face fills more of the photo.';
  }
  if (box.width > side * .77 ||
      box.height > side * .86 ||
      box.left < 8 ||
      box.top < 8 ||
      box.right > width - 8 ||
      box.bottom > height - 8) {
    return 'Move back a little. Show your whole face.';
  }
  if ((box.center.dx - width / 2).abs() > side * .18 ||
      (box.center.dy - height / 2).abs() > side * .25) {
    return 'Centre your face in the camera.';
  }
  if ([face.headEulerAngleX, face.headEulerAngleY, face.headEulerAngleZ]
      .any((a) => a == null || a.abs() > 20)) {
    return 'Hold your head upright and look straight at the camera.';
  }
  if ([
        FaceLandmarkType.leftEye,
        FaceLandmarkType.rightEye,
        FaceLandmarkType.noseBase,
        FaceLandmarkType.bottomMouth
      ].any((k) => face.landmarks[k] == null) ||
      (face.leftEyeOpenProbability ?? 0) < .35 ||
      (face.rightEyeOpenProbability ?? 0) < .35) {
    return 'Keep both eyes open and your whole face visible.';
  }
  return null;
}

String? qualityProblem(img.Image sample) {
  final small = img.copyResize(sample,
      width: 160, height: 160, interpolation: img.Interpolation.average);
  double light = 0, energy = 0;
  double lum(int x, int y) => small.getPixel(x, y).luminance.toDouble();
  for (int y = 1; y < 159; y++) {
    for (int x = 1; x < 159; x++) {
      final center = lum(x, y);
      light += center;
      final edge = 4 * center -
          lum(x - 1, y) -
          lum(x + 1, y) -
          lum(x, y - 1) -
          lum(x, y + 1);
      energy += edge * edge;
    }
  }
  const count = 158 * 158;
  if (light / count < 38 || light / count > 225) {
    return 'Use even lighting. Avoid shadows and direct glare.';
  }
  if (energy / count < 25) {
    return 'The photo looks blurry. Hold still and try again.';
  }
  return null;
}

(int, int) _normalize((String, String) paths) {
  final decoded = img.decodeImage(File(paths.$1).readAsBytesSync());
  if (decoded == null) {
    throw const FormatException('Could not read this photo. Please retake it.');
  }
  final upright = img.bakeOrientation(decoded);
  upright.exif = img.ExifData();
  File(paths.$2).writeAsBytesSync(img.encodeJpg(upright, quality: 94));
  return (upright.width, upright.height);
}

Uint8List _portrait((String, int, int, int, int) input) {
  final (path, x, y, w, h) = input;
  final image = img.decodeJpg(File(path).readAsBytesSync())!;
  final problem =
      qualityProblem(img.copyCrop(image, x: x, y: y, width: w, height: h));
  if (problem != null) throw FormatException(problem);
  final side = math.min(
      math.min(image.width, image.height), (math.max(w, h) * 1.55).round());
  final square = img.copyCrop(image,
      x: (x + w ~/ 2 - side ~/ 2).clamp(0, image.width - side),
      y: (y + h ~/ 2 - side ~/ 2).clamp(0, image.height - side),
      width: side,
      height: side);
  return img.encodeJpg(img.copyResize(square, width: math.min(side, 768)),
      quality: 90);
}

Future<Uint8List?> takeDriverPhoto() async {
  final shot = await ImagePicker().pickImage(
      source: ImageSource.camera,
      preferredCameraDevice: CameraDevice.front,
      maxWidth: 1440,
      maxHeight: 1440,
      imageQuality: 94,
      requestFullMetadata: false);
  if (shot == null) return null;
  final temp = await Directory.systemTemp.createTemp('driver-photo-');
  final path = '${temp.path}/portrait.jpg';
  final detector = FaceDetector(
      options: FaceDetectorOptions(
          enableLandmarks: true,
          enableClassification: true,
          performanceMode: FaceDetectorMode.accurate));
  try {
    final (width, height) = await compute(_normalize, (shot.path, path));
    final faces = await detector.processImage(InputImage.fromFilePath(path));
    final issue = faceProblem(faces, width, height);
    if (issue != null) throw FormatException(issue);
    final box = faces.single.boundingBox;
    return await compute(_portrait, (
      path,
      box.left.round(),
      box.top.round(),
      box.width.round(),
      box.height.round()
    ));
  } finally {
    await detector.close();
    await temp.delete(recursive: true);
    try {
      await File(shot.path).delete();
    } on FileSystemException {/* Picker cache may already be cleared. */}
  }
}
