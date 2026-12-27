import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/data/datasources/dashboard_supabase_datasource.dart';
import 'package:Skolar/features/dashboard/data/dtos/dashboard_dto.dart';
import 'package:Skolar/features/dashboard/presentation/pages/dashboard_page.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/providers/task_removal_provider.dart'
    show SignedInUserId, signedInUserIdProvider;
import 'package:Skolar/features/placement/data/placement_forecast_datasource.dart';
import 'package:Skolar/features/placement/domain/placement_forecast.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/cg_pull_card.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_focus_tile.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/streak_flame.dart';
import 'package:Skolar/features/study_setup/domain/entities/study_setup.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';
import 'package:Skolar/features/study_setup/presentation/widgets/upcoming_events_card.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _Source extends DashboardDummyDataSource {
  int seconds = 0;
  int loads = 0;
  bool failing = false;
  Completer<void>? gate;

  @override
  Future<ProgressStatsDto> getProgressStats() async {
    loads++;
    await gate?.future;
    if (failing) throw Exception('boom');
    return ProgressStatsDto(
      tasksCompletedThisWeek: 0,
      tasksPlannedThisWeek: 0,
      focusSecondsThisSemester: seconds,
      focusSecondsThisWeek: seconds,
      focusSecondsToday: seconds,
      dailyCompletions: const [],
      currentStreak: 0,
    );
  }
}

class _User extends SignedInUserId {
  @override
  String? build() => 'user-1';
}

/// Today's placement time, as the placement check reports it.
class _Forecast implements PlacementForecastDataSource {
  _Forecast(this.seconds);
  final int seconds;

  @override
  Future<PlacementForecast> load(String userId) async => PlacementForecast(
    outlook: ForecastOutlook.unknown,
    gate: null,
    weeksToGate: null,
    topicsLeft: 10,
    placementHoursPerWeek: null,
    hoursPerWeekNeeded: null,
    placementSecondsToday: seconds,
  );
}

/// What the tile reads, changeable while a test runs.
class _World {
  final source = _Source();

  /// Today's seconds on placement topics; null: signed out, so not known.
  int? placementSeconds;

  /// Saved study minutes for every weekday; null if never set.
  WeekMinutes? week = _everyDay(255);
  bool minutesFailing = false;
  Completer<void>? minutesGate;

  /// Monday.
  DateTime now = DateTime(2026, 3, 2, 12);

  List<Override> get overrides => [
    if (placementSeconds case final s?) ...[
      signedInUserIdProvider.overrideWith(_User.new),
      placementForecastDataSourceProvider.overrideWithValue(_Forecast(s)),
    ],
    dashboardDataSourceProvider.overrideWithValue(source),
    setupClockProvider.overrideWithValue(() => now),
    studyMinutesProvider.overrideWith((ref) async {
      await minutesGate?.future;
      if (minutesFailing) throw Exception('boom');
      return week;
    }),
  ];
}

WeekMinutes _everyDay(int minutes) => {
  for (var day = 1; day <= 7; day++) day: minutes,
};

Future<ProviderContainer> _pump(
  WidgetTester tester,
  _World world, {
  double textScale = 1,
}) async {
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(
          body: SingleChildScrollView(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: DashboardFocusTile(),
          ),
        ),
      ),
      for (final path in [AppRoutes.focusSession, AppRoutes.studyHours])
        GoRoute(path: path, builder: (_, _) => Text('screen $path')),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: world.overrides,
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
  await tester.pump();
  await tester.pump();
  return ProviderScope.containerOf(
    tester.element(find.byType(DashboardFocusTile)),
  );
}

/// The share of the bar that is filled, either colour; null with no bar.
double? _bar(WidgetTester tester) {
  final bar = find.byKey(const Key('focus-split-bar'));
  if (bar.evaluate().isEmpty) return null;
  return (_width(tester, 'focus-split-placement') +
          _width(tester, 'focus-split-other')) /
      tester.getSize(bar).width;
}

double _width(WidgetTester tester, String key) {
  final part = find.byKey(Key(key));
  return part.evaluate().isEmpty ? 0 : tester.getSize(part).width;
}

