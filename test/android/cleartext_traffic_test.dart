import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Release builds must not allow http. Debug and profile builds do, so
/// flutter run still reaches the local Nova and PYQ servers.
void main() {
  String manifest(String buildType) =>
      File('android/app/src/$buildType/AndroidManifest.xml').readAsStringSync();

  test('the main manifest does not allow cleartext traffic', () {
    expect(manifest('main'), isNot(contains('usesCleartextTraffic')));
  });

  for (final buildType in ['debug', 'profile']) {
    test('$buildType builds allow cleartext traffic', () {
      expect(
        manifest(buildType),
        contains('<application android:usesCleartextTraffic="true" />'),
      );
    });
  }

  test('there is no release manifest that could turn it back on', () {
    final release = File('android/app/src/release/AndroidManifest.xml');
    if (release.existsSync()) {
      expect(
        release.readAsStringSync(),
        isNot(contains('usesCleartextTraffic="true"')),
      );
    }
  });
}
