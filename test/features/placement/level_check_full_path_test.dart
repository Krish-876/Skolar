// The whole path, with the outcome and the week plan the real rules give
// (written by backend/tests/test_level_check_full_path.py, which fails when
// the rules change and these fixtures do not):
//
// a student coding in Python, with no track started, takes DSA basics and
// does not solve one problem; from the result page they start DSA without
// being asked for a level, then plan the week and see the topics still needed.

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:Skolar/features/dashboard/data/dtos/week_plan_dto.dart';
import 'package:Skolar/features/dashboard/presentation/providers/student_goals_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart'
    show SignedInUserId, signedInUserIdProvider;
import 'package:Skolar/features/dashboard/presentation/providers/week_plan_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/plan_week_sheet.dart';
import 'package:Skolar/features/placement/data/level_check_datasource.dart';
import 'package:Skolar/features/placement/data/placement_datasource.dart';
import 'package:Skolar/features/placement/domain/level_check.dart';
import 'package:Skolar/features/placement/presentation/pages/level_check_pages.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart';

import '../dashboard/week_plan_fixtures.dart';
import '../study_setup/fake_server.dart';

Map<String, dynamic> _fixture(String name) =>
    jsonDecode(
          File('test/features/placement/fixtures/$name').readAsStringSync(),
        )
        as Map<String, dynamic>;

final _outcomeJson = _fixture('level_check_dsa_basics_one_not_solved.json');
final _weekJson = _fixture('week_plan_after_dsa_basics.json');

/// The seeded parts (supabase/migrations/20270103090000_level_check.sql).
Map<String, dynamic> _p(String id, String part, int pos, String title) => {
  'id': id,
  'part': part,
  'position': pos,
  'title': title,
  'url': 'https://leetcode.com/problems/${title.toLowerCase()}/',
  'source': 'LeetCode',
  'is_active': true,
};

const _seed = 'b01c0000-0000-4000-8000-000000000';
final _parts = [
  {
    'part': 'programming',
    'position': 1,
    'name': 'Programming',
    'minutes': 60,
    'level_check_problems': [
      _p('${_seed}101', 'programming', 1, 'A'),
      _p('${_seed}102', 'programming', 2, 'B'),
      _p('${_seed}103', 'programming', 3, 'C'),
    ],
  },
  {
    'part': 'dsa_basics',
    'position': 2,
    'name': 'DSA basics',
    'minutes': 75,
    'level_check_problems': [
      _p('${_seed}201', 'dsa_basics', 1, 'Isomorphic Strings'),
      _p('${_seed}202', 'dsa_basics', 2, 'Path Sum'),
      _p('${_seed}203', 'dsa_basics', 3, 'Search a 2D Matrix'),
    ],
  },
];

/// One fake Supabase for the student's rows: language, taps and tracks.
class _Student {
  final s = FakeServer();
  final answers = <Map<String, dynamic>>[];
  final tracks = <Map<String, dynamic>>[];

  _Student() {
    s.respond = (r) {
      final path = r.url.path;
      if (path.endsWith('/level_check_parts')) return _parts;
      if (path.endsWith('/student_coding_language')) {
        return [
          {'language': 'python'},
        ];
      }
      if (path.endsWith('/student_problem_results')) {
        return r.url.queryParameters.containsKey('level_check_problem_id')
            ? answers
            : const [];
      }
      if (path.endsWith('/study_topics')) {
        return [
          for (final t in ['programming', 'dsa'])
            {'track': t, 'stage': 'foundation', 'est_minutes': 60},
        ];
      }
      if (path.endsWith('/student_tracks')) return tracks;
      return const [];
    };
    s.onWrite = (r) {
      final body = Map<String, dynamic>.from(jsonDecode(r.body) as Map);
      if (r.url.path.endsWith('/student_problem_results')) {
        answers
          ..removeWhere(
            (a) =>
                a['level_check_problem_id'] == body['level_check_problem_id'],
          )
          ..add({
            'id': 'r${answers.length}',
            'level_check_problem_id': body['level_check_problem_id'],
            'study_resource_id': null,
            'outcome': body['outcome'],
            'recorded_on': '2026-12-22',
            'created_at': '2026-12-22T04:00:00Z',
          });
      }
      if (r.url.path.endsWith('/student_tracks')) {
        tracks.add({
          'track': body['track'],
          'started_on': '2026-12-22',
          'paused_at': null,
        });
      }
    };
  }

