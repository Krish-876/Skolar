import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/core/errors/failures.dart';
import 'package:Skolar/features/study_setup/data/repository_impl/study_setup_repository_impl.dart'
    show studySetupNetworkError, studySetupServerError;
import 'package:Skolar/features/study_topics/data/datasources/study_topics_datasource.dart';
import 'package:Skolar/features/study_topics/data/repository_impl/study_topics_repository_impl.dart';
import 'package:Skolar/features/study_topics/domain/entities/study_topic.dart';
import 'package:Skolar/features/study_topics/domain/entities/topic_input.dart';
import 'package:Skolar/features/study_topics/presentation/providers/study_topics_provider.dart';
import 'package:Skolar/shared/models/exam_type.dart';

import 'topics_fakes.dart';

void main() {
  group('data source', () {
    test(
      'loads only own active topics of the subject, in sort_order',
      () async {
        final s = FakeServer();
        serveTopics(s, [
          topicRow('a', 'DFA', minutes: 90, exam: 'quiz1', status: 'done'),
          topicRow('b', 'NFA', order: 1),
        ], ownCount: 7);

        final snapshot = await topicsDataSource(s).getTopics(catalogSubject);

        final load = s.requests.firstWhere(
          (r) => r.url.queryParameters['select'] != 'id',
        );
        expect(load.url.path, endsWith('/rest/v1/study_topics'));
        expect(load.url.queryParameters, {
          'select':
              'id,name,est_minutes,exam_type,sort_order,study_progress(status)',
          'scope': 'eq.student',
          'user_id': 'eq.user-1',
          'subject_id': 'eq.sub-1',
          'is_active': 'eq.true',
          'study_progress.user_id': 'eq.user-1',
          'order': 'sort_order.asc.nullslast,created_at.asc.nullslast',
        });
        // The limit counts every own topic, removed ones too.
        final count = s.requests.singleWhere(
          (r) => r.url.queryParameters['select'] == 'id',
        );
        expect(count.url.queryParameters, {
          'select': 'id',
          'scope': 'eq.student',
          'user_id': 'eq.user-1',
        });

        expect(snapshot.ownTopicCount, 7);
        final [dfa, nfa] = snapshot.topics;
        expect(
          (dfa.id, dfa.name, dfa.estMinutes, dfa.exam, dfa.status),
          ('a', 'DFA', 90, ExamType.quiz1, TopicStatus.done),
        );
        expect(
          (nfa.exam, nfa.sortOrder, nfa.status),
          (null, 1, TopicStatus.todo),
        );
      },
    );

    test('a custom subject filters on custom_subject_id', () async {
      final s = FakeServer();
      await topicsDataSource(s).getTopics(customSubject);
      final query = s.requests.first.url.queryParameters;
      expect(query['custom_subject_id'], 'eq.custom-1');
      expect(query.containsKey('subject_id'), isFalse);
    });

    test(
      'quick add sends every row in one upsert that ignores repeats',
      () async {
        final s = FakeServer();
        await topicsDataSource(s).addTopics(catalogSubject, [
          const StudyTopic(
            id: 'id-1',
            name: 'DFA',
            estMinutes: 60,
            exam: ExamType.midsem,
            sortOrder: 4,
          ),
          const StudyTopic(
            id: 'id-2',
            name: 'NFA',
            estMinutes: 90,
            exam: ExamType.midsem,
            sortOrder: 5,
          ),
        ]);

        final r = s.requests.single;
        expect(r.method, 'POST');
        expect(r.url.path, endsWith('/rest/v1/study_topics'));
        expect(r.url.queryParameters['on_conflict'], 'id');
        expect(r.headers['Prefer'], contains('resolution=ignore-duplicates'));
        expect(jsonDecode(r.body), [
          {
            'id': 'id-1',
            'scope': 'student',
            'user_id': 'user-1',
            'subject_id': 'sub-1',
            'name': 'DFA',
            'est_minutes': 60,
            'exam_type': 'midsem',
            'sort_order': 4,
          },
          {
            'id': 'id-2',
            'scope': 'student',
            'user_id': 'user-1',
            'subject_id': 'sub-1',
            'name': 'NFA',
            'est_minutes': 90,
            'exam_type': 'midsem',
            'sort_order': 5,
          },
        ]);
      },
    );

    test(
      'a custom subject writes custom_subject_id, "No exam" is null',
      () async {
        final s = FakeServer();
        await topicsDataSource(s).addTopics(customSubject, [topic('id-1')]);
        final row = (jsonDecode(s.requests.single.body) as List).single as Map;
        expect(row['custom_subject_id'], 'custom-1');
        expect(row.containsKey('subject_id'), isFalse);
        expect(row['exam_type'], isNull);
        expect(row.containsKey('exam_type'), isTrue);
      },
    );

    test('edit patches name, time, exam and order of own topic', () async {
      final s = FakeServer();
      await topicsDataSource(s).updateTopic(
        const StudyTopic(
          id: 'a',
          name: 'Pumping lemma',
          estMinutes: 45,
          exam: ExamType.compre,
          sortOrder: 3,
        ),
      );
      final r = s.requests.single;
      expect(r.method, 'PATCH');
      expect(r.url.queryParameters, {'id': 'eq.a', 'user_id': 'eq.user-1'});
      expect(jsonDecode(r.body), {
        'name': 'Pumping lemma',
        'est_minutes': 45,
        'exam_type': 'compre',
        'sort_order': 3,
      });
    });

    test('reorder upserts whole rows in one request', () async {
      final s = FakeServer();
      await topicsDataSource(s).saveOrder(catalogSubject, [
        topic('a', name: 'A', order: 1),
        topic('b', name: 'B', order: 0),
      ]);
      final r = s.requests.single;
      expect(r.method, 'POST');
      expect(r.url.queryParameters['on_conflict'], 'id');
      expect(r.headers['Prefer'], contains('resolution=merge-duplicates'));
      expect(
        [
          for (final row in jsonDecode(r.body) as List)
            (row['id'], row['sort_order']),
        ],
        [('a', 1), ('b', 0)],
      );
      expect(
        (jsonDecode(r.body) as List).first,
        containsPair('scope', 'student'),
      );
    });

    test('remove and undo only flip is_active, never delete', () async {
      final s = FakeServer();
      await topicsDataSource(s).setActive('a', false);
      await topicsDataSource(s).setActive('a', true);
      expect([for (final r in s.requests) r.method], ['PATCH', 'PATCH']);
      expect(
        [for (final r in s.requests) jsonDecode(r.body)],
        [
          {'is_active': false},
          {'is_active': true},
        ],
      );
      expect(s.requests.first.url.queryParameters, {
        'id': 'eq.a',
        'user_id': 'eq.user-1',
      });
    });

    test(
      'every status upserts study_progress on (user_id, study_topic_id)',
      () async {
        final s = FakeServer();
        for (final status in TopicStatus.values) {
          await topicsDataSource(s).setStatus('a', status);
        }
        for (final r in s.requests) {
          expect(r.method, 'POST');
          expect(r.url.path, endsWith('/rest/v1/study_progress'));
          expect(
            r.url.queryParameters['on_conflict'],
            'user_id,study_topic_id',
          );
          expect(r.headers['Prefer'], contains('resolution=merge-duplicates'));
        }
        expect(
          [for (final r in s.requests) jsonDecode(r.body)],
          [
            for (final status in ['todo', 'in_progress', 'done', 'skipped'])
              {'user_id': 'user-1', 'study_topic_id': 'a', 'status': status},
          ],
        );
      },
    );

    test('signed out is an error, not an empty list', () async {
      final s = FakeServer();
      final repository = StudyTopicsRepositoryImpl(
        StudyTopicsSupabaseDataSource(s.client, currentUserId: () => null),
      );
      final result = await repository.getTopics(catalogSubject);
      expect(result.leftToNullable()?.message, topicSignedOutError);
      expect(s.requests, isEmpty);
    });
  });

  group('repository messages', () {
    Future<Failure?> failWith(String code) async {
      final s = FakeServer()
        ..failing = true
        ..failCode = code;
      final result = await StudyTopicsRepositoryImpl(
        topicsDataSource(s),
      ).addTopics(catalogSubject, [topic('a')]);
      return result.leftToNullable();
    }

    test('the 500 topic limit', () async {
      expect((await failWith('54000'))!.message, topicLimitError);
    });

    test('name and time checks', () async {
      expect((await failWith('23514'))!.message, topicCheckError);
    });

    test('row level security', () async {
      expect((await failWith('42501'))!.message, topicForbiddenError);
    });

    test('anything else', () async {
      expect((await failWith('XX000'))!.message, studySetupServerError);
    });

    test('offline', () async {
      final s = FakeServer()..offline = true;
      final result = await StudyTopicsRepositoryImpl(
        topicsDataSource(s),
      ).getTopics(catalogSubject);
      expect(result.leftToNullable(), isA<NetworkFailure>());
      expect(result.leftToNullable()!.message, studySetupNetworkError);
    });
  });

  group('topics notifier', () {
    late FakeServer s;
    late ProviderContainer container;

    MyTopicsNotifier notifier() =>
        container.read(myTopicsProvider(catalogSubject).notifier);
    TopicsState state() =>
        container.read(myTopicsProvider(catalogSubject)).requireValue;

    Future<void> load(List<Map<String, dynamic>> rows, {int? ownCount}) async {
      s = FakeServer();
      serveTopics(s, rows, ownCount: ownCount);
      container = ProviderContainer(
        overrides: [
          studyTopicsDataSourceProvider.overrideWithValue(topicsDataSource(s)),
        ],
      );
      addTearDown(container.dispose);
      container.listen(myTopicsProvider(catalogSubject), (_, _) {});
      await container.read(myTopicsProvider(catalogSubject).future);
      s.requests.clear();
    }

    test('a failed load is an error, never an empty list', () async {
      s = FakeServer()..offline = true;
      container = ProviderContainer(
        overrides: [
          studyTopicsDataSourceProvider.overrideWithValue(topicsDataSource(s)),
        ],
      );
      addTearDown(container.dispose);
      container.listen(myTopicsProvider(catalogSubject), (_, _) {});
      await expectLater(
        container.read(myTopicsProvider(catalogSubject).future),
        throwsA(isA<Exception>()),
      );
      final value = container.read(myTopicsProvider(catalogSubject));
      expect(value.hasError, isTrue);
      expect(value.hasValue, isFalse);
    });

    test(
      'a retry after going offline sends the same ids: no duplicates',
      () async {
        await load([topicRow('old', 'Old')]);
        final draft = QuickAddDraft(newId: countingIds());
        draft
          ..examChosen = true
          ..exam = ExamType.quiz1;
        List<StudyTopic> batch() => draft.topicsFor(
          parseQuickAdd('DFA 60\nNFA 1h 30m'),
          state().nextSortOrder,
        );

        s.offline = true;
        expect(await notifier().addTopics(batch()), studySetupNetworkError);
        expect(state().topics.map((t) => t.id), ['old']);

        s.offline = false;
        expect(await notifier().addTopics(batch(), reload: true), isNull);

        final [first, second] = writes(s);
        expect(second.body, first.body);
        expect(
          [for (final row in jsonDecode(second.body) as List) row['id']],
          ['id-1', 'id-2'],
        );
        expect(
          second.headers['Prefer'],
          contains('resolution=ignore-duplicates'),
        );
      },
    );

    test('topics added locally show once, after the existing ones', () async {
      await load([topicRow('old', 'Old', order: 3)], ownCount: 10);
      expect(state().nextSortOrder, 4);
      final added = [topic('n1', order: 4), topic('n2', order: 5)];
      expect(await notifier().addTopics(added), isNull);
      expect(state().topics.map((t) => t.id), ['old', 'n1', 'n2']);
      expect(state().ownTopicCount, 12);
    });

    test(
      'more topics than the limit allows are refused before sending',
      () async {
        await load([], ownCount: 499);
        expect(state().remaining, 1);
        final error = await notifier().addTopics([topic('a'), topic('b')]);
        expect(error, contains('You can add 1 more topic'));
        expect(error, contains('removed topics included'));
        expect(s.requests, isEmpty);
      },
    );

    test('at the limit nothing can be added', () async {
      await load([], ownCount: 500);
      expect(state().remaining, 0);
      expect(await notifier().addTopics([topic('a')]), topicLimitError);
      expect(s.requests, isEmpty);
    });

    test('invalid names and times are refused before sending', () async {
      await load([]);
      expect(
        await notifier().addTopics([topic('a', name: 'x' * 121)]),
        contains('120 characters'),
      );
      expect(
        await notifier().addTopics([topic('a', minutes: 6001)]),
        contains('6000 minutes'),
      );
      expect(s.requests, isEmpty);
    });

    test('every status shows at once and is saved', () async {
      await load([topicRow('a', 'DFA')]);
      for (final status in [
        TopicStatus.inProgress,
        TopicStatus.done,
        TopicStatus.skipped,
        TopicStatus.todo,
      ]) {
        final saving = notifier().setStatus('a', status);
        expect(state().topics.single.status, status);
        expect(await saving, isNull);
      }
      expect(writes(s), hasLength(4));
    });

    test('a failed status change goes back', () async {
      await load([topicRow('a', 'DFA', status: 'in_progress')]);
      s.offline = true;
      expect(
        await notifier().setStatus('a', TopicStatus.done),
        studySetupNetworkError,
      );
      expect(state().topics.single.status, TopicStatus.inProgress);
    });

    test('a late failure does not undo a newer status', () async {
      await load([topicRow('a', 'DFA')]);
      s.offline = true;
      final first = notifier().setStatus('a', TopicStatus.done);
      s.offline = false;
      final second = notifier().setStatus('a', TopicStatus.skipped);
      await Future.wait([first, second]);
      expect(state().topics.single.status, TopicStatus.skipped);
    });

    test('remove hides the topic, undo brings it back in place', () async {
      await load([
        topicRow('a', 'A', order: 0),
        topicRow('b', 'B', order: 1, status: 'done'),
        topicRow('c', 'C', order: 2),
      ]);
      final b = state().topics[1];
      expect(await notifier().remove('b'), isNull);
      expect(state().topics.map((t) => t.id), ['a', 'c']);

      expect(await notifier().restore(b), isNull);
      expect(state().topics.map((t) => t.id), ['a', 'b', 'c']);
      expect(state().topics[1].status, TopicStatus.done);
      expect([for (final r in writes(s)) r.method], ['PATCH', 'PATCH']);
      expect(
        [for (final r in writes(s)) jsonDecode(r.body)],
        [
          {'is_active': false},
          {'is_active': true},
        ],
      );
    });

    test('a failed remove puts the topic back', () async {
      await load([topicRow('a', 'A'), topicRow('b', 'B', order: 1)]);
      s.offline = true;
      expect(await notifier().remove('a'), studySetupNetworkError);
      expect(state().topics.map((t) => t.id), ['a', 'b']);
    });

    test('move swaps two places and writes only those two rows', () async {
      await load([
        topicRow('a', 'A', exam: 'quiz1', order: 0),
        topicRow('b', 'B', exam: 'quiz1', order: 2),
        topicRow('m', 'M', exam: 'midsem', order: 1),
        topicRow('c', 'C', exam: 'quiz1', order: 5),
      ]);
      expect(await notifier().move('c', -1), isNull);
      expect(state().byExam[ExamType.quiz1]!.map((t) => t.id), ['a', 'c', 'b']);
      final body = jsonDecode(writes(s).single.body) as List;
      expect(
        [for (final row in body) (row['id'], row['sort_order'])],
        [('c', 2), ('b', 5)],
      );
    });

    test('move past either end does nothing', () async {
      await load([topicRow('a', 'A'), topicRow('b', 'B', order: 1)]);
      expect(await notifier().move('a', -1), isNull);
      expect(await notifier().move('b', 1), isNull);
      expect(s.requests, isEmpty);
    });

    test('a failed move goes back', () async {
      await load([topicRow('a', 'A'), topicRow('b', 'B', order: 1)]);
      s.offline = true;
      expect(await notifier().move('b', -1), studySetupNetworkError);
      expect(state().topics.map((t) => t.id), ['a', 'b']);
    });

    test('topics with the same sort_order are numbered when moved', () async {
      await load([topicRow('a', 'A'), topicRow('b', 'B'), topicRow('c', 'C')]);
      expect(await notifier().move('c', -1), isNull);
      expect(state().topics.map((t) => t.id), ['a', 'c', 'b']);
      expect(state().topics.map((t) => t.sortOrder), [0, 1, 2]);
    });

    test('edit saves and a new exam puts the topic last', () async {
      await load([
        topicRow('a', 'A', exam: 'quiz1'),
        topicRow('b', 'B', exam: 'midsem', order: 7),
      ]);
      expect(
        await notifier().updateTopic(
          'a',
          name: 'A2',
          minutes: 30,
          exam: ExamType.midsem,
        ),
        isNull,
      );
      expect(state().byExam[ExamType.midsem]!.map((t) => (t.id, t.name)), [
        ('b', 'B'),
        ('a', 'A2'),
      ]);
      expect(jsonDecode(writes(s).single.body)['sort_order'], 8);
    });

    test('a failed edit changes nothing', () async {
      await load([topicRow('a', 'A')]);
      s.failing = true;
      s.failCode = '23514';
      expect(
        await notifier().updateTopic('a', name: 'B', minutes: 30, exam: null),
        topicCheckError,
      );
      expect(state().topics.single.name, 'A');
    });
  });
}
