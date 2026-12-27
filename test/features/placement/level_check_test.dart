import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart'
    show SignedInUserId, signedInUserIdProvider;
import 'package:Skolar/features/dashboard/presentation/providers/student_goals_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/week_plan_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/plan_week_sheet.dart';
import 'package:Skolar/features/placement/data/level_check_datasource.dart';
import 'package:Skolar/features/placement/data/placement_datasource.dart';
import 'package:Skolar/features/placement/data/placement_forecast_datasource.dart';
import 'package:Skolar/features/placement/domain/level_check.dart';
import 'package:Skolar/features/placement/domain/placement.dart';
import 'package:Skolar/features/placement/domain/placement_forecast.dart'
    show startProgrammingLabel;
import 'package:Skolar/features/placement/presentation/pages/level_check_pages.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart';
import 'package:Skolar/features/placement/presentation/widgets/placement_widgets.dart';

import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart'
    show ChunkyButton;

import '../dashboard/week_plan_fixtures.dart';
import '../study_setup/fake_server.dart';

/// Noon on 25 Dec 2026 in India.
final _now = DateTime.utc(2026, 12, 25, 6, 30);
const _today = '2026-12-25';

Map<String, dynamic> _problem(String id, String part, int pos, String title) =>
    {
      'id': id,
      'part': part,
      'position': pos,
      'title': title,
      'url': 'https://leetcode.com/problems/$id/',
      'source': 'LeetCode',
      'is_active': true,
    };

final _parts = [
  {
    'part': 'programming',
    'position': 1,
    'name': 'Programming',
    'minutes': 60,
    'level_check_problems': [
      _problem('p1', 'programming', 1, 'Fizz Buzz'),
      _problem('p2', 'programming', 2, 'Running Sum of 1d Array'),
      _problem('p3', 'programming', 3, 'Reverse String'),
    ],
  },
  {
    'part': 'dsa_basics',
    'position': 2,
    'name': 'DSA basics',
    'minutes': 75,
    'level_check_problems': [
      _problem('d1', 'dsa_basics', 1, 'Two Sum'),
      _problem('d2', 'dsa_basics', 2, 'Best Time to Buy and Sell Stock'),
      _problem('d3', 'dsa_basics', 3, 'Valid Parentheses'),
    ],
  },
];

/// The student's rows on a fake Supabase, kept as writes arrive.
class _Store {
  final s = FakeServer();
  String? language;
  final answers = <Map<String, dynamic>>[];
  var _next = 0;

  _Store() {
    s.respond = (r) {
      final path = r.url.path;
      if (path.endsWith('/level_check_parts')) return _parts;
      if (path.endsWith('/student_coding_language')) {
        return [
          if (language != null) {'language': language},
        ];
      }
      if (path.endsWith('/student_problem_results')) {
        final check = r.url.queryParameters.containsKey(
          'level_check_problem_id',
        );
        return [
          for (final a in answers.reversed)
            if ((a['level_check_problem_id'] != null) == check) a,
        ];
      }
      return const [];
    };
    s.onWrite = (r) {
      final path = r.url.path;
      if (path.endsWith('/student_coding_language')) {
        language = (jsonDecode(r.body) as Map)['language'] as String;
      }
      if (!path.endsWith('/student_problem_results')) return;
      final body = Map<String, dynamic>.from(jsonDecode(r.body) as Map);
      if (r.method == 'PATCH') {
        final id = r.url.queryParameters['id']!.substring(3); // eq.<id>
        answers.firstWhere((a) => a['id'] == id)['outcome'] = body['outcome'];
        return;
      }
      final pid = body['level_check_problem_id'];
      final same = pid == null
          ? null
          : answers.where((a) => a['level_check_problem_id'] == pid);
      if (same != null && same.isNotEmpty) {
        same.first['outcome'] = body['outcome'];
        return;
      }
      answers.add({
        'id': 'r${_next++}',
        'level_check_problem_id': pid,
        'study_resource_id': body['study_resource_id'],
        'outcome': body['outcome'],
        'recorded_on': _today,
        'created_at': '2026-12-25T06:30:0${_next}Z',
      });
    };
  }

