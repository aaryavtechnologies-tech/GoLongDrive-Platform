import 'package:golongdrive_push/golongdrive_push.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'app/theme.dart';
import 'app/router.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Driver API diagnostics can include private trip and profile data.
  if (kReleaseMode) debugPrint = (String? message, {int? wrapWidth}) {};
  try {
    await dotenv.load(fileName: ".env");
  } catch (e) {
    debugPrint("Failed to load .env file: $e");
  }
  await ThemeService.instance.init();
  runApp(const GoLongDriveApp());
  if (dotenv.isInitialized) {
    await RidePush.instance.initialize(dotenv.env, 'com.golongdrive.driver');
  }
}

class GoLongDriveApp extends StatelessWidget {
  const GoLongDriveApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.instance.themeMode,
      builder: (context, themeMode, child) {
        return MaterialApp.router(
          scaffoldMessengerKey: RidePush.instance.messenger,
          title: 'GoLongDrive',
          debugShowCheckedModeBanner: false,
          theme: buildLightTheme(),
          darkTheme: buildDarkTheme(),
          themeMode: themeMode,
          routerConfig: appRouter,
        );
      },
    );
  }
}
