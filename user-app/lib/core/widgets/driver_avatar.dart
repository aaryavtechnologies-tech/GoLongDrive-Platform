import 'package:flutter/material.dart';
import '../data/api_client.dart';

class DriverAvatar extends StatelessWidget {
  const DriverAvatar(this.path, {super.key, required this.size});

  final Object? path;
  final double size;

  static String? photoUrl(Object? path) {
    if (path is! String || path.trim().isEmpty) return null;
    final value = path.trim();
    final uri = Uri.tryParse(value);
    if (uri == null) return null;
    if (uri.hasAuthority && uri.scheme == 'https') return uri.toString();
    if (!value.startsWith('uploads/profile/') &&
        !value.startsWith('/uploads/profile/')) {
      return null;
    }
    return Uri.parse(ApiClient.baseUrl)
        .resolve('/${value.replaceFirst(RegExp(r"^/"), "")}')
        .toString();
  }

  @override
  Widget build(BuildContext context) {
    final url = photoUrl(path);
    final fallback = ColoredBox(
      color: const Color(0xffe9eef9),
      child:
          Icon(Icons.person, size: size * .64, color: const Color(0xff244a91)),
    );
    return Semantics(
      label: 'Driver photo',
      child: ClipOval(
          child: SizedBox.square(
        dimension: size,
        child: url == null
            ? fallback
            : Image.network(
                url,
                key: ValueKey(url),
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => fallback,
              ),
      )),
    );
  }
}
