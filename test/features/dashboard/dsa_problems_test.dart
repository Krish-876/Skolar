import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/features/dashboard/data/datasources/dsa_datasource.dart';
import 'package:Skolar/features/dashboard/data/problem_answer_store.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/providers/problem_answer_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/problem_answer_widgets.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Answers every RPC with [body] (status 200) or a Postgres [errorCode].
DsaDataSource _ds({
  Object? body,
  String? errorCode,
  int status = 400,
  List<http.Request>? seen,
}) {
  final client = SupabaseClient(
    'http://localhost',
    'anon-key',
    httpClient: MockClient((r) async {
      seen?.add(r);
      final resp = errorCode == null
          ? http.Response(
              jsonEncode(body),
              200,
              headers: {'content-type': 'application/json'},
            )
          : http.Response(
              jsonEncode({'code': errorCode, 'message': 'x', 'details': null}),
              status,
              headers: {'content-type': 'application/json'},
            );
      return http.Response(
        resp.body,
        resp.statusCode,
        request: r,
        headers: resp.headers,
      );
    }),
  );
  return DsaDataSource(client);
}

class _MemStore implements ProblemAnswerStore {
  final items = <PendingProblemAnswer>[];

  @override
  Future<List<PendingProblemAnswer>> load() async => List.of(items);

  @override
  Future<void> add(PendingProblemAnswer answer) async {
    items
      ..removeWhere((a) => a.taskId == answer.taskId)
      ..add(answer);
  }

  @override
  Future<void> remove(String taskId) async =>
      items.removeWhere((a) => a.taskId == taskId);
}

class _Harness {
  final store = _MemStore();
  final sent = <(String, ProblemOutcome)>[];
  final messages = <String>[];
  Set<String> waiting = {};
  AnswerSendResult reply = const AnswerSendResult(AnswerSendOutcome.recorded);

  late final answers = ProblemAnswers(
    store: store,
    send: (id, o) async {
      sent.add((id, o));
      return reply;
    },
    waitingCompletions: () async => waiting,
    onMessage: messages.add,
  );
}

