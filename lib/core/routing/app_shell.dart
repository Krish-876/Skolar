import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/theme/app_theme.dart';

/// Global provider to control whether the navigation bar is visible.
/// Can be toggled to false during active immersive sessions (e.g. running focus timer).
final dockVisibilityProvider = StateProvider<bool>((ref) => true);

/// Whether a full-screen overlay inside a tab (e.g. the expanded progress
/// card on Home) currently hides the bottom navigation bar. Kept separate
/// from [dockVisibilityProvider] so routes like the focus timer restoring
/// that provider on pop never bring the bar back over an open overlay.
final overlayHidesDockProvider = StateProvider<bool>((ref) => false);

const double _dockHeight = 64;
const double _dockBottomGap = 12;

/// Height the floating navigation dock covers at the bottom of the screen, not
/// counting the system's own bottom inset.
const double kDockInset = _dockHeight + _dockBottomGap;

/// A bottom-nav tab of [AppShell].
///
/// Like any [StatefulShellBranch], go_router builds its Navigator the first
/// time the tab is visited ([SwipeTabs] builds it a moment earlier when a
/// swipe is about to show it). The branch also tells the shell whether a
/// sub-page is open on top of the tab's own page, which turns swiping off.
class TabBranch extends StatefulShellBranch {
  factory TabBranch({
    required List<RouteBase> routes,
    GlobalKey<NavigatorState>? navigatorKey,
  }) => TabBranch._(routes, navigatorKey, _BranchStackObserver());

  TabBranch._(
    List<RouteBase> routes,
    GlobalKey<NavigatorState>? navigatorKey,
    this._stack,
  ) : super(routes: routes, navigatorKey: navigatorKey, observers: [_stack]);

  final _BranchStackObserver _stack;

  /// Whether a page is open on top of the tab's own page.
  ValueListenable<bool> get hasSubPage => _stack.hasSubPage;
}

class _BranchStackObserver extends NavigatorObserver {
  final ValueNotifier<bool> hasSubPage = ValueNotifier(false);

  // Navigators report pushes while they build, so read the stack afterwards.
  void _changed() {
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        hasSubPage.value = navigator?.canPop() ?? false;
      })
      ..ensureVisualUpdate();
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _changed();

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _changed();

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _changed();

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _changed();
}

/// [StatefulShellRoute.navigatorContainerBuilder] that lays the tabs side by
/// side, so they can be swiped between.
Widget swipeTabsContainer(
  BuildContext context,
  StatefulNavigationShell navigationShell,
  List<Widget> children,
) => SwipeTabs(navigationShell: navigationShell, children: children);

/// The tabs of [AppShell] in a [PageView]: the page follows the finger and
/// snaps to a tab, and the settled tab becomes the shell's branch.
///
/// The shell's branch stays the one source of truth: a nav tap, deep link or
/// `context.go` moves the pages straight to its tab, and a swipe ends by
/// switching the branch.
class SwipeTabs extends ConsumerStatefulWidget {
  const SwipeTabs({
    super.key,
    required this.navigationShell,
    required this.children,
  });

  final StatefulNavigationShell navigationShell;
  final List<Widget> children;

  @override
  ConsumerState<SwipeTabs> createState() => _SwipeTabsState();
}

class _SwipeTabsState extends ConsumerState<SwipeTabs> {
  late final PageController _controller = PageController(
    initialPage: widget.navigationShell.currentIndex,
  );

  /// The user is dragging the pages, or they are still settling.
  bool _scrolling = false;

  /// The user's finger is moving the pages.
  bool _dragging = false;

  /// The pages are being moved to the branch's tab, not by the user.
  bool _jumping = false;

  /// The branch a swipe asked for, until go_router reports it.
  int? _requested;

  /// The branch changed from elsewhere while the user was swiping.
  bool _externalChange = false;

  /// Tabs that have been the shell's branch, so go_router built their
  /// Navigator.
  late final Set<int> _visited = {_index};

