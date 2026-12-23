import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rive/rive.dart' as rive;

import 'package:Skolar/core/rive/rive_file_cache.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/pause_when_hidden.dart';

/// Overridden in widget tests, which have no Rive native library.
final streakFlameAssetProvider = Provider<String>(
  (_) => 'assets/animations/streak.riv',
);

/// The animated flame beside the dashboard's day streak. Shows the plain fire
/// icon while the file loads, or if it can't be loaded.
///
/// Plays only while it can be seen: it pauses when scrolled out of sight, in
/// the background, on another tab, or under a [TickerMode] that is off (the
/// progress card turns it off for whichever of its two flames is hidden).
/// Rive's render object reads [TickerMode] itself and stops its own ticker.
class StreakFlame extends StatefulWidget {
  const StreakFlame({super.key, required this.assetPath, required this.size});

  final String assetPath;
  final double size;

  @override
  State<StreakFlame> createState() => _StreakFlameState();
}

class _StreakFlameState extends State<StreakFlame> {
  rive.Artboard? _artboard;
  rive.StateMachinePainter? _painter;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final file = await decodedRiveFile(widget.assetPath);
      if (!mounted) return;
      final artboard = file.defaultArtboard();
      if (artboard == null) {
        throw StateError('"${widget.assetPath}" has no default artboard.');
      }
      setState(() {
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
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: widget.size,
      child: PauseWhenHidden(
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
      ),
    );
  }
}
