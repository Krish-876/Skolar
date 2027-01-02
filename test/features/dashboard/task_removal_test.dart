import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/features/dashboard/data/datasources/dashboard_datasource.dart';
import 'package:Skolar/features/dashboard/data/datasources/dashboard_supabase_datasource.dart';
import 'package:Skolar/features/dashboard/data/datasources/dsa_datasource.dart';
import 'package:Skolar/features/dashboard/data/dtos/dashboard_dto.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/domain/entities/student_goal.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/problem_answer_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/student_goals_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/week_plan_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/task_options_sheet.dart';
import 'package:Skolar/features/focus_session/controllers/local_task_timer.dart';
import 'package:Skolar/features/focus_session/data/models/pending_completion.dart';
import 'package:Skolar/features/focus_session/services/task_timer_store.dart';
import 'package:Skolar/features/study_topics/domain/entities/study_topic.dart';
import 'package:Skolar/features/study_topics/domain/repositories/study_topics_repository.dart';
import 'package:Skolar/features/study_topics/presentation/providers/study_topics_provider.dart';
import 'package:Skolar/core/errors/either.dart';
import 'package:Skolar/core/errors/failures.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'week_plan_fixtures.dart' show FakeStudentGoalsRepository;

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
const _goalTask = DashboardTaskDto(
  id: 'nova-goal',
  title: 'Research',
  subject: 'Weekly goal',
  timerMinutes: 30,
  fromNova: true,
);
const _goalNote =
    'It can come back in your next plan while its goal is active.';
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

  /// Thrown by every remove call.
  Object? removeError;

  /// Thrown by the next remove calls, one each, before [removeError].
  final removeErrors = <Object>[];

  /// The server removes the task, and then the reply is lost.
  var removesBeforeError = false;

  Object? planError;

  /// skipTopic of every remove call, in order.
  final skipFlags = <bool>[];

  /// Holds remove calls until it completes.
  Completer<void>? removeGate;

  @override
  Future<DashboardPlanDto> getPlan() async {
    log.add('getPlan');
    final error = planError;
    if (error != null) throw error;
    return DashboardPlanDto(plan: List.of(tasks));
  }

  @override
  Future<void> removeTask(String taskId, {bool skipTopic = false}) async {
    log.add('remove:$taskId');
    skipFlags.add(skipTopic);
    await removeGate?.future;
    final error = removeErrors.isNotEmpty
        ? removeErrors.removeAt(0)
        : removeError;
    if (error == null || removesBeforeError) {
      tasks = tasks.where((t) => t.id != taskId).toList();
    }
    if (error != null) throw error;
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
    List<TaskSegment>? segments,
  }) => throw UnimplementedError();

  @override
  Future<void> logTaskBlock({
    required String blockId,
    required String taskId,
    required DateTime startedAt,
    required int seconds,
    required String day,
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

const _subject = (subjectId: 'sub-1', customSubjectId: null);

/// A DSA server whose topic-check request waits on [gate].
class _FakeDsa extends DsaDataSource {
  _FakeDsa()
    : super(
        SupabaseClient(
          'http://localhost',
          'anon-key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        ),
      );

  final gate = Completer<TopicCheckOutcome>();
  final topics = <String>[];

  @override
  Future<TopicCheckOutcome> startTopicCheck(String topic, DateTime today) {
    topics.add(topic);
    return gate.future;
  }
}

/// My topics' server: counts loads.
class _FakeTopics implements StudyTopicsRepository {
  var loads = 0;

  @override
  Future<Either<Failure, TopicsSnapshot>> getTopics(
    TopicSubject subject,
  ) async {
    loads++;
    return Right((topics: <StudyTopic>[], ownTopicCount: 0));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// The signed-in user, switchable in tests.
class _User extends SignedInUserId {
  @override
  String? build() => 'user-a';

  void set(String? id) => state = id;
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
  _Harness(this.source, [List<StudentGoal> goals = const []])
    : goals = FakeStudentGoalsRepository(List.of(goals));
  final _FakeSource source;
  final FakeStudentGoalsRepository goals;
  final topics = _FakeTopics();
  final dsa = _FakeDsa();
  final started = <String>[];
  var statsBuilds = 0;
  late ProviderContainer container;

  void signInAs(String? id) =>
      (container.read(signedInUserIdProvider.notifier) as _User).set(id);

  List<Override> get overrides => [
    dashboardDataSourceProvider.overrideWithValue(source),
    dsaDataSourceProvider.overrideWithValue(dsa),
    progressStatsProvider.overrideWith((ref) async {
      statsBuilds++;
      return _stats;
    }),
    studyTopicsRepositoryProvider.overrideWithValue(topics),
    studentGoalsRepositoryProvider.overrideWithValue(goals),
    signedInUserIdProvider.overrideWith(_User.new),
    liveUserIdProvider.overrideWithValue(
      () => container.read(signedInUserIdProvider),
    ),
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
  List<StudentGoal> goals = const [],
}) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final h = _Harness(_FakeSource(tasks), goals);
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

/// Long-presses [title] and chooses [choice] in its menu.
Future<void> _delete(WidgetTester tester, String title, String choice) async {
  await _longPress(tester, title);
  await tester.tap(find.text(choice));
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
    testWidgets('I know this topic: a check scheduled today is reported and '
        'reloads the plan after the sheet has closed', (tester) async {
      const problem = DashboardTaskDto(
        id: 'prob-1',
        title: 'Two Sum',
        subject: 'Arrays',
        timerMinutes: 45,
        problemSlot: 'new',
      );
      final h = await _pump(tester, [problem]);
      await _longPress(tester, 'Two Sum');
      await tester.tap(find.text('I know this topic'));
      await tester.pumpAndSettle();
      // The sheet is gone (and disposed) before the server answers.
      expect(find.byType(TaskOptionsSheet), findsNothing);
      expect(h.dsa.topics, ['Arrays']);
      final loads = h.source.log.where((e) => e == 'getPlan').length;

      h.dsa.gate.complete(TopicCheckOutcome.scheduledToday);
      await tester.pumpAndSettle();

      expect(
        find.text("Topic check added: 2 Arrays problems are on today's list."),
        findsOneWidget,
      );
      expect(find.textContaining("Couldn't start"), findsNothing);
      expect(h.source.log.where((e) => e == 'getPlan').length, loads + 1);
      // Let the snack bar time out.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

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
      expect(find.text(_goalNote), findsNothing);
    });

    testWidgets('a weekly-goal task says it can come back while its goal is '
        'active', (tester) async {
      await _pump(
        tester,
        [_goalTask],
        goals: const [
          StudentGoal(id: 'g1', title: ' RESEARCH', weeklyMinutes: 180),
        ],
      );
      await _longPress(tester, 'Research');
      expect(find.text('Remove just this task'), findsOneWidget);
      expect(find.text(_goalNote), findsOneWidget);
      expect(find.text('Skip this topic'), findsNothing);
    });

    testWidgets('no goal note for a task of a paused goal: it will not come '
        'back', (tester) async {
      await _pump(
        tester,
        [_goalTask],
        goals: const [
          StudentGoal(
            id: 'g1',
            title: 'Research',
            weeklyMinutes: 180,
            paused: true,
          ),
        ],
      );
      await _longPress(tester, 'Research');
      expect(find.text('Remove just this task'), findsOneWidget);
      expect(find.text(_goalNote), findsNothing);
    });

    testWidgets('no goal note on other tasks, even with a goal of that name', (
      tester,
    ) async {
      // "Research" has no goal any more (deleted); the others are not goal
      // tasks: the student's own, and one linked to a topic.
      const goals = [
        StudentGoal(id: 'g2', title: 'Lab report', weeklyMinutes: 60),
        StudentGoal(id: 'g3', title: 'Revise heaps', weeklyMinutes: 60),
      ];
      await _pump(tester, [_goalTask, _student, _novaLinked], goals: goals);
      for (final title in ['Research', 'Lab report', 'Revise heaps']) {
        await _longPress(tester, title);
        expect(find.byType(TaskOptionsSheet), findsOneWidget);
        expect(find.text(_goalNote), findsNothing, reason: title);
        Navigator.of(tester.element(find.byType(TaskOptionsSheet))).pop();
        await tester.pumpAndSettle();
      }
    });

    test('isGoalTask: only a Nova task with no topic named like a goal', () {
      const goals = [StudentGoal(title: 'Research', weeklyMinutes: 60)];
      DashboardTask t(String title, {bool nova = true, String? topic}) =>
          DashboardTask(
            id: 'x',
            title: title,
            subject: title,
            timerDuration: const Duration(minutes: 30),
            fromNova: nova,
            studyTopicId: topic,
          );
      expect(isGoalTask(t('  RESEARCH '), goals), isTrue);
      expect(isGoalTask(t('Research', nova: false), goals), isFalse);
      expect(isGoalTask(t('Research', topic: 'topic-1'), goals), isFalse);
      expect(isGoalTask(t('Reading'), goals), isFalse);
      expect(isGoalTask(t('Research'), const []), isFalse);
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
      // Built once first: otherwise the read below builds it for the first
      // time, and the count goes up even if nothing refreshed it.
      await h.container.read(progressStatsProvider.future);
      final statsBefore = h.statsBuilds;
      expect(statsBefore, 1);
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
      expect(h.source.skipFlags, [false]);
    });

    testWidgets('Skip this topic waits out the Undo time like the others', (
      tester,
    ) async {
      final h = await _pump(tester, [_novaLinked]);
      await _longPress(tester, 'Revise heaps');
      await tester.tap(find.text('Skip this topic'));
      await tester.pumpAndSettle();
      expect(find.text('Task deleted'), findsOneWidget);
      expect(h.source.skipFlags, isEmpty);

      await _waitOut(tester);
      expect(h.source.skipFlags, [true]);
      expect(find.text('Revise heaps'), findsNothing);
    });

    testWidgets('a refusal from the server (an error it raised) brings the '
        'task back as not deleted, and it is not retried', (tester) async {
      final h = await _pump(tester, [_novaLinked]);
      h.source.removeError = const PostgrestException(
        message: 'boom',
        code: 'P0001',
      );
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
      // A refusal is final: not retried.
      expect(h.source.log.where((e) => e.startsWith('remove:')), hasLength(1));
    });

    testWidgets('two deletions: one message "2 tasks deleted", and Undo '
        'brings both back and sends nothing', (tester) async {
      final h = await _pump(tester, [_student, _novaPlain]);
      await _delete(tester, 'Lab report', 'Delete task');
      await tester.pump(const Duration(seconds: 2));
      await _delete(tester, 'Practice set', 'Remove just this task');

      expect(find.text('2 tasks deleted'), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      expect(find.text('Lab report'), findsOneWidget);
      expect(find.text('Practice set'), findsOneWidget);
      await _waitOut(tester);
      expect(h.source.log.where((e) => e.startsWith('remove:')), isEmpty);
      expect(find.text('Lab report'), findsOneWidget);
      expect(find.text('Practice set'), findsOneWidget);
    });

    testWidgets('the first task being sent does not close Undo for the '
        'second', (tester) async {
      final h = await _pump(tester, [_student, _novaPlain]);
      await _delete(tester, 'Lab report', 'Delete task');
      await tester.pump(const Duration(seconds: 3));
      await _delete(tester, 'Practice set', 'Remove just this task');

      // Lab report's 5 s are over: it goes out, Practice set's do not.
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(h.source.log, contains('remove:student-1'));
      expect(h.source.log, isNot(contains('remove:nova-2')));
      expect(find.text('Task deleted'), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.text('Practice set'), findsOneWidget);
      expect(find.text('Lab report'), findsNothing);
      await _waitOut(tester);
      expect(h.source.log, isNot(contains('remove:nova-2')));
    });

    testWidgets('a blocked attempt does not close Undo', (tester) async {
      final h = await _pump(tester, [_student, _novaPlain]);
      await _delete(tester, 'Lab report', 'Delete task');
      await _longPress(tester, 'Practice set');
      // The timer starts in the same frame as the tap, before the menu can
      // redraw: the controller refuses.
      h.container.read(activeTaskTimerProvider.notifier).state = 'nova-2';
      await tester.tap(find.text('Remove just this task'));
      await tester.pumpAndSettle();

      // The menu stays open and says why.
      expect(find.byType(TaskOptionsSheet), findsOneWidget);
      expect(find.textContaining('timer is running'), findsOneWidget);
      Navigator.of(tester.element(find.byType(TaskOptionsSheet))).pop();
      await tester.pumpAndSettle();
      expect(find.text('Task deleted'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.text('Lab report'), findsOneWidget);
      await _waitOut(tester);
      expect(h.source.log.where((e) => e.startsWith('remove:')), isEmpty);
    });

    testWidgets('lost reply: retried once, and when that goes through the '
        'task stays deleted with no message', (tester) async {
      final h = await _pump(tester, [_student]);
      h.source.removeErrors.add(http.ClientException('connection reset'));
      await _delete(tester, 'Lab report', 'Delete task');
      await _waitOut(tester);

      expect(h.source.log.where((e) => e == 'remove:student-1'), hasLength(2));
      expect(find.text('Lab report'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a gateway error (no answer from the database) is retried '
        'too', (tester) async {
      final h = await _pump(tester, [_student]);
      h.source.removeErrors.add(
        const PostgrestException(message: 'Bad gateway', code: '502'),
      );
      await _delete(tester, 'Lab report', 'Delete task');
      await _waitOut(tester);
      expect(h.source.log.where((e) => e == 'remove:student-1'), hasLength(2));
      expect(find.text('Lab report'), findsNothing);
      expect(find.textContaining('not deleted'), findsNothing);
    });

    testWidgets('still unknown after the retry: the list reloads, '
        '"Couldn\'t confirm the change", and a task the server kept is '
        'shown again', (tester) async {
      final h = await _pump(tester, [_student]);
      h.source.removeError = http.ClientException('offline');
      await _delete(tester, 'Lab report', 'Delete task');
      h.source.log.clear();
      await _waitOut(tester);

      expect(h.source.log, ['remove:student-1', 'remove:student-1', 'getPlan']);
      expect(
        find.textContaining("Couldn't confirm the change"),
        findsOneWidget,
      );
      expect(find.textContaining('not deleted'), findsNothing);
      expect(find.text('Lab report'), findsOneWidget);
    });

    testWidgets('still unknown, but the reload shows the server removed it: '
        'it stays gone', (tester) async {
      final h = await _pump(tester, [_student]);
      h.source
        ..removeError = http.ClientException('offline')
        ..removesBeforeError = true;
      await _delete(tester, 'Lab report', 'Delete task');
      await _waitOut(tester);

      expect(
        find.textContaining("Couldn't confirm the change"),
        findsOneWidget,
      );
      expect(find.textContaining('not deleted'), findsNothing);
      expect(find.text('Lab report'), findsNothing);
    });

    testWidgets('still unknown and the reload fails too: the task is shown '
        'again', (tester) async {
      final h = await _pump(tester, [_student]);
      h.source.removeError = http.ClientException('offline');
      await _delete(tester, 'Lab report', 'Delete task');
      h.source.planError = http.ClientException('offline');
      await _waitOut(tester);

      expect(
        find.textContaining("Couldn't confirm the change"),
        findsOneWidget,
      );
      expect(find.textContaining('not deleted'), findsNothing);
      expect(find.text('Lab report'), findsOneWidget);
    });

    testWidgets('after a skip, My topics reloads if it is open', (
      tester,
    ) async {
      final h = await _pump(tester, [_novaLinked]);
      final open = h.container.listen(myTopicsProvider(_subject), (_, _) {});
      await h.container.read(myTopicsProvider(_subject).future);
      expect(h.topics.loads, 1);

      await _delete(tester, 'Revise heaps', 'Skip this topic');
      await _waitOut(tester);
      await h.container.read(myTopicsProvider(_subject).future);
      expect(h.topics.loads, 2);
      open.close();
    });

    testWidgets('after a skip, My topics is not loaded when it is closed', (
      tester,
    ) async {
      final h = await _pump(tester, [_novaLinked]);
      await _delete(tester, 'Revise heaps', 'Skip this topic');
      await _waitOut(tester);
      expect(h.topics.loads, 0);
    });

    testWidgets('Skip this topic is one remove_task call with the skip, and '
        'nothing else writes progress', (tester) async {
      final h = await _pump(tester, [_novaLinked]);
      await _delete(tester, 'Revise heaps', 'Skip this topic');
      await _waitOut(tester);
      expect(h.source.log.where((e) => e.startsWith('remove:')), [
        'remove:nova-1',
      ]);
      expect(h.source.skipFlags, [true]);
      expect(find.text('Revise heaps'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('Remove just this task and Delete task send no skip', (
      tester,
    ) async {
      final h = await _pump(tester, [_novaLinked, _student]);
      await _delete(tester, 'Revise heaps', 'Remove just this task');
      await _delete(tester, 'Lab report', 'Delete task');
      await _waitOut(tester);
      expect(h.source.skipFlags, [false, false]);
    });

    testWidgets('a deleted task\'s saved timer blocks are forgotten', (
      tester,
    ) async {
      // The signed-in account's records (_User is 'user-a').
      const store = TaskTimerStore.forAccount('user-a');
      TaskProgress saved(String taskId) => TaskProgress(
        taskId: taskId,
        clientId: 'c-$taskId',
        segments: [
          TaskSegment(startedAt: DateTime.utc(2026, 12, 28, 9), seconds: 1500),
        ],
      );
      await store.saveProgress(saved('student-1'));
      // Another task's blocks must survive the deletion.
      final other = saved('other-task');
      await store.saveProgress(other);
      await _pump(tester, [_student]);
      await _delete(tester, 'Lab report', 'Delete task');
      await _waitOut(tester);
      expect(await store.loadProgress('student-1'), isNull);
      final kept = await store.loadProgress('other-task');
      expect(kept?.clientId, other.clientId);
      expect(kept?.segments, other.segments);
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

  group('bound to the signed-in user', () {
    for (final next in ['user-b', null]) {
      testWidgets(
        '${next == null ? 'signing out' : 'another user'}: unsent removals '
        'are cancelled and the hidden tasks cleared',
        (tester) async {
          final h = await _pump(tester, [_student, _novaPlain]);
          await _delete(tester, 'Lab report', 'Delete task');
          expect(find.text('Lab report'), findsNothing);

          h.signInAs(next);
          await tester.pumpAndSettle();

          expect(h.container.read(taskRemovalProvider).hidden, isEmpty);
          expect(find.text('Lab report'), findsOneWidget);
          expect(find.text('Task deleted'), findsNothing);
          await _waitOut(tester);
          expect(h.source.log.where((e) => e.startsWith('remove:')), isEmpty);
        },
      );
    }

    testWidgets('a failure that arrives for the previous user is ignored: no '
        'retry, no message, no reload', (tester) async {
      final h = await _pump(tester, [_student]);
      final gate = h.source.removeGate = Completer<void>();
      h.source.removeError = http.ClientException('offline');
      await _delete(tester, 'Lab report', 'Delete task');
      await tester.pump(const Duration(seconds: 5));
      expect(h.source.log, contains('remove:student-1'));

      h.signInAs('user-b');
      // The new account's own plan loads; only what the stale answer does
      // is checked below.
      await tester.pumpAndSettle();
      h.source.log.clear();
      gate.complete();
      await tester.pumpAndSettle();

      expect(h.source.log, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
      expect(h.container.read(taskRemovalProvider).hidden, isEmpty);
    });

    testWidgets('a success that arrives for the previous user is ignored: no '
        'reload, nothing hidden', (tester) async {
      final h = await _pump(tester, [_student]);
      final gate = h.source.removeGate = Completer<void>();
      await _delete(tester, 'Lab report', 'Delete task');
      await tester.pump(const Duration(seconds: 5));
      h.signInAs(null);
      await tester.pumpAndSettle(); // the account change itself reloads
      final statsBefore = h.statsBuilds;
      h.source.log.clear();
      gate.complete();
      await tester.pumpAndSettle();

      expect(h.source.log, isEmpty);
      expect(h.statsBuilds, statsBefore);
      expect(h.container.read(taskRemovalProvider).hidden, isEmpty);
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
      expect(h.container.read(taskRemovalProvider).hidden, isEmpty);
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

  group('data source', () {
    test(
      'sends p_skip_topic, and "topic unavailable" is a normal success',
      () async {
        final bodies = <Map<String, dynamic>>[];
        final client = SupabaseClient(
          'http://localhost',
          'anon-key',
          httpClient: MockClient((r) async {
            bodies.add(jsonDecode(r.body) as Map<String, dynamic>);
            return http.Response(
              jsonEncode({
                'success': true,
                'status': 'dropped',
                'topic': 'unavailable',
              }),
              200,
              request: r,
              headers: {'content-type': 'application/json'},
            );
          }),
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        );
        final source = DashboardSupabaseDataSource(client);
        await source.removeTask('t-1', skipTopic: true);
        await source.removeTask('t-2');
        expect(bodies, [
          {'p_task_id': 't-1', 'p_skip_topic': true},
          {'p_task_id': 't-2', 'p_skip_topic': false},
        ]);
        client.dispose();
      },
    );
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
