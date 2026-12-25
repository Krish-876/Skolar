import 'package:Skolar/features/dashboard/presentation/pages/dashboard_page.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/cg_pull_card.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_header.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_quick_actions.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/expandable_progress_card.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/streak_flame.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/weekly_analysis_card.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/weekly_line_chart.dart';
import 'package:dotlottie_loader/dotlottie_loader.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lottie/lottie.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// Widget tests have no Rive native library, so each flame shows its fallback
// icon. The icon sits under the same TickerMode the Rive widget would, and
// Rive's render object reads TickerMode itself, so the icon's TickerMode is
// what the real flame would follow.
const _flameIcon = Icons.local_fire_department_rounded;

Future<void> _pumpDashboard(
  WidgetTester tester, {
  bool tickersOn = true,
  double height = 700,
}) async {
  tester.view.physicalSize = Size(400, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        streakFlameAssetProvider.overrideWithValue('no_rive_in_tests'),
        dashboardDataSourceProvider.overrideWithValue(
          DashboardDummyDataSource(),
        ),
      ],
      child: MaterialApp(
        // Stands in for go_router's indexed stack, which turns TickerMode off
        // for every tab but the open one.
        home: TickerMode(enabled: tickersOn, child: const DashboardPage()),
      ),
    ),
  );
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester, {int ticks = 20}) async {
  for (var i = 0; i < ticks; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

bool _tickersOnAt(WidgetTester tester, Finder finder) =>
    TickerMode.getValuesNotifier(tester.element(finder)).value.enabled;

Finder _flameIn(Type parent) => find.descendant(
  of: find.descendant(
    of: find.byType(parent, skipOffstage: false),
    matching: find.byType(StreakFlame, skipOffstage: false),
    skipOffstage: false,
  ),
  matching: find.byIcon(_flameIcon, skipOffstage: false),
  skipOffstage: false,
);

/// The flame in the closed card, which is part of the page.
bool _pageFlameOn(WidgetTester tester) =>
    _tickersOnAt(tester, _flameIn(ClosedProgressCard));

/// The flame in the card's overlay, shown while it is open. Null until the
/// card first opens: the overlay builds its flame once it has measured where
/// the flame goes, which it does on the first drag or tap.
bool? _overlayFlameOn(WidgetTester tester) {
  final flame = _flameIn(ExpandableProgressCard);
  return flame.evaluate().isEmpty ? null : _tickersOnAt(tester, flame);
}

final _emptyTasksLottie = find.descendant(
  of: find.byType(ExpandableProgressCard, skipOffstage: false),
  matching: find.byType(Lottie, skipOffstage: false),
  skipOffstage: false,
);

final _cgLottie = find.descendant(
  of: find.byType(CgPullCard, skipOffstage: false),
  matching: find.byType(Lottie, skipOffstage: false),
  skipOffstage: false,
);

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-anon-key',
      // No deep-link listener: tests have no app_links plugin, and its failed
      // `listen` call lands later, in whichever test then runs real async code.
      authOptions: const FlutterAuthClientOptions(detectSessionInUri: false),
    );
  });

  testWidgets('the resting dashboard has no BackdropFilter', (tester) async {
    await _pumpDashboard(tester);
    // Offstage included: the closed card's overlay stays built.
    expect(find.byType(BackdropFilter, skipOffstage: false), findsNothing);
  });

  testWidgets('with the card closed and the animated cards off screen, no '
      'frame stays scheduled', (tester) async {
    // Short enough that the page scrolls both animated cards out of sight.
    await _pumpDashboard(tester, height: 330);

    final page = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    Rect rectOf(Type type) =>
        tester.getRect(find.byType(type, skipOffstage: false));

    // Both looping animations are really built, and the CG one, scrolled
    // into view, keeps frames coming: so this test can fail.
    expect(_cgLottie, findsOneWidget);
    expect(_emptyTasksLottie, findsOneWidget);
    await tester.ensureVisible(find.byType(CgPullCard, skipOffstage: false));
    await _settle(tester, ticks: 3);
    expect(_tickersOnAt(tester, _cgLottie), isTrue);
    expect(tester.binding.hasScheduledFrame, isTrue);

    page.jumpTo(page.position.maxScrollExtent);
    await _settle(tester, ticks: 3);
    expect(rectOf(ClosedProgressCard).bottom, lessThan(0));
    expect(rectOf(CgPullCard).bottom, lessThan(0));
    expect(_tickersOnAt(tester, _cgLottie), isFalse);
    expect(_pageFlameOn(tester), isFalse);
    expect(_overlayFlameOn(tester), isNot(isTrue));
    expect(_tickersOnAt(tester, _emptyTasksLottie), isFalse);
    expect(tester.binding.hasScheduledFrame, isFalse);

    // Back at the top the flame plays; the CG card is still below the fold.
    page.jumpTo(0);
    await _settle(tester, ticks: 3);
    expect(_pageFlameOn(tester), isTrue);
    expect(rectOf(CgPullCard).top, greaterThan(330));
    expect(_tickersOnAt(tester, _cgLottie), isFalse);

    // Scrolled into view, it plays again.
    await tester.ensureVisible(find.byType(CgPullCard, skipOffstage: false));
    await _settle(tester, ticks: 3);
    expect(_tickersOnAt(tester, _cgLottie), isTrue);
    expect(tester.binding.hasScheduledFrame, isTrue);
  });

  testWidgets('only the visible flame plays, and closing and reopening the '
      'card restarts the open card\'s animations', (tester) async {
    await _pumpDashboard(tester);
    final closedCard = find.byType(ClosedProgressCard);

    // Closed: the overlay stays built but nothing in it plays.
    expect(_pageFlameOn(tester), isTrue);
    expect(_overlayFlameOn(tester), isNot(isTrue));
    expect(_tickersOnAt(tester, _emptyTasksLottie), isFalse);

    await tester.tap(closedCard);
    await _settle(tester, ticks: 10);
    expect(_pageFlameOn(tester), isFalse);
    expect(_overlayFlameOn(tester), isTrue);
    expect(_tickersOnAt(tester, _emptyTasksLottie), isTrue);
    // The page is fully faded behind the open card, so its animations stop.
    expect(_tickersOnAt(tester, _cgLottie), isFalse);

    await tester.binding.handlePopRoute();
    await _settle(tester, ticks: 10);
    expect(_pageFlameOn(tester), isTrue);
    expect(_overlayFlameOn(tester), isFalse);
    expect(_tickersOnAt(tester, _emptyTasksLottie), isFalse);
    expect(_tickersOnAt(tester, _cgLottie), isTrue);

    await tester.tap(closedCard);
    await _settle(tester, ticks: 10);
    expect(_overlayFlameOn(tester), isTrue);
    expect(_tickersOnAt(tester, _emptyTasksLottie), isTrue);
    // And it is really animating again: frames keep coming.
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.binding.hasScheduledFrame, isTrue);
  });

  testWidgets('the CG animation and the flame pause in the background', (
    tester,
  ) async {
    await _pumpDashboard(tester);
    expect(_tickersOnAt(tester, _cgLottie), isTrue);
    expect(_pageFlameOn(tester), isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(_tickersOnAt(tester, _cgLottie), isFalse);
    expect(_pageFlameOn(tester), isFalse);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(_tickersOnAt(tester, _cgLottie), isTrue);
    expect(_pageFlameOn(tester), isTrue);

    // Resuming makes Supabase start its token refresh timers; stop them so
    // the test ends with no timer pending.
    Supabase.instance.client.auth.stopAutoRefresh();
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('on a tab that is not open, nothing on the dashboard plays', (
    tester,
  ) async {
    await _pumpDashboard(tester, tickersOn: false);
    expect(_tickersOnAt(tester, _cgLottie), isFalse);
    expect(_pageFlameOn(tester), isFalse);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('scrolling the page does not repaint its cards', (tester) async {
    // Tall enough that all three cards stay on screen while it scrolls.
    await _pumpDashboard(tester, height: 1100);
    final page = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;

    // The card's own layer: the nearest repaint boundary above it that is
    // still inside the scroll view (one outside it is never redrawn by a
    // scroll, so it would prove nothing).
    RenderRepaintBoundary layerOf(Type card) => tester.renderObject(
      find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.ancestor(
              of: find.byType(card),
              matching: find.byType(RepaintBoundary),
            ),
          )
          .last,
    );
    final cards = [DashboardHeader, WeeklyAnalysisCard, DashboardQuickActions];
    // Times the card was drawn again together with the page around it. A
    // scroll redraws the page, so this rises if the card is redrawn with it.
    int paints(Type card) => layerOf(card).debugSymmetricPaintCount;

    final before = {for (final c in cards) c: paints(c)};
    expect(page.position.maxScrollExtent, greaterThan(60));
    for (final offset in [10.0, 30.0, 60.0, 20.0]) {
      page.jumpTo(offset);
      await tester.pump();
    }
    for (final c in cards) {
      expect(paints(c), before[c], reason: '$c was repainted by scrolling');
    }
  });

  testWidgets('the CG animation and the weekly chart have their own layers', (
    tester,
  ) async {
    await _pumpDashboard(tester);
    Finder boundaryAround<T>() =>
        find.byWidgetPredicate((w) => w is RepaintBoundary && w.child is T);
    expect(boundaryAround<DotLottieLoader>(), findsOneWidget);
    expect(boundaryAround<WeeklyLineChart>(), findsOneWidget);
  });
}
