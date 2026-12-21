import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:golongdrive_push/golongdrive_push.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'missing Firebase settings and mixed projects do not start messaging',
    () {
      expect(pushOptions({}, 'android', 'com.example.app'), isNull);
      final env = {
        'FIREBASE_PROJECT_ID': 'example',
        'FIREBASE_MESSAGING_SENDER_ID': '123',
        'FIREBASE_ANDROID_APP_ID': '1:123:android:abc',
        'FIREBASE_ANDROID_API_KEY': 'key',
      };
      expect(
        pushOptions(env, 'android', 'com.example.app')?.projectId,
        'example',
      );
      expect(pushOptions(env, 'ios', 'com.example.app'), isNull);
      env['FIREBASE_MESSAGING_SENDER_ID'] = '456';
      expect(pushOptions(env, 'android', 'com.example.app'), isNull);
    },
  );
  test(
    'refresh and logout use authenticated requests without account IDs in the body',
    () async {
      final methods = <String>[];
      await http.runWithClient(
        () async {
          await RidePush.deviceRequest(
            'https://example.invalid/api/v1',
            'auth',
            'new',
            'android',
            previous: 'old',
          );
          await RidePush.deviceRequest(
            'https://example.invalid/api/v1',
            'auth',
            'new',
            'android',
            remove: true,
          );
        },
        () => MockClient((request) async {
          expect(request.url.path, '/api/v1/notifications/device');
          expect(request.headers['authorization'], 'Bearer auth');
          methods.add(request.method);
          expect(
            jsonDecode(request.body),
            request.method == 'PUT'
                ? {
                    'token': 'new',
                    'previousToken': 'old',
                    'platform': 'android',
                  }
                : {'token': 'new'},
          );
          return http.Response('', 204);
        }),
      );
      expect(methods, ['PUT', 'DELETE']);
    },
  );
}
