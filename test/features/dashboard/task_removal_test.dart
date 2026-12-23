import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/features/dashboard/data/datasources/dashboard_datasource.dart';
import 'package:Skolar/features/dashboard/data/datasources/dashboard_supabase_datasource.dart';
import 'package:Skolar/features/dashboard/data/dtos/dashboard_dto.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/week_plan_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/task_options_sheet.dart';
import 'package:Skolar/features/focus_session/controllers/local_task_timer.dart';

const _student = DashboardTaskDto(
  id: 'student-1',
  title: 'Lab report',
  subject: 'Physics',
  timerMinutes: 30,
);
const _novaLinked = DashboardTaskDto(
  id: 'nova-1',
  title: 'Revise heaps',
  subject: 'DSA',
  timerMinutes: 25,
  fromNova: true,
  studyTopicId: 'topic-heaps',
  studyTopicName: 'Heaps',
);
const _novaPlain = DashboardTaskDto(
  id: 'nova-2',
  title: 'Practice set',
  subject: 'DSA',
  timerMinutes: 25,
  fromNova: true,
);
const _finished = DashboardTaskDto(
  id: 'done-1',
  title: 'Read chapter 3',
  subject: 'History',
  timerMinutes: 20,
  completed: true,
);

/// In-memory server: today's tasks, and a log of what was asked of it.
class _FakeSource implements DashboardDataSource {
  _FakeSource(this.tasks);

  List<DashboardTaskDto> tasks;
  final log = <String>[];
  Object? removeError;

  @override
  Future<DashboardPlanDto> getPlan() async {
    log.add('getPlan');
    return DashboardPlanDto(plan: List.of(tasks));
  }

  @override
  Future<void> removeTask(String taskId) async {
    log.add('remove:$taskId');
    final error = removeError;
    if (error != null) throw error;
    tasks = tasks.where((t) => t.id != taskId).toList();
  }

  @override
  Future<ProgressStatsDto> getProgressStats() => throw UnimplementedError();

  @override
  Future<DashboardPlanDto> completeTask({
    required String taskId,
    required String clientId,
    required int durationSeconds,
    required DateTime startedAt,
    required DateTime completedOn,
  }) => throw UnimplementedError();

  @override
  Future<DashboardPlanDto> addTask({
    required String title,
    required String topic,
    required DateTime plannedFor,
    required int timerSeconds,
    required String clientId,
    String? userSubjectId,
  }) => throw UnimplementedError();

  @override
  Future<List<SubjectOptionDto>> getUserSubjects() async => const [];
}

const _stats = ProgressStats(
  tasksCompletedThisWeek: 0,
  tasksPlannedThisWeek: 3,
  focusSecondsThisSemester: 0,
  focusSecondsThisWeek: 0,
  focusSecondsToday: 0,
  dailyCompletions: [],
  currentStreak: 0,
);

class _Harness {
  _Harness(this.source);
  final _FakeSource source;
  final skipped = <String>[];
  final started = <String>[];
  var statsBuilds = 0;
  late ProviderContainer container;

  List<Override> get overrides => [
    dashboardDataSourceProvider.overrideWithValue(source),
    progressStatsProvider.overrideWith((ref) async {
      statsBuilds++;
      return _stats;
    }),
    markTopicSkippedProvider.overrideWithValue((id) async => skipped.add(id)),
  ];
}

/// The same list the dashboard's card draws: today's remaining tasks minus
/// the removed ones, each a [RemovableTaskTile], and task errors as
/// snack bars.
class _TodayList extends ConsumerWidget {
  const _TodayList(this.onStart);
  final ValueChanged<DashboardTask> onStart;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<String?>(taskActionErrorProvider, (_, message) {
      if (message == null) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
      ref.read(taskActionErrorProvider.notifier).state = null;
    });
    final removed = ref.watch(taskRemovalProvider);
    final plan = ref.watch(dashboardPlanProvider).valueOrNull;
    final tasks = (plan?.tasks ?? const <DashboardTask>[])
        .where((t) => !removed.contains(t.id))
        .toList();
    final syncing = ref.watch(pendingCompletionTaskIdsProvider);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        for (final t in tasks)
          RemovableTaskTile(
            task: t,
            onStart: onStart,
            syncing: syncing.contains(t.id),
          ),
      ],
    );
  }
}

