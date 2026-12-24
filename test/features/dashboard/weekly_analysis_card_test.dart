import 'dart:async';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/core/widgets/app_loader.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/weekly_analysis_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/weekly_analysis_card.dart';
import 'package:Skolar/features/profile/domain/cgpa_target.dart';
import 'package:Skolar/features/profile/presentation/providers/cgpa_target_provider.dart';

import '../profile/cgpa_fakes.dart';

import 'weekly_analysis_test.dart' show day, stats, wed;

Future<void> _pump(
  WidgetTester tester,
  Future<ProgressStats> Function() load, {
  double textScale = 1,
  Size? size,
  bool settle = true,
  StudentCgpa? cgpa,
}) async {
  if (size != null) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        weeklyAnalysisClockProvider.overrideWithValue(() => wed),
        progressStatsProvider.overrideWith((ref) => load()),
        cgpaTargetRepositoryProvider.overrideWithValue(
          FakeCgpaRepository(target: cgpa, semesterCredits: 20),
        ),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const Scaffold(
          body: SingleChildScrollView(child: WeeklyAnalysisCard()),
        ),
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
}

const _cgpa = StudentCgpa(
  currentCgpa: 8.6,
  creditsCompleted: 80,
  targetCgpa: 8.75,
);

Future<ProgressStats> _week() async =>
    stats({day(12, 21): (2, 90), day(12, 22): (1, 30), day(12, 23): (1, 60)});

void main() {
  testWidgets('shows the total, best day and a line up to today', (
    tester,
  ) async {
    await _pump(tester, _week);
    expect(find.text('Weekly analysis'), findsOneWidget);
    expect(find.text('Focus time'), findsOneWidget);
    expect(find.text('3 h this week'), findsOneWidget);
    expect(find.textContaining('Best day'), findsNothing);
    final bar = tester
        .widget<LineChart>(find.byType(LineChart))
        .data
        .lineBarsData
        .single;
    expect(bar.spots.map((s) => s.x), [0, 1, 2]); // future days blank
    expect(bar.belowBarData.show, isTrue);

    // Today (Wednesday, index 2) has the white-ringed dot.
    FlDotCirclePainter dot(int i) =>
        bar.dotData.getDotPainter(bar.spots[i], 0, bar, i)
            as FlDotCirclePainter;
    expect(dot(2).strokeColor, Colors.white);
    expect(dot(0).strokeColor, isNot(Colors.white));
    expect(dot(1).strokeColor, isNot(Colors.white));

    // Monday (1 h 30 min) is the best day: a faint dashed guide line.
    final guide = tester
        .widget<LineChart>(find.byType(LineChart))
        .data
        .extraLinesData
        .verticalLines
        .single;
    expect(guide.x, 0);
    expect(guide.dashArray, isNotNull);
    expect(guide.color!.a, lessThan(0.3));
  });

  testWidgets('switching to Sessions', (tester) async {
    await _pump(tester, _week);
    await tester.tap(find.text('Focus time'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sessions').last);
    await tester.pumpAndSettle();
    expect(find.text('4 sessions this week'), findsOneWidget);
  });

  testWidgets('loading shows a spinner, not a line', (tester) async {
    final gate = Completer<ProgressStats>();
    await _pump(tester, () => gate.future, settle: false);
    await tester.pump();
    expect(find.byType(AppLoader), findsOneWidget);
    expect(find.byType(LineChart), findsNothing);
    gate.complete(stats({}));
    await tester.pumpAndSettle();
  });

  testWidgets('nothing logged this week says so', (tester) async {
    await _pump(tester, () async => stats({}));
    expect(find.textContaining('Nothing logged yet this week'), findsOneWidget);
  });

  testWidgets('an error says so', (tester) async {
    await _pump(tester, () async => throw Exception('offline'));
    expect(find.textContaining("We couldn't load your week"), findsOneWidget);
  });

  testWidgets('keeps the old card body height', (tester) async {
    await _pump(tester, _week);
    final body = find.ancestor(
      of: find.byType(LineChart),
      matching: find.byWidgetPredicate(
        (w) => w is SizedBox && w.height == kWeeklyAnalysisBodyHeight,
      ),
    );
    expect(body, findsOneWidget);
  });

  testWidgets('360 px wide with large text', (tester) async {
    await _pump(
      tester,
      _week,
      textScale: 2,
      size: const Size(360, 740),
      cgpa: _cgpa,
    );
    expect(tester.takeException(), isNull);
    expect(find.text('CGPA 8.60'), findsOneWidget);
  });

  group('current CGPA', () {
    final badge = find.byKey(const ValueKey('weekly-analysis-cgpa'));

    testWidgets('sits at the right edge of the summary line', (tester) async {
      await _pump(tester, _week, cgpa: _cgpa, size: const Size(400, 800));
      expect(find.text('CGPA 8.60'), findsOneWidget);
      final summary = tester.getRect(find.text('3 h this week'));
      final cgpa = tester.getRect(badge);
      final card = tester.getRect(find.byType(WeeklyAnalysisCard));
      expect(cgpa.center.dy, moreOrLessEquals(summary.center.dy, epsilon: 1));
      expect(cgpa.left, greaterThan(summary.right));
      expect(card.right - cgpa.right, lessThan(24));
    });

    testWidgets('hidden with no CGPA target', (tester) async {
      await _pump(tester, _week);
      expect(badge, findsNothing);
      expect(find.text('3 h this week'), findsOneWidget);
    });

    testWidgets('hidden with no credits completed', (tester) async {
      await _pump(
        tester,
        _week,
        cgpa: const StudentCgpa(
          currentCgpa: null,
          creditsCompleted: 0,
          targetCgpa: 9,
        ),
      );
      expect(badge, findsNothing);
    });

    testWidgets('shown when nothing is logged this week', (tester) async {
      await _pump(tester, () async => stats({}), cgpa: _cgpa);
      expect(badge, findsOneWidget);
    });
  });
}
