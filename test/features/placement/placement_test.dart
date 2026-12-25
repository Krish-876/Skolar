import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart'
    show SignedInUserId, signedInUserIdProvider;
import 'package:Skolar/features/dashboard/presentation/widgets/plan_week_sheet.dart'
    show behindMessage;
import 'package:Skolar/features/dashboard/presentation/widgets/task_options_sheet.dart';
import 'package:Skolar/features/placement/data/level_check_datasource.dart';
import 'package:Skolar/features/placement/data/placement_datasource.dart';
import 'package:Skolar/features/placement/domain/level_check.dart';
import 'package:Skolar/features/placement/domain/placement.dart';
import 'package:Skolar/features/placement/presentation/pages/placement_pages.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart';
import 'package:Skolar/features/placement/presentation/widgets/placement_widgets.dart';

import '../study_setup/fake_server.dart';

// The real OS track's shape: 12 basics and 6 interview topics, 939 minutes.
const _f = 'b05e0000-0000-4000-8000-00000000100';
const _i = 'b05e0000-0000-4000-8000-00000000200';
const _minutes = [35, 33, 34, 52, 33, 48, 48, 47, 50, 51, 33, 52];
const _interviewMinutes = [63, 66, 66, 66, 82, 80];

List<Map<String, dynamic>> _summaryRows() => [
  for (final m in _minutes)
    {'track': 'os', 'stage': 'foundation', 'est_minutes': m},
  for (final m in _interviewMinutes)
    {'track': 'os', 'stage': 'interview', 'est_minutes': m},
  // A track without a name in the app is never shown.
  {'track': 'mystery', 'stage': 'foundation', 'est_minutes': 30},
];

Map<String, dynamic> _topic(
  String id,
  String name, {
  String stage = 'foundation',
  int minutes = 30,
  int order = 0,
  List<String> prereqs = const [],
  String? status,
  bool links = true,
}) => {
  'id': id,
  'name': name,
  'stage': stage,
  'est_minutes': minutes,
  'sort_order': order,
  'study_topic_prereqs': [
    for (final p in prereqs) {'prereq_id': p},
  ],
  'study_resources': links
      ? [
          {
            'title': 'Process page',
            'url': 'https://www.geeksforgeeks.org/operating-systems/x/',
            'kind': 'primary',
            'source': 'GeeksforGeeks',
          },
          {
            'title': 'Chapter',
            'url': 'https://pages.cs.wisc.edu/~remzi/OSTEP/cpu-intro.pdf',
            'kind': 'backup',
            'source': 'OSTEP',
          },
        ]
      : [],
  'study_progress': [
    if (status != null)
      {'status': status, 'proof_url': null, 'proof_note': null},
  ],
};

final _trackTopics = [
  _topic('${_f}1', 'Processes', order: 10),
  _topic('${_f}2', 'Threads', order: 20, prereqs: ['${_f}1']),
  _topic(
    '${_i}1',
    'Interview: processes and threads',
    stage: 'interview',
    order: 30,
    prereqs: ['${_f}1', '${_f}2'],
  ),
];

/// A fake PostgREST for placement: GETs per table, writes recorded.
class _Server {
  final s = FakeServer();
  List<Map<String, dynamic>> topics = _summaryRows();
  List<Map<String, dynamic>> detail = _trackTopics;
  List<Map<String, dynamic>> tracks = [];
  List<Map<String, dynamic>> levels = [];
  List<Map<String, dynamic>> resources = [];
  String? language;

  /// student_problem_results rows (the level-check taps).
  List<Map<String, dynamic>> checkResults = [];

  _Server() {
    s.respond = (r) {
      final path = r.url.path;
      final track = r.url.queryParameters['track'];
      // The list asks for every track (track=not.is.null), a page for one.
      if (path.endsWith('/study_topics')) {
        return track != null && track.startsWith('eq.') ? detail : topics;
      }
      if (path.endsWith('/student_tracks')) return tracks;
      if (path.endsWith('/student_knowledge')) return levels;
      if (path.endsWith('/study_resources')) return resources;
      if (path.endsWith('/student_coding_language')) {
        return [
          if (language != null) {'language': language},
        ];
      }
      if (path.endsWith('/student_problem_results')) return checkResults;
      return const [];
    };
  }

