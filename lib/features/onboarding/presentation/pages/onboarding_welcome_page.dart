import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:rive/rive.dart' as rive;
import 'package:Skolar/core/rive/rive_file_cache.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/auth/presentation/widgets/preview/auth_mode.dart';
import 'package:Skolar/features/auth/presentation/widgets/preview/rocket_carryover.dart';

const String kWelcomeAnimationAsset = 'assets/animations/login_animation.riv';

// The rocket itself. The file's other artboards (a 500x500 preview frame and
// the editor's watermark ones) are never loaded.
const String _welcomeArtboard = '47MUHXJ';
const String _welcomeTimeline = '47MUHXJ';

class OnboardingWelcomePage extends StatefulWidget {
  const OnboardingWelcomePage({super.key});

  @override
  State<OnboardingWelcomePage> createState() => _OnboardingWelcomePageState();
}

class _OnboardingWelcomePageState extends State<OnboardingWelcomePage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver, RouteAware {
  rive.Artboard? _artboard;
  _WelcomeLoopPainter? _painter;

  /// The animation couldn't load: the first frame stays, and the buttons
  /// show anyway.
  bool _failed = false;

  /// The animation is on screen. Until then the first-frame PNG shows.
  bool get _ready => _painter != null;

  // Tracks whether this page is the topmost route, so an OS-level resume
  // (app switcher, home button) doesn't restart the animation underneath
  // whatever's currently pushed on top of it.
  bool _isCurrentRoute = true;