  void answer(String problemId, String outcome, {String on = _today}) =>
      answers.add({
        'id': 'r${_next++}',
        'level_check_problem_id': problemId,
        'study_resource_id': null,
        'outcome': outcome,
        'recorded_on': on,
        'created_at': '${on}T06:00:00Z',
      });

  LevelCheckDataSource get source =>
      LevelCheckDataSource(s.client, currentUserId: () => s.userId);

  List<http.Request> get writes => [
    for (final r in s.requests)
      if (r.method != 'GET') r,
  ];
}

/// The Placement prep tracks (Programming and DSA have topics) and the
/// student's track rows, kept as writes arrive.
class _Tracks {
  final s = FakeServer();
  final rows = <Map<String, dynamic>>[];

  _Tracks({Map<String, String?> started = const {}}) {
    started.forEach(
      (track, pausedAt) => rows.add({
        'track': track,
        'started_on': '2026-12-01',
        'paused_at': pausedAt,
      }),
    );
    s.respond = (r) {
      final path = r.url.path;
      if (path.endsWith('/study_topics')) {
        return [
          for (final t in ['programming', 'dsa'])
            {'track': t, 'stage': 'foundation', 'est_minutes': 60},
        ];
      }
      if (path.endsWith('/student_tracks')) return rows;
      return const [];
    };
    s.onWrite = (r) {
      if (!r.url.path.endsWith('/student_tracks')) return;
      final track = r.url.queryParameters['track']?.substring(3); // eq.<id>
      if (r.method == 'PATCH') {
        rows.firstWhere((row) => row['track'] == track)['paused_at'] = null;
      }
    };
  }

  List<http.Request> get writes => [
    for (final r in s.requests)
      if (r.method != 'GET') r,
  ];
}

class _FakeApi extends LevelCheckApi {
  _FakeApi(this.answer) : super(Dio(), currentUserId: () => 'user-1');
  Future<LevelCheckOutcome> Function() answer;
  int loads = 0;

  @override
  Future<LevelCheckOutcome> load(String userId) {
    loads++;
    return answer();
  }
}

Map<String, dynamic> _topic(String id, String name, String track, String s) => {
  'id': id,
  'name': name,
  'track': track,
  'standing': s,
};

/// After the Programming part: all of it known, one DSA topic to confirm,
/// and DSA basics next.
final _afterProgramming = LevelCheckOutcome.fromJson({
  'language': 'python',
  'parts': {
    'programming': 'passed',
    'dsa_basics': 'untried',
    'dsa_patterns': 'untried',
    'dsa_hard': 'untried',
  },
  'next_part': 'dsa_basics',
  'ended': false,
  'known': [
    {'id': 'p-io', 'name': 'Input, output and variables'},
    {'id': 'p-loops', 'name': 'Loops'},
  ],
  'likely_known': [
    {
      'id': 'd-arrays',
      'topic': 'Arrays and strings',
      'problem_id': 'res-move-zeroes',
      'confirm_with': 'Move Zeroes',
      'url': 'https://leetcode.com/problems/move-zeroes/',
      'minutes': 20,
    },
  ],
  'not_for_language': [
    {'id': 'p-pointers', 'name': 'Pointers and references'},
  ],
  'failed': <String>[],
  'topics': [
    _topic('p-io', 'Input, output and variables', 'programming', 'known'),
    _topic('p-loops', 'Loops', 'programming', 'known'),
    _topic('d-arrays', 'Arrays and strings', 'dsa', 'likely_known'),
    _topic(
      'p-pointers',
      'Pointers and references',
      'programming',
      'not_for_language',
    ),
  ],
});

/// DSA basics not passed: the check ends, with topics to study.
final _afterBasicsNotPassed = LevelCheckOutcome.fromJson({
  'language': 'java',
  'parts': {
    'programming': 'passed',
    'dsa_basics': 'failed',
    'dsa_patterns': 'untried',
    'dsa_hard': 'untried',
  },
  'next_part': null,
  'ended': true,
  'end_reason': 'basics_not_passed',
  'known': [
    {'id': 'p-io', 'name': 'Input, output and variables'},
  ],
  'likely_known': <Object>[],
  'not_for_language': <Object>[],
  'failed': ['d-hashing', 'd-stacks'],
  'topics': [
    _topic('p-io', 'Input, output and variables', 'programming', 'known'),
    _topic('d-hashing', 'Hashing', 'dsa', 'untried'),
    _topic('d-stacks', 'Stacks and queues', 'dsa', 'untried'),
  ],
});

