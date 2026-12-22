import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart';
import 'package:rive/rive.dart' as rive;

const String kFireStreakAsset = 'assets/animations/fire_streak.riv';

/// Developer-only streak screen: plays fire_streak.riv and, once the state
/// machine settles into its loop state, counts the streak up from 0 and
/// fades in "day streak" underneath. Debug builds only (see the router).
class StreakAnimationPage extends StatefulWidget {
  const StreakAnimationPage({
    super.key,
    this.streak = 7,
    this.assetPath = kFireStreakAsset,
    this.bundle,
    this.fallbackReveal = const Duration(seconds: 3),
  });

  /// The streak to count up to.
  final int streak;
  final String assetPath;
  final AssetBundle? bundle;

  /// Reveal the number this long after the animation appears if the file
  /// never reports a state whose name contains "loop" (e.g. no state machine).
  final Duration fallbackReveal;

  @override
  State<StreakAnimationPage> createState() => _StreakAnimationPageState();
}

class _StreakAnimationPageState extends State<StreakAnimationPage> {
  // Same oranges as the streak number's gradient.
  static const _continueColor = Color(0xFFFFA000);
  static const _continueEdge = Color(0xFFFF6D00);

  rive.File? _file;
  rive.Artboard? _artboard;
  rive.StateMachinePainter? _painter;
  rive.CallbackHandler? _stateHandler;
  Timer? _fallback;
  String? _error;
  bool _loading = true;
  final _revealed = ValueNotifier<bool>(false);
  final _showContinue = ValueNotifier<bool>(false);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await (widget.bundle ?? rootBundle).load(widget.assetPath);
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
      _file = file;
      _artboard = artboard;
      _painter = rive.StateMachinePainter(
        fit: rive.Fit.cover, // fill the whole page, no distortion
        withStateMachine: (machine) {
          // Internal + deprecated in rive 0.14, but it is the only signal for
          // "the machine entered its loop state"; acceptable on a dev page.
          // ignore: deprecated_member_use, invalid_use_of_internal_member
          _stateHandler = machine.onStateChanged(_onState);
        },
      );
      _fallback = Timer(widget.fallbackReveal, _reveal);
      setState(() => _loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Failed to load ${widget.assetPath}\n$e';
      });
    }
  }

  void _onState(String name) {
    if (name.toLowerCase().contains('loop')) _reveal();
  }

  void _reveal() {
    // Called from inside the Rive advance, so hop out of the paint phase.
    scheduleMicrotask(() {
      if (mounted) _revealed.value = true;
    });
  }

  @override
  void dispose() {
    _fallback?.cancel();
    _stateHandler?.dispose();
    _painter?.dispose();
    _artboard?.dispose();
    _file?.dispose();
    _revealed.dispose();
    _showContinue.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? SafeArea(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: SelectableText(
                    _error!,
                    key: const Key('streak_animation_error'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFFFF6B6B)),
                  ),
                ),
              ),
            )
          : Stack(
              fit: StackFit.expand,
              children: [
                // Layer 1: the animation, covering the full page edge to edge.
                rive.RiveArtboardWidget(
                  artboard: _artboard!,
                  painter: _painter!,
                ),
                // Layer 2: streak number + label on top of it.
                SafeArea(
                  child: Center(
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _revealed,
                      builder: (_, revealed, _) => StreakCounter(
                        streak: widget.streak,
                        revealed: revealed,
                        onLabelShown: () => _showContinue.value = true,
                      ),
                    ),
                  ),
                ),
                // Layer 3: continue button, fades in after "day streak".
                SafeArea(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                      child: ValueListenableBuilder<bool>(
                        valueListenable: _showContinue,
                        builder: (context, show, _) => IgnorePointer(
                          ignoring: !show,
                          child: AnimatedOpacity(
                            opacity: show ? 1 : 0,
                            duration: const Duration(milliseconds: 500),
                            curve: Curves.easeIn,
                            child: ChunkyButton(
                              label: 'Continue',
                              color: _continueColor,
                              textColor: const Color(0xFF2B1600),
                              shadow: const [
                                BoxShadow(
                                  color: _continueEdge,
                                  blurRadius: 0,
                                  offset: Offset(0, 4),
                                ),
                              ],
                              onTap: () => context.go(AppRoutes.dashboard),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

/// Gold streak number that counts 0 → [streak] once [revealed], followed by a
/// fading-in "day streak" label once the count has finished. Invisible (but
/// space-reserving) until revealed.
class StreakCounter extends StatefulWidget {
  const StreakCounter({
    super.key,
    required this.streak,
    required this.revealed,
    this.countDuration = const Duration(milliseconds: 900),
    this.labelDuration = const Duration(milliseconds: 500),
    this.onLabelShown,
  });

  /// Called once the "day streak" label has finished fading in.
  final VoidCallback? onLabelShown;
  final int streak;
  final bool revealed;
  final Duration countDuration;
  final Duration labelDuration;

  @override
  State<StreakCounter> createState() => _StreakCounterState();
}

class _StreakCounterState extends State<StreakCounter> {
  // Glossy gold: bright yellow on top, a hard highlight split at the middle,
  // deeper orange underneath.
  static const _gold = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      Color(0xFFFFF176),
      Color(0xFFFFD600),
      Color(0xFFFFA000),
      Color(0xFFFF6D00),
    ],
    stops: [0.0, 0.5, 0.5, 1.0],
  );

  static const _numberStyle = TextStyle(
    fontFamily: 'GoogleSans',
    fontSize: 96,
    fontWeight: FontWeight.w800, // heaviest Google Sans in the project
    height: 1.0,
    color: Colors.white, // replaced by the gradient mask
    fontFeatures: [FontFeature.tabularFigures()],
  );

  bool _countDone = false;

  @override
  void didUpdateWidget(covariant StreakCounter old) {
    super.didUpdateWidget(old);
    if (!widget.revealed) _countDone = false;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TweenAnimationBuilder<double>(
          // Holds at 0 until revealed, then runs 0 → streak once.
          tween: Tween(
            begin: 0,
            end: widget.revealed ? widget.streak.toDouble() : 0,
          ),
          duration: widget.revealed ? widget.countDuration : Duration.zero,
          curve: Curves.easeOutCubic,
          onEnd: () {
            if (widget.revealed && !_countDone) {
              setState(() => _countDone = true);
            }
          },
          builder: (_, value, _) => Opacity(
            opacity: widget.revealed ? 1 : 0,
            child: ShaderMask(
              blendMode: BlendMode.srcIn,
              shaderCallback: (bounds) => _gold.createShader(bounds),
              child: Text(
                '${value.round()}',
                key: const Key('streak_number'),
                style: _numberStyle,
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        AnimatedOpacity(
          opacity: widget.revealed && _countDone ? 1 : 0,
          duration: widget.labelDuration,
          curve: Curves.easeIn,
          onEnd: () {
            if (widget.revealed && _countDone) widget.onLabelShown?.call();
          },
          child: const Text(
            'day streak',
            key: Key('streak_label'),
            style: TextStyle(
              fontFamily: 'GoogleSans',
              fontSize: 20,
              fontWeight: FontWeight.w500,
              color: Colors.white,
              letterSpacing: 0.5,
            ),
          ),
        ),
      ],
    );
  }
}
