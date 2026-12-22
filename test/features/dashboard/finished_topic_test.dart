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
    FinishedTopicQuestion make() =>
        FinishedTopicQuestion(markDone: (_) async {});

    test('a Nova task with a named topic is asked about', () {
      final q = make()..offerFor(_novaTopicTask);
      expect(q.state?.topicName, 'Graphs: BFS');
      expect(q.state?.studyTopicId, 'topic-1');
    });

    test(
      "the student's own task, a task without a topic, or none: not asked",
      () {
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
        final q = make()
          ..offerFor(own)
          ..offerFor(noTopic)
          ..offerFor(null);
        expect(q.state, isNull);
        expect(q.askedThisSession, isFalse);
      },
    );

    test('asked at most once per session', () {
      final q = make()..offerFor(_novaTopicTask);
      q.taken();
      q.offerFor(_novaTopicTask);
      q.offerFor(
        const DashboardTask(
          id: 't2',
          title: 'Heaps',
          subject: 'DSA',
          timerDuration: Duration(minutes: 30),
          fromNova: true,
          studyTopicId: 'topic-2',
          studyTopicName: 'Heaps',
        ),
      );
      expect(q.state, isNull);
    });

    test('a failed save is reported, never thrown', () async {
      final q = FinishedTopicQuestion(markDone: (_) => throw Exception('x'));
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
      c.read(finishedTopicQuestionProvider.notifier).offerFor(_novaTopicTask);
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
      c.read(finishedTopicQuestionProvider.notifier).offerFor(_novaTopicTask);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Not yet'));
      await tester.pumpAndSettle();
      expect(marked, isEmpty);
      expect(find.text('Finished Graphs: BFS?'), findsNothing);
    });

    testWidgets('only once per session, even after Not yet', (tester) async {
      final c = await pump(tester);
      final q = c.read(finishedTopicQuestionProvider.notifier);
      q.offerFor(_novaTopicTask);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Not yet'));
      await tester.pumpAndSettle();

      q.offerFor(_novaTopicTask);
      await tester.pumpAndSettle();
      expect(find.text('Finished Graphs: BFS?'), findsNothing);
    });

    testWidgets('a failed save says the task is still completed', (
      tester,
    ) async {
      final c = await pump(tester);
      failing = true;
      c.read(finishedTopicQuestionProvider.notifier).offerFor(_novaTopicTask);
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
      s.requests.single.url.queryParameters['select'],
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
