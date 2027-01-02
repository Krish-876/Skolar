import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:Skolar/features/dashboard/data/datasources/dashboard_supabase_datasource.dart';
import 'package:Skolar/features/dashboard/data/datasources/study_progress_datasource.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/providers/finished_topic_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/finished_topic_listener.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _novaTopicTask = DashboardTask(
  id: 't1',
  title: 'Graphs: BFS',
  subject: 'DSA',
  timerDuration: Duration(minutes: 45),
  fromNova: true,
  studyTopicId: 'topic-1',
  studyTopicName: 'Graphs: BFS',
);

const _heapsTask = DashboardTask(
  id: 't2',
  title: 'Heaps',
  subject: 'DSA',
  timerDuration: Duration(minutes: 30),
  fromNova: true,
  studyTopicId: 'topic-2',
  studyTopicName: 'Heaps',
);

/// A later task on the same topic as [_novaTopicTask].
const _bfsAgainTask = DashboardTask(
  id: 't3',
  title: 'Graphs: BFS practice',
  subject: 'DSA',
  timerDuration: Duration(minutes: 30),
  fromNova: true,
  studyTopicId: 'topic-1',
  studyTopicName: 'Graphs: BFS',
);

class _Client {
  final requests = <http.Request>[];
  bool failing = false;
  List<Object> rows = [];

  late final client = SupabaseClient(
    'http://localhost',
    'anon-key',
    httpClient: MockClient((r) async {
      requests.add(r);
      return http.Response(
        jsonEncode(
          failing
              ? {'code': '42501', 'message': 'denied', 'details': null}
              : rows,
        ),
        failing ? 403 : 200,
        request: r,
        headers: {'content-type': 'application/json'},
      );
    }),
    authOptions: const AuthClientOptions(autoRefreshToken: false),
  );
}

