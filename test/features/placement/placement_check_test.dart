import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart'
    show SignedInUserId, signedInUserIdProvider;
import 'package:Skolar/features/placement/data/level_check_datasource.dart';
import 'package:Skolar/features/placement/data/placement_datasource.dart';
import 'package:Skolar/features/placement/data/placement_forecast_datasource.dart';
import 'package:Skolar/features/placement/domain/placement_forecast.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart';
import 'package:Skolar/features/placement/presentation/widgets/placement_check_card.dart';
import 'package:Skolar/features/placement/presentation/widgets/placement_widgets.dart'
    show PlacementButton, placementLinkColor;
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart'
    show ChunkyButton;
import 'package:Skolar/core/theme/app_theme.dart';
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

const _asked =
    'Most companies ask for 7+ for internships (student-reported, checked '
    '25 Dec 2026).';

Map<String, dynamic> _cgpa(
  String status, {
  double? current,
  bool limits = false,
}) => {
  'status': status,
  'current': current,
  'cutoff': 7.0,
  'basis': 'student_reported',
  'checked_on': '2026-12-25',
  'limits_verdict': limits,
};

Map<String, dynamic> _planned(
  String outlook, {
  double planned = 7,
  List<String> because = const [],
}) => {
  'outlook': outlook,
  'basis': 'planned_hours',
  'hours_per_week_needed': 9.2,
  'hours_per_week_needed_cautious': 15.6,
  'hours_per_week_planned': planned,
  'because': because,
};

/// Year 2, nothing logged, level check taken, 7 h a week set aside.
Map<String, dynamic> _year2Planned({
  Map<String, dynamic>? provisional,
  Map<String, dynamic>? cgpa,
}) => {
  ..._forecast(
    gate: _gate('internship', '2027-07-02'),
    weeksToGate: 27.0,
    needed: 9.2,
    missing: ['dbms', 'cn', 'oop', 'aptitude'],
    next: _next(state: 'active'),
  ),
  'areas_counted': ['dsa', 'os', 'programming'],
  'provisional': provisional ?? _planned('behind'),
  'cgpa': cgpa ?? _cgpa('meets', current: 8.25),
};

const _scope =
    'This counts Programming, DSA and OS only. Not included: DBMS, Computer '
    'Networks, OOP, Aptitude, projects and revision.';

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

  /// The student's level-check taps (student_problem_results).
  List<Map<String, dynamic>> checkResults = [];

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
      if (path.endsWith('/student_problem_results')) return checkResults;
      return const [];
    };
  }

  PlacementDataSource get source =>
      PlacementDataSource(s.client, currentUserId: () => s.userId);

  LevelCheckDataSource get levelCheck =>
      LevelCheckDataSource(s.client, currentUserId: () => s.userId);

  List<String> get writes => [
    for (final r in s.requests)
      if (r.method != 'GET') r.url.path.split('/').last,
  ];
}

/// The removed-alert record in memory; [failing] makes saving it fail.
class _AlertStore implements PlacementAlertStore {
  final removed = <String, String>{};
  bool failing = false;

  @override
  Future<String?> removedAt(String userId) async => removed[userId];

  @override
  Future<void> remove(String userId, String outlook) async {
    if (failing) throw Exception('disk full');
    removed[userId] = outlook;
  }
}

Future<void> _pump(
  WidgetTester tester,
  _FakeForecast forecast, {
  _Placement? placement,
  String? userId = 'user-1',
  Size size = const Size(400, 1000),
  double textScale = 1,
  _AlertStore? alerts,
  bool popup = false,
}) async {
  _firstUser = userId;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final p = placement ?? _Placement();
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                const PlacementAlertCard(),
                const PlacementCheckCard(),
                if (popup) const PlacementAlertPopup(),
                const Text('Rest of Home'),
              ],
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
      GoRoute(
        path: AppRoutes.novaChat,
        builder: (_, _) => const Scaffold(body: Text('Nova chat page')),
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
        placementForecastDataSourceProvider.overrideWithValue(forecast),
        placementDataSourceProvider.overrideWithValue(p.source),
        levelCheckDataSourceProvider.overrideWithValue(p.levelCheck),
        placementAlertStoreProvider.overrideWithValue(alerts ?? _AlertStore()),
        signedInUserIdProvider.overrideWith(_User.new),
      ],
      child: MaterialApp.router(
        routerConfig: router,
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
}

