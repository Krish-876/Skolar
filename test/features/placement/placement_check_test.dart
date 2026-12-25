import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart'
    show SignedInUserId, signedInUserIdProvider;
import 'package:Skolar/features/placement/data/placement_datasource.dart';
import 'package:Skolar/features/placement/data/placement_forecast_datasource.dart';
import 'package:Skolar/features/placement/domain/placement_forecast.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart';
import 'package:Skolar/features/placement/presentation/widgets/placement_check_card.dart';
import 'package:Skolar/features/focus_session/presentation/focus_timer_page.dart'
    show refreshAfterFocusSessionSaved;

import '../study_setup/fake_server.dart';

const _dsa1 = 'd5a00000-0000-4000-8000-000000000001';
const _dsa2 = 'd5a00000-0000-4000-8000-000000000002';

Map<String, dynamic> _gate(String kind, String date, {bool passed = false}) => {
  'kind': kind,
  'date': date,
  'semester': kind == 'internship' ? '3-1' : '4-1',
  'semester_starts_on': date,
  'source': 'projected',
  'basis': 'usual',
  'passed': passed,
};

Map<String, dynamic> _next({
  String id = _dsa1,
  String name = 'Arrays and strings',
  String track = 'dsa',
  String state = 'not_started',
  String? source,
}) => {
  'id': id,
  'name': name,
  'track': track,
  'track_name': 'Data Structures and Algorithms',
  'track_state': state,
  'est_minutes': 90,
  'source': source ?? (state == 'active' ? 'active_track' : 'first_track'),
};

/// A GET /forecast/{user_id} body. Today is Friday 2026-12-25.
Map<String, dynamic> _forecast({
  String outlook = 'unknown',
  Map<String, dynamic>? gate,
  double? weeksToGate,
  double? placement,
  double? needed,
  List<String> missing = const [],
  int topicsLeft = 53,
  Map<String, dynamic>? next,
}) => {
  'today': '2026-12-25',
  'areas_judged': ['aptitude', 'cn', 'dbms', 'dsa', 'oop', 'os'],
  'missing_core_areas': missing,
  'topics_left': topicsLeft,
  'must_have_hours_left': 95.5,
  'must_have_hours_left_range': [80.0, 110.0],
  'hours_per_week': {'placement': placement, 'other_study': 2.0, 'stated': 7},
  'finish': {'early': null, 'likely': null, 'late': null},
  'finish_weeks': {'early': null, 'likely': null, 'late': null},
  'if_stated_hours': null,
  'gate': gate,
  'weeks_to_gate': weeksToGate,
  'hours_per_week_needed': needed,
  'hours_per_week_needed_cautious': needed == null ? null : needed * 1.3,
  'outlook': outlook,
  'overall_pace': 1.0,
  'slowest_areas': <String>[],
  'areas': <Object>[],
  'evidence': {'level': 'none'},
  'problem_results': {'alone': 0, 'with_help': 0, 'could_not': 0},
  'notes': <Object>[],
  'next_topic': next,
};

// Year 1 (1-1 open), no track and no placement study yet: internships are
// usually in July 2028 (3-1 starts 1 August 2028, less 30 days).
final _year1NoTrack = _forecast(
  gate: _gate('internship', '2028-07-02'),
  weeksToGate: 79.3,
  needed: 1.2,
  next: _next(),
);

// Year 2 (2-1 open), DSA started, likely on track.
final _year2Started = _forecast(
  outlook: 'likely',
  gate: _gate('internship', '2027-07-02'),
  weeksToGate: 27.0,
  placement: 4.0,
  needed: 3.24,
  next: _next(state: 'active'),
);

// Year 3 (3-1 open): internships passed, compared with placements; behind.
final _year3Behind = _forecast(
  outlook: 'behind',
  gate: _gate('placement', '2027-08-01'),
  weeksToGate: 31.3,
  placement: 3.0,
  needed: 9.5,
  next: _next(id: _dsa2, name: 'Graphs: BFS and DFS', state: 'active'),
);