  List<http.Request> get writes => [
    for (final r in s.requests)
      if (r.method != 'GET') r,
  ];
}

class _RealOutcome extends LevelCheckApi {
  _RealOutcome() : super(Dio(), currentUserId: () => 'user-1');

  @override
  Future<LevelCheckOutcome> load(String userId) async =>
      LevelCheckOutcome.fromJson(_outcomeJson);
}

class _User extends SignedInUserId {
  @override
  String? build() => 'user-1';
}

void main() {
  testWidgets('no track: DSA basics with one problem not solved, start DSA '
      'from the result without a level, plan the week', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final student = _Student();
    final plans = FakeWeekPlanRepository()
      ..onPreview = () => weekPlanFromJson(_weekJson);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          levelCheckDataSourceProvider.overrideWithValue(
            LevelCheckDataSource(
              student.s.client,
              currentUserId: () => 'user-1',
            ),
          ),
          placementDataSourceProvider.overrideWithValue(
            PlacementDataSource(
              student.s.client,
              currentUserId: () => 'user-1',
            ),
          ),
          levelCheckApiProvider.overrideWithValue(_RealOutcome()),
          levelCheckClockProvider.overrideWithValue(
            () => DateTime.utc(2026, 12, 22, 4),
          ),
          signedInUserIdProvider.overrideWith(_User.new),
          weekPlanSyncProvider.overrideWithValue(() async => true),
          weekPlanRepositoryProvider.overrideWithValue(plans),
          studentGoalsRepositoryProvider.overrideWithValue(
            FakeStudentGoalsRepository(),
          ),
          weekPlanClockProvider.overrideWithValue(
            () => DateTime(2026, 12, 22, 9),
          ),
          weekPlanIdProvider.overrideWithValue(() => 'req-1'),
          weekPlanAfterSaveProvider.overrideWithValue(() async {}),
        ],
        child: const MaterialApp(home: LevelCheckPage()),
      ),
    );
    await tester.pumpAndSettle();

    // DSA basics: two solved alone, one not.
    await tester.tap(find.text('DSA basics'));
    await tester.pumpAndSettle();
    for (final (i, label) in [
      'Solved alone',
      'Solved alone',
      "Couldn't solve",
    ].indexed) {
      final tap = find.text(label).at(i);
      await tester.ensureVisible(tap);
      await tester.tap(tap);
      await tester.pumpAndSettle();
    }
    expect(student.answers.map((a) => a['outcome']), [
      'alone',
      'alone',
      'could_not',
    ]);
    await tester.ensureVisible(find.text(seeResultLabel));
    await tester.tap(find.text(seeResultLabel));
    await tester.pumpAndSettle();

    // The result, as the rules give it.
    expect(
      find.text("That's the check done. Here is where to start."),
      findsOneWidget,
    );
    expect(find.text('• Your first LeetCode problems'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('What to study next'), 300);
    await tester.scrollUntilVisible(find.text('• Binary search'), 100);
    await tester.scrollUntilVisible(find.text('Start DSA'), 300);
    expect(find.text('Done'), findsOneWidget); // a small link
    expect(find.textContaining('Plan your week'), findsNothing);

    // Start DSA: no level asked, no level saved.
    await tester.tap(find.text('Start DSA'));
    await tester.pumpAndSettle();
    expect(find.text('How well do you know DSA?'), findsNothing);
    final trackWrite = student.writes.last;
    expect(trackWrite.url.path, endsWith('/student_tracks'));
    expect(jsonDecode(trackWrite.body)['track'], 'dsa');
    expect(
      student.writes.where((r) => r.url.path.endsWith('/student_knowledge')),
      isEmpty,
    );
    expect(
      find.text('You started Data Structures and Algorithms'),
      findsOneWidget,
    );

    // Behind the dialog the result page already offers the next step for an
    // active track.
    expect(find.text('Start DSA'), findsNothing);
    expect(find.text('Plan my week'), findsNWidgets(2));

    // Plan the week: the topics still needed are in it.
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Plan my week'),
      ),
    );
    await tester.pumpAndSettle();
    expect(plans.calls.single.dryRun, isTrue);
    final sheet = find.byType(PlanWeekSheet);
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.text('Binary search')),
      findsWidgets,
    );
    expect(
      find.descendant(
        of: sheet,
        matching: find.textContaining('Your first LeetCode problems'),
      ),
      findsNothing,
    );
  });
}
