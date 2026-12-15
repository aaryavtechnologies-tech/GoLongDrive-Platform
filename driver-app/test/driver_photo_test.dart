import 'package:flutter/services.dart' show PlatformException;
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:golongdrive/core/data/api_service.dart';
import 'package:golongdrive/features/profile/driver_photo.dart';
import 'package:golongdrive/features/profile/driver_photo_screen.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Face example({double angle = 0, double eyes = 1, double size = 400}) => Face(
      boundingBox: Rect.fromCenter(
          center: const Offset(400, 500), width: size, height: size),
      landmarks: {
        for (final key in FaceLandmarkType.values)
          key: FaceLandmark(type: key, position: const Point(400, 500))
      },
      contours: {},
      headEulerAngleX: 0,
      headEulerAngleY: angle,
      headEulerAngleZ: 0,
      leftEyeOpenProbability: eyes,
      rightEyeOpenProbability: eyes,
    );

void main() {
  test(
      'requires one clear face, visible eyes, frontal pose and sufficient size',
      () {
    expect(faceProblem([example()], 800, 1000), isNull);
    for (final faces in <List<Face>>[
      [],
      [example(), example()],
      [example(angle: 35)],
      [example(eyes: .1)],
      [example(size: 100)],
      [example(size: 780)]
    ]) {
      expect(faceProblem(faces, 800, 1000), isNotNull);
    }
  });
  test('rejects dark, overexposed and low detail photos', () {
    final image = img.Image(width: 160, height: 160);
    for (final level in [0, 255, 120]) {
      image.clear(img.ColorRgb8(level, level, level));
      expect(qualityProblem(image), isNotNull);
    }
    for (final p in image) {
      if (p.x % 8 == 0) p.setRgb(20, 20, 20);
    }
    expect(qualityProblem(image), isNull);
  });
  test(
      'a private verification selfie cannot satisfy the public photo requirement',
      () {
    expect(
        profilePath({
          'documents': {'selfiePhoto': 'uploads/documents/private.jpg'}
        }),
        isNull);
    expect(profilePath({'profileImage': '  '}), isNull);
    expect(profilePath({'profileImage': 'uploads/profile/test.jpg'}),
        'uploads/profile/test.jpg');
  });
  test('registration uploads the actual public profile field', () async {
    dotenv.loadFromString(
        envString: 'API_BASE_URL=https://example.invalid/api/v1');
    await http.runWithClient(() async {
      final res = await ApiService.uploadPortrait(Uint8List.fromList([1, 2, 3]),
          registrationToken: 'test');
      expect(res.statusCode, 200);
    },
        () => MockClient((request) async {
              expect(request.method, 'PUT');
              expect(request.url.path, '/api/v1/driver/profile');
              expect(request.headers['authorization'], 'Bearer test');
              expect(request.body, contains('name="profileImage"'));
              expect(request.body, contains('image/jpeg'));
              return http.Response('{}', 200);
            }));
  });
  for (final code in ['camera_access_denied', 'no_available_camera']) {
    testWidgets('camera failure stays recoverable for $code', (tester) async {
      await tester.pumpWidget(MaterialApp(
          home: DriverPhotoScreen(
        capture: () async => throw PlatformException(code: code),
      )));
      await tester.ensureVisible(find.text('Take photo'));
      await tester.tap(find.text('Take photo'));
      await tester.pumpAndSettle();
      expect(find.text('Open settings'),
          code == 'camera_access_denied' ? findsOneWidget : findsNothing);
      expect(find.text('Take photo'), findsOneWidget);
      expect(find.text('Upload photo'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('failed validation allows retake and blocks upload',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: DriverPhotoScreen(
            capture: () async =>
                throw const FormatException('No face detected.'))));
    await tester.ensureVisible(find.text('Take photo'));
    await tester.tap(find.text('Take photo'));
    await tester.pumpAndSettle();
    expect(find.text('No face detected.'), findsOneWidget);
    expect(find.text('Upload photo'), findsNothing);
    expect(find.text('Take photo'), findsOneWidget);
  });
}
