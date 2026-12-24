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

const double _dockHeight = 64;
const double _dockBottomGap = 12;

/// Height the floating navigation dock covers at the bottom of the screen, not
/// counting the system's own bottom inset.
const double kDockInset = _dockHeight + _dockBottomGap;

/// A bottom-nav tab of [AppShell].
///
/// Like any [StatefulShellBranch], its Navigator is built the first time the
/// tab is visited. A swipe that is about to show the tab builds it a moment
/// earlier, and the branch tells the shell whether a sub-page is open on top
/// of the tab's own page, which turns swiping off.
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

  /// True for one frame when [AppShell] has go_router build this branch
  /// before it is visited (its preload runs whenever the shell updates).
  @override
  bool get preload => _stack.warm;

  /// Whether a page is open on top of the tab's own page.
  ValueListenable<bool> get hasSubPage => _stack.hasSubPage;
}

class _BranchStackObserver extends NavigatorObserver {
  final ValueNotifier<bool> hasSubPage = ValueNotifier(false);

  /// See [TabBranch.preload]. Kept here because branches are immutable.
  bool warm = false;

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

  /// The pages are being moved to the branch's tab, not by the user.
  bool _jumping = false;

  /// The branch a swipe asked for, until go_router reports it.
  int? _requested;

  /// The branch changed from elsewhere while the user was swiping.
  bool _externalChange = false;

  int get _index => widget.navigationShell.currentIndex;

  @override
  void didUpdateWidget(covariant SwipeTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    final index = _index;
    if (index == _requested) _requested = null;
    if (index == oldWidget.navigationShell.currentIndex) return;
    // A swipe's switch is still on its way: this is a step towards it.
    if (_requested != null) return;
    if (_scrolling) {
      _externalChange = true;
    } else {
      // Moving the pages sends scroll notifications, so not while building.
      SchedulerBinding.instance.addPostFrameCallback((_) => _jumpToBranch());
    }
  }

  /// Moves the pages straight to the branch's tab, past any in between.
  void _jumpToBranch() {
    if (!mounted || !_controller.hasClients || _scrolling) return;
    if (_controller.page == _index.toDouble()) return;
    _jumping = true;
    _controller.jumpToPage(_index);
    _jumping = false;
  }

  bool _onScroll(ScrollNotification notification) {
    // Only the pages themselves; tabs' own scroll views are deeper.
    if (notification.depth != 0 || _jumping) return false;
    if (notification is ScrollStartNotification) {
      if (!_scrolling) setState(() => _scrolling = true);
    } else if (notification is ScrollUpdateNotification) {
      final page = _controller.page;
      if (page != null) {
        // Build a tab just before the swipe shows it.
        final shell = context.findAncestorStateOfType<_AppShellState>();
        shell?._warmUp(page.floor());
        shell?._warmUp(page.ceil());
      }
    } else if (notification is ScrollEndNotification) {
      setState(() => _scrolling = false);
      if (_externalChange) {
        _externalChange = false;
        SchedulerBinding.instance.addPostFrameCallback((_) => _jumpToBranch());
        return false;
      }
      final page = _controller.page?.round();
      if (page != null && page != (_requested ?? _index)) {
        _requested = page;
        widget.navigationShell.goBranch(page);
      }
    }
    return false;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dockVisible = ref.watch(dockVisibilityProvider);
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
                  child: widget.children[i],
                ),
            ],
          ),
        );
      },
    );
  }
}

/// For a branch that is not a [TabBranch]: never has a sub-page.
final ValueListenable<bool> _noSubPage = ValueNotifier(false);

class AppShell extends ConsumerStatefulWidget {
  final StatefulNavigationShell navigationShell;

  const AppShell({super.key, required this.navigationShell});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  bool _isNavBarVisible = true;

  /// Tabs already built: visited, or warmed up by a swipe.
  late final Set<int> _built = {widget.navigationShell.currentIndex};

  /// A copy of [AppShell.navigationShell], made so go_router's shell updates
  /// and preloads a tab a swipe is about to show.
  StatefulNavigationShell? _refreshedShell;

  @override
  void didUpdateWidget(covariant AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    _refreshedShell = null;
    final index = widget.navigationShell.currentIndex;
    _built.add(index);
    if (oldWidget.navigationShell.currentIndex != index) {
      // Always show bottom nav when switching tabs
      _isNavBarVisible = true;
      FocusManager.instance.primaryFocus?.unfocus();
    }
  }

  /// Builds tab [index] now if it has not been built yet.
  void _warmUp(int index) {
    final shell = widget.navigationShell;
    final branches = shell.route.branches;
    if (index < 0 || index >= branches.length || _built.contains(index)) {
      return;
    }
    final branch = branches[index];
    if (branch is! TabBranch) return;
    _built.add(index);
    branch._stack.warm = true;
    setState(() {
      _refreshedShell = StatefulNavigationShell(
        shellRouteContext: shell.shellRouteContext,
        router: GoRouter.of(context),
        containerBuilder: shell.containerBuilder,
      );
    });
    // go_router preloads it once; a later shell must not build it eagerly.
    SchedulerBinding.instance.addPostFrameCallback(
      (_) => branch._stack.warm = false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final showDock = ref.watch(dockVisibilityProvider);
    final isKeyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final showBar = _isNavBarVisible && showDock && !isKeyboardOpen;
    final currentIndex = widget.navigationShell.currentIndex;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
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
            child: _refreshedShell ?? widget.navigationShell,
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
                        child: Row(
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