const _error = "Couldn't load today's progress";

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      anonKey: 'test-anon-key',
      // No deep-link listener: tests have no app_links plugin, and its failed
      // `listen` call lands later, in whichever test then runs real async code.
      authOptions: const FlutterAuthClientOptions(detectSessionInUri: false),
    );
  });

  testWidgets('in progress', (tester) async {
    final world = _World()..source.seconds = 80 * 60;
    await _pump(tester, world);
    expect(find.text('Start'), findsNothing);
    expect(find.byType(Icon), findsNothing);
    expect(find.text('1h 20m of 4h 15m'), findsOneWidget);
    expect(find.text('2h 55m left'), findsOneWidget);
    expect(_bar(tester), closeTo(80 / 255, 0.003));
  });

  group('placement time and other study in one bar', () {
    testWidgets('purple for placement, green for the rest, with a key', (
      tester,
    ) async {
      final world = _World()
        ..source.seconds = 80 * 60
        ..placementSeconds = 30 * 60;
      await _pump(tester, world);
      await tester.pump();
      expect(find.text('1h 20m of 4h 15m'), findsOneWidget);
      expect(find.text('30m placement'), findsOneWidget);
      expect(find.text('50m other'), findsOneWidget);
      final full = tester.getSize(find.byKey(const Key('focus-split-bar')));
      expect(
        _width(tester, 'focus-split-placement') / full.width,
        closeTo(30 / 255, 0.003),
      );
      expect(
        _width(tester, 'focus-split-other') / full.width,
        closeTo(50 / 255, 0.003),
      );
      ColoredBox box(String key) =>
          tester.widget<ColoredBox>(find.byKey(Key(key)));
      expect(box('focus-split-placement').color, AppTheme.accentPurple);
      expect(box('focus-split-other').color, AppTheme.progressRing);
      // Placement comes first.
      expect(
        tester.getTopLeft(find.byKey(const Key('focus-split-placement'))).dx,
        lessThan(
          tester.getTopLeft(find.byKey(const Key('focus-split-other'))).dx,
        ),
      );
      expect(
        find.bySemanticsLabel(RegExp('30m on placement, 50m on other study')),
        findsOneWidget,
      );
    });

    testWidgets('past the goal: full, still split by share', (tester) async {
      final world = _World()
        ..week = _everyDay(60)
        ..source.seconds = 120 * 60
        ..placementSeconds = 90 * 60;
      await _pump(tester, world);
      await tester.pump();
      expect(_bar(tester), closeTo(1, 0.003));
      final full = tester.getSize(find.byKey(const Key('focus-split-bar')));
      expect(
        _width(tester, 'focus-split-placement') / full.width,
        closeTo(0.75, 0.003),
      );
    });

    testWidgets('never more placement than the time done', (tester) async {
      final world = _World()
        ..source.seconds = 10 * 60
        ..placementSeconds = 40 * 60;
      await _pump(tester, world);
      await tester.pump();
      expect(find.text('10m placement'), findsOneWidget);
      expect(find.text('0m other'), findsOneWidget);
      expect(_width(tester, 'focus-split-other'), 0);
    });

    testWidgets('not known (signed out): one white bar, no key', (
      tester,
    ) async {
      final world = _World()..source.seconds = 80 * 60;
      await _pump(tester, world);
      expect(find.textContaining('placement'), findsNothing);
      expect(
        tester
            .widget<ColoredBox>(find.byKey(const Key('focus-split-other')))
            .color,
        AppTheme.white,
      );
      expect(find.byKey(const Key('focus-split-placement')), findsNothing);
    });
  });

  testWidgets('uses the target for today\'s weekday', (tester) async {
    final world = _World()
      ..week = {for (var day = 1; day <= 7; day++) day: day * 60}
      ..now = DateTime(2026, 3, 8, 12); // Sunday
    await _pump(tester, world);
    expect(find.text('0m of 7h'), findsOneWidget);
  });

  for (final (name, seconds, extra) in [
    ('exactly 100%', 255 * 60, null),
    ('under a minute over', 255 * 60 + 59, null),
    ('over 100%', 275 * 60, '+20m'),
  ]) {
    testWidgets('target reached: $name', (tester) async {
      await _pump(tester, _World()..source.seconds = seconds);
      expect(find.text('Goal reached'), findsOneWidget);
      expect(
        find.textContaining('+'),
        extra == null ? findsNothing : findsOneWidget,
      );
      if (extra != null) expect(find.text(extra), findsOneWidget);
      expect(find.textContaining('left'), findsNothing);
      expect(_bar(tester), 1.0);
    });
  }

  testWidgets('under 1 minute completed', (tester) async {
    await _pump(tester, _World()..source.seconds = 30);
    expect(find.text('<1m of 4h 15m'), findsOneWidget);
    expect(find.text('4h 15m left'), findsOneWidget);
  });

  testWidgets('under 1 minute left is not shown as reached', (tester) async {
    await _pump(tester, _World()..source.seconds = 255 * 60 - 30);
    expect(find.text('4h 14m of 4h 15m'), findsOneWidget);
    expect(find.text('1m left'), findsOneWidget);
    expect(find.text('Goal reached'), findsNothing);
  });

  testWidgets('rest day', (tester) async {
    await _pump(tester, _World()..week = _everyDay(0));
    expect(find.text('Rest day!'), findsOneWidget);
    expect(find.textContaining('completed'), findsNothing);
    expect(_bar(tester), isNull);
  });

  testWidgets('rest day with time completed', (tester) async {
    final world = _World()
      ..week = _everyDay(0)
      ..source.seconds = 20 * 60;
    await _pump(tester, world);
    expect(find.text('Rest day!'), findsOneWidget);
    expect(find.textContaining('completed'), findsNothing);
    expect(_bar(tester), isNull);
  });

  testWidgets('no hours saved links to study hours', (tester) async {
    final world = _World()
      ..week = null
      ..source.seconds = 20 * 60;
    await _pump(tester, world);
    expect(find.text('20m completed'), findsOneWidget);
    expect(_bar(tester), isNull);
    await tester.tap(find.text('Set your daily target'));
    await tester.pumpAndSettle();
    expect(find.text('screen /study-hours'), findsOneWidget);
  });

  for (final slow in ['stats', 'study hours']) {
    testWidgets('loading $slow shows no numbers', (tester) async {
      final world = _World();
      final gate = Completer<void>();
      slow == 'stats' ? world.source.gate = gate : world.minutesGate = gate;
      await _pump(tester, world);
      expect(find.bySemanticsLabel("Loading today's progress"), findsOneWidget);
      expect(find.textContaining('0m'), findsNothing);
      expect(_bar(tester), isNull);
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('0m of 4h 15m'), findsOneWidget);
    });
  }

  for (final broken in ['stats', 'study hours']) {
    testWidgets('$broken error: Retry recovers', (tester) async {
      final world = _World();
      broken == 'stats'
          ? world.source.failing = true
          : world.minutesFailing = true;
      await _pump(tester, world);
      expect(find.text(_error), findsOneWidget);
      expect(find.textContaining('0m'), findsNothing);

      world.source.failing = false;
      world.minutesFailing = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text(_error), findsNothing);
      expect(find.text('0m of 4h 15m'), findsOneWidget);
      // Retry did not also start a session.
      expect(find.text('screen /focus-session'), findsNothing);
    });
  }

  for (final (name, setUpWorld) in <(String, void Function(_World))>[
    ('in progress', (w) => w.source.seconds = 600),
    ('reached', (w) => w.source.seconds = 20000),
    ('rest day', (w) => w.week = _everyDay(0)),
    ('no hours', (w) => w.week = null),
    ('loading', (w) => w.source.gate = Completer<void>()),
    ('error', (w) => w.source.failing = true),
  ]) {
    testWidgets('$name: tapping the card opens a session', (tester) async {
      final world = _World();
      setUpWorld(world);
      await _pump(tester, world);
      // The corner, clear of the Retry and target buttons.
      await tester.tapAt(
        tester.getTopLeft(find.byType(DashboardFocusTile)) + const Offset(8, 8),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('screen /focus-session'), findsOneWidget);
    });

    testWidgets('$name: fits 360px with large text', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final world = _World();
      setUpWorld(world);
      await _pump(tester, world, textScale: 2);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (name, minutes, seconds, label) in [
    ('in progress', 255, 4800, '1h 20m completed, target 4h 15m'),
    ('reached', 60, 4800, '1h 20m completed, target 1h, goal reached'),
    ('rest day', 0, 600, 'rest day'),
  ]) {
    testWidgets('screen reader label: $name', (tester) async {
      final world = _World()
        ..week = _everyDay(minutes)
        ..source.seconds = seconds;
      await _pump(tester, world);
      expect(
        find.bySemanticsLabel(RegExp("Today's focus: $label")),
        findsOneWidget,
      );
    });
  }

  testWidgets('a saved session refreshes the time', (tester) async {
    final world = _World();
    final container = await _pump(tester, world);
    expect(find.text('0m of 4h 15m'), findsOneWidget);

    world.source.seconds = 25 * 60;
    // What the focus timer does once the session is saved.
    container.invalidate(progressStatsProvider);
    await tester.pumpAndSettle();
    expect(find.text('25m of 4h 15m'), findsOneWidget);
  });

  testWidgets('changed study hours refresh the target', (tester) async {
    final world = _World();
    final container = await _pump(tester, world);
    world.week = _everyDay(60);
    // What the study hours screen does after saving.
    container.invalidate(studyMinutesProvider);
    await tester.pumpAndSettle();
    expect(find.text('0m of 1h'), findsOneWidget);
  });

  testWidgets('midnight: new target, never yesterday\'s time', (tester) async {
    final world = _World()
      ..week =
          {..._everyDay(60), 2: 120} // Tuesday
      ..now = DateTime(2026, 3, 2, 23, 59)
      ..source.seconds = 30 * 60;
    await _pump(tester, world);
    expect(find.text('30m of 1h'), findsOneWidget);

    final gate = Completer<void>();
    world.source
      ..gate = gate
      ..seconds = 0;
    world.now = DateTime(2026, 3, 3, 0, 0, 2);
    await tester.pump(const Duration(minutes: 2));
    await tester.pump();
    expect(find.textContaining('30m'), findsNothing);
    expect(find.bySemanticsLabel("Loading today's progress"), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('0m of 2h'), findsOneWidget);
    expect(world.source.loads, 2);
  });

  testWidgets('midnight: a failed reload shows the error', (tester) async {
    final world = _World()
      ..now = DateTime(2026, 3, 2, 23, 59)
      ..source.seconds = 30 * 60;
    await _pump(tester, world);
    world.source.failing = true;
    world.now = DateTime(2026, 3, 3, 0, 0, 2);
    await tester.pump(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(find.text(_error), findsOneWidget);
    expect(find.textContaining('30m'), findsNothing);
  });

  testWidgets('pull to refresh reloads time and target', (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final world = _World();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...world.overrides,
          streakFlameAssetProvider.overrideWithValue('no_rive_in_tests'),
        ],
        child: const MaterialApp(home: DashboardPage()),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await settle();
    expect(find.text('0m of 4h 15m'), findsOneWidget);
    // Below the CG pull card, and so below Upcoming events.
    expect(
      tester.getTopLeft(find.byType(CgPullCard)).dy,
      lessThan(tester.getTopLeft(find.byType(DashboardFocusTile)).dy),
    );
    expect(
      tester.getTopLeft(find.byType(UpcomingEventsTile)).dy,
      lessThan(tester.getTopLeft(find.byType(DashboardFocusTile)).dy),
    );
    world.source.seconds = 600;
    world.week = _everyDay(60);
    // Completes only as the test advances time, so it is not awaited here.
    unawaited(
      tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh(),
    );
    await settle();
    expect(find.text('10m of 1h'), findsOneWidget);
  });

  test('today\'s seconds come from the one get_activity_daily call', () async {
    String day(DateTime d) => d.toIso8601String().substring(0, 10);
    final now = DateTime.now();
    final calls = <String>[];
    final client = SupabaseClient(
      'http://localhost',
      'anon-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((r) async {
        calls.add(r.url.path);
        final rows = r.url.path.endsWith('/get_activity_daily')
            ? [
                for (final (date, seconds) in [
                  (DateTime(now.year, now.month, now.day - 1), 999),
                  (now, 4800),
                ])
                  {
                    'day': day(date),
                    'sessions': 1,
                    'counted_focus_seconds': seconds,
                  },
              ]
            : <Object>[];
        return http.Response(
          jsonEncode(rows),
          200,
          request: r,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    final stats = await DashboardSupabaseDataSource(client).getProgressStats();
    expect(stats.focusSecondsToday, 4800);
    expect(calls.where((p) => p.contains('/rpc/')), hasLength(1));
  });
}