  /// Navigators built here for tabs a swipe is showing before their first
  /// visit. go_router only builds a branch once it is visited (its preload
  /// works only when the shell is first created), which would leave a blank
  /// page under the finger.
  final Map<int, Widget> _early = {};

  int get _index => widget.navigationShell.currentIndex;

  @override
  void didUpdateWidget(covariant SwipeTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    final index = _index;
    // go_router has now built this tab's Navigator, under the branch's key.
    // If one was built here, its state moves over to go_router's.
    _visited.add(index);
    _early.remove(index);
    final requested = _requested;
    if (index == requested) _requested = null;
    if (index == oldWidget.navigationShell.currentIndex) return;
    // A swipe's own switch arriving, or a step towards it: not a change from
    // elsewhere, even if the user has started another swipe since.
    if (requested != null) return;
    if (_dragging) {
      // The pages are under the user's finger: they follow once it lets go.
      _externalChange = true;
    } else {
      // Moving the pages sends scroll notifications, so not while building.
      SchedulerBinding.instance.addPostFrameCallback((_) => _jumpToBranch());
    }
  }

  /// Moves the pages straight to the branch's tab, past any in between, and
  /// stops them settling on another.
  void _jumpToBranch() {
    if (!mounted || !_controller.hasClients || _dragging) return;
    _externalChange = false;
    if (_controller.page != _index.toDouble()) {
      _jumping = true;
      _controller.jumpToPage(_index);
      _jumping = false;
    }
    _swipeBackdrop?.jumpTo(_index.toDouble());
    // The jump's own scroll notifications were ignored, its end among them.
    if (_scrolling) setState(() => _scrolling = false);
    _shownTab?.value = _index;
  }

  /// The tab the nav bar shows as selected, if [AppShell] is above.
  ValueNotifier<int>? get _shownTab =>
      context.getInheritedWidgetOfExactType<_ShownTab>()?.notifier;

  /// The shared backdrop state for cross-tab transitions, if [AppShell] is above.
  _SwipeBackdropController? get _swipeBackdrop =>
      context.getInheritedWidgetOfExactType<_SwipeBackdropScope>()?.controller;

  void _syncBackdrop() {
    if (_jumping || !_controller.hasClients) return;
    final page = _controller.page;
    if (page != null) _swipeBackdrop?.setSwipePage(page);
  }

  @override
  void initState() {
    super.initState();
    _controller.addListener(_syncBackdrop);
  }

  bool _onScroll(ScrollNotification notification) {
    // Only the pages themselves; tabs' own scroll views are deeper.
    if (notification.depth != 0 || _jumping) return false;
    if (notification is ScrollStartNotification) {
      _dragging = notification.dragDetails != null;
      if (!_scrolling) setState(() => _scrolling = true);
    } else if (notification is ScrollUpdateNotification) {
      _dragging = notification.dragDetails != null;
      final page = _controller.page;
      if (page != null) {
        // Build a tab as soon as the swipe starts to show it.
        _buildEarly(page.floor());
        _buildEarly(page.ceil());
        // The nav bar shows the tab most of the screen belongs to.
        _shownTab?.value = page.round();
      }
      if (_externalChange && !_dragging) {
        // The finger let go: go to the branch now, not after settling.
        SchedulerBinding.instance.addPostFrameCallback((_) => _jumpToBranch());
      }
    } else if (notification is ScrollEndNotification) {
      _dragging = false;
      if (_externalChange) {
        SchedulerBinding.instance.addPostFrameCallback((_) => _jumpToBranch());
        return false;
      }
      final page = _controller.page;
      // A finger caught the pages before they settled: the scroll ends, but
      // the swipe goes on. Its drag, or the settling after it, ends on a page.
      if (page == null || (page - page.round()).abs() > _settled) return false;
      setState(() => _scrolling = false);
      final settled = page.round();
      if (settled != (_requested ?? _index)) {
        _requested = settled;
        widget.navigationShell.goBranch(settled);
      }
    }
    return false;
  }