/// Loads the app's GoogleSans, so sizes are measured with the real font
/// rather than the test font's wide squares.
Future<void> _loadGoogleSans() async {
  final loader = FontLoader('GoogleSans');
  for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    loader.addFont(
      File(
        'assets/fonts/GoogleSans-$w.ttf',
      ).readAsBytes().then((b) => ByteData.sublistView(b)),
    );
  }
  await loader.load();
}

/// Opens the card's Details.
Future<void> _details(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('placement-check-details')));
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
    test('today\'s placement time is read; missing or bad is 0', () {
      expect(
        _parse({
          ..._year1NoTrack,
          'placement_seconds_today': 1500,
        }).placementSecondsToday,
        1500,
      );
      expect(_parse(_year1NoTrack).placementSecondsToday, 0); // older server
      for (final bad in [-5, 'x', 2.5, null]) {
        expect(
          _parse({
            ..._year1NoTrack,
            'placement_seconds_today': bad,
          }).placementSecondsToday,
          0,
          reason: '$bad',
        );
      }
    });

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
        "We don't have enough information to tell yet. We need some time "
        'logged on placement topics.',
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
        expect(line, startsWith('We '), reason: line);
        expect(_verdict.hasMatch(line), isFalse, reason: line);
      }
      expect(
        outlookLine(_parse(_forecast())),
        "We don't have enough information to tell yet. We need your semester "
        'dates and some time logged on placement topics.',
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

  group('CGPA and the provisional verdict, in plain words', () {
    PlacementForecast withCgpa(Map<String, dynamic>? c, [String o = 'safe']) =>
        _parse({..._year2Started, 'outlook': o, 'cgpa': c});

    test('the CGPA line says the cut-off, its source and where to add one', () {
      expect(
        cgpaLine(withCgpa(_cgpa('below', current: 6.99))),
        'Your CGPA is 6.99, below the cut-off. $_asked',
      );
      expect(
        cgpaLine(withCgpa(_cgpa('meets', current: 7))),
        'Your CGPA is 7. $_asked',
      );
      expect(
        cgpaLine(withCgpa(_cgpa('meets', current: 10))),
        'Your CGPA is 10. $_asked',
      );
      expect(
        cgpaLine(withCgpa(_cgpa('not_known'))),
        'CGPA: not known. $_asked Once you have one, add it in Profile, on '
        'the CGPA target card (it also asks for a target).',
      );
      expect(cgpaWarning(withCgpa(_cgpa('meets', current: 8))), isNull);
      expect(cgpaWarning(withCgpa(_cgpa('not_known'))), isNotNull);
      expect(cgpaLine(withCgpa(null)), isNull); // placements, older server
    });

    test('at risk because of the CGPA does not blame the pace', () {
      expect(
        outlookLine(
          withCgpa(_cgpa('below', current: 6, limits: true), 'at_risk'),
        ),
        'At risk because of your CGPA, not your study pace.',
      );
      expect(
        outlookLine(withCgpa(_cgpa('below', current: 6), 'at_risk')),
        'It could be tight at your current pace.',
      );
    });

    test('malformed or missing blocks are ignored', () {
      for (final bad in <Object?>[
        null,
        'below',
        {..._cgpa('below')}, // no CGPA to show
        {..._cgpa('maybe', current: 6)},
        {..._cgpa('not_known'), 'checked_on': null},
      ]) {
        expect(_parse({..._year2Started, 'cgpa': bad}).cgpa, isNull);
      }
      for (final bad in <Object?>[
        null,
        'likely',
        _planned('safe'),
        _planned('unknown'),
        {..._planned('likely'), 'hours_per_week_planned': null},
      ]) {
        expect(
          _parse({..._year1NoTrack, 'provisional': bad}).provisional,
          isNull,
        );
      }
    });

    test('every provisional verdict is a first estimate with both hours', () {
      String line(String o, [List<String> because = const []]) =>
          provisionalLine(
            _parse(
              _year2Planned(provisional: _planned(o, because: because)),
            ).provisional!,
          );
      final lines = [
        line('likely'),
        line('behind'),
        line('at_risk'),
        line('at_risk', ['cgpa_below']),
        line('at_risk', ['no_placement_time']),
        line('at_risk', ['no_placement_time', 'cgpa_below']),
      ];
      expect(lines.toSet(), hasLength(6));
      for (final l in lines) {
        expect(l, startsWith('First estimate: '));
      }
      expect(lines[3], contains('CGPA'));
      expect(lines[4], contains('placement time'));

      String hours(double planned) => provisionalHoursLine(
        _parse(
          _year2Planned(provisional: _planned('behind', planned: planned)),
        ).provisional!,
      );
      expect(
        hours(7),
        'Needed: about 9.2 to 15.6 h a week · Set aside: 7 h a week · Short '
        'by 2.2 h a week',
      );
      expect(
        hours(12),
        'Needed: about 9.2 to 15.6 h a week · Set aside: 12 h a week',
      );
    });

    test('the scope names what is counted and what is not', () {
      expect(coverageLine(_parse(_year2Planned())), _scope);
      expect(
        coverageLine(
          _parse({
            ..._year2Started,
            'areas_counted': ['dsa', 'os', 'dbms'],
          }),
        ),
        'This counts DSA, OS and DBMS only. Not included: projects and '
        'revision.',
      );
    });

    test('a removed alert is remembered by everything it warned about', () {
      expect(_parse(_year3Behind).alertKey, 'behind');
      expect(_parse(_year2Planned()).alertKey, 'unknown.planned_behind');
      expect(
        withCgpa(_cgpa('not_known'), 'likely').alertKey,
        'likely.cgpa_notKnown',
      );
      expect(
        withCgpa(_cgpa('below', current: 6), 'at_risk').alertKey,
        'atRisk.cgpa_below',
      );
    });
  });

  group('the card', () {
    testWidgets('a provisional verdict: both hours, what it is based on, the '
        'scope and the next step; repeated under Details', (tester) async {
      await _pump(tester, _answering(_year2Planned()));
      final alert = find.byKey(const Key('placement-alert-card'));
      final check = find.byKey(const Key('placement-check-card'));
      const verdict =
          'First estimate: behind. The hours you planned are not enough.';
      const hours =
          'Needed: about 9.2 to 15.6 h a week · Set aside: 7 h a week · Short '
          'by 2.2 h a week';
      for (final line in [
        verdict,
        hours,
        provisionalBasisLine,
        _scope,
        'Next: Arrays and strings',
      ]) {
        expect(
          find.descendant(of: alert, matching: find.text(line)),
          findsOneWidget,
          reason: line,
        );
      }
      expect(find.textContaining('Studied:'), findsNothing);
      await _details(tester);
      for (final line in [verdict, hours, provisionalBasisLine, _scope]) {
        expect(
          find.descendant(of: check, matching: find.text(line)),
          findsOneWidget,
          reason: line,
        );
      }
      expect(
        find.textContaining("We don't have enough information"),
        findsNothing,
      );
    });

    testWidgets('a low or unknown CGPA is said while the outlook is unknown', (
      tester,
    ) async {
      final alert = find.byKey(const Key('placement-alert-card'));
      for (final (cgpa, text) in [
        (_cgpa('below', current: 6.5), 'Your CGPA is 6.5, below the cut-off.'),
        (_cgpa('not_known'), 'add it in Profile, on the CGPA target card'),
      ]) {
        await _pump(tester, _answering({..._year1NoTrack, 'cgpa': cgpa}));
        expect(
          find.descendant(of: alert, matching: find.textContaining(text)),
          findsOneWidget,
        );
      }
      await _pump(
        tester,
        _answering({..._year1NoTrack, 'cgpa': _cgpa('meets', current: 8)}),
      );
      expect(find.textContaining('CGPA'), findsNothing); // only under Details
      await _details(tester);
      expect(find.text('Your CGPA is 8. $_asked'), findsOneWidget);
    });

    testWidgets('a removed alert comes back when the provisional verdict or '
        'the CGPA changes', (tester) async {
      final alert = find.byKey(const Key('placement-alert-card'));
      final store = _AlertStore()..removed['user-1'] = 'unknown.planned_behind';
      await _pump(tester, _answering(_year2Planned()), alerts: store);
      expect(alert, findsNothing);
      await _pump(
        tester,
        _answering(_year2Planned(provisional: _planned('at_risk'))),
        alerts: store,
      );
      expect(alert, findsOneWidget);
      await _pump(
        tester,
        _answering(_year2Planned(cgpa: _cgpa('below', current: 6))),
        alerts: store,
      );
      expect(alert, findsOneWidget);
    });

    testWidgets('the pop-up says the same and fits a small screen with large '
        'text', (tester) async {
      await _pump(
        tester,
        _answering(
          _year2Planned(
            provisional: _planned('at_risk', because: ['cgpa_below']),
            cgpa: _cgpa('below', current: 6.5, limits: true),
          ),
        ),
        popup: true,
        size: const Size(320, 640),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      final popup = find.byKey(const Key('placement-alert-popup'));
      for (final text in [
        'First estimate: at risk because of your CGPA.',
        provisionalBasisLine,
        'Your CGPA is 6.5, below the cut-off. $_asked',
        _scope,
      ]) {
        expect(
          find.descendant(of: popup, matching: find.text(text)),
          findsOneWidget,
          reason: text,
        );
      }
      final hours = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const Key('placement-alert-popup-hours')),
          matching: find.byType(Text),
        ),
      );
      final needed = (hours.textSpan! as TextSpan).children!
          .cast<TextSpan>()
          .firstWhere((s) => s.style?.color == AppTheme.alertRed);
      expect(needed.text, '9.2 to 15.6 h');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(popup, findsNothing);
    });

    testWidgets('year 1 with no track: start DSA with the usual flow, then '
        'the check loads again', (tester) async {
      final forecast = _answering(_year1NoTrack);
      final placement = _Placement();
      await _pump(tester, forecast, placement: placement);

      expect(find.text('Placement check'), findsOneWidget);
      expect(find.textContaining('about 79 weeks from now'), findsOneWidget);
      expect(find.text('Arrays and strings'), findsOneWidget);
      expect(forecast.loads, 1);

      await tester.tap(find.byTooltip('Start DSA'));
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
      await tester.tap(find.byTooltip('Start DSA'));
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
      expect(find.text('Likely on track at your current pace.'), findsNothing);
      await _details(tester);
      expect(
        find.text('Likely on track at your current pace.'),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Open topic'));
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
      expect(
        find.byTooltip('Start DSA'),
        findsOneWidget,
      ); // the button is unchanged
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

    testWidgets('something missing: one line that opens Nova chat', (
      tester,
    ) async {
      await _pump(
        tester,
        _answering({
          ..._year2Started,
          'missing': ['study hours', 'goal'],
        }),
      );
      final line = find.byKey(const Key('placement-check-ask-nova'));
      expect(line, findsOneWidget);
      expect(find.text(askNovaLabel), findsOneWidget);
      await tester.tap(line);
      await tester.pumpAndSettle();
      expect(find.text('Nova chat page'), findsOneWidget);
    });

    testWidgets('nothing missing, or an older server: no such line', (
      tester,
    ) async {
      for (final body in [
        {..._year2Started, 'missing': <String>[]},
        {..._year2Started, 'missing': null},
        _year2Started,
      ]) {
        await _pump(tester, _answering(body));
        expect(find.text('Placement check'), findsOneWidget);
        expect(find.byKey(const Key('placement-check-ask-nova')), findsNothing);
      }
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
      await _details(tester);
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
      await _details(tester);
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
      // Under the next topic, without opening Details.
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
      await _details(tester);
      expect(find.text(startProgrammingLabel), findsNothing);
      expect(find.text(checkLevelLabel), findsNothing);
      await _pump(tester, _answering(_forecast(outlook: 'likely')));
      await _details(tester);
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
      await _details(tester);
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

      await tester.tap(find.byTooltip('Start DSA'));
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
      await tester.tap(find.byTooltip('Open OS'));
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
      await tester.tap(find.byTooltip('Open DSA'));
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

    testWidgets('the season and the hours are on the Placement alert card; '
        'the Placement check has the next topic and its button; the rest is '
        'under Details', (tester) async {
      await _pump(tester, _answering(_year1NoTrack));
      double top(Finder f) => tester.getTopLeft(f).dy;
      final alert = find.byKey(const Key('placement-alert-card'));
      final check = find.byKey(const Key('placement-check-card'));
      Finder inAlert(Finder f) => find.descendant(of: alert, matching: f);
      Finder inCheck(Finder f) => find.descendant(of: check, matching: f);
      final title = inCheck(find.text('Arrays and strings'));
      final button = inCheck(find.byTooltip('Start DSA'));
      final season = inAlert(find.textContaining('Internship season usually'));
      final hours = inAlert(
        find.text(
          'Needed: about 1.2 h a week · Studied: no placement time recorded '
          'yet',
        ),
      );
      expect(inAlert(find.text('Placement alert')), findsOneWidget);
      expect(title, findsOneWidget);
      expect(button, findsOneWidget);
      // The arrow sits to the right of the topic, on the same row.
      expect(
        tester.getTopRight(title).dx,
        lessThan(tester.getTopLeft(button).dx),
      );
      expect(top(season), lessThan(top(hours)));
      expect(inCheck(find.textContaining('season usually')), findsNothing);
      expect(inCheck(find.textContaining('Needed:')), findsNothing);
      // Unknown: not led with; it says what is needed and that nothing is
      // recorded yet, and the reason is under Details.
      expect(
        find.textContaining("We don't have enough information"),
        findsNothing,
      );
      expect(find.text('Details'), findsOneWidget);
      await _details(tester);
      expect(
        find.textContaining("We don't have enough information"),
        findsOneWidget,
      );
      expect(find.text('Hide details'), findsOneWidget);
      await tester.tap(find.text('Hide details'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining("We don't have enough information"),
        findsNothing,
      );
    });

    for (final (name, forecast, signedIn) in [
      ('while the check loads', 'loading', true),
      ('when it fails', 'failing', true),
      ('when signed out', 'ok', false),
    ]) {
      testWidgets('the Placement alert card takes no space $name', (
        tester,
      ) async {
        await _pump(
          tester,
          _FakeForecast(
            () => switch (forecast) {
              'loading' => Completer<PlacementForecast>().future,
              'failing' => Future.error(
                const ForecastException(ForecastErrorKind.server),
              ),
              _ => Future.value(_parse(_year2Started)),
            },
          ),
          userId: signedIn ? 'user-1' : null,
        );
        expect(find.byKey(const Key('placement-alert-card')), findsNothing);
      });
    }

    group('the Placement alert pop-up', () {
      final popup = find.byKey(const Key('placement-alert-popup'));

      testWidgets('shows the alert once the check loads, and OK closes it', (
        tester,
      ) async {
        await _pump(tester, _answering(_year3Behind), popup: true);
        expect(popup, findsOneWidget);
        expect(
          find.descendant(
            of: popup,
            matching: find.text('Behind at your current pace.'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: popup,
            matching: find.textContaining(
              'Needed: about 9.5 h a week',
              findRichText: true,
            ),
          ),
          findsOneWidget,
        );
        // The season line is one plain colour, weeks included.
        final season = tester.widget<Text>(
          find.byKey(const Key('placement-alert-popup-season')),
        );
        expect(season.data, contains('about 31 weeks from'));
        expect(season.textSpan, isNull);
        // The hours a week needed are in the soft red.
        final hours = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const Key('placement-alert-popup-hours')),
            matching: find.byType(Text),
          ),
        );
        final needed = (hours.textSpan! as TextSpan).children!
            .cast<TextSpan>()
            .firstWhere((s) => s.style?.color == AppTheme.alertRed);
        expect(needed.text, '9.5 h');
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(popup, findsNothing);
      });

      testWidgets('only OK closes it: not a tap outside it, nor Back', (
        tester,
      ) async {
        await _pump(tester, _answering(_year3Behind), popup: true);
        await tester.tapAt(const Offset(5, 5)); // the dimmed area outside
        await tester.pumpAndSettle();
        expect(popup, findsOneWidget);
        await tester.binding.handlePopRoute(); // Android Back
        await tester.pumpAndSettle();
        expect(popup, findsOneWidget);
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(popup, findsNothing);
      });

      testWidgets('only once per opening of the app', (tester) async {
        final forecast = _answering(_year3Behind);
        await _pump(tester, forecast, popup: true);
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        refreshAfterFocusSessionSaved(_container(tester));
        await tester.pumpAndSettle();
        expect(forecast.loads, 2);
        expect(popup, findsNothing);
      });

      for (final (name, make, userId) in [
        (
          'while loading',
          () => _FakeForecast(() => Completer<PlacementForecast>().future),
          'user-1',
        ),
        (
          'on an error',
          () => _FakeForecast(
            () async =>
                throw const ForecastException(ForecastErrorKind.offline),
          ),
          'user-1',
        ),
        ('when signed out', () => _answering(_year3Behind), null),
      ]) {
        testWidgets('not $name', (tester) async {
          await _pump(tester, make(), popup: true, userId: userId);
          expect(popup, findsNothing);
        });
      }

      testWidgets('not when the student removed the alert at this outlook', (
        tester,
      ) async {
        final store = _AlertStore()..removed['user-1'] = 'behind';
        await _pump(
          tester,
          _answering(_year3Behind),
          popup: true,
          alerts: store,
        );
        expect(popup, findsNothing);
      });
    });

    group('removing the Placement alert', () {
      final alert = find.byKey(const Key('placement-alert-card'));

      Future<void> longPress(WidgetTester tester) async {
        await tester.longPress(alert);
        await tester.pumpAndSettle();
        expect(find.text('Remove this alert?'), findsOneWidget);
      }

      testWidgets('a long press asks first; Remove hides it for this '
          'student', (tester) async {
        final store = _AlertStore();
        await _pump(tester, _answering(_year3Behind), alerts: store);
        await longPress(tester);
        expect(
          find.text(
            "It may come back later if you don't keep up with your suggested topics.",
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(alert, findsNothing);
        expect(find.text('Alert removed.'), findsOneWidget);
        expect(store.removed, {'user-1': 'behind'});
        // The Placement check itself stays.
        expect(find.byKey(const Key('placement-check-card')), findsOneWidget);
        // Still removed the next time Home opens.
        await _pump(tester, _answering(_year3Behind), alerts: store);
        expect(alert, findsNothing);
      });

      testWidgets('Keep leaves it', (tester) async {
        final store = _AlertStore();
        await _pump(tester, _answering(_year3Behind), alerts: store);
        await longPress(tester);
        await tester.tap(find.text('Keep'));
        await tester.pumpAndSettle();
        expect(alert, findsOneWidget);
        expect(store.removed, isEmpty);
      });

      testWidgets('it comes back when the outlook changes', (tester) async {
        final store = _AlertStore()..removed['user-1'] = 'likely';
        await _pump(tester, _answering(_year2Started), alerts: store);
        expect(alert, findsNothing); // removed while likely on track
        await _pump(tester, _answering(_year3Behind), alerts: store);
        expect(alert, findsOneWidget); // now behind: shown again
        expect(find.text('Behind at your current pace.'), findsOneWidget);
      });

      testWidgets('removed by one student, still shown to another', (
        tester,
      ) async {
        final store = _AlertStore()..removed['user-2'] = 'behind';
        await _pump(tester, _answering(_year3Behind), alerts: store);
        expect(alert, findsOneWidget);
      });

      testWidgets('a failed save says so and keeps the alert', (tester) async {
        final store = _AlertStore()..failing = true;
        await _pump(tester, _answering(_year3Behind), alerts: store);
        await longPress(tester);
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();
        expect(
          find.text("Couldn't remove the alert. Try again."),
          findsOneWidget,
        );
        expect(alert, findsOneWidget);
      });
    });

    testWidgets('behind or tight stays visible without opening Details', (
      tester,
    ) async {
      await _pump(tester, _answering(_year3Behind));
      expect(
        find.descendant(
          of: find.byKey(const Key('placement-alert-card')),
          matching: find.text('Behind at your current pace.'),
        ),
        findsOneWidget,
      );
      await _pump(
        tester,
        _answering(
          _forecast(
            outlook: 'at_risk',
            next: _next(state: 'active'),
          ),
        ),
      );
      expect(
        find.text('It could be tight at your current pace.'),
        findsOneWidget,
      );
      await _details(tester);
      expect(
        find.text('It could be tight at your current pace.'),
        findsOneWidget, // not said twice
      );
    });

    testWidgets('no track and no level-check result: "New to coding?" under '
        'the topic, the level check in Details', (tester) async {
      await _pump(tester, _answering(_year1NoTrack));
      expect(find.byKey(const Key('placement-check-next')), findsOneWidget);
      expect(find.byType(PlacementButton), findsNothing);
      expect(find.text(startProgrammingLabel), findsOneWidget);
      expect(find.text(checkLevelLabel), findsNothing);
      final details = find.byKey(const Key('placement-check-details'));
      expect(
        tester.getTopLeft(find.text(startProgrammingLabel)).dy,
        lessThan(tester.getTopLeft(details).dy),
      );
      await _details(tester);
      expect(find.text(checkLevelLabel), findsOneWidget);
      expect(
        tester.getTopLeft(find.text(checkLevelLabel)).dy,
        greaterThan(tester.getTopLeft(details).dy),
      );
      await tester.ensureVisible(find.text(checkLevelLabel));
      await tester.tap(find.text(checkLevelLabel));
      await tester.pumpAndSettle();
      expect(find.text('Level check page'), findsOneWidget);
    });

    testWidgets('a student with a level-check result is not offered it', (
      tester,
    ) async {
      final placement = _Placement()
        ..checkResults = [
          {'id': 'r1'},
        ];
      await _pump(tester, _answering(_year1NoTrack), placement: placement);
      await _details(tester);
      expect(find.text(checkLevelLabel), findsNothing);
      expect(find.byTooltip('Start DSA'), findsOneWidget);
    });

    testWidgets('a level-check read that fails hides the link', (tester) async {
      final placement = _Placement()..s.offline = true;
      await _pump(tester, _answering(_year1NoTrack), placement: placement);
      await tester.pump(const Duration(minutes: 1)); // Supabase's retries
      expect(find.text(checkLevelLabel), findsNothing);
      expect(find.byTooltip('Start DSA'), findsOneWidget);
    });

    for (final (name, json) in [
      ('year 1, no track', _year1NoTrack),
      ('year 2, started', _year2Started),
      ('year 3, behind', _year3Behind),
    ]) {
      testWidgets('closed, the card takes at most 40% of a phone screen '
          '($name)', (tester) async {
        await tester.runAsync(_loadGoogleSans);
        await _pump(tester, _answering(json), size: const Size(360, 780));
        final card = tester.getSize(
          find.byKey(const Key('placement-check-card')),
        );
        expect(card.height, lessThanOrEqualTo(0.4 * 780));
      });
    }

    testWidgets('large text on a small screen: nothing overflows, open or '
        'closed', (tester) async {
      for (final json in [_year1NoTrack, _year3Behind]) {
        await _pump(
          tester,
          _answering(json),
          size: const Size(320, 640),
          textScale: 2,
        );
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(
          find.byKey(const Key('placement-check-details')),
        );
        await _details(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('Hide details'), findsOneWidget);
      }
    });

    testWidgets('the next step is a plain ">" arrow in soft white, and '
        'Details is soft white too; the arrow is labelled with what it does', (
      tester,
    ) async {
      await _pump(tester, _answering(_year1NoTrack));
      final arrow = find.byKey(const Key('placement-check-next'));
      expect(find.byTooltip('Start DSA'), findsOneWidget);
      expect(
        find.descendant(
          of: arrow,
          matching: find.byIcon(Icons.chevron_right_rounded),
        ),
        findsOneWidget,
      );
      final button = tester.widget<IconButton>(arrow);
      expect(button.color, AppTheme.white.withValues(alpha: 0.7));
      final details = tester.widget<TextButton>(
        find.byKey(const Key('placement-check-details')),
      );
      expect(
        details.style!.foregroundColor!.resolve({}),
        AppTheme.white.withValues(alpha: 0.7),
      );
      expect(button.style, isNull); // no filled background
      // No wide button left in the card.
      expect(find.byType(ChunkyButton), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
    });

    test('links meet WCAG AA contrast', () {
      double ratio(Color a, Color b) {
        final la = a.computeLuminance(), lb = b.computeLuminance();
        final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
        return (hi + 0.05) / (lo + 0.05);
      }

      expect(
        ratio(placementLinkColor, AppTheme.surface),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        ratio(placementLinkColor, AppTheme.background),
        greaterThanOrEqualTo(4.5),
      );
    });

    testWidgets('nothing ready: opens Placement prep', (tester) async {
      await _pump(
        tester,
        _answering(_forecast(outlook: 'likely', missing: ['os'])),
      );
      expect(find.text(nothingToSuggestLine), findsOneWidget);
      expect(find.textContaining('Not included yet: OS.'), findsNothing);
      await _details(tester);
      expect(find.textContaining('Not included yet: OS.'), findsOneWidget);
      await tester.tap(find.byTooltip('Open Placement prep'));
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
