import 'package:flutter/widgets.dart';

/// Pauses the animations under it while they can't be seen: when its scroll
/// view has scrolled it fully out of sight, or while the app is in the
/// background. It does this by turning [TickerMode] off, so it stops anything
/// driven by a ticker that respects it: an [AnimationController] from a
/// `TickerProviderStateMixin`, Lottie, and the Rive flame (its render object
/// reads [TickerMode] itself). An inactive tab or a route covering this one
/// already turns [TickerMode] off from above, and that still applies here.
///
/// A ticker's owner must sit below this widget to be paused by it.
class PauseWhenHidden extends StatefulWidget {
  const PauseWhenHidden({super.key, required this.child});

  final Widget child;

  @override
  State<PauseWhenHidden> createState() => _PauseWhenHiddenState();
}

class _PauseWhenHiddenState extends State<PauseWhenHidden>
    with WidgetsBindingObserver {
  ScrollableState? _scrollable;
  bool _onScreen = true;
  bool _appVisible = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _appVisible = _isVisible(WidgetsBinding.instance.lifecycleState);
    WidgetsBinding.instance.addPostFrameCallback(_afterFrame);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scrollable = Scrollable.maybeOf(context);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = _isVisible(state);
    if (visible != _appVisible) setState(() => _appVisible = visible);
  }

  // Inactive still counts as visible: on Android a split-screen app that has
  // lost focus is inactive but on screen.
  static bool _isVisible(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;

  // Looks again at the end of every frame that is drawn anyway, so it notices
  // any move: a scroll, or the content above growing and pushing it out of
  // sight. A post-frame callback never asks for a frame, so an idle screen
  // costs nothing.
  void _afterFrame(Duration _) {
    if (!mounted) return;
    _check();
    WidgetsBinding.instance.addPostFrameCallback(_afterFrame);
  }

  void _check() {
    final box = context.findRenderObject() as RenderBox?;
    final viewport = _scrollable?.context.findRenderObject() as RenderBox?;
    if (box == null ||
        !box.attached ||
        !box.hasSize ||
        viewport == null ||
        !viewport.hasSize) {
      return;
    }
    final rect = box.localToGlobal(Offset.zero, ancestor: viewport) & box.size;
    final onScreen = rect.overlaps(Offset.zero & viewport.size);
    if (onScreen != _onScreen) setState(() => _onScreen = onScreen);
  }

  @override
  Widget build(BuildContext context) {
    return TickerMode(enabled: _onScreen && _appVisible, child: widget.child);
  }
}