PlacementForecast _parse(Map<String, dynamic> json) =>
    PlacementForecast.fromJson(json);

/// Answers load() from [answer], recording whom each load was for.
class _FakeForecast implements PlacementForecastDataSource {
  _FakeForecast(this.answer);
  Future<PlacementForecast> Function() answer;
  final userIds = <String>[];
  int get loads => userIds.length;

  @override
  Future<PlacementForecast> load(String userId) {
    userIds.add(userId);
    return answer();
  }
}

/// The signed-in user: [_firstUser] at the start, then whatever [set] says.
String? _firstUser = 'user-1';

class _User extends SignedInUserId {
  @override
  String? build() => _firstUser;

  void set(String? id) => state = id;
}

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.text('Rest of Home')));

void _signIn(WidgetTester tester, String? userId) =>
    (_container(tester).read(signedInUserIdProvider.notifier) as _User).set(
      userId,
    );

/// PostgREST for the start flow and the topic sheet.
class _Placement {
  final s = FakeServer();
  List<Map<String, dynamic>> tracks = [];

  _Placement() {
    s.respond = (r) {
      final path = r.url.path;
      final track = r.url.queryParameters['track'];
      if (path.endsWith('/study_topics')) {
        if (track != null && track.startsWith('eq.')) {
          return [
            {
              'id': _dsa1,
              'name': 'Arrays and strings',
              'stage': 'foundation',
              'est_minutes': 90,
              'sort_order': 10,
              'study_topic_prereqs': <Object>[],
              'study_resources': <Object>[],
              'study_progress': <Object>[],
            },
          ];
        }
        return [
          {'track': 'programming', 'stage': 'foundation', 'est_minutes': 60},
          {'track': 'dsa', 'stage': 'foundation', 'est_minutes': 90},
        ];
      }
      if (path.endsWith('/student_tracks')) return tracks;
      return const [];
    };
  }

  PlacementDataSource get source =>
      PlacementDataSource(s.client, currentUserId: () => s.userId);

  List<String> get writes => [
    for (final r in s.requests)
      if (r.method != 'GET') r.url.path.split('/').last,
  ];
}

Future<void> _pump(
  WidgetTester tester,
  _FakeForecast forecast, {
  _Placement? placement,
  String? userId = 'user-1',
}) async {
  _firstUser = userId;
  tester.view.physicalSize = const Size(400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final p = placement ?? _Placement();
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [PlacementCheckCard(), Text('Rest of Home')],
            ),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.placementPrep,
        builder: (_, _) => const Scaffold(body: Text('Placement prep page')),
      ),
      GoRoute(
        path: AppRoutes.placementTrack,
        builder: (_, _) => const Scaffold(body: Text('Track page')),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        placementForecastDataSourceProvider.overrideWithValue(forecast),
        placementDataSourceProvider.overrideWithValue(p.source),
        signedInUserIdProvider.overrideWith(_User.new),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
}

_FakeForecast _answering(Map<String, dynamic> json) =>
    _FakeForecast(() async => _parse(json));

/// Words that sound like good or bad news.
final _verdict = RegExp(
  r'on track|behind|tight|finished|room to spare|risk|good|great|bad|worry',
  caseSensitive: false,
);

