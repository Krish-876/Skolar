import 'dart:async';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/weekly_analysis_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/add_task_sheet.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/weekly_analysis_card.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';

import 'weekly_analysis_test.dart' show day, stats, studyWeek, wed;

/// The closed height of the "All-Round Development" card this replaced,
/// measured from the old widget at the default text size.
const double kOldCardHeight = 350.4;

class _Plan extends DashboardPlanNotifier {
  _Plan(this.tasks);
  final int tasks;

  @override
  Future<DashboardPlan> build() async => DashboardPlan(
    tasks: [
      for (var i = 0; i < tasks; i++)
        DashboardTask(
          id: 't$i',
          title: 'Task $i',
          subject: 'x',
          timerDuration: const Duration(minutes: 25),
        ),
    ],
  );
}

class _World {
  Future<ProgressStats> Function() loadStats = () async => stats({
    day(12, 21): (2, 90),
    day(12, 22): (1, 30),
    day(12, 23): (1, 60),
    day(12, 14): (1, 60),
  });
  Map<int, int>? minutes = studyWeek;
  int tasks = 2;

  List<Override> get overrides => [
    weeklyAnalysisClockProvider.overrideWithValue(() => wed),
    progressStatsProvider.overrideWith((ref) => loadStats()),
    studyMinutesProvider.overrideWith((ref) async => minutes),
    dashboardPlanProvider.overrideWith(() => _Plan(tasks)),
    dashboardDataSourceProvider.overrideWithValue(DashboardDummyDataSource()),
  ];
}

Future<void> _pump(
  WidgetTester tester,
  _World world, {
  double textScale = 1,
  Size? size,
  bool settle = true,
}) async {
  if (size != null) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(
          body: SingleChildScrollView(child: WeeklyAnalysisCard()),
        ),
      ),
      for (final path in [AppRoutes.studyHours, AppRoutes.focusSession])
        GoRoute(
          path: path,
          builder: (_, _) => Scaffold(body: Text('screen $path')),
        ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: world.overrides,
      child: MaterialApp.router(
        routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
}

double _height(WidgetTester tester) =>
    tester.getSize(find.byType(WeeklyAnalysisCard)).height;

LineChart _chart(WidgetTester tester) =>
    tester.widget<LineChart>(find.byType(LineChart));

void main() {
  testWidgets('the week: total, best day, insight, line and target', (
    tester,
  ) async {
    await _pump(tester, _World());
    expect(find.text('Weekly analysis'), findsOneWidget);
    expect(find.text('Hours'), findsOneWidget);
    expect(find.text('3 h this week'), findsOneWidget);
    expect(find.text('Best day: Monday'), findsOneWidget);
    expect(
      find.text("You're right on track with your target so far."),
      findsOneWidget,
    );

    final bars = _chart(tester).data.lineBarsData;
    expect(bars, hasLength(2));
    // Up to today only: Mon, Tue, Wed. Future days are blank, not zero.
    expect(bars[0].spots.map((s) => s.x), [0, 1, 2]);
    expect(bars[0].preventCurveOverShooting, isTrue);
    expect(bars[0].belowBarData.show, isTrue);
    // The target is dashed and covers the whole week.
    expect(bars[1].dashArray, isNotNull);
    expect(bars[1].spots, hasLength(7));
    expect(_chart(tester).data.minY, 0);
  });

  testWidgets('no hours saved: no target line, and "Set your study hours"', (
    tester,
  ) async {
    final w = _World()..minutes = null;
    await _pump(tester, w);
    expect(_chart(tester).data.lineBarsData, hasLength(1));
    await tester.tap(find.text('Set your study hours'));
    await tester.pumpAndSettle();
    expect(find.text('screen ${AppRoutes.studyHours}'), findsOneWidget);
  });

  testWidgets('no tasks today: "Add a task for today" opens the add sheet', (
    tester,
  ) async {
    final w = _World()..tasks = 0;
    await _pump(tester, w);
    await tester.tap(find.text('Add a task for today'));
    await tester.pumpAndSettle();
    expect(find.byType(AddTaskSheet), findsOneWidget);
  });

  testWidgets('otherwise: "Start a focus session"', (tester) async {
    await _pump(tester, _World());
    await tester.tap(find.text('Start a focus session'));
    await tester.pumpAndSettle();
    expect(find.text('screen ${AppRoutes.focusSession}'), findsOneWidget);
  });

  testWidgets('switching to Sessions re-draws the same chart', (tester) async {
    await _pump(tester, _World());
    await tester.tap(find.text('Hours'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sessions').last);
    await tester.pumpAndSettle();

    expect(find.text('4 sessions this week'), findsOneWidget);
    final bars = _chart(tester).data.lineBarsData;
    expect(bars, hasLength(1)); // Sessions has no target
    expect(bars[0].spots.map((s) => s.y), [2, 1, 1]);
    expect(
      find.textContaining('more than the same days last week'),
      findsOneWidget,
    );
  });

  testWidgets('loading shows a spinner, never a line', (tester) async {
    final gate = Completer<ProgressStats>();
    final w = _World()..loadStats = () => gate.future;
    await _pump(tester, w, settle: false);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(LineChart), findsNothing);
    expect(_height(tester), closeTo(kOldCardHeight, 0.5));
    gate.complete(stats({}));
    await tester.pumpAndSettle();
  });

  testWidgets('error: a message and Retry that reloads', (tester) async {
    var calls = 0;
    final w = _World()
      ..loadStats = () async {
        calls++;
        if (calls == 1) throw Exception('offline');
        return stats({day(12, 21): (1, 60)});
      };
    await _pump(tester, w);
    expect(find.text("We couldn't load your week."), findsOneWidget);
    expect(find.byType(LineChart), findsNothing);
    expect(_height(tester), closeTo(kOldCardHeight, 0.5));

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.byType(LineChart), findsOneWidget);
  });

  testWidgets('no data yet: a message, no flat line', (tester) async {
    final w = _World()..loadStats = () async => stats({});
    await _pump(tester, w);
    expect(find.textContaining('No study logged yet'), findsOneWidget);
    expect(find.byType(LineChart), findsNothing);
    expect(find.text('Start a focus session'), findsOneWidget);
    expect(_height(tester), closeTo(kOldCardHeight, 0.5));
  });

  testWidgets('same closed height as the old card', (tester) async {
    await _pump(tester, _World());
    expect(_height(tester), closeTo(kOldCardHeight, 0.5));
  });

  testWidgets('screen readers get the whole week in one label', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, _World());
    expect(
      find.bySemanticsLabel(
        RegExp(
          r'^Weekly analysis, Hours\. 3 h this week\. Monday: 1 h 30 min, target 1 h\.',
        ),
      ),
      findsOneWidget,
    );
    handle.dispose();
  });

  group('360 px wide with large text', () {
    final cases = <String, _World Function()>{
      'the week': _World.new,
      'no hours': () => _World()..minutes = null,
      'no data': () => _World()..loadStats = () async => stats({}),
      'error': () => _World()..loadStats = () async => throw Exception('x'),
    };
    for (final c in cases.entries) {
      testWidgets(c.key, (tester) async {
        await _pump(
          tester,
          c.value(),
          textScale: 2,
          size: const Size(360, 740),
        );
        expect(tester.takeException(), isNull);
        expect(find.byType(WeeklyAnalysisCard), findsOneWidget);
      });
    }
  });
}
