import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/routing/app_shell.dart';
import 'package:Skolar/core/theme/app_theme.dart';

/// Tabs whose page has been built, in the order they were built.
final List<int> _built = [];

/// One tab: a sideways list on top, a long vertical list below.
class _TabPage extends StatefulWidget {
  const _TabPage(this.index);

  final int index;

  @override
  State<_TabPage> createState() => _TabPageState();
}

class _TabPageState extends State<_TabPage> {
  @override
  void initState() {
    super.initState();
    _built.add(widget.index);
  }

  @override
  Widget build(BuildContext context) {
    final i = widget.index;
    return Material(
      child: Column(
        children: [
          Text('Tab $i'),
          SizedBox(
            height: 100,
            child: ListView.builder(
              key: Key('inner$i'),
              scrollDirection: Axis.horizontal,
              itemCount: 20,
              itemBuilder: (_, n) => SizedBox(width: 200, child: Text('c$n')),
            ),
          ),
          Expanded(
            child: ListView.builder(
              key: Key('list$i'),
              itemCount: 60,
              itemBuilder: (_, n) => SizedBox(height: 50, child: Text('r$n')),
            ),
          ),
        ],
      ),
    );
  }
}

GoRouter _router([String initial = '/t0']) => GoRouter(
  initialLocation: initial,
  routes: [
    StatefulShellRoute(
      builder: (_, _, shell) => AppShell(navigationShell: shell),
      navigatorContainerBuilder: swipeTabsContainer,
      branches: [
        for (var i = 0; i < 5; i++)
          TabBranch(
            routes: [
              GoRoute(
                path: '/t$i',
                builder: (_, _) => _TabPage(i),
                routes: [
                  GoRoute(
                    path: 'sub',
                    builder: (_, _) => const Material(child: Text('Sub page')),
                  ),
                ],
              ),
            ],
          ),
      ],
    ),
  ],
);

String _path(GoRouter router) =>
    router.routerDelegate.currentConfiguration.uri.path;

double _pixels(WidgetTester tester, String key) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byKey(Key(key)),
        matching: find.byType(Scrollable),
      ),
    )
    .position
    .pixels;

double _page(WidgetTester tester) =>
    tester.widget<PageView>(find.byType(PageView)).controller!.page!;

/// The tab the nav bar shows as selected.
int _selected(WidgetTester tester) {
  const icons = [
    Icons.space_dashboard_rounded,
    Icons.assignment_rounded,
    Icons.auto_awesome_rounded,
    Icons.notes_rounded,
    Icons.person_rounded,
  ];
  final selected = [
    for (var i = 0; i < icons.length; i++)
      if (i == 2
          ? (tester
                            .widget<AnimatedContainer>(
                              find.ancestor(
                                of: find.byIcon(icons[i]),
                                matching: find.byType(AnimatedContainer),
                              ),
                            )
                            .decoration!
                        as BoxDecoration)
                    .border!
                    .top
                    .color ==
                AppTheme.accentPurple
          : tester.widget<Icon>(find.byIcon(icons[i])).color ==
                AppTheme.accentPurple)
        i,
  ];
  expect(selected, hasLength(1));
  return selected.single;
}

