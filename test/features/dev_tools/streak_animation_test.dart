import 'dart:async';

import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_quick_actions.dart';
import 'package:Skolar/features/dev_tools/presentation/streak_animation_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

ProgressStats _statsWithStreak(int streak) => ProgressStats(
  currentStreak: streak,
  tasksCompletedThisWeek: 0,
  tasksPlannedThisWeek: 0,
  focusSecondsThisSemester: 0,
  focusSecondsThisWeek: 0,
  focusSecondsToday: 0,
  dailyCompletions: const [],
);

void main() {
  testWidgets('streak page shows an error state for a bad asset path', (
    tester,
  ) async {
    const bad = 'assets/animations/does_not_exist.riv';
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          progressStatsProvider.overrideWith((_) => _statsWithStreak(3)),
        ],
        child: const MaterialApp(home: StreakAnimationPage(assetPath: bad)),
      ),
    );
    await tester.pumpAndSettle();

    final error = find.byKey(const Key('streak_animation_error'));
    expect(error, findsOneWidget);
    expect(tester.widget<SelectableText>(error).data, contains(bad));
  });

  group('StreakCounter', () {
    Future<void> pump(WidgetTester tester, {required bool revealed}) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: StreakCounter(streak: 42, revealed: revealed)),
          ),
        );

    double opacityOf(WidgetTester tester, Key key) => tester
        .widget<Opacity>(
          find.ancestor(of: find.byKey(key), matching: find.byType(Opacity)),
        )
        .opacity;

    testWidgets('is hidden until revealed', (tester) async {
      await pump(tester, revealed: false);
      await tester.pump(const Duration(seconds: 2));
      expect(opacityOf(tester, const Key('streak_number')), 0);
      final label = tester.widget<AnimatedOpacity>(
        find.ancestor(
          of: find.byKey(const Key('streak_label')),
          matching: find.byType(AnimatedOpacity),
        ),
      );
      expect(label.opacity, 0);
    });

    testWidgets('counts 0 → streak, then fades in "day streak"', (
      tester,
    ) async {
      await pump(tester, revealed: false);
      await pump(tester, revealed: true);
      expect(find.text('0'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 300));
      final mid = int.parse(
        tester.widget<Text>(find.byKey(const Key('streak_number'))).data!,
      );
      expect(mid, greaterThan(0));
      expect(mid, lessThan(42));

      await tester.pump(const Duration(seconds: 1)); // count finishes
      expect(find.text('42'), findsOneWidget);
      await tester.pumpAndSettle(); // label fade
      final label = tester.widget<AnimatedOpacity>(
        find.ancestor(
          of: find.byKey(const Key('streak_label')),
          matching: find.byType(AnimatedOpacity),
        ),
      );
      expect(label.opacity, 1);
      expect(find.text('day streak'), findsOneWidget);
    });

    testWidgets('reports when the label has faded in', (tester) async {
      var shown = 0;
      Widget build(bool revealed) => MaterialApp(
        home: Scaffold(
          body: StreakCounter(
            streak: 5,
            revealed: revealed,
            onLabelShown: () => shown++,
          ),
        ),
      );
      await tester.pumpWidget(build(false));
      await tester.pumpWidget(build(true));
      await tester.pump(const Duration(milliseconds: 1000));
      expect(shown, 0); // count done, label still fading
      await tester.pumpAndSettle();
      expect(shown, 1);
    });
  });

  group('CurrentStreakCounter', () {
    Future<void> pump(
      WidgetTester tester,
      Future<ProgressStats> Function() stats, {
      VoidCallback? onDone,
    }) => tester.pumpWidget(
      ProviderScope(
        overrides: [progressStatsProvider.overrideWith((_) => stats())],
        child: MaterialApp(
          home: Scaffold(
            body: CurrentStreakCounter(revealed: true, onDone: onDone ?? () {}),
          ),
        ),
      ),
    );

    testWidgets('counts to the current streak, as on the dashboard', (
      tester,
    ) async {
      await pump(tester, () async => _statsWithStreak(23));
      await tester.pumpAndSettle();
      expect(find.text('23'), findsOneWidget);
      expect(find.text('7'), findsNothing);
    });

    testWidgets('waits for the streak to load before counting', (tester) async {
      final stats = Completer<ProgressStats>();
      await pump(tester, () => stats.future);
      await tester.pump(const Duration(seconds: 2));
      final number = tester.widget<Opacity>(
        find.ancestor(
          of: find.byKey(const Key('streak_number')),
          matching: find.byType(Opacity),
        ),
      );
      expect(number.opacity, 0);

      stats.complete(_statsWithStreak(4));
      await tester.pumpAndSettle();
      expect(find.text('4'), findsOneWidget);
    });

    testWidgets('says so if the streak cannot be loaded', (tester) async {
      var done = 0;
      await pump(
        tester,
        () async => throw Exception('offline'),
        onDone: () => done++,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('streak_load_error')), findsOneWidget);
      expect(find.byKey(const Key('streak_number')), findsNothing);
      expect(done, 1); // the Continue button can still appear
    });
  });

  group('DashboardQuickActions dev card', () {
    Future<void> pump(WidgetTester tester, {required bool showDevTools}) async {
      tester.view.physicalSize = const Size(3000, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DashboardQuickActions(showDevTools: showDevTools),
          ),
        ),
      );
    }

    testWidgets('is hidden when not in debug mode', (tester) async {
      await pump(tester, showDevTools: false);
      expect(find.text('Subjects'), findsOneWidget);
      expect(find.text('Animation test'), findsNothing);
      expect(find.text('404 test'), findsNothing);
    });

    testWidgets('is shown after the other cards when dev tools are enabled', (
      tester,
    ) async {
      await pump(tester, showDevTools: true);
      expect(find.text('Animation test'), findsOneWidget);
      expect(find.text('404 test'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Animation test')).dx,
        greaterThan(tester.getTopLeft(find.text('Subjects')).dx),
      );
    });
  });
}
