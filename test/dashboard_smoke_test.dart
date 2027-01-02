import 'package:Skolar/features/dashboard/data/dtos/dashboard_dto.dart';
import 'package:Skolar/features/dashboard/presentation/pages/dashboard_page.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/cg_pull_card.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_focus_tile.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_header.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/expandable_progress_card.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/streak_flame.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/weekly_analysis_card.dart';
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart';
import 'package:Skolar/features/placement/data/placement_forecast_datasource.dart';
import 'package:Skolar/features/placement/domain/placement_forecast.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart';
import 'package:Skolar/features/placement/presentation/widgets/placement_check_card.dart'
    show PlacementAlertShown, placementAlertShownProvider;
import 'package:Skolar/features/study_setup/presentation/widgets/upcoming_events_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _User extends SignedInUserId {
  @override
  String? build() => 'user-1';
}

/// A student with no placement study yet.
class _Forecast implements PlacementForecastDataSource {
  @override
  Future<PlacementForecast> load(String userId) async =>
      const PlacementForecast(
        outlook: ForecastOutlook.unknown,
        gate: null,
        weeksToGate: null,
        topicsLeft: 40,
        placementHoursPerWeek: null,
        hoursPerWeekNeeded: null,
      );
}

/// Nothing left to do today, and one done problem still to answer.
class _UnansweredProblem extends DashboardDummyDataSource {
  @override
  Future<DashboardPlanDto> getPlan() async => const DashboardPlanDto(
    plan: [
      DashboardTaskDto(
        id: 'p1',
        title: 'Two Sum',
        subject: 'Arrays',
        timerMinutes: 45,
        completed: true,
        problemSlot: 'new',
      ),
    ],
  );
}