void main() {
  late ProviderContainer container;

  setUp(() {
    _built.clear();
    container = ProviderContainer();
  });

  tearDown(() => container.dispose());

  Future<GoRouter> pumpApp(
    WidgetTester tester, [
    String initial = '/t0',
  ]) async {
    final router = _router(initial);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  Future<void> swipe(WidgetTester tester, double dx) async {
    await tester.drag(find.byType(PageView), Offset(dx, 0));
    await tester.pumpAndSettle();
  }

  testWidgets('swiping moves to the tab on either side', (tester) async {
    final router = await pumpApp(tester);
    expect(_built, [0]);

    await swipe(tester, -500);
    expect(_path(router), '/t1');
    expect(find.text('Tab 1'), findsOneWidget);
    expect(find.text('Tab 0'), findsNothing);

    await swipe(tester, -500);
    expect(_path(router), '/t2');

    await swipe(tester, 500);
    expect(_path(router), '/t1');
    expect(find.text('Tab 1'), findsOneWidget);

    await swipe(tester, 500);
    expect(_path(router), '/t0');
    expect(find.text('Tab 0'), findsOneWidget);
    // Each tab was built once, when the swipe first reached it.
    expect(_built, [0, 1, 2]);
  });

  testWidgets('a short drag snaps back', (tester) async {
    final router = await pumpApp(tester);
    await swipe(tester, -150);
    expect(_path(router), '/t0');
    expect(find.text('Tab 0'), findsOneWidget);
  });

  testWidgets('a tab built by a peek is kept when it is opened', (
    tester,
  ) async {
    final router = await pumpApp(tester);
    await swipe(tester, -150);
    expect(_path(router), '/t0');
    expect(_built, [0, 1]);

    await tester.tap(find.byIcon(Icons.assignment_rounded));
    await tester.pumpAndSettle();
    expect(_path(router), '/t1');
    expect(find.text('Tab 1'), findsOneWidget);
    // go_router took over the Navigator built for the peek, not a new one.
    expect(_built, [0, 1]);
    expect(tester.takeException(), isNull);

    await swipe(tester, 500);
    expect(_path(router), '/t0');
    await swipe(tester, -500);
    expect(_path(router), '/t1');
    expect(_built, [0, 1]);
  });

  testWidgets('no swipe past the first or last tab', (tester) async {
    final router = await pumpApp(tester);
    await swipe(tester, 500);
    expect(_path(router), '/t0');
    expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, 0);

    await tester.tap(find.byIcon(Icons.person_rounded));
    await tester.pumpAndSettle();
    expect(_path(router), '/t4');

    await swipe(tester, -500);
    expect(_path(router), '/t4');
    expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, 4);
  });

  testWidgets('a nav tap jumps straight to its tab', (tester) async {
    final router = await pumpApp(tester);

    await tester.tap(find.byIcon(Icons.person_rounded));
    await tester.pump();
    await tester.pump();
    expect(_path(router), '/t4');
    expect(find.text('Tab 4'), findsOneWidget);
    await tester.pumpAndSettle();
    // The tabs in between were never built on the way.
    expect(_built, [0, 4]);

    await tester.tap(find.byIcon(Icons.space_dashboard_rounded));
    await tester.pumpAndSettle();
    expect(_path(router), '/t0');
    expect(find.text('Tab 0'), findsOneWidget);
    expect(_built, [0, 4]);
  });

  testWidgets('a deep link and context.go pick the tab', (tester) async {
    final router = await pumpApp(tester, '/t3');
    expect(find.text('Tab 3'), findsOneWidget);
    expect(_built, [3]);

    router.go('/t1');
    await tester.pumpAndSettle();
    expect(find.text('Tab 1'), findsOneWidget);
    expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, 1);

    await swipe(tester, -500);
    expect(_path(router), '/t2');
  });

  testWidgets('each tab keeps its state', (tester) async {
    final router = await pumpApp(tester);
    await tester.drag(find.byKey(const Key('list0')), const Offset(0, -300));
    await tester.pumpAndSettle();
    final scrolled = _pixels(tester, 'list0');
    expect(scrolled, greaterThan(0));

    await swipe(tester, -500);
    expect(_path(router), '/t1');
    await tester.tap(find.byIcon(Icons.person_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.space_dashboard_rounded));
    await tester.pumpAndSettle();

    expect(_path(router), '/t0');
    expect(_pixels(tester, 'list0'), scrolled);
    expect(_built.where((i) => i == 0), hasLength(1));
  });

  testWidgets('vertical scrolling does not change tabs', (tester) async {
    final router = await pumpApp(tester);
    await tester.drag(find.byKey(const Key('list0')), const Offset(40, -300));
    await tester.pumpAndSettle();
    expect(_path(router), '/t0');
  });

  testWidgets('no swipe while the dock is hidden', (tester) async {
    final router = await pumpApp(tester);
    container.read(dockVisibilityProvider.notifier).state = false;
    await tester.pumpAndSettle();

    await swipe(tester, -500);
    expect(_path(router), '/t0');
    expect(_built, [0]);

    container.read(dockVisibilityProvider.notifier).state = true;
    await tester.pumpAndSettle();
    await swipe(tester, -500);
    expect(_path(router), '/t1');
  });

  testWidgets('no swipe while a sub-page is open', (tester) async {
    final router = await pumpApp(tester);
    router.go('/t0/sub');
    await tester.pumpAndSettle();
    expect(find.text('Sub page'), findsOneWidget);

    await swipe(tester, -500);
    expect(_path(router), '/t0/sub');

    router.go('/t0');
    await tester.pumpAndSettle();
    await swipe(tester, -500);
    expect(_path(router), '/t1');
  });

  testWidgets('an inner sideways scroll wins over the tab swipe', (
    tester,
  ) async {
    final router = await pumpApp(tester);
    await tester.drag(find.byKey(const Key('inner0')), const Offset(-500, 0));
    await tester.pumpAndSettle();

    expect(_path(router), '/t0');
    expect(_pixels(tester, 'inner0'), greaterThan(0));
    expect(_built, [0]);
  });

  testWidgets('a sideways swipe leaves the nav bar shown', (tester) async {
    await pumpApp(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PageView)),
    );
    await gesture.moveBy(const Offset(-100, 0));
    await gesture.moveBy(const Offset(-100, 0));
    await tester.pump();
    expect(
      tester.widget<AnimatedSlide>(find.byType(AnimatedSlide)).offset,
      Offset.zero,
    );
    // The tab being swiped into was built in time to follow the finger.
    expect(find.text('Tab 1'), findsOneWidget);
    expect(_built, [0, 1]);
    await gesture.up();
    await tester.pumpAndSettle();
  });

  /// Flings the pages to the left (or right, with [back]) by half a screen,
  /// then lets [frames] frames pass: not enough for them to settle.
  Future<void> flingLeft(
    WidgetTester tester, {
    int frames = 10,
    bool back = false,
  }) async {
    await tester.fling(
      find.byType(PageView),
      Offset(back ? 400 : -400, 0),
      1500,
    );
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  testWidgets('a second swipe before the first settles carries on', (
    tester,
  ) async {
    final router = await pumpApp(tester);
    await flingLeft(tester);
    // Most of the way to tab 1, but still moving.
    expect(_page(tester), greaterThan(0.5));
    expect(_page(tester), lessThan(1));

    await flingLeft(tester, frames: 0);
    await tester.pumpAndSettle();
    expect(_path(router), '/t2');
    expect(_page(tester), 2);
    expect(find.text('Tab 2'), findsOneWidget);
  });

  testWidgets('catching the pages mid-swipe does not switch the tab', (
    tester,
  ) async {
    final router = await pumpApp(tester);
    await flingLeft(tester);
    final caught = _page(tester);
    expect(caught, greaterThan(0.5));

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PageView)),
    );
    await tester.pump();
    await tester.pump();
    // Held still under the finger, on the way to tab 1.
    expect(_page(tester), caught);
    expect(_path(router), '/t0');

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_path(router), '/t1');
    expect(_page(tester), 1);
  });

  testWidgets('quick swipes in a row end where the pages stop', (tester) async {
    final router = await pumpApp(tester);
    for (var i = 0; i < 3; i++) {
      await flingLeft(tester, frames: 6);
    }
    await tester.pumpAndSettle();
    // Each swipe carried on from where the one before had got to: none was
    // undone, and the tab is the one the pages stopped on.
    final forward = _page(tester).toInt();
    expect(forward, greaterThanOrEqualTo(2));
    expect(_page(tester), forward);
    expect(_path(router), '/t$forward');
    expect(_selected(tester), forward);

    for (var i = 0; i < 2; i++) {
      await flingLeft(tester, frames: 6, back: true);
    }
    await tester.pumpAndSettle();
    final back = _page(tester).toInt();
    expect(back, lessThanOrEqualTo(forward - 2));
    expect(_page(tester), back);
    expect(_path(router), '/t$back');
    expect(_selected(tester), back);
    // No tab was built twice on the way.
    expect(_built.toSet(), hasLength(_built.length));
  });

  testWidgets('a nav tap while a swipe settles goes straight to its tab', (
    tester,
  ) async {
    final router = await pumpApp(tester);
    await flingLeft(tester, frames: 2);
    expect(_page(tester), lessThan(1));

    await tester.tap(find.byIcon(Icons.person_rounded));
    await tester.pump();
    await tester.pump();
    // No settling on tab 1 first.
    expect(_path(router), '/t4');
    expect(_page(tester), 4);
    await tester.pumpAndSettle();
    expect(_path(router), '/t4');
    expect(_page(tester), 4);
    expect(_selected(tester), 4);
  });

  testWidgets('the nav icon follows a swipe past halfway', (tester) async {
    final router = await pumpApp(tester);
    expect(_selected(tester), 0);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PageView)),
    );
    final width = tester.getSize(find.byType(PageView)).width;
    // Past the touch slop, so the pages follow the finger from here.
    await gesture.moveBy(const Offset(-40, 0));
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(_page(tester), 0);

    await gesture.moveBy(Offset(-width * 0.3, 0));
    await tester.pump();
    expect(_page(tester), lessThan(0.5));
    expect(_selected(tester), 0);

    await gesture.moveBy(Offset(-width * 0.3, 0));
    await tester.pump();
    expect(_page(tester), greaterThan(0.5));
    // The icon moves on, but the branch waits for the swipe to end.
    expect(_selected(tester), 1);
    expect(_path(router), '/t0');

    // Back under halfway: the icon comes back too.
    await gesture.moveBy(Offset(width * 0.2, 0));
    await tester.pump();
    expect(_selected(tester), 0);

    await gesture.moveBy(Offset(-width * 0.3, 0));
    await tester.pump();
    expect(_selected(tester), 1);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_path(router), '/t1');
    expect(_selected(tester), 1);
  });

  testWidgets('the nav icon comes back when a swipe snaps back', (
    tester,
  ) async {
    final router = await pumpApp(tester);
    await swipe(tester, -150);
    expect(_path(router), '/t0');
    expect(_selected(tester), 0);
  });

  testWidgets('quick swipes back and forth keep the tab steady', (
    tester,
  ) async {
    final router = await pumpApp(tester, '/t2');
    // The branch the pages last came to rest on.
    var rested = _path(router);
    final center = tester.getCenter(find.byType(PageView));
    var clock = Duration.zero;
    // The most the pages moved in one frame with no finger moving them.
    var biggestStep = 0.0;
    Future<void> frames(int count) async {
      for (var i = 0; i < count; i++) {
        final before = _page(tester);
        clock += const Duration(milliseconds: 16);
        await tester.pump(const Duration(milliseconds: 16));
        final step = (_page(tester) - before).abs();
        if (step > biggestStep) biggestStep = step;
      }
    }

    /// A swipe as a finger makes it: it rests for a few frames before
    /// moving, then flicks over several frames.
    Future<void> flick(double dx) async {
      final gesture = await tester.startGesture(center);
      await frames(3);
      // Caught mid-slide: the branch stays where the pages last rested, and
      // the icon shows the tab most of the screen belongs to.
      if (_page(tester) != _page(tester).roundToDouble()) {
        expect(_path(router), rested);
      }
      expect(_selected(tester), _page(tester).round());
      for (var i = 0; i < 5; i++) {
        clock += const Duration(milliseconds: 16);
        await gesture.moveBy(Offset(dx / 5, 0), timeStamp: clock);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up(timeStamp: clock);
    }

    for (final gap in [2, 4, 6, 8, 12, 20]) {
      for (var i = 0; i < 6; i++) {
        await flick(i.isOdd ? 300 : -300);
        await frames(gap);
      }
      await frames(120);
      final page = _page(tester);
      expect(page, page.roundToDouble());
      expect(_path(router), '/t${page.toInt()}');
      expect(_selected(tester), page.toInt());
      expect(find.text('Tab ${page.toInt()}'), findsOneWidget);
      rested = _path(router);
    }
    // Settling glides a little each frame; a jump moves a big part of a page.
    expect(biggestStep, lessThan(0.2));
    expect(tester.takeException(), isNull);
  });
}