class _User extends SignedInUserId {
  @override
  String? build() => 'user-1';
}

Future<ProviderContainer> _pump(
  WidgetTester tester,
  _Store store, {
  _FakeApi? api,
  Widget home = const LevelCheckPage(),
  Size size = const Size(400, 900),
  double textScale = 1,
  _Tracks? tracks,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final placement = (tracks ?? _Tracks()).s;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        levelCheckDataSourceProvider.overrideWithValue(store.source),
        levelCheckApiProvider.overrideWithValue(
          api ?? _FakeApi(() async => _afterProgramming),
        ),
        levelCheckClockProvider.overrideWithValue(() => _now),
        placementDataSourceProvider.overrideWithValue(
          PlacementDataSource(placement.client, currentUserId: () => 'user-1'),
        ),
        signedInUserIdProvider.overrideWith(_User.new),
        weekPlanSyncProvider.overrideWithValue(() async => true),
        weekPlanRepositoryProvider.overrideWithValue(FakeWeekPlanRepository()),
        studentGoalsRepositoryProvider.overrideWithValue(
          FakeStudentGoalsRepository(),
        ),
        weekPlanClockProvider.overrideWithValue(
          () => DateTime(2026, 12, 22, 9),
        ),
        weekPlanIdProvider.overrideWithValue(() => 'req-1'),
        weekPlanAfterSaveProvider.overrideWithValue(() async {}),
      ],
      child: MaterialApp(
        home: home,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byWidget(home)));
}

ChoiceChip _chip(WidgetTester tester, String label, {int index = 0}) =>
    tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label).at(index));

/// No screen calls a part not passed a failure.
final _failWords = find.textContaining(
  RegExp(r'\bfail|\bfailed|\bwrong|\bbad\b', caseSensitive: false),
);

