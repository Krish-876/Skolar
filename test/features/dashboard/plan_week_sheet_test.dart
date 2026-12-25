import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/widgets/app_loader.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/routing/app_shell.dart' show kDockInset;
import 'package:Skolar/features/dashboard/domain/entities/week_plan.dart';
import 'package:Skolar/features/dashboard/domain/repositories/week_plan_repository.dart';
import 'package:Skolar/features/dashboard/domain/entities/student_goal.dart';
import 'package:Skolar/features/dashboard/presentation/providers/student_goals_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/week_plan_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_quick_actions.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/plan_week_sheet.dart';

import 'week_plan_fixtures.dart';

class _World {
  final repo = FakeWeekPlanRepository();
  final goals = FakeStudentGoalsRepository();
  var ids = 0;
  var refreshes = 0;
  var syncs = 0;
  bool synced = true;

  List<Override> get overrides => [
    weekPlanSyncProvider.overrideWithValue(() async {
      syncs++;
      return synced;
    }),
    weekPlanRepositoryProvider.overrideWithValue(repo),
    studentGoalsRepositoryProvider.overrideWithValue(goals),
    weekPlanClockProvider.overrideWithValue(
      () => DateTime(2026, 12, 22, 21, 5),
    ),
    weekPlanIdProvider.overrideWithValue(() => 'req-${++ids}'),
    weekPlanAfterSaveProvider.overrideWithValue(() async => refreshes++),
  ];
}

Future<void> _pump(
  WidgetTester tester,
  _World world, {
  double textScale = 1,
  Size? size,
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
          body: Center(child: DashboardQuickActions(showDevTools: false)),
        ),
      ),
      for (final path in [AppRoutes.studyHours, AppRoutes.subjects])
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
}

/// Taps "Plan my week" and lets the preview finish.
Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.text('Plan my week'));
  await tester.pumpAndSettle();
}

Finder _inSheet(Finder f) =>
    find.descendant(of: find.byType(PlanWeekSheet), matching: f);

