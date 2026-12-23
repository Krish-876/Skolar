import 'package:flutter/material.dart';
import 'package:rive/rive.dart' as rive;

import 'package:Skolar/core/rive/rive_file_cache.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/pause_when_hidden.dart';

const String _loaderAsset = 'assets/animations/icon_animation_experiment.riv';
const String _loaderArtboard = 'Explore';
const String _loaderStateMachine = 'State Machine 1';
const String _replayInput = 'Hover';

/// The app's loading animation: the "Explore" icon from
/// icon_animation_experiment.riv, playing its "State Machine 1" over and over.
///
/// Used for every loading indicator in the app, from whole pages (see
/// [FullPageLoader]) down to buttons, so loading looks the same everywhere.
///
/// Pauses while it can't be seen (scrolled away, another tab, background).
/// Shows nothing if Rive can't run, for example in widget tests, which turn
/// Rive off with [riveEnabled].
class AppLoader extends StatefulWidget {
  const AppLoader({super.key, this.size = 120});

  /// Side of the square the icon is drawn in.
  final double size;

  @override
  State<AppLoader> createState() => _AppLoaderState();
}

class _AppLoaderState extends State<AppLoader> {
  rive.Artboard? _artboard;
  _ReplayingStateMachinePainter? _painter;

  @override
  void initState() {
    super.initState();
    if (riveEnabled) _load();
  }

  Future<void> _load() async {
    try {
      final file = await decodedRiveFile(_loaderAsset);
      if (!mounted) return;
      final artboard = file.artboard(_loaderArtboard);
      if (artboard == null) {
        throw StateError('"$_loaderAsset" has no "$_loaderArtboard" artboard.');
      }
      setState(() {
        _artboard = artboard;
        _painter = _ReplayingStateMachinePainter();
      });
    } catch (e) {
      debugPrint('Loading animation failed to load: $e');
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
    final Widget child;
    if (_artboard != null) {
      child = RepaintBoundary(
        child: rive.RiveArtboardWidget(
          artboard: _artboard!,
          painter: _painter!,
        ),
      );
    } else {
      // Still decoding (a moment, the first time only), or Rive couldn't
      // run. Either way the space stays empty: no stock spinner instead.
      child = const SizedBox.shrink();
    }
    return Semantics(
      label: 'Loading',
      child: SizedBox.square(
        dimension: widget.size,
        child: PauseWhenHidden(child: child),
      ),
    );
  }
}

/// Plays "State Machine 1" and starts it again each time it finishes.
///
/// In the file, the machine's "Hover" input starts on, so it goes from Idle
/// straight to its Hover animation, which plays once and then holds. Mouse
/// hover is what normally replays it (turning the input off and on), which
/// never happens on a phone. So when the machine has nothing left to play,
/// this turns the input off and on itself: Hover, then Idle, then Hover again
/// from the start, just as the machine was built to do.
base class _ReplayingStateMachinePainter extends rive.StateMachinePainter {
  _ReplayingStateMachinePainter()
    : super(
        stateMachineName: _loaderStateMachine,
        fit: rive.Fit.contain,
        // Never takes taps, and a desktop mouse can't change its state.
        hitTestBehavior: rive.RiveHitTestBehavior.none,
      );

  @override
  bool advance(double elapsedSeconds) {
    if (super.advance(elapsedSeconds)) return true;
    final machine = stateMachine;
    // Inputs are deprecated in favour of data binding, but this file drives
    // its machine with an input, so that is what it answers to.
    // ignore: deprecated_member_use
    final replay = machine?.boolean(_replayInput);
    if (replay == null) return false;
    replay.value = false;
    super.advance(0); // Hover -> Idle
    replay.value = true; // Idle -> Hover on the next frame
    return true;
  }
}

/// [AppLoader] centred in the space it is given, with an optional line of
/// text under it. Use it wherever a whole page (or its whole body, under an
/// app bar) is waiting for its content.
class FullPageLoader extends StatelessWidget {
  const FullPageLoader({super.key, this.message});

  final String? message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const AppLoader(),
          if (message != null) ...[
            const SizedBox(height: 16),
            Text(
              message!,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontFamily: 'GoogleSans',
                color: AppTheme.onBackground2,
                fontSize: 13,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