void main() {
  group('DsaDataSource.recordProblemResult', () {
    test('sends the task and the outcome', () async {
      final seen = <http.Request>[];
      final r = await _ds(
        body: {'status': 'recorded', 'topic_check': null},
        seen: seen,
      ).recordProblemResult('t1', ProblemOutcome.neededHelp);
      expect(r.outcome, AnswerSendOutcome.recorded);
      expect(r.topicCheck, isNull);
      expect(seen.single.url.path, endsWith('/rpc/record_problem_result'));
      expect(jsonDecode(seen.single.body), {
        'p_task_id': 't1',
        'p_outcome': 'needed_help',
      });
    });

    test('reports a decided topic check', () async {
      final r = await _ds(
        body: {'status': 'recorded', 'topic_check': 'passed'},
      ).recordProblemResult('t1', ProblemOutcome.solvedAlone);
      expect(r.topicCheck, 'passed');
    });

    for (final c in {
      'DS002': AnswerSendOutcome.notCompletedYet,
      'DS001': AnswerSendOutcome.refused,
      'DS003': AnswerSendOutcome.refused,
      '42501': AnswerSendOutcome.refused,
      'XX000': AnswerSendOutcome.retry,
    }.entries) {
      test('${c.key} -> ${c.value}', () async {
        final r = await _ds(
          errorCode: c.key,
        ).recordProblemResult('t1', ProblemOutcome.solvedAlone);
        expect(r.outcome, c.value);
      });
    }
  });

  group('DsaDataSource.startTopicCheck', () {
    test('sends the topic and the local date', () async {
      final seen = <http.Request>[];
      final r = await _ds(
        body: {'status': 'scheduled', 'planned_for': '2027-01-20'},
        seen: seen,
      ).startTopicCheck('Graphs', DateTime(2027, 1, 20));
      expect(r, TopicCheckOutcome.scheduledToday);
      expect(jsonDecode(seen.single.body), {
        'p_topic': 'Graphs',
        'p_local_date': '2027-01-20',
      });
    });

    for (final c in {
      'queued': TopicCheckOutcome.queued,
      'already_queued': TopicCheckOutcome.alreadyPlanned,
      'already_scheduled': TopicCheckOutcome.alreadyPlanned,
    }.entries) {
      test('${c.key} -> ${c.value}', () async {
        final r = await _ds(
          body: {'status': c.key, 'planned_for': null},
        ).startTopicCheck('Graphs', DateTime(2027, 1, 20));
        expect(r, c.value);
      });
    }

    test('DS004: not enough problems', () async {
      final r = await _ds(
        errorCode: 'DS004',
      ).startTopicCheck('Graphs', DateTime(2027, 1, 20));
      expect(r, TopicCheckOutcome.notEnoughProblems);
    });

    test('other failures throw', () {
      expect(
        _ds(errorCode: '28000').startTopicCheck('Graphs', DateTime(2027)),
        throwsA(isA<PostgrestException>()),
      );
    });
  });

  group('ProblemAnswers', () {
    test('waits for a completion that is still queued offline', () async {
      final h = _Harness()..waiting = {'t1'};
      await h.answers.answer('t1', ProblemOutcome.neededHelp);
      expect(h.sent, isEmpty);
      expect(h.store.items.single.taskId, 't1');
      expect(h.answers.state, {'t1'});

      // The completion synced.
      h.waiting = {};
      await h.answers.flush();
      expect(h.sent, [('t1', ProblemOutcome.neededHelp)]);
      expect(h.store.items, isEmpty);
      expect(h.answers.state, {'t1'}, reason: 'still answered on screen');
    });

    test('keeps an answer when the server cannot be reached', () async {
      final h = _Harness()
        ..reply = const AnswerSendResult(AnswerSendOutcome.retry);
      await h.answers.answer('t1', ProblemOutcome.solvedAlone);
      expect(h.store.items, hasLength(1));
      h.reply = const AnswerSendResult(AnswerSendOutcome.recorded);
      await h.answers.flush();
      expect(h.store.items, isEmpty);
      expect(h.sent, hasLength(2));
    });

    test('drops an answer whose completion the server refused', () async {
      final h = _Harness()
        ..reply = const AnswerSendResult(AnswerSendOutcome.notCompletedYet);
      await h.answers.answer('t1', ProblemOutcome.solvedAlone);
      expect(h.store.items, isEmpty);
      expect(h.answers.state, isEmpty);
    });

    test('says when a topic check is decided', () async {
      final h = _Harness()
        ..reply = const AnswerSendResult(
          AnswerSendOutcome.recorded,
          topicCheck: 'passed',
        );
      await h.answers.answer('t1', ProblemOutcome.solvedAlone);
      expect(h.messages.single, contains('Topic check passed'));
    });

    test('shows answers queued in an earlier run as answered', () async {
      final store = _MemStore()
        ..items.add(
          const PendingProblemAnswer(
            taskId: 'old',
            outcome: ProblemOutcome.neededHelp,
          ),
        );
      final answers = ProblemAnswers(
        store: store,
        send: (_, _) async =>
            const AnswerSendResult(AnswerSendOutcome.recorded),
        waitingCompletions: () async => {},
        onMessage: (_) {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(answers.state, {'old'});
    });
  });

  group('ProblemAnswerStore', () {
    test('adds, replaces and removes per task', () async {
      SharedPreferences.setMockInitialValues({});
      const store = ProblemAnswerStore();
      await store.add(
        const PendingProblemAnswer(
          taskId: 't1',
          outcome: ProblemOutcome.solvedAlone,
        ),
      );
      await store.add(
        const PendingProblemAnswer(
          taskId: 't1',
          outcome: ProblemOutcome.neededHelp,
        ),
      );
      final list = await store.load();
      expect(list.single.outcome, ProblemOutcome.neededHelp);
      await store.remove('t1');
      expect(await store.load(), isEmpty);
    });

    test('a corrupt list reads as empty', () async {
      SharedPreferences.setMockInitialValues({'dsa.pending_answers': '{nope'});
      expect(await const ProblemAnswerStore().load(), isEmpty);
    });
  });

  testWidgets('the answer row sends "Needed help"', (tester) async {
    final h = _Harness();
    const task = DashboardTask(
      id: 't1',
      title: 'Two Sum',
      subject: 'Arrays',
      timerDuration: Duration(minutes: 45),
      completed: true,
      problemSlot: 'new',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [problemAnswersProvider.overrideWith((_) => h.answers)],
        child: const MaterialApp(
          home: Scaffold(body: ProblemAnswerTile(task: task)),
        ),
      ),
    );
    expect(find.text('How did Two Sum go?'), findsOneWidget);
    await tester.tap(find.text('Needed help'));
    await tester.pump();
    expect(h.sent, [('t1', ProblemOutcome.neededHelp)]);
  });
}
