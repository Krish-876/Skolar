import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/routing/app_shell.dart';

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
}