Future<_Harness> _pump(
  WidgetTester tester,
  List<DashboardTaskDto> tasks, {
  double width = 400,
  double textScale = 1,
}) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final h = _Harness(_FakeSource(tasks));
  await tester.pumpWidget(
    ProviderScope(
      overrides: h.overrides,
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(body: _TodayList((t) => h.started.add(t.id))),
      ),
    ),
  );
  await tester.pumpAndSettle();
  h.container = ProviderScope.containerOf(
    tester.element(find.byType(_TodayList)),
  );
  // Wait for the plan's startup work (timer recovery, sync).
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  return h;
}

Future<void> _longPress(WidgetTester tester, String title) async {
  await tester.longPress(find.text(title));
  await tester.pumpAndSettle();
}

/// Lets the 5 s Undo time run out and the request and reload finish.
Future<void> _waitOut(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LocalTaskTimer.debugResetRecovery();
  });

  group('the menu', () {
    testWidgets('long press: light haptic, then the task name and Delete task '
        'for a student task', (tester) async {
      final haptics = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'HapticFeedback.vibrate') {
            haptics.add(call.arguments as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await _pump(tester, [_student]);

      await _longPress(tester, 'Lab report');

      expect(haptics, ['HapticFeedbackType.lightImpact']);
      expect(find.byType(TaskOptionsSheet), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(TaskOptionsSheet),
          matching: find.text('Lab report'),
        ),
        findsOneWidget,
      );
      expect(find.text('Delete task'), findsOneWidget);
      expect(find.text('Remove just this task'), findsNothing);
      expect(find.text('Skip this topic'), findsNothing);
    });

    testWidgets('tap still starts the timer and opens no menu', (tester) async {
      final h = await _pump(tester, [_student]);
      await tester.tap(find.text('Lab report'));
      await tester.pumpAndSettle();
      expect(h.started, ['student-1']);
      expect(find.byType(TaskOptionsSheet), findsNothing);
    });

    testWidgets('Nova task linked to a topic: remove just this, or skip the '
        'topic, with the one-line explanation', (tester) async {
      await _pump(tester, [_novaLinked]);
      await _longPress(tester, 'Revise heaps');
      expect(find.text('Delete task'), findsNothing);
      expect(find.text('Remove just this task'), findsOneWidget);
      expect(find.text('Skip this topic'), findsOneWidget);
      expect(
        find.text(
          'It can come back in your next plan, because its topic is not '
          'finished yet.',
        ),
        findsOneWidget,
      );
      expect(find.text('Nova stops planning Heaps.'), findsOneWidget);
    });

    testWidgets('Nova task with no topic: only Remove just this task', (
      tester,
    ) async {
      await _pump(tester, [_novaPlain]);
      await _longPress(tester, 'Practice set');
      expect(find.text('Remove just this task'), findsOneWidget);
      expect(find.text('Skip this topic'), findsNothing);
    });

    testWidgets('finished task: no delete, finished work is kept', (
      tester,
    ) async {
      await _pump(tester, [_finished]);
      await _longPress(tester, 'Read chapter 3');
      expect(find.text(finishedTaskKeptMessage), findsOneWidget);
      expect(find.text('Delete task'), findsNothing);
      expect(find.text('Remove just this task'), findsNothing);
    });

    testWidgets('screen reader: a "Task options" action opens the same menu', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await _pump(tester, [_student]);

      final node = tester.getSemantics(find.byType(RemovableTaskTile));
      final actionId = CustomSemanticsAction.getIdentifier(
        const CustomSemanticsAction(label: taskOptionsActionLabel),
      );
      expect(node.getSemanticsData().customSemanticsActionIds, [actionId]);
      node.owner!.performAction(
        node.id,
        SemanticsAction.customAction,
        actionId,
      );
      await tester.pumpAndSettle();

      expect(find.byType(TaskOptionsSheet), findsOneWidget);
      expect(find.text('Delete task'), findsOneWidget);
      semantics.dispose();
    });
  });

  group('delete with undo', () {
    testWidgets('student task: hidden at once, sent only after 5 s, then '
        'today and the weekly counts reload', (tester) async {
      final h = await _pump(tester, [_student, _novaPlain]);
      final statsBefore = h.statsBuilds;
      await _longPress(tester, 'Lab report');
      await tester.tap(find.text('Delete task'));
      await tester.pumpAndSettle();

      expect(find.text('Lab report'), findsNothing);
      expect(find.text('Task deleted'), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);
      expect(h.source.log, isNot(contains('remove:student-1')));

      await tester.pump(const Duration(seconds: 4));
      expect(h.source.log, isNot(contains('remove:student-1')));

      h.source.log.clear();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(h.source.log, ['remove:student-1', 'getPlan']);
      await h.container.read(progressStatsProvider.future);
      expect(h.statsBuilds, greaterThan(statsBefore));
      expect(find.text('Lab report'), findsNothing);
      expect(find.text('Task deleted'), findsNothing);
      expect(find.text('Practice set'), findsOneWidget);
    });

    testWidgets('Undo brings the task back and sends nothing', (tester) async {
      final h = await _pump(tester, [_student]);
      await _longPress(tester, 'Lab report');
      await tester.tap(find.text('Delete task'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      expect(find.text('Lab report'), findsOneWidget);
      await _waitOut(tester);
      expect(h.source.log.where((e) => e.startsWith('remove:')), isEmpty);
      expect(find.text('Lab report'), findsOneWidget);
    });

    testWidgets('Remove just this task (Nova) does not skip the topic', (
      tester,
    ) async {
      final h = await _pump(tester, [_novaLinked]);
      await _longPress(tester, 'Revise heaps');
      await tester.tap(find.text('Remove just this task'));
      await _waitOut(tester);
      expect(h.source.log, contains('remove:nova-1'));
      expect(h.skipped, isEmpty);
    });

    testWidgets('Skip this topic removes the task and marks the topic '
        'skipped, after the task is removed', (tester) async {
      final h = await _pump(tester, [_novaLinked]);
      await _longPress(tester, 'Revise heaps');
      await tester.tap(find.text('Skip this topic'));
      await tester.pumpAndSettle();
      expect(find.text('Task deleted'), findsOneWidget);
      expect(h.skipped, isEmpty);

      await _waitOut(tester);
      expect(h.source.log, contains('remove:nova-1'));
      expect(h.skipped, ['topic-heaps']);
      expect(find.text('Revise heaps'), findsNothing);
    });

    testWidgets('a failed request brings the task back with a message, and '
        'skips no topic', (tester) async {
      final h = await _pump(tester, [_novaLinked]);
      h.source.removeError = http.ClientException('offline');
      await _longPress(tester, 'Revise heaps');
      await tester.tap(find.text('Skip this topic'));
      await tester.pumpAndSettle();
      expect(find.text('Revise heaps'), findsNothing);

      await _waitOut(tester);
      expect(find.text('Revise heaps'), findsOneWidget);
      expect(
        find.textContaining(
          '"Revise heaps" was not deleted and is back in your list.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Check your connection'), findsOneWidget);
      expect(h.skipped, isEmpty);
    });

    testWidgets('a refusal from the server (finished elsewhere) brings it '
        'back with the reason', (tester) async {
      final h = await _pump(tester, [_student]);
      h.source.removeError = RemoveTaskException.fromCode('TK001');
      await _longPress(tester, 'Lab report');
      await tester.tap(find.text('Delete task'));
      await _waitOut(tester);
      expect(find.text('Lab report'), findsOneWidget);
      expect(
        find.textContaining('Finished work is kept in your history.'),
        findsOneWidget,
      );
    });

    testWidgets('going to the background sends it at once', (tester) async {
      final h = await _pump(tester, [_student]);
      await _longPress(tester, 'Lab report');
      await tester.tap(find.text('Delete task'));
      await tester.pumpAndSettle();
      expect(h.source.log, isNot(contains('remove:student-1')));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(h.source.log, contains('remove:student-1'));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Task deleted'), findsNothing);
      expect(find.text('Lab report'), findsNothing);

      // Sent once only: the 5 s timer was cancelled.
      await _waitOut(tester);
      expect(h.source.log.where((e) => e == 'remove:student-1'), hasLength(1));
    });

    testWidgets('a list refresh sends it first, then reloads', (tester) async {
      final h = await _pump(tester, [_student]);
      await _longPress(tester, 'Lab report');
      await tester.tap(find.text('Delete task'));
      await tester.pumpAndSettle();
      h.source.log.clear();

      await h.container.read(dashboardPlanProvider.notifier).refresh();
      await tester.pumpAndSettle();
      expect(h.source.log, ['remove:student-1', 'getPlan']);
      expect(find.text('Lab report'), findsNothing);
    });

    testWidgets('previewing a plan sends it first', (tester) async {
      final h = await _pump(tester, [_student]);
      await _longPress(tester, 'Lab report');
      await tester.tap(find.text('Delete task'));
      await tester.pumpAndSettle();
      h.source.log.clear();

      await h.container.read(weekPlanSyncProvider)();
      expect(h.source.log.first, 'remove:student-1');
      await tester.pumpAndSettle();
    });
  });

  group('not while the timer is involved', () {
    testWidgets('running timer: the menu says why and offers no delete; tap '
        'is unchanged', (tester) async {
      final h = await _pump(tester, [_student]);
      h.container.read(activeTaskTimerProvider.notifier).state = 'student-1';
      await _longPress(tester, 'Lab report');
      expect(find.textContaining('timer is running'), findsOneWidget);
      expect(find.text('Delete task'), findsNothing);

      // The controller refuses too, whatever the UI shows.
      final task = DashboardTask(
        id: 'student-1',
        title: 'Lab report',
        subject: 'Physics',
        timerDuration: const Duration(minutes: 30),
      );
      expect(
        h.container
            .read(taskRemovalProvider.notifier)
            .remove(task, TaskRemovalKind.deleteTask),
        isNotNull,
      );
      expect(h.container.read(taskRemovalProvider), isEmpty);
    });

    testWidgets('completion waiting to sync: the menu says why and offers no '
        'delete', (tester) async {
      final h = await _pump(tester, [_student]);
      h.container.read(pendingCompletionTaskIdsProvider.notifier).state = {
        'student-1',
      };
      await tester.pump();
      await _longPress(tester, 'Lab report');
      expect(find.textContaining('waiting to sync'), findsOneWidget);
      expect(find.text('Delete task'), findsNothing);
    });

    testWidgets('a completion queued during the Undo time cancels the '
        'removal and brings the task back', (tester) async {
      final h = await _pump(tester, [_student]);
      await _longPress(tester, 'Lab report');
      await tester.tap(find.text('Delete task'));
      await tester.pumpAndSettle();
      h.container.read(pendingCompletionTaskIdsProvider.notifier).state = {
        'student-1',
      };
      await _waitOut(tester);
      expect(h.source.log, isNot(contains('remove:student-1')));
      expect(find.text('Lab report'), findsOneWidget);
    });
  });

  group('small screen, large text', () {
    for (final task in [_novaLinked, _student, _finished]) {
      testWidgets('360 px at 2x text: ${task.title} row and menu fit', (
        tester,
      ) async {
        const long = DashboardTaskDto(
          id: 'long',
          title: 'Revise the whole chapter on binary heaps and priority queues',
          subject: 'Data Structures and Algorithms',
          timerMinutes: 90,
          fromNova: true,
          studyTopicId: 't',
          studyTopicName: 'Binary heaps and priority queues',
        );
        await _pump(tester, [task, long], width: 360, textScale: 2);
        expect(tester.takeException(), isNull);
        await _longPress(tester, task.title);
        expect(tester.takeException(), isNull);
        expect(find.byType(TaskOptionsSheet), findsOneWidget);
        Navigator.of(tester.element(find.byType(TaskOptionsSheet))).pop();
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text(long.title));
        await tester.pumpAndSettle();
        await _longPress(tester, long.title);
        expect(tester.takeException(), isNull);
        expect(find.text('Skip this topic'), findsOneWidget);
        // The sheet scrolls when the text is this large.
        await tester.ensureVisible(find.text('Skip this topic'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Skip this topic'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Undo'), findsOneWidget);
      });
    }
  });

  group('error codes', () {
    test('TK003 now says the task was removed from the plan', () {
      expect(
        TaskCompletionException.fromCode('TK003', 'x')!.message,
        'This task was removed from your plan.',
      );
    });

    test('remove_task codes map to final refusals; others are unknown', () {
      expect(
        RemoveTaskException.fromCode('TK001')!.error,
        RemoveTaskError.finished,
      );
      expect(
        RemoveTaskException.fromCode('42501')!.error,
        RemoveTaskError.notFound,
      );
      expect(
        RemoveTaskException.fromCode('28000')!.error,
        RemoveTaskError.signedOut,
      );
      expect(RemoveTaskException.fromCode('XX000'), isNull);
    });
  });
}
