import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rive/rive.dart' as rive;

import 'package:Skolar/core/theme/app_theme.dart';

/// Overridden in widget tests, which have no Rive native library.
final streakFlameAssetProvider = Provider<String>(
  (_) => 'assets/animations/streak.riv',
);

/// The animated flame beside the dashboard's day streak. Shows the plain fire
/// icon while the file loads, or if it can't be loaded.
class StreakFlame extends StatefulWidget {
  const StreakFlame({super.key, required this.assetPath, required this.size});

  final String assetPath;
  final double size;

  @override
  State<StreakFlame> createState() => _StreakFlameState();
}

class _StreakFlameState extends State<StreakFlame> {
  rive.File? _file;
  rive.Artboard? _artboard;
  rive.StateMachinePainter? _painter;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await rootBundle.load(widget.assetPath);
      final file = await rive.File.decode(
        bytes.buffer.asUint8List(),
        riveFactory: rive.Factory.rive,
      );
      if (file == null) {
        throw StateError('Could not decode "${widget.assetPath}".');
      }
      if (!mounted) {
        file.dispose();
        return;
      }
      final artboard = file.defaultArtboard();
      if (artboard == null) {
        file.dispose();
        throw StateError('"${widget.assetPath}" has no default artboard.');
      }
      setState(() {
        _file = file;
        _artboard = artboard;
        _painter = rive.StateMachinePainter(fit: rive.Fit.contain);
      });
    } catch (e) {
      debugPrint('Streak animation failed to load: $e');
    }
  }

  @override
  void dispose() {
    _painter?.dispose();
    _artboard?.dispose();
    _file?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: widget.size,
      child: _artboard == null
          ? Icon(
              Icons.local_fire_department_rounded,
              size: widget.size / 2,
              color: AppTheme.accent,
            )
          : RepaintBoundary(
              child: rive.RiveArtboardWidget(
                artboard: _artboard!,
                painter: _painter!,
              ),
            ),
    );
  }
}
