import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:project/core/widgets/driver_avatar.dart';

void main() {
  test('resolves profile photos and excludes private documents', () {
    expect(DriverAvatar.photoUrl('/uploads/profile/driver.jpg'),
        endsWith('/uploads/profile/driver.jpg'));
    expect(DriverAvatar.photoUrl('uploads/profile/driver.jpg'),
        DriverAvatar.photoUrl('/uploads/profile/driver.jpg'));
    expect(DriverAvatar.photoUrl('uploads/documents/selfie.jpg'), isNull);
    expect(DriverAvatar.photoUrl('https://example.com/driver.jpg'),
        'https://example.com/driver.jpg');
  });
  testWidgets('missing photo uses a neutral fallback', (tester) async {
    await tester
        .pumpWidget(const MaterialApp(home: DriverAvatar(null, size: 48)));
    expect(find.byIcon(Icons.person), findsOneWidget);
  });
}