Future<void> _pumpHome(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        streakFlameAssetProvider.overrideWithValue('no_rive_in_tests'),
        dashboardDataSourceProvider.overrideWithValue(
          DashboardDummyDataSource(),
        ),
        placementForecastDataSourceProvider.overrideWithValue(_Forecast()),
        // These tests drag Home; the pop-up has its own tests.
        placementAlertShownProvider.overrideWithValue(
          PlacementAlertShown()..value = true,
        ),
        signedInUserIdProvider.overrideWith(_User.new),
      ],
      child: const MaterialApp(home: DashboardPage()),
    ),
  );
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester, {int ticks = 20}) async {
  for (var i = 0; i < ticks; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      anonKey: 'test-anon-key',
      // No deep-link listener: tests have no app_links plugin, and its failed
      // `listen` call lands later, in whichever test then runs real async code.
      authOptions: const FlutterAuthClientOptions(detectSessionInUri: false),
    );
  });

  testWidgets('DashboardPage renders and the expand gesture works', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          streakFlameAssetProvider.overrideWithValue('no_rive_in_tests'),
          dashboardDataSourceProvider.overrideWithValue(
            DashboardDummyDataSource(),
          ),
          placementForecastDataSourceProvider.overrideWithValue(_Forecast()),
          // These tests drag Home; the pop-up has its own tests.
          placementAlertShownProvider.overrideWithValue(
            PlacementAlertShown()..value = true,
          ),
          signedInUserIdProvider.overrideWith(_User.new),
        ],
        child: const MaterialApp(home: DashboardPage()),
      ),
    );
    await _settle(tester);

    expect(find.textContaining('Halo'), findsOneWidget);
    // The Placement check sits below the CG pull card.
    expect(find.text('Placement check'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Placement check')).dy,
      greaterThan(tester.getBottomLeft(find.byType(CgPullCard)).dy),
    );
    expect(find.text('days'), findsWidgets);
    expect(find.text('Weekly analysis'), findsOneWidget);

    // Drag the progress card fully open, then fully closed, exercising the
    // whole 0..1 expansion range (ring resize, bar chart at full width, etc).
    final closedCard = find.byType(ClosedProgressCard);
    expect(closedCard, findsOneWidget);

    // The collapsed/expanded content trees both stay permanently mounted
    // (`Visibility(maintainState: true)`, see expandable_progress_card.dart)
    // so the floating ring/badges always have both anchors to measure —
    // `find.text('Weekly Progress')` (the bar chart, only ever built inside
    // the expanded layout) alone can't tell collapsed from expanded, since
    // it's in the tree either way. The `Visibility` wrapping it is what
    // actually toggles, so check that instead.
    Visibility expandedVisibility() => tester.widget<Visibility>(
      find
          .ancestor(
            of: find.text('Weekly Progress'),
            matching: find.byType(Visibility),
          )
          .first,
    );

    await tester.drag(closedCard, const Offset(0, -600));
    await _settle(tester, ticks: 10);
    expect(find.text('Weekly Progress'), findsOneWidget);
    expect(expandedVisibility().visible, isTrue);

    // Once fully expanded, the card's own GestureDetector intentionally
    // stops handling vertical drags (so they reach the expanded view's own
    // scroll view instead) — collapsing from there is only wired through
    // the system back gesture/button (PopScope), not a second drag.
    await tester.binding.handlePopRoute();
    await _settle(tester, ticks: 10);
    // Closed again: the overlay is offstage and the card in the page shows.
    expect(find.text('Weekly Progress'), findsNothing);
    expect(closedCard, findsOneWidget);

    // A tap opens it too.
    await tester.tap(closedCard);
    await _settle(tester, ticks: 10);
    expect(expandedVisibility().visible, isTrue);
  });

  testWidgets('a long press on a task in the open card deletes it with Undo', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final source = DashboardDummyDataSource();
    // Real async: the dummy source waits on a timer of its own.
    await tester.runAsync(
      () => source.addTask(
        title: 'Lab report',
        topic: 'Physics',
        plannedFor: DateTime.now(),
        timerSeconds: 1800,
        clientId: 'task-1',
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          streakFlameAssetProvider.overrideWithValue('no_rive_in_tests'),
          dashboardDataSourceProvider.overrideWithValue(source),
        ],
        child: const MaterialApp(home: DashboardPage()),
      ),
    );
    await _settle(tester);
    await tester.tap(find.byType(ClosedProgressCard));
    await _settle(tester, ticks: 10);

    await tester.longPress(find.text('Lab report').hitTestable());
    await _settle(tester, ticks: 10);
    await tester.tap(find.text('Delete task'));
    await _settle(tester, ticks: 5);

    expect(find.text('Lab report').hitTestable(), findsNothing);
    expect(find.text('Task deleted'), findsOneWidget);
    expect(find.text('Yay! No tasks left'), findsWidgets);

    // After the Undo time the request goes out and the task stays gone.
    await _settle(tester, ticks: 60);
    expect(find.text('Lab report'), findsNothing);
    expect(find.text('Task deleted'), findsNothing);
  });

  testWidgets('no tasks left but one unanswered problem: the open card asks '
      'about it instead of showing the empty state', (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          streakFlameAssetProvider.overrideWithValue('no_rive_in_tests'),
          dashboardDataSourceProvider.overrideWithValue(_UnansweredProblem()),
        ],
        child: const MaterialApp(home: DashboardPage()),
      ),
    );
    await _settle(tester);
    await tester.tap(find.byType(ClosedProgressCard));
    await _settle(tester, ticks: 10);

    expect(find.text('How did Two Sum go?').hitTestable(), findsOneWidget);
    expect(find.text('Solved alone').hitTestable(), findsOneWidget);
    expect(find.text('Needed help').hitTestable(), findsOneWidget);
    expect(find.text('Yay! No tasks left'), findsNothing);
    expect(find.text('Edit with Nova'), findsNothing);
  });

  testWidgets('Home order: header, progress ring and Upcoming events, CG '
      'pull card, Placement check, focus tile, Weekly analysis; no Placement '
      'alert card', (tester) async {
    await _pumpHome(tester, const Size(400, 2400));
    final header = tester.getRect(find.byType(DashboardHeader));
    final ring = tester.getRect(find.byType(ClosedProgressCard));
    final events = tester.getRect(find.byType(UpcomingEventsTile));
    final cg = tester.getRect(find.byType(CgPullCard));
    final check = tester.getRect(find.byKey(const Key('placement-check-card')));
    final focus = tester.getRect(find.byType(DashboardFocusTile));
    final weekly = tester.getRect(find.byType(WeeklyAnalysisCard));

    expect(header.bottom, lessThanOrEqualTo(ring.top));
    expect(ring.top, moreOrLessEquals(events.top));
    expect(ring.bottom, lessThan(cg.top));
    expect(cg.bottom, lessThan(check.top));
    expect(check.bottom, lessThan(focus.top));
    expect(focus.bottom, lessThan(weekly.top));
    // Its message is the pop-up shown when the app opens.
    expect(find.byKey(const Key('placement-alert-card')), findsNothing);
  });

  for (final scrolled in [0.0, 120.0]) {
    testWidgets('the progress ring opens from where the closed card now is '
        '(page scrolled $scrolled)', (tester) async {
      await _pumpHome(tester, const Size(400, 800));
      final page = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      page.jumpTo(scrolled);
      await tester.pump();
      final card = find.byType(ClosedProgressCard);
      final closed = tester.getRect(card);

      // Halfway through a drag the open card is the closed card's rect
      // moved part of the way to the full screen, by the same fraction on
      // every side: so it started exactly on the closed card.
      final gesture = await tester.startGesture(tester.getCenter(card));
      for (var i = 0; i < 3; i++) {
        await gesture.moveBy(const Offset(0, -15));
        await tester.pump();
      }
      final surface = find
          .descendant(
            of: find.byType(ExpandableProgressCard),
            matching: find.byType(Offstage),
          )
          .first;
      expect(tester.widget<Offstage>(surface).offstage, isFalse);
      final open = tester.getRect(surface);
      const screen = Rect.fromLTWH(0, 0, 400, 800);
      final t = (open.left - closed.left) / (screen.left - closed.left);
      expect(t, greaterThan(0.01));
      expect(t, lessThan(0.99));
      final expected = Rect.lerp(closed, screen, t)!;
      expect(open.top, moreOrLessEquals(expected.top, epsilon: 1));
      expect(open.right, moreOrLessEquals(expected.right, epsilon: 1));
      expect(open.bottom, moreOrLessEquals(expected.bottom, epsilon: 1));

      // Let go past halfway and it opens fully; back closes it onto the card.
      for (var i = 0; i < 20; i++) {
        await gesture.moveBy(const Offset(0, -20));
        await tester.pump();
      }
      await gesture.up();
      await _settle(tester, ticks: 10);
      expect(tester.getRect(surface), screen);
      await tester.binding.handlePopRoute();
      await _settle(tester, ticks: 10);
      expect(tester.widget<Offstage>(surface).offstage, isTrue);
      expect(tester.getRect(card), closed);
    });
  }

  testWidgets('the closed card scrolls in step with the page', (tester) async {
    tester.view.physicalSize = const Size(400, 700);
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
        child: const MaterialApp(home: DashboardPage()),
      ),
    );
    await _settle(tester);

    final card = find.byType(ClosedProgressCard);
    final neighbour = find.byType(UpcomingEventsTile);
    final page = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;

    // One frame per step: the card must not trail its neighbour in the row.
    for (final offset in [40.0, 90.0, 20.0, 0.0]) {
      page.jumpTo(offset);
      await tester.pump();
      expect(
        tester.getTopLeft(card).dy,
        moreOrLessEquals(tester.getTopLeft(neighbour).dy),
        reason: 'at scroll offset $offset',
      );
    }
  });

  testWidgets('a downward swipe on the closed card is left to the page', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 700);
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
        child: const MaterialApp(home: DashboardPage()),
      ),
    );
    await _settle(tester);
    final card = find.byType(ClosedProgressCard);
    final page = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    page.jumpTo(100);
    await tester.pump();

    await tester.drag(card, const Offset(0, 60));
    await _settle(tester, ticks: 10);

    expect(page.offset, lessThan(100));
    expect(find.text('Weekly Progress'), findsNothing);
  });

  testWidgets('every debug task-section state renders without throwing', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          streakFlameAssetProvider.overrideWithValue('no_rive_in_tests'),
          dashboardDataSourceProvider.overrideWithValue(
            DashboardDummyDataSource(),
          ),
        ],
        child: const MaterialApp(home: DashboardPage()),
      ),
    );
    await _settle(tester);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(DashboardPage)),
    );

    // Fully expand once so the task section is actually built/visible.
    final closedCard = find.byType(ClosedProgressCard);
    await tester.drag(closedCard, const Offset(0, -600));
    await _settle(tester, ticks: 10);

    for (final state in DebugTaskSectionState.values) {
      container.read(debugTaskSectionStateProvider.notifier).state = state;
      await _settle(tester, ticks: 5);
      expect(tester.takeException(), isNull, reason: 'state: $state');
    }
  });
}