void main() {
  group('next topic from the level check', () {
    test('confirm_problem is read; a topic without one shows its name', () {
      final plain = _parse(_forecast(next: _next())).nextTopic!;
      expect(plain.confirm, isNull);
      expect(plain.title, plain.name);

      final likely = _parse(
        _forecast(
          next: {
            ..._next(),
            'confirm_problem': {
              'title': ' Missing Number ',
              'url': 'https://leetcode.com/problems/missing-number/',
              'minutes': 30,
            },
          },
        ),
      ).nextTopic!;
      expect(likely.confirm!.title, 'Missing Number');
      expect(
        likely.confirm!.url,
        'https://leetcode.com/problems/missing-number/',
      );
      expect(likely.confirm!.minutes, 30);
      expect(likely.title, 'Confirm: Missing Number');
    });

    test('a malformed confirm_problem is ignored', () {
      for (final bad in <Object?>[
        null,
        'Fizz Buzz',
        {'title': '', 'url': 'https://x.test'},
        {'title': 'Fizz Buzz'},
      ]) {
        final t = _parse(
          _forecast(next: {..._next(), 'confirm_problem': bad}),
        ).nextTopic!;
        expect(t.confirm, isNull);
        expect(t.title, t.name);
      }
    });
  });

  group('in plain words', () {
    test('year 1: internships usually begin in July 2028, weeks away', () {
      final f = _parse(_year1NoTrack);
      expect(
        gateLine(f),
        'Internship season usually begins around July 2028, about 79 weeks '
        'from now.',
      );
      expect(gateLine(f), isNot(contains('2 July')));
      expect(
        outlookLine(f),
        'Not enough to judge yet. It needs some time logged on placement '
        'topics.',
      );
      expect(
        hoursLine(f),
        'Needed: about 1.2 h a week · Studied: no placement time recorded yet',
      );
      expect(nextButtonLabel(f.nextTopic), 'Start DSA');
    });

    test('year 2: likely, needed next to studied', () {
      final f = _parse(_year2Started);
      expect(gateLine(f), contains('about 27 weeks from now'));
      expect(outlookLine(f), 'Likely on track at your current pace.');
      expect(
        hoursLine(f),
        'Needed: about 3.2 h a week · Studied: 4 h a week on placement topics',
      );
      expect(nextButtonLabel(f.nextTopic), 'Open topic');
    });

    test('year 3: compared with placements, and behind', () {
      final f = _parse(_year3Behind);
      expect(
        gateLine(f),
        'Placement season usually begins around August 2027, about 31 weeks '
        'from now.',
      );
      expect(outlookLine(f), 'Behind at your current pace.');
      expect(
        hoursLine(f),
        'Needed: about 9.5 h a week · Studied: 3 h a week on placement topics',
      );
    });

    test('unknown says what is missing and never sounds like news', () {
      final cases = [
        _forecast(next: _next()), // no semester records, no study
        _forecast(placement: 5, next: _next()), // no semester records
        _forecast(gate: _gate('internship', '2027-07-02'), weeksToGate: 27),
        _forecast(
          gate: _gate('placement', '2026-08-01', passed: true),
          placement: 5,
        ),
        _forecast(placement: 5, gate: _gate('internship', '2027-07-02')),
      ];
      for (final json in cases) {
        final line = outlookLine(_parse(json));
        expect(line, startsWith('Not'), reason: line);
        expect(_verdict.hasMatch(line), isFalse, reason: line);
      }
      expect(
        outlookLine(_parse(_forecast())),
        'Not enough to judge yet. It needs your semester dates and some time '
        'logged on placement topics.',
      );
      expect(
        gateLine(_parse(_forecast())),
        contains('Add your semester dates'),
      );
    });

    test('missing core areas: covers only the areas it has', () {
      final f = _parse(
        _forecast(outlook: 'likely', missing: ['os', 'dbms', 'cn']),
      );
      expect(
        coverageLine(f),
        'This check covers only the areas that have topics so far. Not '
        'included yet: OS, DBMS and Computer Networks.',
      );
      expect(coverageLine(_parse(_year2Started)), isNull);
    });

    test('a passed gate and a gate this week', () {
      final passed = _parse(
        _forecast(gate: _gate('placement', '2026-08-01', passed: true)),
      );
      expect(
        gateLine(passed),
        'Placement season usually began around August 2026.',
      );
      final now = _parse(
        _forecast(gate: _gate('internship', '2026-12-28'), weeksToGate: 0.4),
      );
      expect(gateLine(now), contains('around now'));
    });

    test('the button: open an active topic, start a new track, open a '
        'paused one', () {
      NextTopic? next(String state, [String track = 'dsa']) => _parse(
        _forecast(
          next: _next(state: state, track: track),
        ),
      ).nextTopic;
      expect(nextButtonLabel(next('active')), 'Open topic');
      expect(nextButtonLabel(next('not_started')), 'Start DSA');
      expect(nextButtonLabel(next('paused')), 'Open DSA');
      expect(nextButtonLabel(next('not_started', 'os')), 'Start OS');
      expect(nextButtonLabel(next('paused', 'os')), 'Open OS');
    });

    test('Start with Programming is offered only to a student with no active '
        'track', () {
      NextTopic? next(String state, String source) => _parse(
        _forecast(
          next: _next(state: state, source: source),
        ),
      ).nextTopic;
      expect(next('not_started', 'first_track')!.offersProgramming, isTrue);
      expect(next('paused', 'first_track')!.offersProgramming, isFalse);
      // finished Programming and offered DSA: Programming is not new to them
      expect(next('not_started', 'next_track')!.offersProgramming, isFalse);
      expect(next('active', 'active_track')!.offersProgramming, isFalse);
      expect(
        next('not_started', 'next_track')!.source,
        NextTopicSource.nextTrack,
      );
    });

    test('a next topic in a track the app cannot name is not shown', () {
      final f = _parse(_forecast(next: _next(track: 'astrology')));
      expect(f.nextTopic, isNull);
      expect(nextButtonLabel(f.nextTopic), 'Open Placement prep');
    });
  });

  group('the card', () {
    testWidgets('year 1 with no track: start DSA with the usual flow, then '
        'the check loads again', (tester) async {
      final forecast = _answering(_year1NoTrack);
      final placement = _Placement();
      await _pump(tester, forecast, placement: placement);

      expect(find.text('Placement check'), findsOneWidget);
      expect(find.textContaining('about 79 weeks from now'), findsOneWidget);
      expect(find.text('Arrays and strings'), findsOneWidget);
      expect(forecast.loads, 1);

      await tester.tap(find.text('Start DSA'));
      await tester.pumpAndSettle();
      // The existing start flow: the level question first.
      expect(
        find.text('How well do you know Data Structures and Algorithms?'),
        findsOneWidget,
      );
      await tester.tap(find.text('Never learnt'));
      await tester.pumpAndSettle();
      expect(placement.writes, ['student_knowledge', 'student_tracks']);
      expect(
        find.text('You started Data Structures and Algorithms'),
        findsOneWidget,
      );
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(forecast.loads, 2);
    });

    testWidgets('closing the level question starts nothing and keeps the '
        'check', (tester) async {
      final forecast = _answering(_year1NoTrack);
      final placement = _Placement();
      await _pump(tester, forecast, placement: placement);
      await tester.tap(find.text('Start DSA'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(placement.writes, isEmpty);
      expect(forecast.loads, 1);
    });

    testWidgets('year 2 with a track: opens the topic, and marking it done '
        'loads the check again', (tester) async {
      final forecast = _answering(_year2Started);
      final placement = _Placement()
        ..tracks = [
          {'track': 'dsa', 'started_on': '2026-12-01', 'paused_at': null},
        ];
      await _pump(tester, forecast, placement: placement);
      expect(
        find.text('Likely on track at your current pace.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Open topic'));
      await tester.pumpAndSettle();
      expect(find.text('Mark as done'), findsOneWidget);
      expect(find.text('Arrays and strings'), findsNWidgets(2)); // card, sheet

      await tester.tap(find.text('Mark as done'));
      await tester.pumpAndSettle();
      expect(placement.writes, ['study_progress']);
      expect(
        find.text('Arrays and strings is marked as done.'),
        findsOneWidget,
      );
      expect(forecast.loads, 2);
    });

    testWidgets('a likely known topic is shown as its confirming problem', (
      tester,
    ) async {
      final next = {
        ..._next(id: _dsa1, name: 'Your first LeetCode problems'),
        'est_minutes': 10,
        'confirm_problem': {
          'title': 'Fizz Buzz',
          'url': 'https://leetcode.com/problems/fizz-buzz/',
          'minutes': 10,
        },
      };
      await _pump(tester, _answering(_forecast(next: next)));
      expect(find.text('Confirm: Fizz Buzz'), findsOneWidget);
      expect(find.text('Your first LeetCode problems'), findsNothing);
      expect(
        find.text('Data Structures and Algorithms · about 10 min'),
        findsOneWidget,
      );
      expect(find.text('Start DSA'), findsOneWidget); // the button is unchanged
    });

    testWidgets('year 3, behind: needed next to studied', (tester) async {
      await _pump(tester, _answering(_year3Behind));
      expect(find.text('Behind at your current pace.'), findsOneWidget);
      expect(
        find.text(
          'Needed: about 9.5 h a week · Studied: 3 h a week on placement topics',
        ),
        findsOneWidget,
      );
      expect(find.text('Graphs: BFS and DFS'), findsOneWidget);
      expect(find.textContaining('Placement season usually'), findsOneWidget);
    });

    testWidgets('a failed request stays in the card; Try again loads it', (
      tester,
    ) async {
      var fail = true;
      final forecast = _FakeForecast(() async {
        if (fail) throw const ForecastException(ForecastErrorKind.server);
        return _parse(_year2Started);
      });
      await _pump(tester, forecast);
      expect(find.text(placementCheckLoadError), findsOneWidget);
      expect(find.text('Rest of Home'), findsOneWidget);

      fail = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text(placementCheckLoadError), findsNothing);
      expect(
        find.text('Likely on track at your current pace.'),
        findsOneWidget,
      );
    });

    testWidgets('offline says so', (tester) async {
      await _pump(
        tester,
        _FakeForecast(
          () async => throw const ForecastException(ForecastErrorKind.offline),
        ),
      );
      expect(find.text(placementOfflineError), findsOneWidget);
      expect(find.text('Rest of Home'), findsOneWidget);
    });

    testWidgets('loading does not hold back the rest of Home', (tester) async {
      final never = Completer<PlacementForecast>();
      await _pump(tester, _FakeForecast(() => never.future));
      expect(find.text('Checking your placement prep…'), findsOneWidget);
      expect(find.text('Rest of Home'), findsOneWidget);
    });

    testWidgets('signed out takes no space and asks for nothing', (
      tester,
    ) async {
      final forecast = _answering(_year2Started);
      await _pump(tester, forecast, userId: null);
      expect(find.text('Placement check'), findsNothing);
      expect(find.text('Rest of Home'), findsOneWidget);
      expect(forecast.loads, 0);
    });

    testWidgets('a sign-out during a load takes no space', (tester) async {
      await _pump(
        tester,
        _FakeForecast(
          () async =>
              throw const ForecastException(ForecastErrorKind.signedOut),
        ),
      );
      expect(find.text('Placement check'), findsNothing);
    });

    testWidgets('another student on the same phone never sees the first '
        'one\'s check, not even while theirs loads', (tester) async {
      final second = Completer<PlacementForecast>();
      late final _FakeForecast forecast;
      forecast = _FakeForecast(
        () => forecast.userIds.last == 'user-1'
            ? Future.value(_parse(_year3Behind))
            : second.future,
      );
      await _pump(tester, forecast);
      expect(find.text('Behind at your current pace.'), findsOneWidget);

      _signIn(tester, null);
      await tester.pumpAndSettle();
      expect(find.text('Placement check'), findsNothing);

      _signIn(tester, 'user-2');
      await tester.pumpAndSettle();
      expect(find.text('Checking your placement prep…'), findsOneWidget);
      expect(find.text('Behind at your current pace.'), findsNothing);
      expect(find.text('Graphs: BFS and DFS'), findsNothing);
      expect(forecast.userIds, ['user-1', 'user-2']);

      second.complete(_parse(_year2Started));
      await tester.pumpAndSettle();
      expect(
        find.text('Likely on track at your current pace.'),
        findsOneWidget,
      );

      // Straight from one account to another, with no sign-out between.
      _signIn(tester, 'user-3');
      await tester.pump();
      expect(find.text('Likely on track at your current pace.'), findsNothing);
      await tester.pumpAndSettle();
      expect(forecast.userIds.last, 'user-3');
    });

    testWidgets('no track: "New to coding? Start with Programming" starts '
        'Programming with the same flow', (tester) async {
      final forecast = _answering(_year1NoTrack);
      final placement = _Placement();
      await _pump(tester, forecast, placement: placement);
      expect(find.text(startProgrammingLabel), findsOneWidget);

      await tester.tap(find.text(startProgrammingLabel));
      await tester.pumpAndSettle();
      expect(find.text('How well do you know Programming?'), findsOneWidget);
      await tester.tap(find.text('Never learnt'));
      await tester.pumpAndSettle();
      expect(placement.writes, ['student_knowledge', 'student_tracks']);
      final started = placement.s.requests.lastWhere((r) => r.method != 'GET');
      expect(jsonDecode(started.body)['track'], 'programming');
      expect(find.text('You started Programming'), findsOneWidget);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(forecast.loads, 2);
    });

    testWidgets('a track already started has no Programming link', (
      tester,
    ) async {
      await _pump(tester, _answering(_year2Started));
      expect(find.text(startProgrammingLabel), findsNothing);
      await _pump(tester, _answering(_forecast(outlook: 'likely')));
      expect(find.text(startProgrammingLabel), findsNothing); // nothing named
    });

    testWidgets('Programming paused: the link opens its page to resume it, '
        'and starts nothing', (tester) async {
      final placement = _Placement()
        ..tracks = [
          {
            'track': 'programming',
            'started_on': '2026-12-01',
            'paused_at': '2026-12-10T00:00:00Z',
          },
        ];
      await _pump(tester, _answering(_year1NoTrack), placement: placement);
      await tester.tap(find.text(startProgrammingLabel));
      await tester.pumpAndSettle();
      expect(find.text('Track page'), findsOneWidget);
      expect(placement.writes, isEmpty);
    });

    testWidgets('Programming finished: offers to start DSA, with no '
        'Programming link', (tester) async {
      final forecast = _answering(
        _forecast(
          outlook: 'likely',
          next: _next(
            name: 'Your first LeetCode problems',
            source: 'next_track',
          ),
        ),
      );
      final placement = _Placement();
      await _pump(tester, forecast, placement: placement);
      expect(find.text(nextTrackLine), findsOneWidget);
      expect(find.text('Your first LeetCode problems'), findsOneWidget);
      expect(find.text(startProgrammingLabel), findsNothing);

      await tester.tap(find.text('Start DSA'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Never learnt'));
      await tester.pumpAndSettle();
      final started = placement.s.requests.lastWhere((r) => r.method != 'GET');
      expect(jsonDecode(started.body)['track'], 'dsa');
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(forecast.loads, 2);
    });

    testWidgets('the next core track paused: opens its page to resume it', (
      tester,
    ) async {
      final placement = _Placement();
      await _pump(
        tester,
        _answering(
          _forecast(
            outlook: 'likely',
            next: _next(
              name: 'Processes',
              track: 'os',
              state: 'paused',
              source: 'next_track',
            ),
          ),
        ),
        placement: placement,
      );
      expect(find.text(nextTrackLine), findsOneWidget);
      await tester.tap(find.text('Open OS'));
      await tester.pumpAndSettle();
      expect(find.text('Track page'), findsOneWidget);
      expect(placement.writes, isEmpty);
    });

    testWidgets('no active track and DSA paused: opens DSA to resume it', (
      tester,
    ) async {
      final placement = _Placement();
      await _pump(
        tester,
        _answering(_forecast(next: _next(state: 'paused'))),
        placement: placement,
      );
      expect(find.text(nextTrackLine), findsNothing);
      expect(find.text(startProgrammingLabel), findsNothing);
      await tester.tap(find.text('Open DSA'));
      await tester.pumpAndSettle();
      expect(find.text('Track page'), findsOneWidget);
      expect(placement.writes, isEmpty);
    });

    testWidgets('a saved focus session loads the check again', (tester) async {
      final forecast = _answering(_year2Started);
      await _pump(tester, forecast);
      refreshAfterFocusSessionSaved(_container(tester));
      await tester.pumpAndSettle();
      expect(forecast.loads, 2);
      expect(forecast.userIds, ['user-1', 'user-1']);
    });

    testWidgets('nothing ready: opens Placement prep', (tester) async {
      await _pump(
        tester,
        _answering(_forecast(outlook: 'likely', missing: ['os'])),
      );
      expect(find.text(nothingToSuggestLine), findsOneWidget);
      expect(find.textContaining('Not included yet: OS.'), findsOneWidget);
      await tester.tap(find.text('Open Placement prep'));
      await tester.pumpAndSettle();
      expect(find.text('Placement prep page'), findsOneWidget);
    });
  });

  group('data source', () {
    ({_Adapter adapter, PlacementForecastDataSource ds}) make({
      String? userId = 'user-1',
    }) {
      final adapter = _Adapter();
      final dio = Dio(BaseOptions(baseUrl: 'http://api.test'))
        ..httpClientAdapter = adapter;
      return (
        adapter: adapter,
        ds: PlacementForecastDataSource(dio, currentUserId: () => userId),
      );
    }

    Matcher kind(ForecastErrorKind k) =>
        throwsA(isA<ForecastException>().having((e) => e.kind, 'kind', k));

    test('gets the signed-in student\'s forecast', () async {
      final m = make();
      m.adapter.respond = (_) => _json(_year3Behind, 200);
      final f = await m.ds.load('user-1');
      expect(m.adapter.requests.single.path, '/forecast/user-1');
      expect(m.adapter.requests.single.method, 'GET');
      expect(f.outlook, ForecastOutlook.behind);
      expect(f.gate!.kind, GateKind.placement);
      expect(f.nextTopic!.id, _dsa2);
    });

    test('failures', () async {
      final signedOut = make(userId: null);
      await expectLater(
        signedOut.ds.load('user-1'),
        kind(ForecastErrorKind.signedOut),
      );
      // Asked for someone who is no longer signed in: nothing is fetched.
      final switched = make(userId: 'user-2');
      await expectLater(
        switched.ds.load('user-1'),
        kind(ForecastErrorKind.signedOut),
      );
      expect(signedOut.adapter.requests, isEmpty);
      expect(switched.adapter.requests, isEmpty);
      final m = make();
      m.adapter.respond = (_) => _json({'detail': 'Forecast failed.'}, 500);
      await expectLater(m.ds.load('user-1'), kind(ForecastErrorKind.server));
      m.adapter.respond = (_) => _json({'detail': 'no'}, 401);
      await expectLater(m.ds.load('user-1'), kind(ForecastErrorKind.signedOut));
      m.adapter.respond = (_) => _json(['not', 'a', 'forecast'], 200);
      await expectLater(m.ds.load('user-1'), kind(ForecastErrorKind.server));
      m.adapter.respond = (_) => _json({'outlook': 'safe'}, 200);
      await expectLater(m.ds.load('user-1'), kind(ForecastErrorKind.server));
      m.adapter.respond = (o) => throw DioException.connectionError(
        requestOptions: o,
        reason: 'offline',
      );
      await expectLater(m.ds.load('user-1'), kind(ForecastErrorKind.offline));
    });
  });
}

class _Adapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  late ResponseBody Function(RequestOptions) respond;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object body, int status) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);
