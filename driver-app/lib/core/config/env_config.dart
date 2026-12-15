import 'package:flutter_dotenv/flutter_dotenv.dart';

class EnvConfig {
  static String get apiUrl =>
      (dotenv.isInitialized ? dotenv.env['API_BASE_URL'] : null) ??
      'https://api.golongdrive.online/api/v1';
  static String get socketUrl =>
      (dotenv.isInitialized ? dotenv.env['SOCKET_URL'] : null) ??
      'https://api.golongdrive.online';
}