  /// Builds tab [index]'s Navigator, as go_router's own preload would, if
  /// neither go_router nor this has built it yet.
  void _buildEarly(int index) {
    final shell = widget.navigationShell;
    final branches = shell.route.branches;
    if (index < 0 ||
        index >= branches.length ||
        _visited.contains(index) ||
        _early.containsKey(index)) {
      return;
    }
    final branch = branches[index];
    final defaultRoute = branch.defaultRoute;
    final configuration = GoRouter.of(context).configuration;
    final location =
        branch.initialLocation ??
        (defaultRoute == null
            ? null
            : configuration.locationForRoute(defaultRoute));
    if (location == null) return;
    final matchList = configuration.findMatch(Uri.parse(location));
    final match = _shellMatch(matchList.matches, shell.route);
    if (match == null) return;
    setState(() {
      _early[index] = _KeptAlive(
        child: shell.shellRouteContext.navigatorBuilder(
          branch.navigatorKey,
          match,
          matchList,
          branch.observers,
          branch.restorationScopeId,
        ),
      );
    });
  }

  @override
  void dispose() {
    _controller.removeListener(_syncBackdrop);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dockVisible =
        ref.watch(dockVisibilityProvider) &&
        !ref.watch(overlayHidesDockProvider);
    final branch = widget.navigationShell.route.branches[_index];
    final hasSubPage = branch is TabBranch ? branch.hasSubPage : _noSubPage;

    return ValueListenableBuilder<bool>(
      valueListenable: hasSubPage,
      builder: (context, subPageOpen, _) {
        final canSwipe = dockVisible && !subPageOpen;
        return NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: PageView(
            controller: _controller,
            // Clamped: no swiping past the first or last tab on any platform.
            physics: canSwipe
                ? const PageScrollPhysics(parent: ClampingScrollPhysics())
                : const NeverScrollableScrollPhysics(),
            scrollBehavior: ScrollConfiguration.of(
              context,
            ).copyWith(overscroll: false, scrollbars: false),
            children: [
              for (var i = 0; i < widget.children.length; i++)
                TickerMode(
                  // Off-screen tabs stay alive but paused, as before.
                  enabled:
                      i == _index || (_scrolling && (i - _index).abs() == 1),
                  child: _early[i] ?? widget.children[i],
                ),
            ],
          ),
        );
      },
    );
  }
}

/// How far from a whole page the pages may stop and count as settled.
const double _settled = 1e-3;

/// Gives [SwipeTabs] the tab the nav bar of [AppShell] shows as selected, so a
/// swipe can move the highlight before the branch changes.
class _ShownTab extends InheritedWidget {
  const _ShownTab({required this.notifier, required super.child});

  final ValueNotifier<int> notifier;

  @override
  bool updateShouldNotify(_ShownTab oldWidget) =>
      notifier != oldWidget.notifier;
}

/// Coordinates the persistent top gradient backdrop shown behind the Feed (3)
/// and Profile (4) tabs in [AppShell].
///
/// Swiping between tab 3 and tab 4 drives [page] directly so the gradient
/// smoothly sweeps down from the top (or recedes back up) across both pages.
/// Direct tab jumps animate smoothly instead of snapping.
class _SwipeBackdropController {
  _SwipeBackdropController(double initialPage)
    : page = ValueNotifier(initialPage),
      isJump = ValueNotifier(false);

  final ValueNotifier<double> page;
  final ValueNotifier<bool> isJump;
  final ValueNotifier<double> profileScrollOffset = ValueNotifier(0.0);

  void setSwipePage(double value) {
    isJump.value = false;
    if (page.value != value) page.value = value;
  }

  void jumpTo(double value) {
    isJump.value = true;
    page.value = value;
  }

