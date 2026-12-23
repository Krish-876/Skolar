import 'package:flutter/services.dart';
import 'package:rive/rive.dart' as rive;

/// Each .riv file is read and decoded once, then shared by every widget that
/// shows it: each widget only makes its own artboard from it. A file is kept
/// for the life of the app. A failed load is forgotten, so the next widget
/// tries again.
final Map<String, Future<rive.File>> _decodedFiles = {};

/// Whether Rive can run. Widget tests have no Rive native library, and trying
/// to load it there fails the test, so test/flutter_test_config.dart turns
/// this off; every Rive widget then shows its stand-in.
bool riveEnabled = true;

Future<rive.File> decodedRiveFile(String assetPath) {
  return _decodedFiles.putIfAbsent(assetPath, () async {
    try {
      final bytes = await rootBundle.load(assetPath);
      final file = await rive.File.decode(
        bytes.buffer.asUint8List(),
        riveFactory: rive.Factory.rive,
      );
      if (file == null) throw StateError('Could not decode "$assetPath".');
      return file;
    } catch (_) {
      _decodedFiles.remove(assetPath);
      rethrow;
    }
  });
}
