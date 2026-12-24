import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/streak_lines/presentation/streak_line_provider.dart';
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart';
import 'package:rive/rive.dart' as rive;
import 'package:Skolar/core/widgets/app_loader.dart';

const String kFireStreakAsset = 'assets/animations/fire_streak.riv';

/// Streak screen: plays fire_streak.riv and, once the state machine settles
/// into its loop state, counts the streak up from 0 and fades in "day streak"
/// underneath. Opened after the first task of the day ([AppRoutes.streak]),
/// and from the debug animation playground.
///
/// The streak is the student's current one, from [progressStatsProvider]:
/// the same value the dashboard shows. The count waits for it to load.
class StreakAnimationPage extends ConsumerStatefulWidget {
  const StreakAnimationPage({
    super.key,
    this.assetPath = kFireStreakAsset,
    this.bundle,
    this.fallbackReveal = const Duration(seconds: 3),
  });

  final String assetPath;
  final AssetBundle? bundle;

  /// Reveal the number this long after the animation appears if the file
  /// never reports a state whose name contains "loop" (e.g. no state machine).
  final Duration fallbackReveal;

  @override
  ConsumerState<StreakAnimationPage> createState() =>
      _StreakAnimationPageState();
}

class _StreakAnimationPageState extends ConsumerState<StreakAnimationPage> {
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
  final _labelShown = ValueNotifier<bool>(false);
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
    _labelShown.dispose();
    _showContinue.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: _loading
          ? const FullPageLoader()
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
                // Layer 2: streak number, label and today's line on top of it.
                SafeArea(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ValueListenableBuilder<bool>(
                          valueListenable: _revealed,
                          builder: (_, revealed, _) => CurrentStreakCounter(
                            revealed: revealed,
                            onDone: () => _labelShown.value = true,
                          ),
                        ),
                        const SizedBox(height: 28),
                        ValueListenableBuilder<bool>(
                          valueListenable: _labelShown,
                          builder: (_, labelShown, _) => StreakLineSlot(
                            labelShown: labelShown,
                            onDone: () => _showContinue.value = true,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // Layer 3: continue button, fades in after today's line.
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
                              onTap: () => context.canPop()
                                  ? context.pop()
                                  : context.go(AppRoutes.dashboard),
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

/// [StreakCounter] for the student's current streak, from
/// [progressStatsProvider]: the same value the dashboard shows. Stays hidden
/// until the streak has loaded (or reloaded, right after a task completes), so
/// it never counts to a stand-in or out-of-date number. If it
/// can't be loaded, says so instead. [onDone] runs once the label (or that
/// message) is showing.
class CurrentStreakCounter extends ConsumerWidget {
  const CurrentStreakCounter({
    super.key,
    required this.revealed,
    required this.onDone,
  });

  final bool revealed;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(progressStatsProvider);
    if (stats.hasError && !stats.hasValue) {
      return _StreakLoadError(onShown: onDone);
    }
    return StreakCounter(
      streak: stats.valueOrNull?.currentStreak ?? 0,
      revealed: revealed && stats.hasValue && !stats.isLoading,
      onLabelShown: onDone,
    );
  }
}

/// Today's line under "day streak" (see [streakLineProvider]).
///
/// Its three lines of space are kept from the start, so nothing above it moves
/// when it appears. It starts loading at once but fades in only once
/// [labelShown]; [onDone] runs when it has faded in, or straight away if there
/// is no line to show.
class StreakLineSlot extends ConsumerStatefulWidget {
  const StreakLineSlot({
    super.key,
    required this.labelShown,
    required this.onDone,
    this.fadeDuration = const Duration(milliseconds: 500),
  });

  final bool labelShown;
  final VoidCallback onDone;
  final Duration fadeDuration;

  @override
  ConsumerState<StreakLineSlot> createState() => _StreakLineSlotState();
}

class _StreakLineSlotState extends ConsumerState<StreakLineSlot> {
  static const _fontSize = 16.0;
  static const _lineHeight = 1.35;
  static const _maxLines = 3;

  bool _done = false;

  void _finish() {
    if (_done || !mounted) return;
    _done = true;
    widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final line = ref.watch(streakLineProvider);
    final text = line.valueOrNull;
    final ready = widget.labelShown && !line.isLoading;
    if (ready && text == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _finish());
    }
    final reserved =
        MediaQuery.textScalerOf(context).scale(_fontSize) *
        _lineHeight *
        _maxLines;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: SizedBox(
        height: reserved,
        child: Align(
          alignment: Alignment.topCenter,
          child: AnimatedOpacity(
            opacity: ready && text != null ? 1 : 0,
            duration: widget.fadeDuration,
            curve: Curves.easeIn,
            onEnd: () {
              if (ready && text != null) _finish();
            },
            child: Text(
              text ?? '',
              key: const Key('streak_line'),
              textAlign: TextAlign.center,
              maxLines: _maxLines,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'GoogleSans',
                fontSize: _fontSize,
                height: _lineHeight,
                fontWeight: FontWeight.w500,
                color: Colors.white.withValues(alpha: 0.6),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shown in place of the number when the streak couldn't be loaded. Lets the
/// Continue button appear so the page isn't a dead end.
class _StreakLoadError extends StatefulWidget {
  const _StreakLoadError({required this.onShown});

  final VoidCallback onShown;

  @override
  State<_StreakLoadError> createState() => _StreakLoadErrorState();
}

class _StreakLoadErrorState extends State<_StreakLoadError> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onShown());
  }

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.all(24),
      child: Text(
        "Couldn't load your streak.",
        key: Key('streak_load_error'),
        textAlign: TextAlign.center,
        style: TextStyle(
          fontFamily: 'GoogleSans',
          fontSize: 18,
          color: Colors.white,
        ),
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
