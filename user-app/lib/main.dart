import 'package:golongdrive_push/golongdrive_push.dart';
// lib/main.dart
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await dotenv.load(fileName: ".env");
  } catch (e) {
    debugPrint("Failed to load .env file: $e");
  }
  runApp(const GoLongDriveApp());
  if (dotenv.isInitialized) {
    await RidePush.instance.initialize(dotenv.env, 'com.golongdrive.userapp');
  }
}