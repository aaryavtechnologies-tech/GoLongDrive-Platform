import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:golongdrive/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('driver app renders its splash screen', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(const GoLongDriveApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1500));

    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.text('GO LONG DRIVE'), findsOneWidget);

    // Let the splash decision finish, then dispose the router tree so no
    // navigation work leaks into another test.
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Login to continue'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
