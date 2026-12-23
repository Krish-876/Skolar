import 'dart:async';

import 'package:Skolar/core/rive/rive_file_cache.dart';

/// Runs before every test file. Widget tests have no Rive native library and
/// fail if anything tries to load it, so Rive widgets show their stand-ins.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  riveEnabled = false;
  await testMain();
}