  // Plays once, on tap, before navigating — buttons fade + slide down so
  // they don't just vanish when the route swaps.
  late final AnimationController _exitCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 150),
  );
  late final Animation<double> _buttonsExitOpacity = Tween<double>(
    begin: 1,
    end: 0,
  ).animate(CurvedAnimation(parent: _exitCtrl, curve: Curves.easeIn));
  late final Animation<Offset> _buttonsExitSlide = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(0, 0.15),
  ).animate(CurvedAnimation(parent: _exitCtrl, curve: Curves.easeIn));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (riveEnabled) _load();
  }

  Future<void> _load() async {
    try {
      final file = await decodedRiveFile(kWelcomeAnimationAsset);
      if (!mounted) return;
      final artboard = file.artboard(_welcomeArtboard);
      if (artboard == null) {
        throw StateError('No "$_welcomeArtboard" artboard.');
      }
      setState(() {
        _artboard = artboard;
        _painter = _WelcomeLoopPainter();
      });
      // Opened behind another page, or with the app in the background.
      if (!_isCurrentRoute ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        _painter!.pause();
      }
    } catch (e) {
      // The first frame stays up; the buttons still appear.
      debugPrint('Welcome animation failed to load: $e');
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute<void>) {
      routeObserver.subscribe(this, route);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    routeObserver.unsubscribe(this);
    _painter?.dispose();
    _artboard?.dispose();
    _exitCtrl.dispose();
    super.dispose();
  }

  // RouteAware — fires on in-app navigation, e.g. pushing/popping the auth
  // preview page. Generalizes beyond this one screen: any future route
  // pushed on top of this page pauses the animation, and returning to it
  // (back button, or the pushed route popping itself) resumes it.
  @override
  void didPushNext() {
    _isCurrentRoute = false;
    _painter?.pause();
  }

  @override
  void didPopNext() {
    _isCurrentRoute = true;
    _painter?.play();
    // _exitCtrl stays at its forwarded (buttons-hidden) end state after the
    // tap that navigated away — nothing ever reversed it, so without this
    // the buttons would never come back on return. Animate them back in
    // rather than snapping, matching how they animated out.
    _exitCtrl.reverse();
  }

  // WidgetsBindingObserver — OS-level backgrounding (home button, app
  // switcher, incoming call), not just in-app navigation.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final painter = _painter;
    if (painter == null) return;
    switch (state) {
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        painter.pause();
      case AppLifecycleState.resumed:
        if (_isCurrentRoute) painter.play();
      case AppLifecycleState.detached:
        break;
    }
  }

  Future<void> _goToAuth(AuthMode mode) async {
    // Freeze on the first frame, the one the auth page's carried-over rocket
    // shows, then play the buttons out before the route actually swaps.
    _painter?.rewindAndPause();
    await _exitCtrl.forward();
    if (!mounted) return;
    context.push(AppRoutes.auth, extra: mode);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.background,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // The first frame, under the animation until it has loaded (the
          // file takes a moment to decode the first time).
          const RocketCarryover(),
          if (_ready)
            // Same fit as the PNG: full height, centred, sides cropped.
            ClipRect(
              child: RepaintBoundary(
                child: rive.RiveArtboardWidget(
                  key: const Key('welcome_animation'),
                  artboard: _artboard!,
                  painter: _painter!,
                ),
              ),
            ),
          SafeArea(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                AnimatedOpacity(
                  duration: const Duration(milliseconds: 300),
                  opacity: _ready || _failed || !riveEnabled ? 1 : 0,
                  child: FadeTransition(
                    opacity: _buttonsExitOpacity,
                    child: SlideTransition(
                      position: _buttonsExitSlide,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          AppTheme.lg,
                          0,
                          AppTheme.lg,
                          40,
                        ),
                        child: Column(
                          children: [
                            _ChunkyButton(
                              label: 'Get started',
                              onTap: () => _goToAuth(AuthMode.signup),
                              color: AppTheme.accentPurple,
                              shadow: AppTheme.chunkyButtonShadow,
                            ),
                            const SizedBox(height: AppTheme.smd),
                            _ChunkyButton(
                              label: 'I already have an account',
                              onTap: () => _goToAuth(AuthMode.login),
                              color: AppTheme.background,
                              border: Border.all(
                                color: AppTheme.onboardingButtonBorder,
                                width: 2,
                              ),
                              shadow: AppTheme.chunkyButtonShadowOutline,
                              textColor: AppTheme.onSecondary,
                              fontWeight: FontWeight.normal,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Loops the rocket's timeline, and can pause it or jump back to its first
/// frame. The timeline loops on its own; this only decides whether it moves.
base class _WelcomeLoopPainter extends rive.BasicArtboardPainter {
  _WelcomeLoopPainter() : super(fit: rive.Fit.fitHeight);

  rive.Animation? _timeline;

  /// Where the timeline starts (its loop region's start), for rewinding.
  double _start = 0;
  bool _playing = true;
  bool _redraw = false;

  @override
  void artboardChanged(rive.Artboard artboard) {
    super.artboardChanged(artboard);
    _timeline = artboard.animationNamed(_welcomeTimeline);
    _start = _timeline?.time ?? 0;
    notifyListeners();
  }

  void pause() => _playing = false;

  void play() {
    if (_playing) return;
    _playing = true;
    notifyListeners(); // restarts the ticker
  }

  /// Shows the first frame and holds it.
  void rewindAndPause() {
    _playing = false;
    _timeline?.time = _start;
    _redraw = true;
    notifyListeners();
  }

  @override
  bool advance(double elapsedSeconds) {
    final timeline = _timeline;
    if (timeline == null) return false;
    if (_playing) return timeline.advanceAndApply(elapsedSeconds);
    if (_redraw) {
      _redraw = false;
      timeline.advanceAndApply(0);
      return true; // draw this frame, then stop
    }
    return false;
  }
}

class _ChunkyButton extends StatefulWidget {
  final String label;
  final VoidCallback onTap;
  final List<BoxShadow> shadow;
  final Color color;
  final Color textColor;
  final BoxBorder? border;
  final FontWeight fontWeight;

  const _ChunkyButton({
    required this.label,
    required this.onTap,
    required this.shadow,
    required this.color,
    this.textColor = AppTheme.onPrimary,
    this.border,
    this.fontWeight = FontWeight.bold,
  });

  @override
  State<_ChunkyButton> createState() => _ChunkyButtonState();
}

class _ChunkyButtonState extends State<_ChunkyButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 60),
        transform: _pressed
            ? Matrix4.translationValues(0, 4, 0)
            : Matrix4.identity(),
        width: double.infinity,
        height: 56,
        decoration: BoxDecoration(
          color: widget.color,
          border: widget.border,
          borderRadius: BorderRadius.circular(AppTheme.radiusXl),
          boxShadow: _pressed ? [] : widget.shadow,
        ),
        alignment: Alignment.center,
        child: Text(
          widget.label,
          style: TextStyle(
            fontFamily: 'GoogleSans',
            color: widget.textColor,
            fontWeight: widget.fontWeight,
            fontSize: 16,
          ),
        ),
      ),
    );
  }
}