void main() {
  setUp(() => openStudyLinkInBrowser = (_) async => true);

  group('first screen', () {
    testWidgets('explains the check in two lines, asks the language with '
        'nothing chosen, and waits for it before a part opens', (tester) async {
      final store = _Store();
      await _pump(tester, store);
      expect(find.text(levelCheckIntro), findsOneWidget);
      expect(find.text(levelCheckIntro2), findsOneWidget);
      expect(find.text(chooseLanguagePrompt), findsOneWidget);
      for (final l in CodingLanguage.values) {
        expect(_chip(tester, l.label).selected, isFalse);
      }
      expect(find.textContaining('recommend'), findsNothing);
      expect(find.text(startProgrammingLabel), findsOneWidget);

      await tester.tap(find.text('Programming'));
      await tester.pumpAndSettle();
      expect(find.text(aloneMeaning), findsNothing); // still here

      await tester.tap(find.text('Python'));
      await tester.pumpAndSettle();
      final saved = store.writes.single;
      expect(saved.url.path, endsWith('/student_coding_language'));
      expect(saved.url.queryParameters['on_conflict'], 'user_id');
      expect(jsonDecode(saved.body), {
        'user_id': 'user-1',
        'language': 'python',
      });
      expect(_chip(tester, 'Python').selected, isTrue);
      expect(find.text('Your coding language'), findsOneWidget);

      await tester.tap(find.text('Programming'));
      await tester.pumpAndSettle();
      expect(find.text(aloneMeaning), findsOneWidget);
    });

    testWidgets('with a saved language it is shown, not asked, and every '
        'part says how long it takes', (tester) async {
      final store = _Store()..language = 'java';
      await _pump(tester, store);
      expect(find.text(chooseLanguagePrompt), findsNothing);
      expect(_chip(tester, 'Java').selected, isTrue);
      expect(
        find.text('3 problems · about 60 minutes for all three'),
        findsOneWidget,
      );
      expect(
        find.text('3 problems · about 75 minutes for all three'),
        findsOneWidget,
      );
    });

    testWidgets('a failed language save says so and changes nothing', (
      tester,
    ) async {
      final store = _Store()..language = 'java';
      await _pump(tester, store);
      store.s.failing = true;
      await tester.tap(find.text('C++'));
      await tester.pumpAndSettle();
      expect(find.text(placementServerError), findsOneWidget);
      expect(_chip(tester, 'Java').selected, isTrue);
      expect(_chip(tester, 'C++').selected, isFalse);
      expect(store.language, 'java');
    });

    testWidgets('offline: says so, and Try again loads it', (tester) async {
      final store = _Store()..s.offline = true;
      await _pump(tester, store);
      await tester.pump(const Duration(minutes: 1)); // Supabase's retries
      await tester.pumpAndSettle();
      expect(find.text(placementOfflineError), findsOneWidget);

      store.s.offline = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text(levelCheckIntro), findsOneWidget);
    });

    testWidgets('with answers already given: carry on where it stopped, or '
        'see what they show', (tester) async {
      final store = _Store()..language = 'python';
      for (final p in ['p1', 'p2', 'p3']) {
        store.answer(p, 'alone');
      }
      await _pump(tester, store);
      expect(find.text('3 of 3 answered'), findsOneWidget);
      await tester.tap(find.text('Carry on: DSA basics'));
      await tester.pumpAndSettle();
      expect(find.text('1. Two Sum'), findsOneWidget);
    });
  });

  group('a part', () {
    testWidgets('each problem has Open and one tap; leaving halfway keeps '
        'the answers', (tester) async {
      final store = _Store()..language = 'python';
      final opened = <Uri>[];
      openStudyLinkInBrowser = (url) async {
        opened.add(url);
        return true;
      };
      await _pump(tester, store);
      await tester.tap(find.text('Programming'));
      await tester.pumpAndSettle();
      expect(find.text('About 60 minutes for all three'), findsOneWidget);
      expect(find.text(aloneMeaning), findsOneWidget);
      expect(find.text(sameDayNote), findsOneWidget);
      expect(find.text('Open on LeetCode'), findsNWidgets(3));

      await tester.tap(find.text('Open on LeetCode').first);
      await tester.pumpAndSettle();
      expect(opened.single.toString(), 'https://leetcode.com/problems/p1/');

      await tester.tap(find.text('Solved alone').first);
      await tester.pumpAndSettle();
      final saved = store.writes.single;
      expect(
        saved.url.queryParameters['on_conflict'],
        'user_id,level_check_problem_id',
      );
      expect(jsonDecode(saved.body), {
        'user_id': 'user-1',
        'level_check_problem_id': 'p1',
        'outcome': 'alone',
      });
      expect(_chip(tester, 'Solved alone').selected, isTrue);
      await tester.scrollUntilVisible(
        find.text('1 of 3 answered. You can stop and carry on later.'),
        200,
      );

      // Changed the same day.
      await tester.scrollUntilVisible(find.text('Needed help').first, -200);
      await tester.tap(find.text('Needed help').first);
      await tester.pumpAndSettle();
      expect(store.answers.single['outcome'], 'with_help');
      expect(_chip(tester, 'Needed help').selected, isTrue);
      expect(_chip(tester, 'Solved alone').selected, isFalse);

      // Leave and come back: the answer is still there.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('1 of 3 answered'), findsOneWidget);
      await tester.tap(find.text('Programming'));
      await tester.pumpAndSettle();
      expect(_chip(tester, 'Needed help').selected, isTrue);
    });

    testWidgets('a tap from an earlier day stays as it was', (tester) async {
      final store = _Store()..language = 'python';
      store.answer('p1', 'could_not', on: '2026-12-20');
      await _pump(
        tester,
        store,
        home: const LevelCheckPartPage(partId: 'programming'),
      );
      expect(find.text(lockedNote), findsOneWidget);
      expect(_chip(tester, "Couldn't solve").selected, isTrue);
      expect(_chip(tester, 'Solved alone').onSelected, isNull);
      await tester.tap(find.text('Solved alone').first);
      await tester.pumpAndSettle();
      expect(store.writes, isEmpty);
    });

    testWidgets('a failed save says so and leaves the tap as it was', (
      tester,
    ) async {
      final store = _Store()..language = 'python';
      await _pump(
        tester,
        store,
        home: const LevelCheckPartPage(partId: 'programming'),
      );
      store.s.failing = true;
      await tester.tap(find.text('Solved alone').first);
      await tester.pumpAndSettle();
      expect(find.text(placementServerError), findsOneWidget);
      expect(_chip(tester, 'Solved alone').selected, isFalse);
      expect(store.answers, isEmpty);
    });

    testWidgets('the database refusing a later change is explained', (
      tester,
    ) async {
      final store = _Store()..language = 'python';
      await _pump(
        tester,
        store,
        home: const LevelCheckPartPage(partId: 'programming'),
      );
      store.s
        ..failing = true
        ..failCode = 'PR001';
      await tester.tap(find.text('Solved alone').first);
      await tester.pumpAndSettle();
      expect(find.text(earlierDayError), findsOneWidget);
    });

    testWidgets('all answered: shows the result', (tester) async {
      final store = _Store()..language = 'python';
      final api = _FakeApi(() async => _afterProgramming);
      await _pump(tester, store, api: api);
      await tester.tap(find.text('Programming'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 3; i++) {
        await tester.ensureVisible(find.text('Solved alone').at(i));
        await tester.tap(find.text('Solved alone').at(i));
        await tester.pumpAndSettle();
      }
      expect(store.answers, hasLength(3));
      await tester.ensureVisible(find.text(seeResultLabel));
      await tester.tap(find.text(seeResultLabel));
      await tester.pumpAndSettle();
      expect(find.text(LevelCheckResultPage.title), findsOneWidget);
    });
  });

  group('result', () {
    testWidgets('what they know, what needs one problem, what next, and the '
        'next part or Stop', (tester) async {
      final store = _Store()..language = 'python';
      for (final p in ['p1', 'p2', 'p3']) {
        store.answer(p, 'alone');
      }
      final opened = <Uri>[];
      openStudyLinkInBrowser = (url) async {
        opened.add(url);
        return true;
      };
      await _pump(tester, store, home: const LevelCheckResultPage());
      expect(find.text('What you know'), findsOneWidget);
      expect(find.text('• Input, output and variables'), findsOneWidget);
      expect(find.text('• Loops'), findsOneWidget);
      expect(find.text('One problem to confirm each'), findsOneWidget);
      expect(find.text('Arrays and strings'), findsOneWidget);
      expect(find.text('Confirm: Move Zeroes · about 20 min'), findsOneWidget);
      expect(find.text('What to study next'), findsOneWidget);
      expect(
        find.text('Not needed in Python: Pointers and references.'),
        findsOneWidget,
      );
      expect(_failWords, findsNothing);

      await tester.tap(find.text('Open the problem'));
      await tester.pumpAndSettle();
      expect(
        opened.single.toString(),
        'https://leetcode.com/problems/move-zeroes/',
      );

      // The next part first, the next real step below it, then Stop.
      await tester.ensureVisible(find.text(stopLabel));
      final next = find.text('Next: DSA basics');
      final start = find.text('Start DSA');
      expect(
        find.ancestor(of: next, matching: find.byType(ChunkyButton)),
        findsOneWidget,
      );
      expect(
        find.ancestor(of: start, matching: find.byType(OutlinedButton)),
        findsOneWidget,
      );
      expect(tester.getTopLeft(next).dy, lessThan(tester.getTopLeft(start).dy));
      expect(
        tester.getTopLeft(start).dy,
        lessThan(tester.getTopLeft(find.text(stopLabel)).dy),
      );
      expect(find.textContaining('Plan your week'), findsNothing);
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(find.text('1. Two Sum'), findsOneWidget);
    });

    testWidgets('a part not passed is never called a failure', (tester) async {
      final store = _Store()..language = 'java';
      await _pump(
        tester,
        store,
        api: _FakeApi(() async => _afterBasicsNotPassed),
        home: const LevelCheckResultPage(),
      );
      expect(
        find.text("That's the check done. Here is where to start."),
        findsOneWidget,
      );
      expect(find.text('• Hashing'), findsOneWidget);
      expect(find.text('• Stacks and queues'), findsOneWidget);
      expect(find.text(notPassedNote), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
      expect(find.text(stopLabel), findsNothing);
      expect(_failWords, findsNothing);
    });

    Future<void> ended(WidgetTester tester, _Tracks tracks) => _pump(
      tester,
      _Store()
        ..language = 'java'
        ..answer('d1', 'alone')
        ..answer('d2', 'could_not')
        ..answer('d3', 'could_not'),
      api: _FakeApi(() async => _afterBasicsNotPassed),
      home: const LevelCheckResultPage(),
      tracks: tracks,
    );

    Finder mainButton(String label) => find.ancestor(
      of: find.text(label),
      matching: find.byType(ChunkyButton),
    );

    testWidgets('DSA not started: the main button starts it, with no level '
        'asked; Done is a small link', (tester) async {
      final tracks = _Tracks();
      await ended(tester, tracks);
      await tester.ensureVisible(find.text('Done'));
      expect(mainButton('Start DSA'), findsOneWidget);
      expect(
        find.ancestor(of: find.text('Done'), matching: find.byType(TextButton)),
        findsOneWidget,
      );
      expect(find.byType(ChunkyButton), findsOneWidget);
      await tester.tap(find.text('Start DSA'));
      await tester.pumpAndSettle();
      expect(find.textContaining('How well do you know'), findsNothing);
      expect(tracks.writes.single.url.path, endsWith('/student_tracks'));
    });

    testWidgets('DSA paused: "Resume DSA" resumes it, then offers Plan my '
        'week', (tester) async {
      final tracks = _Tracks(started: {'dsa': '2026-12-10T00:00:00Z'});
      await ended(tester, tracks);
      await tester.ensureVisible(find.text('Done'));
      expect(mainButton('Resume DSA'), findsOneWidget);
      await tester.tap(find.text('Resume DSA'));
      await tester.pumpAndSettle();
      expect(tracks.writes.single.method, 'PATCH');
      expect(
        find.text(
          'Data Structures and Algorithms resumed. Plan your week to include '
          'it again.',
        ),
        findsOneWidget,
      );
      expect(mainButton('Plan my week'), findsOneWidget);
    });

    testWidgets('DSA active: "Plan my week" opens the plan', (tester) async {
      await ended(tester, _Tracks(started: {'dsa': null}));
      await tester.ensureVisible(find.text('Done'));
      expect(mainButton('Plan my week'), findsOneWidget);
      await tester.tap(find.text('Plan my week'));
      await tester.pumpAndSettle();
      expect(find.byType(PlanWeekSheet), findsOneWidget);
    });

    testWidgets('where Programming was not shown, the step is Start '
        'Programming', (tester) async {
      await _pump(
        tester,
        _Store()..language = 'python',
        api: _FakeApi(
          () async => LevelCheckOutcome.fromJson({
            'language': 'python',
            'parts': {
              'programming': 'failed',
              'dsa_basics': 'untried',
              'dsa_patterns': 'untried',
              'dsa_hard': 'untried',
            },
            'next_part': null,
            'ended': true,
            'end_reason': 'programming_not_passed',
            'known': [
              {'id': 'p-io', 'name': 'Input, output and variables'},
            ],
            'failed': ['p-strings'],
            'topics': [
              _topic(
                'p-io',
                'Input, output and variables',
                'programming',
                'known',
              ),
              _topic('p-strings', 'Strings', 'programming', 'untried'),
            ],
          }),
        ),
        home: const LevelCheckResultPage(),
      );
      await tester.ensureVisible(find.text('Done'));
      expect(mainButton('Start Programming'), findsOneWidget);
      expect(find.text('Start DSA'), findsNothing);
      expect(find.text('• Strings'), findsOneWidget);
    });

    testWidgets('offline: says so, and Try again loads it', (tester) async {
      var offline = true;
      final api = _FakeApi(() async {
        if (offline) {
          throw const ForecastException(ForecastErrorKind.offline);
        }
        return _afterProgramming;
      });
      await _pump(
        tester,
        _Store(),
        api: api,
        home: const LevelCheckResultPage(),
      );
      expect(find.text(placementOfflineError), findsOneWidget);
      offline = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('What you know'), findsOneWidget);
    });
  });

  group('small screen and large text', () {
    for (final (name, home) in [
      ('first screen', const LevelCheckPage() as Widget),
      ('a part', const LevelCheckPartPage(partId: 'dsa_basics')),
      ('result', const LevelCheckResultPage()),
    ]) {
      testWidgets(name, (tester) async {
        final store = _Store()..language = 'python';
        store.answer('p1', 'could_not', on: '2026-12-20');
        await _pump(
          tester,
          store,
          home: home,
          size: const Size(320, 568),
          textScale: 2,
        );
        expect(tester.takeException(), isNull);
        await tester.fling(
          find.byType(Scrollable).first,
          const Offset(0, -3000),
          3000,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('topic page', () {
    const confirm = PracticeProblem(
      id: 'res-move-zeroes',
      title: 'Move Zeroes',
      url: 'https://leetcode.com/problems/move-zeroes/',
      source: 'LeetCode',
      minutes: 20,
      sortOrder: 2,
    );
    const topic = TrackTopic(
      id: 'd-arrays',
      name: 'Arrays and strings',
      stage: null,
      minutes: 180,
      sortOrder: 1,
      whyItMatters: 'Most interview problems start with an array.',
      howDeep: 'Indexing, two pointers and prefix sums.',
      whatToSkip: 'Skip suffix arrays.',
      moveOnCheck: 'Solve Two Sum in C++ with a vector.',
      moveOnCheckNotCpp: 'Solve Two Sum alone in your language.',
      practice: [
        PracticeProblem(
          id: 'res-two-sum',
          title: 'Two Sum',
          url: 'https://leetcode.com/problems/two-sum/',
          source: 'LeetCode',
          sortOrder: 1,
        ),
        confirm,
        PracticeProblem(
          id: 'res-cpp',
          title: 'Vector drills',
          url: 'https://example.com/vectors',
          language: 'cpp',
          sortOrder: 3,
        ),
      ],
    );

    Widget sheet() => const Scaffold(
      body: SingleChildScrollView(
        child: TrackTopicSheet(track: 'dsa', topic: topic),
      ),
    );

    testWidgets('why, how deep, what to skip and the move-on check for the '
        'language; the confirming problem first; problems for this language '
        'only', (tester) async {
      final store = _Store()..language = 'python';
      await _pump(tester, store, home: sheet());
      expect(
        find.text(
          'Likely known: solve the first problem below alone to confirm it.',
        ),
        findsOneWidget,
      );
      expect(find.text('Why it matters'), findsOneWidget);
      expect(
        find.text('Most interview problems start with an array.'),
        findsOneWidget,
      );
      expect(find.text('Skip suffix arrays.'), findsOneWidget);
      expect(
        find.text('Solve Two Sum alone in your language.'),
        findsOneWidget,
      );
      expect(find.text('Solve Two Sum in C++ with a vector.'), findsNothing);
      expect(find.text('Vector drills'), findsNothing); // C++ only
      expect(find.text('Confirms this topic'), findsOneWidget);
      double top(String t) => tester.getTopLeft(find.text(t)).dy;
      expect(top('Move Zeroes'), lessThan(top('Two Sum')));
    });

    testWidgets('one tap saves a practice result; the same day changes it, '
        'and a failed save says so', (tester) async {
      final store = _Store()..language = 'cpp';
      await _pump(tester, store, home: sheet());
      expect(find.text('Vector drills'), findsOneWidget); // C++: all of them
      expect(find.text('Solve Two Sum in C++ with a vector.'), findsOneWidget);

      final first = find.byKey(const ValueKey('practice-res-move-zeroes'));
      await tester.ensureVisible(first);
      await tester.tap(
        find.descendant(of: first, matching: find.text('Solved alone')),
      );
      await tester.pumpAndSettle();
      final insert = store.writes.single;
      expect(insert.method, 'POST');
      expect(jsonDecode(insert.body), {
        'user_id': 'user-1',
        'study_resource_id': 'res-move-zeroes',
        'outcome': 'alone',
      });

      await tester.tap(
        find.descendant(of: first, matching: find.text('Needed help')),
      );
      await tester.pumpAndSettle();
      final change = store.writes.last;
      expect(change.method, 'PATCH');
      expect(change.url.queryParameters['id'], 'eq.r0');
      expect(store.answers.single['outcome'], 'with_help');

      store.s.failing = true;
      await tester.tap(
        find.descendant(of: first, matching: find.text("Couldn't solve")),
      );
      await tester.pumpAndSettle();
      expect(find.text(placementServerError), findsOneWidget);
      expect(store.answers.single['outcome'], 'with_help');
    });

    testWidgets('a tap from an earlier day is shown, and a new tap adds '
        'today\'s', (tester) async {
      final store = _Store()..language = 'python';
      store.answers.add({
        'id': 'old',
        'level_check_problem_id': null,
        'study_resource_id': 'res-two-sum',
        'outcome': 'could_not',
        'recorded_on': '2026-12-20',
        'created_at': '2026-12-20T06:00:00Z',
      });
      await _pump(tester, store, home: sheet());
      expect(
        find.text("Last time (2026-12-20): Couldn't solve"),
        findsOneWidget,
      );
      final row = find.byKey(const ValueKey('practice-res-two-sum'));
      await tester.ensureVisible(row);
      await tester.tap(
        find.descendant(of: row, matching: find.text('Solved alone')),
      );
      await tester.pumpAndSettle();
      expect(store.writes.single.method, 'POST');
      expect(store.answers, hasLength(2));
    });

    testWidgets('large text on a small screen does not overflow', (
      tester,
    ) async {
      await _pump(
        tester,
        _Store()..language = 'java',
        home: sheet(),
        size: const Size(320, 568),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('reloads', () {
    test('a saved tap or language reloads Home, the tracks and the topic '
        'pages', () async {
      final store = _Store();
      final forecastLoads = <String>[];
      final container = ProviderContainer(
        overrides: [
          levelCheckDataSourceProvider.overrideWithValue(store.source),
          placementForecastDataSourceProvider.overrideWithValue(
            _CountingForecast(forecastLoads),
          ),
        ],
      );
      addTearDown(container.dispose);
      final sub = container.listen(
        placementForecastProvider('user-1'),
        (_, _) {},
      );
      addTearDown(sub.close);
      Future<void> settle() async {
        try {
          await container.read(placementForecastProvider('user-1').future);
        } on ForecastException {
          // The fake always fails; only the loads are counted.
        }
      }

      final lang = container.listen(codingLanguageProvider, (_, _) {});
      addTearDown(lang.close);
      await settle();
      await container.read(codingLanguageProvider.future);
      expect(forecastLoads, hasLength(1));

      final actions = container.read(levelCheckActionsProvider);
      expect(await actions.saveLanguage(CodingLanguage.java), isNull);
      await settle();
      expect(forecastLoads, hasLength(2));
      expect(
        await container.read(codingLanguageProvider.future),
        CodingLanguage.java,
      );

      expect(await actions.saveCheckAnswer('p1', ProblemOutcome.alone), isNull);
      await settle();
      expect(forecastLoads, hasLength(3));

      store.s.failing = true;
      expect(
        await actions.saveCheckAnswer('p2', ProblemOutcome.alone),
        placementServerError,
      );
      await settle();
      expect(forecastLoads, hasLength(3)); // nothing changed, nothing reloaded
    });
  });
}

class _CountingForecast extends PlacementForecastDataSource {
  _CountingForecast(this.loads) : super(Dio(), currentUserId: () => 'user-1');
  final List<String> loads;

  @override
  Future<Never> load(String userId) async {
    loads.add(userId);
    throw const ForecastException(ForecastErrorKind.server);
  }
}