Future<void> _tapInSheet(WidgetTester tester, String text) async {
  final f = _inSheet(find.text(text));
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows a loading state while planning', (tester) async {
    final w = _World()..repo.gate = Completer<void>();
    await _pump(tester, w);
    await tester.tap(find.text('Plan my week'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Planning your week…'), findsOneWidget);
    expect(find.byType(AppLoader), findsOneWidget);
    w.repo.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Planning your week…'), findsNothing);
  });

  testWidgets('on_track preview: days, minutes, reasons, own tasks, changes', (
    tester,
  ) async {
    final w = _World();
    await _pump(tester, w);
    await _open(tester);

    expect(w.repo.calls.single.dryRun, isTrue);
    expect(find.text(statusMessage(WeekPlanStatus.onTrack)), findsOneWidget);
    expect(find.text('TODAY · TUE 22 DEC'), findsOneWidget);
    expect(find.text('TOMORROW · WED 23 DEC'), findsOneWidget);
    expect(find.text('Graphs: BFS'), findsOneWidget);
    expect(find.text('45 min'), findsOneWidget);
    expect(find.text('1 h'), findsOneWidget);
    expect(find.text('CS F211 Midsem is in 5 days'), findsNWidgets(2));
    expect(find.text('Lab record'), findsOneWidget);
    expect(find.text('Your task'), findsOneWidget); // only the student's
    expect(find.text('Nothing planned'), findsOneWidget);
    expect(find.text('• 2 new tasks added'), findsOneWidget);
    expect(find.text('• 1 task moved to another day'), findsOneWidget);
    expect(find.text('• 1 task removed'), findsOneWidget);
    expect(_inSheet(find.text('Use this plan')), findsOneWidget);
  });

  testWidgets('at_risk preview', (tester) async {
    final w = _World()..repo.onPreview = () => plan(status: 'at_risk');
    await _pump(tester, w);
    await _open(tester);
    expect(find.text(statusMessage(WeekPlanStatus.atRisk)), findsOneWidget);
    expect(_inSheet(find.text('Use this plan')), findsOneWidget);
  });

  testWidgets('needs_hours links to study hours and cannot be saved', (
    tester,
  ) async {
    final w = _World()
      ..repo.onPreview = () => plan(
        status: 'needs_hours',
        days: {'2026-12-22': []},
        changes: emptyChanges,
      );
    await _pump(tester, w);
    await _open(tester);
    expect(find.text(statusMessage(WeekPlanStatus.needsHours)), findsOneWidget);
    expect(find.text('Use this plan'), findsNothing);
    expect(find.textContaining('already up to date'), findsNothing);

    await _tapInSheet(tester, 'Set study hours');
    expect(find.text('screen ${AppRoutes.studyHours}'), findsOneWidget);
  });

  testWidgets('needs_topics lists exams and links to Subjects', (tester) async {
    final w = _World()
      ..repo.onPreview = () => plan(
        status: 'needs_topics',
        days: {
          '2026-12-22': [
            taskJson('s1', '2026-12-22', 'Lab record', 30, source: 'student'),
          ],
        },
        changes: emptyChanges,
        examsWithoutTopics: [
          {
            'user_subject_id': 'us-1',
            'subject': 'Operating Systems',
            'exam_type': 'midsem',
            'exam_date': '2027-01-05',
          },
          {
            'user_subject_id': 'us-2',
            'subject': 'Microeconomics',
            'exam_type': 'compre',
            'exam_date': '2027-01-12',
          },
        ],
      );
    await _pump(tester, w);
    await _open(tester);
    expect(
      find.text(statusMessage(WeekPlanStatus.needsTopics)),
      findsOneWidget,
    );
    expect(find.text('Operating Systems · Midsem on 5 Jan'), findsOneWidget);
    expect(find.text('Microeconomics · Compre on 12 Jan'), findsOneWidget);
    expect(find.text('Your task'), findsOneWidget);

    await _tapInSheet(tester, 'Add topics in Subjects');
    expect(find.text('screen ${AppRoutes.subjects}'), findsOneWidget);
  });

  testWidgets('infeasible shows options as information only', (tester) async {
    final w = _World()
      ..repo.onPreview = () => plan(
        status: 'infeasible',
        options: [
          {'kind': 'more_minutes', 'extra_minutes_per_day': 30},
          {
            'kind': 'skip_optional',
            'topic_ids': ['x'],
            'topics': ['Tries', 'Segment trees'],
          },
          {
            'kind': 'move_date',
            'days': 2,
            'topic_ids': ['y'],
            'topics': ['Heaps'],
          },
        ],
      );
    await _pump(tester, w);
    await _open(tester);
    expect(find.text(statusMessage(WeekPlanStatus.infeasible)), findsOneWidget);
    expect(
      find.text(
        '• More minutes: about 30 more minutes on each study day would make '
        'it fit.',
      ),
      findsOneWidget,
    );
    expect(
      find.text('• Leave out optional topics: Tries, Segment trees.'),
      findsOneWidget,
    );
    expect(find.text('• Give Heaps 2 more days.'), findsOneWidget);
    expect(
      find.text('These are only ideas. Nothing changes unless you change it.'),
      findsOneWidget,
    );
    // Nothing was saved or changed by showing them.
    expect(w.repo.calls.where((c) => !c.dryRun), isEmpty);

    await _tapInSheet(tester, 'Change study hours');
    expect(find.text('screen ${AppRoutes.studyHours}'), findsOneWidget);
    expect(w.repo.calls.where((c) => !c.dryRun), isEmpty);
  });

  group('latest safe start', () {
    Map<String, dynamic> startBy(String date) => {
      'date': date,
      'limited_by': {'label': 'DSA Quiz 1', 'date': '2027-01-06'},
    };
    const later =
        'Your dated work can wait until Thu 31 Dec. Start after that and '
        'DSA Quiz 1 is at risk. This relies on the time estimates.';
    const today = 'Your dated work needs study time from today.';

    testWidgets('a later day: how long it can wait and what is at risk', (
      tester,
    ) async {
      final w = _World()
        ..repo.onPreview = () => plan(startBy: startBy('2026-12-31'));
      await _pump(tester, w);
      await _open(tester);
      expect(_inSheet(find.text(later)), findsOneWidget);
      expect(find.text(today), findsNothing);
    });

    testWidgets('today: it needs study time from today', (tester) async {
      final w = _World()
        ..repo.onPreview = () => plan(startBy: startBy('2026-12-22'));
      await _pump(tester, w);
      await _open(tester);
      expect(_inSheet(find.text(today)), findsOneWidget);
      expect(find.textContaining('can wait until'), findsNothing);
    });

    testWidgets('null: nothing is shown', (tester) async {
      final w = _World();
      await _pump(tester, w);
      await _open(tester);
      expect(find.text(today), findsNothing);
      expect(find.textContaining('can wait until'), findsNothing);
      expect(find.textContaining('time estimates'), findsNothing);
    });

    test('parsing: missing or malformed start_by is null, never an error', () {
      expect(plan().startBy, isNull);
      expect(plan(startBy: {'date': 'soon'}).startBy, isNull);
      expect(plan(startBy: {'date': '2026-12-31'}).startBy, isNull);
      final s = plan(startBy: startBy('2026-12-31')).startBy!;
      expect(s.date, '2026-12-31');
      expect(s.limitedByLabel, 'DSA Quiz 1');
      expect(s.limitedByDate, '2027-01-06');
    });

    test('an unnamed date still reads as a sentence', () {
      final p = plan(
        startBy: {
          'date': '2026-12-31',
          'limited_by': {'label': '', 'date': '2027-01-06'},
        },
      );
      expect(
        startByMessage(p),
        'Your dated work can wait until Thu 31 Dec. Start after that and some '
        'of your dated work is at risk. This relies on the time estimates.',
      );
    });
  });

  testWidgets('behind_weeks says what moved, without guilt', (tester) async {
    final w = _World()
      ..repo.onPreview = () =>
          plan(status: 'at_risk', behindWeeks: {'DSA': 1, 'Web dev': 2});
    await _pump(tester, w);
    await _open(tester);
    expect(find.text('We moved your DSA plan by 1 week.'), findsOneWidget);
    expect(find.text('We moved your Web dev plan by 2 weeks.'), findsOneWidget);
    for (final word in ['behind', 'failed', 'should have', 'missed']) {
      expect(find.textContaining(word), findsNothing, reason: word);
    }
  });

  testWidgets('nothing to change: already up to date, no save button', (
    tester,
  ) async {
    final w = _World()..repo.onPreview = () => plan(changes: emptyChanges);
    await _pump(tester, w);
    await _open(tester);
    expect(
      find.text('Your week is already up to date. Nothing needs to change.'),
      findsOneWidget,
    );
    expect(find.text('Use this plan'), findsNothing);
  });

  testWidgets('Use this plan saves with the same request_id and refreshes', (
    tester,
  ) async {
    final w = _World();
    await _pump(tester, w);
    await _open(tester);
    await _tapInSheet(tester, 'Use this plan');

    expect(w.repo.calls.map((c) => c.dryRun), [true, false]);
    expect(w.repo.calls.map((c) => c.requestId).toSet(), {'req-1'});
    expect(
      find.text('Your week is saved. Your tasks for today are updated.'),
      findsOneWidget,
    );
    expect(find.textContaining('changed while saving'), findsNothing);
    expect(w.refreshes, 1);

    await _tapInSheet(tester, 'Done');
    expect(find.byType(PlanWeekSheet), findsNothing);
  });

  testWidgets('a saved plan that differs is shown instead of the preview', (
    tester,
  ) async {
    final w = _World()
      ..repo.onSave = () => plan(
        saved: true,
        dryRun: false,
        days: {
          '2026-12-22': [taskJson('a1', '2026-12-22', 'Graphs: BFS', 30)],
        },
        changes: {
          ...emptyChanges,
          'added': ['a1'],
          'skipped': ['a2'],
        },
      );
    await _pump(tester, w);
    await _open(tester);
    expect(find.text('Graphs: DFS'), findsOneWidget);
    await _tapInSheet(tester, 'Use this plan');

    expect(
      find.text(
        'A few things changed while saving, so this is the plan that was '
        'saved.',
      ),
      findsOneWidget,
    );
    expect(find.text('Graphs: DFS'), findsNothing);
    expect(find.text('30 min'), findsOneWidget);
    expect(
      find.text('• 1 task you finished while saving kept as done'),
      findsOneWidget,
    );
  });

  testWidgets('double taps open one sheet and save once', (tester) async {
    final w = _World();
    await _pump(tester, w);
    await tester.tap(find.text('Plan my week'));
    await tester.tap(find.text('Plan my week'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.byType(PlanWeekSheet), findsOneWidget);
    expect(w.repo.calls, hasLength(1));

    w.repo.gate = Completer<void>();
    final button = _inSheet(find.text('Use this plan'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    // The button is now busy and cannot be tapped again.
    expect(find.text('Use this plan'), findsNothing);
    final busy = tester.widget<ChunkyButton>(
      _inSheet(find.byType(ChunkyButton)),
    );
    expect(busy.label, 'Saving…');
    expect(busy.onTap, isNull);
    await tester.tap(_inSheet(find.byType(ChunkyButton)), warnIfMissed: false);
    w.repo.gate!.complete();
    await tester.pumpAndSettle();
    expect(w.repo.calls.where((c) => !c.dryRun), hasLength(1));
  });

  for (final kind in WeekPlanErrorKind.values) {
    testWidgets('preview error ${kind.name} has its own message and a retry', (
      tester,
    ) async {
      final w = _World()..repo.onPreview = () => failWith(kind);
      await _pump(tester, w);
      await _open(tester);
      expect(
        find.text(weekPlanErrorMessage(kind, saving: false)),
        findsOneWidget,
      );
      final retryLabel = switch (kind) {
        WeekPlanErrorKind.conflict => 'Preview again',
        WeekPlanErrorKind.unsyncedCompletions => 'Retry',
        _ => 'Try again',
      };
      w.repo.onPreview = () => plan();
      await _tapInSheet(tester, retryLabel);
      expect(find.text('Graphs: BFS'), findsOneWidget);
      expect(w.repo.calls.every((c) => c.dryRun), isTrue);
    });

    testWidgets('save error ${kind.name} is never shown as saved', (
      tester,
    ) async {
      final w = _World()..repo.onSave = () => failWith(kind);
      await _pump(tester, w);
      await _open(tester);
      await _tapInSheet(tester, 'Use this plan');
      expect(
        find.text(weekPlanErrorMessage(kind, saving: true)),
        findsOneWidget,
      );
      expect(find.textContaining('Your week is saved'), findsNothing);
      expect(find.text('Graphs: BFS'), findsOneWidget); // preview stays
      expect(w.refreshes, 0);
    });
  }

  test('each error kind has its own message', () {
    for (final saving in [false, true]) {
      final all = {
        for (final k in WeekPlanErrorKind.values)
          weekPlanErrorMessage(k, saving: saving),
      };
      expect(all, hasLength(WeekPlanErrorKind.values.length));
    }
  });

  testWidgets('409 on save offers a new preview with a new request_id', (
    tester,
  ) async {
    final w = _World()
      ..repo.onSave = () => failWith(WeekPlanErrorKind.conflict);
    await _pump(tester, w);
    await _open(tester);
    await _tapInSheet(tester, 'Use this plan');
    expect(
      find.text(weekPlanErrorMessage(WeekPlanErrorKind.conflict, saving: true)),
      findsOneWidget,
    );
    await _tapInSheet(tester, 'Preview again');
    expect(w.repo.calls.last.dryRun, isTrue);
    expect(w.repo.calls.last.requestId, 'req-2');
    expect(_inSheet(find.text('Use this plan')), findsOneWidget);
  });

  testWidgets('a save the server did not make says nothing changed', (
    tester,
  ) async {
    final w = _World()..repo.onSave = () => plan(saved: false, dryRun: false);
    await _pump(tester, w);
    await _open(tester);
    await _tapInSheet(tester, 'Use this plan');
    expect(find.textContaining("We couldn't save this plan"), findsOneWidget);
    expect(find.textContaining('Your week is saved'), findsNothing);
    expect(w.refreshes, 0);
  });

  for (final (label, scale, size) in [
    ('phone size', 1.0, const Size(400, 800)),
    ('360 px with large text', 2.0, const Size(360, 740)),
  ]) {
    testWidgets('the button stays clear of the nav dock ($label)', (
      tester,
    ) async {
      final w = _World();
      await _pump(tester, w, textScale: scale, size: size);
      await _open(tester);
      final button = _inSheet(find.text('Use this plan'));
      final bottom = tester.getBottomLeft(button).dy;
      expect(bottom, lessThanOrEqualTo(size.height - kDockInset));
      expect(tester.takeException(), isNull);
    });
  }

  group('360 px wide with large text', () {
    final cases = <String, WeekPlan Function()>{
      'on_track': () => plan(),
      'at_risk': () => plan(status: 'at_risk', behindWeeks: {'DSA': 1}),
      'needs_hours': () => plan(
        status: 'needs_hours',
        days: {'2026-12-22': []},
        changes: emptyChanges,
      ),
      'needs_topics': () => plan(
        status: 'needs_topics',
        changes: emptyChanges,
        examsWithoutTopics: [
          {
            'subject': 'Principles of Programming Languages',
            'exam_type': 'midsem',
            'exam_date': '2027-01-05',
          },
        ],
      ),
      'infeasible': () => plan(
        status: 'infeasible',
        options: [
          {'kind': 'more_minutes', 'extra_minutes_per_day': 45},
          {
            'kind': 'move_date',
            'days': 3,
            'topics': ['Dynamic programming on trees'],
          },
        ],
      ),
    };
    for (final c in cases.entries) {
      testWidgets(c.key, (tester) async {
        final w = _World()..repo.onPreview = c.value;
        await _pump(tester, w, textScale: 2, size: const Size(360, 740));
        await _open(tester);
        expect(tester.takeException(), isNull);
        expect(find.byType(PlanWeekSheet), findsOneWidget);
      });
    }

    testWidgets('saving and an error banner', (tester) async {
      final w = _World()
        ..repo.onSave = () => failWith(WeekPlanErrorKind.timeout);
      await _pump(tester, w, textScale: 2, size: const Size(360, 740));
      await _open(tester);
      await _tapInSheet(tester, 'Use this plan');
      expect(tester.takeException(), isNull);
      expect(
        find.text(
          weekPlanErrorMessage(WeekPlanErrorKind.timeout, saving: true),
        ),
        findsOneWidget,
      );
    });
  });

  group('unsynced task completions', () {
    testWidgets('preview: says so with Retry, and does not plan', (
      tester,
    ) async {
      final w = _World()..synced = false;
      await _pump(tester, w);
      await _open(tester);

      expect(
        _inSheet(
          find.text(
            weekPlanErrorMessage(
              WeekPlanErrorKind.unsyncedCompletions,
              saving: false,
            ),
          ),
        ),
        findsOneWidget,
      );
      expect(w.repo.calls, isEmpty);

      w.synced = true;
      await _tapInSheet(tester, 'Retry');
      expect(w.syncs, 2);
      expect(w.repo.calls.single.dryRun, isTrue);
      expect(find.text('Graphs: BFS'), findsOneWidget);
    });

    testWidgets('save: says so with Retry, and does not save', (tester) async {
      final w = _World();
      await _pump(tester, w);
      await _open(tester);
      w.synced = false;
      await _tapInSheet(tester, 'Use this plan');

      expect(
        _inSheet(
          find.text(
            weekPlanErrorMessage(
              WeekPlanErrorKind.unsyncedCompletions,
              saving: true,
            ),
          ),
        ),
        findsOneWidget,
      );
      expect(w.repo.calls.where((c) => !c.dryRun), isEmpty);
      expect(find.text('Graphs: BFS'), findsOneWidget); // preview stays

      w.synced = true;
      await _tapInSheet(tester, 'Retry');
      expect(w.repo.calls.where((c) => !c.dryRun), hasLength(1));
      expect(w.refreshes, 1);
    });
  });
  group('weekly goals', () {
    testWidgets('no goals: an invitation and an add button', (tester) async {
      final w = _World();
      await _pump(tester, w);
      await _open(tester);
      expect(_inSheet(find.text('WEEKLY GOALS')), findsOneWidget);
      expect(_inSheet(find.text('Add a weekly goal')), findsOneWidget);
      expect(find.text(statusMessage(WeekPlanStatus.onTrack)), findsOneWidget);
    });

    testWidgets('adding a goal saves it and plans again', (tester) async {
      final w = _World();
      await _pump(tester, w);
      await _open(tester);
      expect(w.repo.calls, hasLength(1));

      await _tapInSheet(tester, 'Add a weekly goal');
      await tester.enterText(find.byKey(const Key('goal_title')), ' Research ');
      await tester.enterText(find.byKey(const Key('goal_minutes')), '180');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(w.goals.saved.single.title, 'Research');
      expect(w.goals.saved.single.weeklyMinutes, 180);
      expect(w.goals.saved.single.id, isNull);
      expect(_inSheet(find.text('Research')), findsOneWidget);
      expect(_inSheet(find.text('3 h a week')), findsOneWidget);
      // A new preview (dry run, new request_id); nothing saved.
      expect(w.repo.calls, hasLength(2));
      expect(w.repo.calls.last.dryRun, isTrue);
      expect(w.repo.calls.last.requestId, isNot(w.repo.calls.first.requestId));
    });

    testWidgets('the goal form checks the name and minutes', (tester) async {
      final w = _World();
      await _pump(tester, w);
      await _open(tester);
      await _tapInSheet(tester, 'Add a weekly goal');

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Give it a name.'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('goal_title')), 'Reading');
      await tester.enterText(find.byKey(const Key('goal_minutes')), '10');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Minutes a week must be 15 to 3000.'), findsOneWidget);
      expect(w.goals.saved, isEmpty);

      w.goals.fail = const StudentGoalException(
        StudentGoalErrorKind.duplicateTitle,
      );
      await tester.enterText(find.byKey(const Key('goal_minutes')), '60');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(
        find.text('You already have a goal with this name.'),
        findsOneWidget,
      );
      expect(w.repo.calls, hasLength(1)); // no new plan
    });

    testWidgets('editing and removing a goal', (tester) async {
      final w = _World();
      w.goals.goals.add(
        const StudentGoal(id: 'g1', title: 'Research', weeklyMinutes: 180),
      );
      await _pump(tester, w);
      await _open(tester);
      expect(_inSheet(find.text('3 h a week')), findsOneWidget);

      await tester.tap(_inSheet(find.byKey(const ValueKey('goal_g1'))));
      await tester.pumpAndSettle();
      expect(find.text('Edit weekly goal'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('goal_minutes')), '90');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(w.goals.saved.single.id, 'g1');
      expect(_inSheet(find.text('1 h 30 min a week')), findsOneWidget);
      expect(w.repo.calls, hasLength(2));

      await tester.tap(_inSheet(find.byKey(const ValueKey('goal_g1'))));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Remove'));
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(find.text('Remove this goal?'), findsOneWidget);
      await tester.tap(find.text('Remove').last);
      await tester.pumpAndSettle();
      expect(w.goals.removed, ['g1']);
      expect(_inSheet(find.text('Research')), findsNothing);
      expect(w.repo.calls, hasLength(3));
    });

    testWidgets('a goal that did not fit says so in plain words', (
      tester,
    ) async {
      final w = _World()
        ..goals.goals.add(
          const StudentGoal(id: 'g1', title: 'Research', weeklyMinutes: 600),
        )
        ..repo.onPreview = () => plan(
          warnings: [
            {
              'code': 'goal_minimum_short',
              'goal_id': 'g1',
              'goal': 'Research',
              'minutes_short': 420,
            },
          ],
        );
      await _pump(tester, w);
      await _open(tester);
      expect(
        _inSheet(
          find.text(
            "Research: 7 h of this goal's weekly time didn't fit in the next "
            '7 days. Add study time or lower the goal.',
          ),
        ),
        findsOneWidget,
      );
    });

    testWidgets('infeasible: pausing the minimums is an idea, never done', (
      tester,
    ) async {
      final w = _World()
        ..goals.goals.add(
          const StudentGoal(id: 'g1', title: 'Research', weeklyMinutes: 600),
        )
        ..repo.onPreview = () => plan(
          status: 'infeasible',
          options: [
            {
              'kind': 'pause_goal_minimums',
              'goal_ids': ['g1'],
              'goals': ['Research'],
            },
          ],
        );
      await _pump(tester, w);
      await _open(tester);
      expect(
        _inSheet(
          find.text(
            "• Pause your weekly goals: without the time set aside for "
            "Research, everything else would fit. Nova won't do this for "
            'you. Pause, change or remove a goal under Weekly goals.',
          ),
        ),
        findsOneWidget,
      );
      expect(w.goals.removed, isEmpty);
      expect(w.goals.saved, isEmpty);
      expect(w.repo.calls.where((c) => !c.dryRun), isEmpty);
    });

    testWidgets('needs_topics with goals says the week holds the goals', (
      tester,
    ) async {
      final w = _World()
        ..goals.goals.add(
          const StudentGoal(id: 'g1', title: 'Research', weeklyMinutes: 180),
        )
        ..repo.onPreview = () => plan(status: 'needs_topics');
      await _pump(tester, w);
      await _open(tester);
      expect(
        find.text(
          'There are no study topics to plan yet, so this week has time for '
          "your weekly goals. Add topics and we'll plan them too.",
        ),
        findsOneWidget,
      );
      expect(_inSheet(find.text('Use this plan')), findsOneWidget);
    });

    testWidgets(
      'a paused goal is listed as Paused; Resume and Pause plan again',
      (tester) async {
        final w = _World()
          ..goals.goals.addAll(const [
            StudentGoal(id: 'g1', title: 'Research', weeklyMinutes: 180),
            StudentGoal(
              id: 'g2',
              title: 'Reading',
              weeklyMinutes: 90,
              paused: true,
            ),
          ]);
        await _pump(tester, w);
        await _open(tester);
        expect(
          _inSheet(find.byKey(const ValueKey('goal_paused_g2'))),
          findsOne,
        );
        expect(
          _inSheet(find.byKey(const ValueKey('goal_paused_g1'))),
          findsNothing,
        );
        expect(_inSheet(find.text('1 h 30 min a week')), findsOneWidget);

        // Resume the paused one.
        await tester.tap(_inSheet(find.byKey(const ValueKey('goal_g2'))));
        await tester.pumpAndSettle();
        expect(
          find.text('Paused: Nova plans no time for it until you resume it.'),
          findsOneWidget,
        );
        expect(find.text('Pause'), findsNothing);
        await tester.ensureVisible(find.text('Resume'));
        await tester.tap(find.text('Resume'));
        await tester.pumpAndSettle();
        expect(w.goals.resumed, ['g2']);
        expect(_inSheet(find.text('Paused')), findsNothing);
        expect(w.repo.calls, hasLength(2));

        // Pause the other.
        await tester.tap(_inSheet(find.byKey(const ValueKey('goal_g1'))));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Pause'));
        await tester.tap(find.text('Pause'));
        await tester.pumpAndSettle();
        expect(w.goals.paused, ['g1']);
        expect(
          _inSheet(find.byKey(const ValueKey('goal_paused_g1'))),
          findsOne,
        );
        expect(w.repo.calls, hasLength(3));
        expect(w.goals.removed, isEmpty);
      },
    );

    testWidgets('resuming into a name clash says so and keeps it paused', (
      tester,
    ) async {
      final w = _World()
        ..goals.goals.add(
          const StudentGoal(
            id: 'g2',
            title: 'Reading',
            weeklyMinutes: 90,
            paused: true,
          ),
        );
      await _pump(tester, w);
      await _open(tester);
      await tester.tap(_inSheet(find.byKey(const ValueKey('goal_g2'))));
      await tester.pumpAndSettle();
      w.goals.fail = const StudentGoalException(
        StudentGoalErrorKind.duplicateTitle,
      );
      await tester.ensureVisible(find.text('Resume'));
      await tester.tap(find.text('Resume'));
      await tester.pumpAndSettle();
      expect(
        find.text('You already have a goal with this name.'),
        findsOneWidget,
      );
      expect(find.text('Edit weekly goal'), findsOneWidget);
      expect(w.repo.calls, hasLength(1));
    });

    testWidgets('renaming to another goal\'s name says so', (tester) async {
      final w = _World()
        ..goals.goals.addAll(const [
          StudentGoal(id: 'g1', title: 'Research', weeklyMinutes: 180),
          StudentGoal(id: 'g2', title: 'Reading', weeklyMinutes: 90),
        ]);
      await _pump(tester, w);
      await _open(tester);
      await tester.tap(_inSheet(find.byKey(const ValueKey('goal_g2'))));
      await tester.pumpAndSettle();
      w.goals.fail = const StudentGoalException(
        StudentGoalErrorKind.duplicateTitle,
      );
      await tester.enterText(find.byKey(const Key('goal_title')), 'research');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(
        find.text('You already have a goal with this name.'),
        findsOneWidget,
      );
      expect(w.repo.calls, hasLength(1));
    });

    testWidgets('adding the name of a paused goal sets its time and says it is '
        'paused', (tester) async {
      final w = _World()
        ..goals.goals.add(
          const StudentGoal(
            id: 'g2',
            title: 'Reading',
            weeklyMinutes: 90,
            paused: true,
          ),
        );
      await _pump(tester, w);
      await _open(tester);
      await _tapInSheet(tester, 'Add a weekly goal');
      await tester.enterText(find.byKey(const Key('goal_title')), ' READING ');
      await tester.enterText(find.byKey(const Key('goal_minutes')), '120');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text(goalPausedNotice), findsOneWidget);
      expect(
        goalPausedNotice,
        'This goal is paused. Resume it to plan time for it.',
      );
      expect(w.goals.saved.single.id, isNull);
      expect(w.goals.goals.single.weeklyMinutes, 120);
      expect(w.goals.goals.single.paused, isTrue);
      expect(w.goals.resumed, isEmpty);

      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text(goalPausedNotice), findsNothing);
      expect(_inSheet(find.text('2 h a week')), findsOneWidget);
      expect(_inSheet(find.byKey(const ValueKey('goal_paused_g2'))), findsOne);
      expect(w.repo.calls, hasLength(2));
    });

    final closings = <String, Future<void> Function(WidgetTester)>{
      'Done': (tester) => tester.tap(find.text('Done')),
      'back': (tester) => tester.binding.handlePopRoute(),
      'a tap outside': (tester) => tester.tapAt(const Offset(10, 10)),
      'a drag': (tester) =>
          tester.drag(find.text(goalPausedNotice), const Offset(0, 600)),
    };
    for (final MapEntry(key: how, value: close) in closings.entries) {
      testWidgets('after saving onto a paused goal, closing by $how refreshes '
          'the goals and the plan', (tester) async {
        final w = _World()
          ..goals.goals.add(
            const StudentGoal(
              id: 'g2',
              title: 'Reading',
              weeklyMinutes: 90,
              paused: true,
            ),
          );
        await _pump(tester, w);
        await _open(tester);
        await _tapInSheet(tester, 'Add a weekly goal');
        await tester.enterText(find.byKey(const Key('goal_title')), 'reading');
        await tester.enterText(find.byKey(const Key('goal_minutes')), '120');
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(find.text(goalPausedNotice), findsOneWidget);
        expect(w.repo.calls, hasLength(1));

        await close(tester);
        await tester.pumpAndSettle();
        expect(find.text(goalPausedNotice), findsNothing);
        expect(
          find.text('WEEKLY GOALS'),
          findsOneWidget,
        ); // the plan stays open
        expect(_inSheet(find.text('2 h a week')), findsOneWidget);
        expect(
          _inSheet(find.byKey(const ValueKey('goal_paused_g2'))),
          findsOneWidget,
        );
        expect(w.repo.calls, hasLength(2));
        expect(w.repo.calls.last.dryRun, isTrue);
      });
    }

    testWidgets('adding the name of an active goal sets its time, no notice', (
      tester,
    ) async {
      final w = _World()
        ..goals.goals.add(
          const StudentGoal(id: 'g1', title: 'Research', weeklyMinutes: 180),
        );
      await _pump(tester, w);
      await _open(tester);
      await _tapInSheet(tester, 'Add a weekly goal');
      await tester.enterText(find.byKey(const Key('goal_title')), 'research');
      await tester.enterText(find.byKey(const Key('goal_minutes')), '60');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text(goalPausedNotice), findsNothing);
      expect(w.goals.goals.single.id, 'g1');
      expect(_inSheet(find.text('1 h a week')), findsOneWidget);
    });

    testWidgets('only paused goals: needs_topics does not promise goal time', (
      tester,
    ) async {
      final w = _World()
        ..goals.goals.add(
          const StudentGoal(
            id: 'g1',
            title: 'Research',
            weeklyMinutes: 180,
            paused: true,
          ),
        )
        ..repo.onPreview = () => plan(status: 'needs_topics');
      await _pump(tester, w);
      await _open(tester);
      expect(
        find.text(
          'There are no study topics to plan yet, so this week has time for '
          "your weekly goals. Add topics and we'll plan them too.",
        ),
        findsNothing,
      );
      expect(
        find.text(statusMessage(WeekPlanStatus.needsTopics)),
        findsOneWidget,
      );
    });

    testWidgets('goals that fail to load do not block the plan', (
      tester,
    ) async {
      final w = _World()
        ..goals.fail = const StudentGoalException(StudentGoalErrorKind.other);
      await _pump(tester, w);
      await _open(tester);
      expect(
        _inSheet(find.text("We couldn't load your weekly goals.")),
        findsOneWidget,
      );
      expect(_inSheet(find.text('Use this plan')), findsOneWidget);

      w.goals.fail = null;
      await _tapInSheet(tester, 'Try again');
      expect(_inSheet(find.text('Add a weekly goal')), findsOneWidget);
    });
  });
}