  LevelCheckDataSource get levelCheck =>
      LevelCheckDataSource(s.client, currentUserId: () => s.userId);

  PlacementDataSource get source => PlacementDataSource(
    s.client,
    currentUserId: () => s.userId,
    now: () => DateTime(2026, 12, 24, 9),
  );

  List<http.Request> get writes =>
      s.requests.where((r) => r.method != 'GET').toList();
}

Map<String, dynamic> _body(http.Request r) =>
    jsonDecode(r.body) as Map<String, dynamic>;

class _User extends SignedInUserId {
  @override
  String? build() => 'user-1';
}

class _Outcome extends LevelCheckApi {
  _Outcome(this.outcome) : super(Dio(), currentUserId: () => 'user-1');
  final LevelCheckOutcome outcome;

  @override
  Future<LevelCheckOutcome> load(String userId) async => outcome;
}

Future<GoRouter> _open(
  WidgetTester tester,
  _Server server,
  String start, {
  LevelCheckOutcome outcome = LevelCheckOutcome.empty,
}) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(body: PlacementPrepLine()),
      ),
      GoRoute(
        path: AppRoutes.placementPrep,
        builder: (_, _) => const PlacementPrepPage(),
      ),
      GoRoute(
        path: AppRoutes.placementTrack,
        builder: (_, state) => TrackPage(track: state.extra! as String),
      ),
      GoRoute(
        path: AppRoutes.levelCheck,
        builder: (_, _) => const Scaffold(body: Text('Level check page')),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        placementDataSourceProvider.overrideWithValue(server.source),
        levelCheckDataSourceProvider.overrideWithValue(server.levelCheck),
        levelCheckApiProvider.overrideWithValue(_Outcome(outcome)),
        signedInUserIdProvider.overrideWith(_User.new),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  if (start == AppRoutes.placementPrep) {
    await tester.tap(find.text('Placement prep'));
  } else {
    router.push(AppRoutes.placementTrack, extra: start);
  }
  await tester.pumpAndSettle();
  return router;
}

/// No raw values anywhere on screen: no id as a whole text, and no id with an
/// underscore (or the bare track id) inside a text. Plain words such as
/// "interview topics" are fine.
void _noRawValues() {
  for (final raw in [
    'os',
    'not_started',
    'learning',
    'comfortable',
    'foundation',
    'interview',
    'in_progress',
    'todo',
    'mystery',
  ]) {
    expect(find.text(raw), findsNothing, reason: raw);
  }
  for (final raw in ['os', 'not_started', 'in_progress', 'mystery']) {
    expect(
      find.textContaining(RegExp('\\b$raw\\b')),
      findsNothing,
      reason: raw,
    );
  }
}