  void dispose() {
    page.dispose();
    isJump.dispose();
    profileScrollOffset.dispose();
  }
}

class _SwipeBackdropScope extends InheritedWidget {
  const _SwipeBackdropScope({required this.controller, required super.child});

  final _SwipeBackdropController controller;

  @override
  bool updateShouldNotify(_SwipeBackdropScope oldWidget) =>
      controller != oldWidget.controller;
}

/// Renders the Profile purple top gradient behind [SwipeTabs]'s [PageView] so
/// it persists seamlessly while swiping between Community Feed and Profile.
class _ProfileBackdropGradient extends StatefulWidget {
  const _ProfileBackdropGradient({
    required this.controller,
    required this.topInset,
  });

  final _SwipeBackdropController controller;
  final double topInset;

  @override
  State<_ProfileBackdropGradient> createState() =>
      _ProfileBackdropGradientState();
}

class _ProfileBackdropGradientState extends State<_ProfileBackdropGradient>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;

  double _targetForPage(double page) => (page - 3.0).clamp(0.0, 1.0);

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      value: _targetForPage(widget.controller.page.value),
    );
    widget.controller.page.addListener(_onPageChanged);
  }

  @override
  void didUpdateWidget(covariant _ProfileBackdropGradient oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.page.removeListener(_onPageChanged);
      widget.controller.page.addListener(_onPageChanged);
      _anim.value = _targetForPage(widget.controller.page.value);
    }
  }

  void _onPageChanged() {
    final target = _targetForPage(widget.controller.page.value);
    if (widget.controller.isJump.value) {
      if (_anim.value == target && !_anim.isAnimating) return;
      _anim.animateTo(
        target,
        duration: target > _anim.value
            ? const Duration(milliseconds: 650)
            : const Duration(milliseconds: 280),
        curve: target > _anim.value ? Curves.easeOutCubic : Curves.easeOut,
      );
    } else {
      if (_anim.isAnimating) _anim.stop();
      _anim.value = target;
    }
  }

  @override
  void dispose() {
    widget.controller.page.removeListener(_onPageChanged);
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final heroHeight = widget.topInset + 390;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: heroHeight,
      child: IgnorePointer(
        child: RepaintBoundary(
          child: ListenableBuilder(
            listenable: Listenable.merge([
              _anim,
              widget.controller.profileScrollOffset,
            ]),
            builder: (_, _) {
              final t = _anim.value;
              if (t <= 0.001) return const SizedBox.shrink();
              final scrollOffset = widget.controller.profileScrollOffset.value;
              if (scrollOffset >= heroHeight) return const SizedBox.shrink();
              return Transform.translate(
                offset: Offset(0, -scrollOffset),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color.lerp(
                          AppTheme.pureBlack,
                          const Color(0xFF4A148C),
                          t,
                        )!,
                        Color.lerp(
                          AppTheme.pureBlack,
                          const Color(0xFF360F6B),
                          t,
                        )!,
                        Color.lerp(
                          AppTheme.pureBlack,
                          const Color(0xFF230B47),
                          t,
                        )!,
                        Color.lerp(
                          AppTheme.pureBlack,
                          const Color(0xFF100422),
                          t,
                        )!,
                        AppTheme.pureBlack,
                      ],
                      stops: [0.0, 0.28 * t, 0.56 * t, 0.80 * t, t],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// The match for [route] among [matches], at any depth.
ShellRouteMatch? _shellMatch(List<RouteMatchBase> matches, RouteBase route) {
  for (final m in matches) {
    if (m is! ShellRouteMatch) continue;
    if (m.route == route) return m;
    final inner = _shellMatch(m.matches, route);
    if (inner != null) return inner;
  }
  return null;
}

/// Keeps a tab built early alive while the pages move away from it, as
/// go_router's own branch pages are.
class _KeptAlive extends StatefulWidget {
  const _KeptAlive({required this.child});

  final Widget child;

  @override
  State<_KeptAlive> createState() => _KeptAliveState();
}

class _KeptAliveState extends State<_KeptAlive>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// For a branch that is not a [TabBranch]: never has a sub-page.
final ValueListenable<bool> _noSubPage = ValueNotifier(false);

class AppShell extends ConsumerStatefulWidget {
  final StatefulNavigationShell navigationShell;

  const AppShell({super.key, required this.navigationShell});

  /// Notifier carrying Profile's vertical scroll offset (clamped >= 0) so the
  /// shared backdrop gradient moves up with the hero while keeping overscroll
  /// tinted purple during pull-to-refresh.
  static ValueNotifier<double>? profileScrollOffsetOf(BuildContext context) =>
      context
          .getInheritedWidgetOfExactType<_SwipeBackdropScope>()
          ?.controller
          .profileScrollOffset;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  bool _isNavBarVisible = true;

  /// The tab shown as selected: the branch, or the tab a swipe is passing
  /// through.
  late final ValueNotifier<int> _shownTab = ValueNotifier(
    widget.navigationShell.currentIndex,
  );

  /// Drives the persistent top purple gradient shared across Feed <-> Profile.
  late final _SwipeBackdropController _swipeBackdrop = _SwipeBackdropController(
    widget.navigationShell.currentIndex.toDouble(),
  );

  @override
  void dispose() {
    _shownTab.dispose();
    _swipeBackdrop.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    final index = widget.navigationShell.currentIndex;
    if (oldWidget.navigationShell.currentIndex != index) {
      _shownTab.value = index;
      // Always show bottom nav when switching tabs
      _isNavBarVisible = true;
      FocusManager.instance.primaryFocus?.unfocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final showDock =
        ref.watch(dockVisibilityProvider) &&
        !ref.watch(overlayHidesDockProvider);
    final isKeyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final showBar = _isNavBarVisible && showDock && !isKeyboardOpen;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          _ProfileBackdropGradient(
            controller: _swipeBackdrop,
            topInset: MediaQuery.paddingOf(context).top,
          ),
          NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              // Do not scroll-hide in chat tab where input dock is docked
              if (widget.navigationShell.currentIndex == 2) {
                return false;
              }
              // Swiping tabs, or any sideways scroll, leaves the bar alone.
              if (notification.metrics.axis != Axis.vertical) {
                return false;
              }
              if (notification is ScrollUpdateNotification) {
                final delta = notification.scrollDelta ?? 0;
                // Instantly hide on scrolling down (delta > 2px)
                if (delta > 2.0) {
                  if (_isNavBarVisible) {
                    setState(() => _isNavBarVisible = false);
                  }
                } else if (delta < -2.0) {
                  // Instantly show on scrolling up (delta < -2px)
                  if (!_isNavBarVisible) {
                    setState(() => _isNavBarVisible = true);
                  }
                }
                // Always show when near the top of the scrollable
                if (notification.metrics.pixels <= 16 && !_isNavBarVisible) {
                  setState(() => _isNavBarVisible = true);
                }
              } else if (notification is UserScrollNotification) {
                if (notification.direction == ScrollDirection.reverse) {
                  if (_isNavBarVisible) {
                    setState(() => _isNavBarVisible = false);
                  }
                } else if (notification.direction == ScrollDirection.forward) {
                  if (!_isNavBarVisible) {
                    setState(() => _isNavBarVisible = true);
                  }
                }
              }
              return false;
            },
            child: _ShownTab(
              notifier: _shownTab,
              child: _SwipeBackdropScope(
                controller: _swipeBackdrop,
                child: widget.navigationShell,
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: kDockInset + MediaQuery.paddingOf(context).bottom + 36,
            child: IgnorePointer(
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 200),
                opacity: showBar ? 1.0 : 0.0,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.0),
                        Colors.black.withValues(alpha: 0.72),
                        Colors.black.withValues(alpha: 0.94),
                      ],
                      stops: const [0.0, 0.45, 1.0],
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: IgnorePointer(
              ignoring: !showBar,
              child: AnimatedSlide(
                duration: const Duration(milliseconds: 240),
                curve: Curves.easeInOut,
                offset: showBar ? Offset.zero : const Offset(0, 1.4),
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeInOut,
                  opacity: showBar ? 1.0 : 0.0,
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: _dockBottomGap),
                      child: Container(
                        height: _dockHeight,
                        margin: const EdgeInsets.symmetric(horizontal: 18),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        decoration: BoxDecoration(
                          color: const Color(0xFF16151D),
                          borderRadius: BorderRadius.circular(36),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.12),
                            width: 1,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.5),
                              blurRadius: 24,
                              offset: const Offset(0, 8),
                            ),
                          ],
                        ),
                        child: ValueListenableBuilder<int>(
                          valueListenable: _shownTab,
                          builder: (context, currentIndex, _) => Row(
                            children: [
                              const SizedBox(width: 4),
                              _PillNavItem(
                                icon: Icons.space_dashboard_rounded,
                                isSelected: currentIndex == 0,
                                onTap: () => _selectTab(0),
                              ),
                              const SizedBox(width: 28),
                              _PillNavItem(
                                icon: Icons.assignment_rounded,
                                isSelected: currentIndex == 1,
                                onTap: () => _selectTab(1),
                              ),
                              const Spacer(),
                              _CenterNovaButton(
                                isSelected: currentIndex == 2,
                                onTap: () => _selectTab(2),
                              ),
                              const Spacer(),
                              _PillNavItem(
                                icon: Icons.notes_rounded,
                                isSelected: currentIndex == 3,
                                onTap: () => _selectTab(3),
                              ),
                              const SizedBox(width: 28),
                              _PillNavItem(
                                icon: Icons.person_rounded,
                                isSelected: currentIndex == 4,
                                onTap: () => _selectTab(4),
                              ),
                              const SizedBox(width: 4),
                            ],
                          ),
                        ),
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

  void _selectTab(int index) {
    if (!_isNavBarVisible) {
      setState(() => _isNavBarVisible = true);
    }
    widget.navigationShell.goBranch(
      index,
      initialLocation: index == widget.navigationShell.currentIndex,
    );
  }
}

class _PillNavItem extends StatelessWidget {
  final IconData icon;
  final bool isSelected;
  final VoidCallback onTap;

  const _PillNavItem({
    required this.icon,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.lightImpact();
        onTap();
      },
      child: SizedBox(
        width: 44,
        height: 48,
        child: Center(
          child: AnimatedScale(
            scale: isSelected ? 1.10 : 1.0,
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOutCubic,
            child: Icon(
              icon,
              size: 24,
              color: isSelected
                  ? AppTheme.accentPurple
                  : Colors.white.withValues(alpha: 0.55),
            ),
          ),
        ),
      ),
    );
  }
}

class _CenterNovaButton extends StatelessWidget {
  final bool isSelected;
  final VoidCallback onTap;

  const _CenterNovaButton({required this.isSelected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.lightImpact();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white,
          border: Border.all(
            color: isSelected
                ? AppTheme.accentPurple
                : Colors.white.withValues(alpha: 0.9),
            width: isSelected ? 2.5 : 1.5,
          ),
          boxShadow: [
            if (isSelected)
              BoxShadow(
                color: AppTheme.primary.withValues(alpha: 0.45),
                blurRadius: 12,
                spreadRadius: 1,
              )
            else
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.28),
                blurRadius: 8,
                offset: const Offset(0, 3),
              ),
          ],
        ),
        child: const Center(
          child: Icon(
            Icons.auto_awesome_rounded,
            size: 23,
            color: AppTheme.primary,
          ),
        ),
      ),
    );
  }
}