void main() {
  group('who is asked', () {
    late Set<String> doneOnServer;
    late List<String> checked;

    FinishedTopicQuestion make({bool checkFails = false}) {
      doneOnServer = {};
      checked = [];
      return FinishedTopicQuestion(
        markDone: (id) async => doneOnServer.add(id),
        isDone: (id) async {
          checked.add(id);
          if (checkFails) throw Exception('offline');
          return doneOnServer.contains(id);
        },
      );
    }

    test('a Nova task with a named topic is asked about', () async {
      final q = make();
      await q.offerFor(_novaTopicTask);
      expect(q.state?.topicName, 'Graphs: BFS');
      expect(q.state?.studyTopicId, 'topic-1');
      expect(checked, ['topic-1']);
    });

    test(
      "the student's own task, a task without a topic, or none: not asked",
      () async {
        const own = DashboardTask(
          id: 's',
          title: 'Lab',
          subject: 'x',
          timerDuration: Duration(minutes: 5),
          studyTopicId: 'topic-1',
          studyTopicName: 'Lab',
        );
        const noTopic = DashboardTask(
          id: 'n',
          title: 'Read',
          subject: 'x',
          timerDuration: Duration(minutes: 5),
          fromNova: true,
        );
        final q = make();
        await q.offerFor(own);
        await q.offerFor(noTopic);
        await q.offerFor(null);
        expect(q.state, isNull);
        expect(checked, isEmpty);
      },
    );

    test('a different topic after the first is asked too', () async {
      final q = make();
      await q.offerFor(_novaTopicTask);
      q.taken();
      await q.offerFor(_heapsTask);
      expect(q.state?.studyTopicId, 'topic-2');
      expect(q.state?.topicName, 'Heaps');
    });

    test('the same topic on a later task is asked again', () async {
      final q = make();
      await q.offerFor(_novaTopicTask);
      q.taken();
      await q.offerFor(_bfsAgainTask);
      expect(q.state?.studyTopicId, 'topic-1');
    });

    test('once per completed task', () async {
      final q = make();
      await q.offerFor(_novaTopicTask);
      q.taken();
      await q.offerFor(_novaTopicTask);
      expect(q.state, isNull);
    });

    test('a topic that is already done is not asked about', () async {
      final q = make();
      doneOnServer.add('topic-1');
      await q.offerFor(_novaTopicTask);
      expect(q.state, isNull);
    });

    test('after Yes, a later task on that topic is not asked', () async {
      final q = make();
      await q.offerFor(_novaTopicTask);
      final p = q.state!;
      q.taken();
      expect(await q.confirm(p), isTrue);
      await q.offerFor(_bfsAgainTask);
      expect(q.state, isNull);
    });

    test('when the check fails, the question is still asked', () async {
      final q = make(checkFails: true);
      await q.offerFor(_novaTopicTask);
      expect(q.state?.studyTopicId, 'topic-1');
    });

    test('a failed save is reported, never thrown', () async {
      final q = FinishedTopicQuestion(
        markDone: (_) => throw Exception('x'),
        isDone: (_) async => false,
      );
      final ok = await q.confirm(
        const FinishedTopicPrompt(studyTopicId: 'topic-1', topicName: 'A'),
      );
      expect(ok, isFalse);
    });
  });

  group('the question', () {
    late List<String> marked;
    late bool failing;

    Future<ProviderContainer> pump(WidgetTester tester) async {
      marked = [];
      failing = false;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            finishedTopicQuestionProvider.overrideWith(
              (ref) => FinishedTopicQuestion(
                markDone: (id) async {
                  if (failing) throw Exception('offline');
                  marked.add(id);
                },
                isDone: (id) async => marked.contains(id),
              ),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: FinishedTopicListener(child: Text('dashboard')),
            ),
          ),
        ),
      );
      return ProviderScope.containerOf(tester.element(find.text('dashboard')));
    }

    testWidgets('Yes marks the topic done', (tester) async {
      final c = await pump(tester);
      await c
          .read(finishedTopicQuestionProvider.notifier)
          .offerFor(_novaTopicTask);
      await tester.pumpAndSettle();

      expect(find.text('Finished Graphs: BFS?'), findsOneWidget);
      expect(find.text('Not yet'), findsOneWidget);
      await tester.tap(find.text('Yes'));
      await tester.pumpAndSettle();

      expect(marked, ['topic-1']);
      expect(find.textContaining('marked as finished'), findsOneWidget);
    });

    testWidgets('Not yet changes nothing', (tester) async {
      final c = await pump(tester);
      await c
          .read(finishedTopicQuestionProvider.notifier)
          .offerFor(_novaTopicTask);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Not yet'));
      await tester.pumpAndSettle();
      expect(marked, isEmpty);
      expect(find.text('Finished Graphs: BFS?'), findsNothing);
    });

    testWidgets('after Not yet, the next task on that topic asks again', (
      tester,
    ) async {
      final c = await pump(tester);
      final q = c.read(finishedTopicQuestionProvider.notifier);
      await q.offerFor(_novaTopicTask);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Not yet'));
      await tester.pumpAndSettle();

      await q.offerFor(_novaTopicTask);
      await tester.pumpAndSettle();
      expect(find.text('Finished Graphs: BFS?'), findsNothing);

      await q.offerFor(_bfsAgainTask);
      await tester.pumpAndSettle();
      expect(find.text('Finished Graphs: BFS?'), findsOneWidget);
    });

    testWidgets('after Yes, the next task on that topic does not ask', (
      tester,
    ) async {
      final c = await pump(tester);
      final q = c.read(finishedTopicQuestionProvider.notifier);
      await q.offerFor(_novaTopicTask);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Yes'));
      await tester.pumpAndSettle();
      expect(marked, ['topic-1']);

      await q.offerFor(_bfsAgainTask);
      await tester.pumpAndSettle();
      expect(find.text('Finished Graphs: BFS?'), findsNothing);
    });

    testWidgets('a failed save says the task is still completed', (
      tester,
    ) async {
      final c = await pump(tester);
      failing = true;
      await c
          .read(finishedTopicQuestionProvider.notifier)
          .offerFor(_novaTopicTask);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Yes'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          "We couldn't save that just now. Your task is still completed.",
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('StudyProgressDataSource', () {
    test('upserts the topic as done on (user_id, study_topic_id)', () async {
      final s = _Client();
      await StudyProgressDataSource(
        s.client,
        currentUserId: () => 'user-1',
      ).markTopicDone('topic-1');

      final r = s.requests.single;
      expect(r.method, 'POST');
      expect(r.url.path, endsWith('/rest/v1/study_progress'));
      expect(r.url.queryParameters['on_conflict'], 'user_id,study_topic_id');
      expect(r.headers['Prefer'], contains('resolution=merge-duplicates'));
      expect(jsonDecode(r.body), {
        'user_id': 'user-1',
        'study_topic_id': 'topic-1',
        'status': 'done',
      });
    });

    test('reads whether the topic is done for this student', () async {
      final s = _Client()
        ..rows = [
          {'status': 'done'},
        ];
      final ds = StudyProgressDataSource(
        s.client,
        currentUserId: () => 'user-1',
      );
      expect(await ds.isTopicDone('topic-1'), isTrue);
      final r = s.requests.single;
      expect(r.method, 'GET');
      expect(r.url.path, endsWith('/rest/v1/study_progress'));
      expect(r.url.queryParameters['user_id'], 'eq.user-1');
      expect(r.url.queryParameters['study_topic_id'], 'eq.topic-1');

      s.rows = [
        {'status': 'in_progress'},
      ];
      expect(await ds.isTopicDone('topic-1'), isFalse);
      s.rows = [];
      expect(await ds.isTopicDone('topic-1'), isFalse);
    });

    test('a refused write throws, for the caller to report', () async {
      final s = _Client()..failing = true;
      await expectLater(
        StudyProgressDataSource(
          s.client,
          currentUserId: () => 'user-1',
        ).markTopicDone('topic-1'),
        throwsA(anything),
      );
    });
  });

  test("today's tasks carry their origin and study topic name", () async {
    final s = _Client()
      ..rows = [
        {
          'id': 't1',
          'title': 'Graphs: BFS',
          'topic': 'DSA',
          'timer_seconds': 2700,
          'status': 'pending',
          'user_subject_id': null,
          'origin': 'nova',
          'study_topic_id': 'topic-1',
          'study_topics': {'name': 'Graphs: BFS'},
        },
        {
          'id': 's1',
          'title': 'Lab',
          'topic': 'Lab',
          'timer_seconds': 600,
          'status': 'pending',
          'user_subject_id': null,
          'origin': 'student',
          'study_topic_id': null,
          'study_topics': null,
        },
      ];
    final plan = (await DashboardSupabaseDataSource(
      s.client,
    ).getPlan()).toEntity();

    expect(
      s.requests
          .singleWhere((r) => r.url.path.endsWith('/rest/v1/tasks'))
          .url
          .queryParameters['select'],
      contains('study_topics(name)'),
    );
    final nova = plan.tasks.first;
    expect(nova.fromNova, isTrue);
    expect(nova.studyTopicId, 'topic-1');
    expect(nova.studyTopicName, 'Graphs: BFS');
    expect(nova.copyWith(completed: true).studyTopicName, 'Graphs: BFS');
    expect(plan.tasks.last.fromNova, isFalse);
    expect(plan.tasks.last.studyTopicName, isNull);
  });
}