void main() {
  group('data source', () {
    test(
      'lists named tracks with topic counts and minutes, own rows only',
      () async {
        final server = _Server()
          ..levels = [
            {'track': 'os', 'level': 'learning'},
          ];
        final [os] = await server.source.loadTracks();
        expect(os.name, 'Operating Systems');
        expect(
          (os.foundationCount, os.interviewCount, os.totalMinutes),
          (12, 6, 939),
        );
        expect(os.state, TrackState.notStarted);
        expect(os.level, KnowledgeLevel.learning);
        final byPath = {
          for (final r in server.s.requests)
            r.url.path.split('/').last: r.url.queryParameters,
        };
        expect(byPath['study_topics'], containsPair('scope', 'eq.base'));
        expect(byPath['study_topics'], containsPair('is_active', 'eq.true'));
        expect(byPath['student_tracks'], containsPair('user_id', 'eq.user-1'));
        expect(
          byPath['student_knowledge'],
          containsPair('user_id', 'eq.user-1'),
        );
      },
    );

    test('a student without tracks, or no seeded topics', () async {
      final server = _Server()..topics = [];
      expect(await server.source.loadTracks(), isEmpty);
      final started = _Server()
        ..tracks = [
          {
            'track': 'os',
            'started_on': '2026-12-20',
            'paused_at': '2026-12-22T00:00:00Z',
          },
        ];
      expect(
        (await started.source.loadTracks()).single.state,
        TrackState.paused,
      );
    });

    test(
      'start saves the level first, then the track, keeping an existing row',
      () async {
        final server = _Server();
        await server.source.startTrack('os', level: KnowledgeLevel.notStarted);
        final [level, track] = server.writes;
        expect(level.url.path, endsWith('/student_knowledge'));
        expect(_body(level), {
          'user_id': 'user-1',
          'track': 'os',
          'level': 'not_started',
        });
        expect(track.url.path, endsWith('/student_tracks'));
        expect(_body(track), {
          'user_id': 'user-1',
          'track': 'os',
          'started_on': '2026-12-24',
        });
        expect(
          track.headers['Prefer'],
          contains('resolution=ignore-duplicates'),
        );
      },
    );

    test(
      'pause and resume only set paused_at; nothing is ever deleted',
      () async {
        final server = _Server();
        await server.source.pauseTrack('os');
        await server.source.resumeTrack('os');
        final [pause, resume] = server.writes;
        for (final r in [pause, resume]) {
          expect(r.method, 'PATCH');
          expect(r.url.queryParameters, {
            'user_id': 'eq.user-1',
            'track': 'eq.os',
          });
        }
        expect(_body(pause)['paused_at'], isNotNull);
        expect(_body(resume), {'paused_at': null});
        expect(server.s.requests.where((r) => r.method == 'DELETE'), isEmpty);
      },
    );

    test('done with and without proof', () async {
      final server = _Server();
      await server.source.markDone(
        't1',
        proofUrl: ' https://x.test/n ',
        proofNote: 'notes',
      );
      await server.source.markDone('t2');
      final [withProof, without] = server.writes;
      expect(_body(withProof), {
        'user_id': 'user-1',
        'study_topic_id': 't1',
        'status': 'done',
        'proof_url': 'https://x.test/n',
        'proof_note': 'notes',
      });
      // A proof saved before is kept: the keys are left out.
      expect(_body(without), {
        'user_id': 'user-1',
        'study_topic_id': 't2',
        'status': 'done',
      });
    });

    test('links: https only, primary first', () async {
      final server = _Server()
        ..resources = [
          {
            'title': 'B',
            'url': 'https://b.test',
            'kind': 'backup',
            'source': 'Wikipedia',
          },
          {
            'title': 'P',
            'url': 'https://p.test',
            'kind': 'primary',
            'source': 'GeeksforGeeks',
          },
          {
            'title': 'X',
            'url': 'http://x.test',
            'kind': 'primary',
            'source': null,
          },
        ];
      final links = await server.source.linksFor('t1');
      expect(
        [for (final l in links) l.url],
        ['https://p.test', 'https://b.test'],
      );
    });

    // 20270101090000_programming_dsa_tracks.sql adds practice links (linked
    // problems) and the sort_order and language columns. This app does not
    // show practice links yet: it must keep working and simply leave them out.
    test('practice links and the new columns are ignored', () async {
      Map<String, dynamic> link(String url, String kind, int order) => {
        'title': kind,
        'url': url,
        'kind': kind,
        'source': 'LeetCode',
        'sort_order': order,
        'language': kind == 'practice' ? 'cpp' : null,
      };
      final server = _Server()
        ..resources = [
          link('https://leetcode.com/problems/two-sum/', 'practice', 3),
          link('https://usaco.guide/bronze/intro-sets', 'primary', 1),
          link('https://www.programiz.com/dsa/hash-table', 'backup', 2),
        ]
        ..detail = [
          {
            ..._topic('t1', 'Hashing: sets and maps'),
            'study_resources': [
              link('https://leetcode.com/problems/two-sum/', 'practice', 3),
              link('https://usaco.guide/bronze/intro-sets', 'primary', 1),
            ],
          },
        ];
      final links = await server.source.linksFor('t1');
      expect(
        [for (final l in links) l.url],
        [
          'https://usaco.guide/bronze/intro-sets',
          'https://www.programiz.com/dsa/hash-table',
        ],
      );
      final detail = await server.source.loadTrack('dsa');
      expect(
        [for (final l in detail.topics.single.links) l.url],
        ['https://usaco.guide/bronze/intro-sets'],
      );
    });

    test('programming is listed before DSA, all basics', () async {
      final server = _Server()
        ..topics = [
          {'track': 'dsa', 'stage': 'foundation', 'est_minutes': 50},
          {'track': 'dsa', 'stage': 'interview', 'est_minutes': 300},
          {'track': 'programming', 'stage': 'foundation', 'est_minutes': 55},
          {'track': 'programming', 'stage': 'foundation', 'est_minutes': 85},
        ];
      final tracks = await server.source.loadTracks();
      expect(
        [for (final t in tracks) t.name],
        ['Programming', 'Data Structures and Algorithms'],
      );
      expect(topicCountText(tracks.first), '2 basics');
      expect(tracks.first.totalMinutes, 140);
    });
  });

  group('rules in plain words', () {
    test('estimates, counts and waiting text', () {
      expect(estimateText(939), 'About 16 hours (an estimate)');
      expect(estimateText(45), 'About 45 minutes (an estimate)');
      const summary = TrackSummary(
        track: 'os',
        name: 'Operating Systems',
        foundationCount: 12,
        interviewCount: 6,
        totalMinutes: 939,
        state: TrackState.notStarted,
      );
      expect(topicCountText(summary), '12 basics and 6 interview topics');
      final topics = [
        const TrackTopic(
          id: 'a',
          name: 'Processes',
          stage: TopicStage.foundation,
          minutes: 30,
          sortOrder: 1,
        ),
        const TrackTopic(
          id: 'b',
          name: 'Threads',
          stage: TopicStage.foundation,
          minutes: 30,
          sortOrder: 2,
          prereqIds: ['a'],
        ),
        const TrackTopic(
          id: 'c',
          name: 'Interview',
          stage: TopicStage.interview,
          minutes: 60,
          sortOrder: 3,
          prereqIds: ['a', 'b'],
        ),
      ];
      final unknown = TrackDetail(summary: summary, topics: topics);
      expect(
        unknown.waitingText(topics[2]),
        'Waiting until you finish: Processes, Threads.',
      );
      expect(unknown.waitingText(topics[1]), 'Best after: Processes.');
      expect(unknown.waitingText(topics[0]), isNull);
      final comfortable = TrackDetail(
        summary: TrackSummary(
          track: 'os',
          name: 'Operating Systems',
          foundationCount: 2,
          interviewCount: 1,
          totalMinutes: 120,
          state: TrackState.active,
          level: KnowledgeLevel.comfortable,
        ),
        topics: topics,
      );
      expect(
        comfortable.waitingText(topics[2]),
        'Best after: Processes, Threads.',
      );
    });

    test('proof follows the database rules', () {
      expect(proofProblem(), isNull);
      expect(proofProblem(url: 'https://x.test/notes'), isNull);
      expect(proofProblem(url: 'http://x.test'), proofUrlError);
      expect(proofProblem(url: 'https://x.test/a b'), proofUrlError);
      expect(proofProblem(url: 'https://${'a' * 2000}'), proofUrlError);
      expect(proofProblem(note: 'n' * 1001), proofNoteError);
    });

    test('the plan sheet names tracks, never shows their id', () {
      expect(
        behindMessage('os', 2),
        'We moved your Operating Systems plan by 2 weeks.',
      );
      expect(behindMessage('DSA', 1), 'We moved your DSA plan by 1 week.');
    });
  });

  group('actions', () {
    ProviderContainer container(_Server server) {
      final c = ProviderContainer(
        overrides: [
          placementDataSourceProvider.overrideWithValue(server.source),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('a failed save says nothing was saved', () async {
      final server = _Server();
      server.s.failing = true;
      final actions = container(server).read(placementActionsProvider);
      expect(await actions.start('os'), placementServerError);
      expect(await actions.pause('os'), placementServerError);
      expect(await actions.resume('os'), placementServerError);
      expect(
        await actions.setLevel('os', KnowledgeLevel.learning),
        placementServerError,
      );
    });

    test('offline', () async {
      final server = _Server();
      server.s.offline = true;
      final actions = container(server).read(placementActionsProvider);
      expect(await actions.start('os'), placementOfflineError);
      expect(await actions.markDone('os', 't1'), placementOfflineError);
    });

    test('a bad proof link is refused before any request', () async {
      final server = _Server();
      final actions = container(server).read(placementActionsProvider);
      expect(
        await actions.markDone('os', 't1', proofUrl: 'http://x.test'),
        proofUrlError,
      );
      expect(server.s.requests, isEmpty);
    });

    test('the server refusing a proof is explained', () async {
      final server = _Server();
      server.s
        ..failing = true
        ..failCode = '23514';
      final actions = container(server).read(placementActionsProvider);
      expect(
        await actions.markDone('os', 't1', proofUrl: 'https://x.test'),
        proofUrlError,
      );
    });
  });

  group('Placement prep page', () {
    testWidgets('lists the track with counts and an estimate, no raw values', (
      tester,
    ) async {
      final server = _Server();
      await _open(tester, server, AppRoutes.placementPrep);
      expect(find.text('Operating Systems'), findsOneWidget);
      expect(find.text('12 basics and 6 interview topics'), findsOneWidget);
      expect(find.text('About 16 hours (an estimate)'), findsOneWidget);
      expect(find.text(startExplanation), findsOneWidget);
      expect(find.text('Start'), findsOneWidget);
      _noRawValues();
      expect(server.writes, isEmpty); // opening it changes nothing
    });

    testWidgets('no tracks', (tester) async {
      await _open(tester, _Server()..topics = [], AppRoutes.placementPrep);
      expect(find.text('No tracks are ready yet.'), findsOneWidget);
    });

    testWidgets('offline load shows a retry', (tester) async {
      final server = _Server();
      server.s.offline = true;
      await _open(tester, server, AppRoutes.placementPrep);
      // The client retries a failed read a few times before giving up.
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.text(placementOfflineError), findsOneWidget);
      server.s.offline = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Operating Systems'), findsOneWidget);
    });

    testWidgets(
      'start with an unknown level asks first, then offers Plan my week',
      (tester) async {
        final server = _Server();
        await _open(tester, server, AppRoutes.placementPrep);
        await tester.tap(find.text('Start'));
        await tester.pumpAndSettle();
        expect(
          find.text('How well do you know Operating Systems?'),
          findsOneWidget,
        );
        for (final l in ['Never learnt', 'Still learning', 'Comfortable']) {
          expect(find.text(l), findsOneWidget);
        }
        await tester.tap(find.text('Still learning'));
        await tester.pumpAndSettle();
        final [level, track] = server.writes;
        expect(_body(level)['level'], 'learning');
        expect(track.url.path, endsWith('/student_tracks'));
        expect(find.text('You started Operating Systems'), findsOneWidget);
        expect(find.text('Plan my week'), findsOneWidget);
        await tester.tap(find.text('Not now'));
        await tester.pumpAndSettle();
        expect(server.writes, hasLength(2)); // nothing planned by itself
      },
    );

    testWidgets('closing the level question starts nothing', (tester) async {
      final server = _Server();
      await _open(tester, server, AppRoutes.placementPrep);
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(5, 5)); // outside the dialog
      await tester.pumpAndSettle();
      expect(server.writes, isEmpty);
    });

    testWidgets('a known level is not asked again', (tester) async {
      final server = _Server()
        ..levels = [
          {'track': 'os', 'level': 'comfortable'},
        ];
      await _open(tester, server, AppRoutes.placementPrep);
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(
        find.text('How well do you know Operating Systems?'),
        findsNothing,
      );
      expect(
        [for (final r in server.writes) r.url.path.split('/').last],
        ['student_tracks'],
      );
    });

    testWidgets('a failed start says so and changes nothing on screen', (
      tester,
    ) async {
      final server = _Server()
        ..levels = [
          {'track': 'os', 'level': 'learning'},
        ];
      await _open(tester, server, AppRoutes.placementPrep);
      server.s.failing = true;
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(find.text(placementServerError), findsOneWidget);
      expect(find.text('You started Operating Systems'), findsNothing);
    });

    testWidgets('pause and resume', (tester) async {
      final server = _Server()
        ..tracks = [
          {'track': 'os', 'started_on': '2026-12-20', 'paused_at': null},
        ];
      await _open(tester, server, AppRoutes.placementPrep);
      await tester.tap(find.text('Pause'));
      await tester.pumpAndSettle();
      expect(
        find.text('Operating Systems paused. Your progress is kept.'),
        findsOneWidget,
      );
      server.tracks = [
        {
          'track': 'os',
          'started_on': '2026-12-20',
          'paused_at': '2026-12-24T00:00:00Z',
        },
      ];
      await tester.tap(
        find.text('Pause'),
      ); // the list reloads only after a save
      await tester.pumpAndSettle();
      server.s.requests.clear();
      expect(find.text('Resume'), findsOneWidget);
      expect(find.text(pausedExplanation), findsOneWidget);
      await tester.tap(find.text('Resume'));
      await tester.pumpAndSettle();
      expect(_body(server.writes.single), {'paused_at': null});
      expect(server.s.requests.where((r) => r.method == 'DELETE'), isEmpty);
    });
  });

  group('coding language', () {
    ChoiceChip chip(WidgetTester tester, String label) =>
        tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label));

    testWidgets('Placement prep: C++, Java, Python or Other, nothing '
        'chosen; a tap saves it; Check your level opens the level check', (
      tester,
    ) async {
      final server = _Server();
      server.s.onWrite = (r) => server.language = _body(r)['language'];
      await _open(tester, server, AppRoutes.placementPrep);
      for (final l in ['C++', 'Java', 'Python', 'Other']) {
        expect(chip(tester, l).selected, isFalse, reason: l);
      }
      await tester.tap(find.text('Python'));
      await tester.pumpAndSettle();
      final saved = server.writes.single;
      expect(saved.url.path, endsWith('/student_coding_language'));
      expect(_body(saved), {'user_id': 'user-1', 'language': 'python'});
      expect(chip(tester, 'Python').selected, isTrue);

      await tester.tap(find.text(levelCheckTitle));
      await tester.pumpAndSettle();
      expect(find.text('Level check page'), findsOneWidget);
    });

    testWidgets('the programming page: the language, and a note that the '
        'beginner steps are in C++', (tester) async {
      final server = _Server()..language = 'python';
      await _open(tester, server, 'programming');
      expect(chip(tester, 'Python').selected, isTrue);
      expect(
        find.text(
          'The beginner steps are written in C++ for now. The ideas are the '
          'same in Python.',
        ),
        findsOneWidget,
      );
      expect(find.text(levelCheckTitle), findsOneWidget);
    });

    testWidgets('the DSA page shows the language and each topic\'s standing '
        'from the level check', (tester) async {
      final server = _Server()..language = 'cpp';
      await _open(
        tester,
        server,
        'dsa',
        outcome: LevelCheckOutcome.fromJson({
          'language': 'cpp',
          'parts': {'programming': 'passed', 'dsa_basics': 'in_progress'},
          'known': [
            {'id': '${_f}1', 'name': 'Processes'},
          ],
          'likely_known': [
            {'id': '${_f}2', 'topic': 'Threads'},
          ],
          'failed': ['${_i}1'],
          'topics': [
            {
              'id': '${_f}1',
              'name': 'Processes',
              'track': 'dsa',
              'standing': 'known',
            },
            {
              'id': '${_f}2',
              'name': 'Threads',
              'track': 'dsa',
              'standing': 'likely_known',
            },
            {'id': '${_i}1', 'name': 'Interview', 'track': 'dsa'},
          ],
        }),
      );
      expect(chip(tester, 'C++').selected, isTrue);
      expect(find.textContaining('written in C++ for now'), findsNothing);
      await tester.scrollUntilVisible(find.text('Known'), 200);
      expect(find.text('Confirm with one problem'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Worth learning properly'),
        200,
      );
      // The check's summary replaces the stated level.
      expect(find.textContaining('Your level'), findsNothing);
      expect(
        find.text(
          'Level check: 1 topic known, 1 to confirm with one problem, 1 to '
          'learn properly.',
        ),
        findsOneWidget,
      );
      await tester.ensureVisible(find.text('See your level check'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('See your level check'));
      await tester.pumpAndSettle();
      expect(find.text('Level check page'), findsOneWidget);
    });

    testWidgets('other tracks have no language choice and keep the level '
        'row', (tester) async {
      await _open(tester, _Server(), 'os');
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.text(levelCheckTitle), findsNothing);
      expect(find.text('Your level: not set yet'), findsOneWidget);
    });

    testWidgets('the programming page: the check not taken yet, with a link '
        'to it, and no level row', (tester) async {
      await _open(tester, _Server(), 'programming');
      expect(find.text('Level check: not taken yet.'), findsOneWidget);
      expect(find.textContaining('Your level'), findsNothing);
      expect(find.text('Set'), findsNothing);
      await tester.tap(find.text(levelCheckTitle));
      await tester.pumpAndSettle();
      expect(find.text('Level check page'), findsOneWidget);
    });
  });

  group('starting Programming or DSA', () {
    testWidgets('with a level-check result, no level is asked or saved', (
      tester,
    ) async {
      final server = _Server()
        ..checkResults = [
          {'id': 'r1'},
        ];
      await _open(tester, server, 'dsa');
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(find.text('How well do you know DSA?'), findsNothing);
      expect(find.textContaining('How well do you know'), findsNothing);
      expect(server.writes.single.url.path, endsWith('/student_tracks'));
      expect(_body(server.writes.single)['track'], 'dsa');
      expect(
        find.text('You started Data Structures and Algorithms'),
        findsOneWidget,
      );
    });

    testWidgets('with no result, "Check your level" is offered next to the '
        'levels, and opens the level check without starting', (tester) async {
      final server = _Server();
      await _open(tester, server, 'programming');
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(find.text('How well do you know Programming?'), findsOneWidget);
      expect(find.text('Never learnt'), findsOneWidget);
      await tester.tap(find.text('Not sure? $levelCheckTitle'));
      await tester.pumpAndSettle();
      expect(find.text(levelCheckIntro), findsOneWidget);
      expect(server.writes, isEmpty);
    });

    testWidgets('with no result, a level can still be chosen as before', (
      tester,
    ) async {
      final server = _Server();
      await _open(tester, server, 'dsa');
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Never learnt'));
      await tester.pumpAndSettle();
      expect(server.writes.map((r) => r.url.path.split('/').last), [
        'student_knowledge',
        'student_tracks',
      ]);
    });

    testWidgets('other tracks never offer the level check', (tester) async {
      await _open(tester, _Server(), 'os');
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(find.textContaining('How well do you know'), findsOneWidget);
      expect(find.textContaining(levelCheckTitle), findsNothing);
    });
  });

  group('track page', () {
    late List<Uri> opened;
    setUp(() {
      opened = [];
      openStudyLinkInBrowser = (url) async {
        opened.add(url);
        return true;
      };
    });

    testWidgets('topics in order, grouped, with what each still needs', (
      tester,
    ) async {
      await _open(tester, _Server(), 'os');
      expect(find.text('BASICS'), findsOneWidget);
      expect(find.text('INTERVIEW PREP'), findsOneWidget);
      expect(find.text('0 of 3 done'), findsOneWidget);
      expect(find.text('Your level: not set yet'), findsOneWidget);
      expect(
        find.text('Waiting until you finish: Processes, Threads.'),
        findsOneWidget,
      );
      expect(find.text('Best after: Processes.'), findsOneWidget);
      final y = [
        for (final n in [
          'Processes',
          'Threads',
          'Interview: processes and threads',
        ])
          tester.getTopLeft(find.text(n)).dy,
      ];
      expect(y, [...y]..sort());
      _noRawValues();
    });

    testWidgets('changing the level saves it', (tester) async {
      final server = _Server();
      await _open(tester, server, 'os');
      await tester.tap(find.text('Set'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Comfortable'));
      await tester.pumpAndSettle();
      expect(_body(server.writes.single), {
        'user_id': 'user-1',
        'track': 'os',
        'level': 'comfortable',
      });
    });

    testWidgets(
      'a topic opens its links outside the app and is marked done with proof',
      (tester) async {
        final server = _Server();
        await _open(tester, server, 'os');
        await tester.tap(find.text('Processes'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open on GeeksforGeeks'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Backup: OSTEP'));
        await tester.pumpAndSettle();
        expect(opened, [
          Uri.parse('https://www.geeksforgeeks.org/operating-systems/x/'),
          Uri.parse('https://pages.cs.wisc.edu/~remzi/OSTEP/cpu-intro.pdf'),
        ]);

        await tester.enterText(
          find.widgetWithText(TextField, 'Proof link (optional)'),
          'http://notes',
        );
        await tester.tap(find.text('Mark as done'));
        await tester.pumpAndSettle();
        expect(find.text(proofUrlError), findsOneWidget);
        expect(server.writes, isEmpty);

        await tester.enterText(
          find.widgetWithText(TextField, 'Proof link (optional)'),
          'https://notes.test/p',
        );
        await tester.tap(find.text('Mark as done'));
        await tester.pumpAndSettle();
        expect(_body(server.writes.single), {
          'user_id': 'user-1',
          'study_topic_id': '${_f}1',
          'status': 'done',
          'proof_url': 'https://notes.test/p',
        });
        expect(find.text('Processes is marked as done.'), findsOneWidget);
      },
    );

    testWidgets('a link that cannot open says so', (tester) async {
      openStudyLinkInBrowser = (_) async => false;
      await _open(tester, _Server(), 'os');
      await tester.tap(find.text('Processes'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open on GeeksforGeeks'));
      await tester.pumpAndSettle();
      expect(
        find.text("Couldn't open the link. Try the backup link."),
        findsOneWidget,
      );
    });

    testWidgets('an unknown track id is never shown', (tester) async {
      await _open(tester, _Server(), 'mystery');
      expect(find.text('This track is not available.'), findsOneWidget);
      expect(find.textContaining('mystery'), findsNothing);
    });
  });

  group('dashboard task', () {
    late List<Uri> opened;
    setUp(() {
      opened = [];
      openStudyLinkInBrowser = (url) async {
        opened.add(url);
        return true;
      };
    });

    Future<_Server> pumpSheet(WidgetTester tester, DashboardTask task) async {
      final server = _Server()
        ..resources = [
          {
            'title': 'P',
            'url': 'https://p.test/page',
            'kind': 'primary',
            'source': 'GeeksforGeeks',
          },
        ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            placementDataSourceProvider.overrideWithValue(server.source),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TaskOptionsSheet(
                  task: task,
                  messenger: ScaffoldMessenger.of(context),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return server;
    }

    testWidgets('a task linked to a study topic offers its link', (
      tester,
    ) async {
      await pumpSheet(
        tester,
        const DashboardTask(
          id: 't1',
          title: 'Processes',
          subject: 'Operating Systems',
          timerDuration: Duration(minutes: 30),
          fromNova: true,
          studyTopicId: 'topic-1',
          studyTopicName: 'Processes',
        ),
      );
      await tester.tap(find.text('Open study link'));
      await tester.pumpAndSettle();
      expect(opened, [Uri.parse('https://p.test/page')]);
    });

    testWidgets('a task without a topic has no link', (tester) async {
      await pumpSheet(
        tester,
        const DashboardTask(
          id: 't2',
          title: 'Lab',
          subject: 'Lab',
          timerDuration: Duration(minutes: 30),
        ),
      );
      expect(find.text('Open study link'), findsNothing);
    });
  });
}
