import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/core/widgets/app_loader.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/study_setup/data/datasources/upcoming_events_cache.dart';
import 'package:Skolar/features/study_setup/domain/entities/upcoming_event.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';
import 'package:Skolar/features/study_setup/presentation/widgets/upcoming_events_card.dart';

import 'fake_server.dart';

final _today = DateTime(2026, 3, 10, 14);

/// An exam row as the joined query returns it.
Map<String, dynamic> _exam(
  String date, {
  String subject = 'DSA',
  String type = 'midsem',
}) => {
  'user_subject_id': 'us-$subject',
  'exam_type': type,
  'exam_date': date,
  'user_subjects': {
    'subjects': {'name': '$subject full name', 'short_name': subject},
    'custom_subjects': null,
  },
};

Future<void> _pump(
  WidgetTester tester,
  FakeServer s, {
  DateTime Function()? clock,
  bool settle = true,
}) async {
  tester.view.physicalSize = const Size(360, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(
          body: SingleChildScrollView(child: UpcomingEventsCard()),
        ),
      ),
      GoRoute(
        path: AppRoutes.subjects,
        builder: (_, _) => const Text('exam date screen'),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        studySetupDataSourceProvider.overrideWithValue(s.dataSource),
        setupClockProvider.overrideWithValue(clock ?? () => _today),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  if (settle) await tester.pumpAndSettle();
}

int _reads(FakeServer s) => s.requests
    .where(
      (r) =>
          r.method == 'GET' && r.url.queryParameters.containsKey('exam_date'),
    )
    .length;

/// Lets postgrest's retry backoff for a failed read run out.
Future<void> _waitOutRetries(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(seconds: 10));
  }
  await tester.pumpAndSettle();
}

/// Loads [s] successfully, closes the screen, then reopens it offline.
Future<void> _loadThenReopenOffline(
  WidgetTester tester,
  FakeServer s, {
  DateTime? reopenedAt,
}) async {
  await _pump(tester, s);
  await tester.pumpWidget(const SizedBox());
  s.offline = true;
  await _pump(tester, s, clock: () => reopenedAt ?? _today);
  await _waitOutRetries(tester);
}

void _expectNoInvitation() {
  expect(find.text('Set exam dates'), findsNothing);
  expect(find.text('Add your next exam date'), findsNothing);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the dashboard tile fits two ruled events', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final s = FakeServer()
      ..examRows = [
        _exam('2026-03-11'),
        _exam('2026-03-20', subject: 'Operating Systems'),
        _exam('2026-03-25', subject: 'DBMS'),
        _exam('2026-03-28', subject: 'Maths'),
      ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          studySetupDataSourceProvider.overrideWithValue(s.dataSource),
          setupClockProvider.overrideWithValue(() => _today),
        ],
        child: const MaterialApp(
          home: Scaffold(
            // The size it gets beside the progress card on a narrow phone.
            body: Center(
              child: SizedBox(
                width: 158,
                height: 116,
                child: UpcomingEventsTile(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('DSA'), findsOneWidget);
    expect(find.text('Operating Systems'), findsOneWidget);
    expect(find.text('DBMS'), findsNothing);
    expect(find.text('Maths'), findsNothing);
    // Between events only, none under the heading.
    expect(find.byType(Divider), findsNWidgets(1));
    expect(tester.takeException(), isNull);
  });

  group('saved events', () {
    testWidgets('failed refresh shows them with a note; retry recovers', (
      tester,
    ) async {
      final s = FakeServer()..examRows = [_exam('2026-03-20')];
      await _loadThenReopenOffline(tester, s);
      expect(find.text('DSA'), findsOneWidget);
      expect(
        find.text("Couldn't refresh, last updated 2:00 PM"),
        findsOneWidget,
      );
      expect(
        find.text('Could not load your exams and deadlines.'),
        findsNothing,
      );

      s
        ..offline = false
        ..examRows = [_exam('2026-03-22')];
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('in 12 days'), findsOneWidget);
      expect(find.textContaining("Couldn't refresh"), findsNothing);
    });

    testWidgets('a server error does the same on pull to refresh', (
      tester,
    ) async {
      final s = FakeServer()..examRows = [_exam('2026-03-20')];
      await _pump(tester, s);
      s.failing = true;
      ProviderScope.containerOf(
        tester.element(find.byType(UpcomingEventsCard)),
      ).invalidate(upcomingEventsProvider);
      await _waitOutRetries(tester);
      expect(find.text('DSA'), findsOneWidget);
      expect(find.textContaining("Couldn't refresh"), findsOneWidget);
    });

    testWidgets('passed dates are hidden, with an older timestamp', (
      tester,
    ) async {
      final s = FakeServer()
        ..examRows = [_exam('2026-03-10', subject: 'OLD'), _exam('2026-03-20')];
      await _loadThenReopenOffline(
        tester,
        s,
        reopenedAt: DateTime(2026, 3, 11, 9),
      );
      expect(find.text('OLD'), findsNothing);
      expect(find.text('DSA'), findsOneWidget);
      expect(
        find.text("Couldn't refresh, last updated 10 Mar, 2:00 PM"),
        findsOneWidget,
      );
    });

    for (final (name, rows, reopenedAt) in [
      ('saved list was empty', <Map<String, dynamic>>[], DateTime(2026, 3, 10)),
      ('everything saved has passed', [_exam('2026-03-10')], DateTime(2026, 4)),
    ]) {
      testWidgets('$name: no invitation to set dates', (tester) async {
        await _loadThenReopenOffline(
          tester,
          FakeServer()..examRows = rows,
          reopenedAt: reopenedAt,
        );
        _expectNoInvitation();
        expect(
          find.text('No upcoming exams or deadlines saved.'),
          findsOneWidget,
        );
        expect(find.text('Retry'), findsOneWidget);
      });
    }

    testWidgets('nothing saved yet: the error message', (tester) async {
      await _pump(tester, FakeServer()..offline = true);
      await _waitOutRetries(tester);
      expect(
        find.text('Could not load your exams and deadlines.'),
        findsOneWidget,
      );
      expect(find.textContaining("Couldn't refresh"), findsNothing);
      _expectNoInvitation();
    });

    testWidgets('another user never sees them', (tester) async {
      await _pump(tester, FakeServer()..examRows = [_exam('2026-03-20')]);
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, FakeServer(userId: 'user-2')..offline = true);
      await _waitOutRetries(tester);
      expect(find.text('DSA'), findsNothing);
      expect(
        find.text('Could not load your exams and deadlines.'),
        findsOneWidget,
      );
    });

    test('sign-out clears them, and nothing else', () async {
      SharedPreferences.setMockInitialValues({'other_setting': true});
      const cache = UpcomingEventsCache();
      const UpcomingEvents empty = (events: [], hasPast: false);
      await cache.save('user-1', empty, _today, stillSignedIn: () => true);
      expect(await cache.load('user-1'), isNotNull);

      final client = FakeServer().client;
      final sub = clearSavedEventsOnSignOut(client.auth.onAuthStateChange);
      await client.auth.signOut();
      await pumpEventQueue();

      expect(await cache.load('user-1'), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), {'other_setting'});
      await sub.cancel();
    });

    test('a load finishing after sign-out saves nothing', () async {
      const cache = UpcomingEventsCache();
      const UpcomingEvents empty = (events: [], hasPast: false);
      await cache.save('user-1', empty, _today, stillSignedIn: () => false);
      expect(await cache.load('user-1'), isNull);
    });
  });

  group('background refresh', () {
    /// Saves [_exam] for 20 March, then reopens with the server not answering.
    Future<Completer<void>> reopenSlow(
      WidgetTester tester,
      FakeServer s,
    ) async {
      await _pump(tester, s..examRows = [_exam('2026-03-20')]);
      await tester.pumpWidget(const SizedBox());
      final gate = Completer<void>();
      s.gate = gate.future;
      await _pump(tester, s, settle: false);
      await tester.pump();
      await tester.pump();
      return gate;
    }

    testWidgets('slow: saved events show at once, with no note', (
      tester,
    ) async {
      final s = FakeServer();
      final gate = await reopenSlow(tester, s);
      expect(find.text('in 10 days'), findsOneWidget);
      expect(find.byType(AppLoader), findsNothing);
      expect(find.textContaining("Couldn't refresh"), findsNothing);

      s.examRows = [_exam('2026-03-22')];
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('in 12 days'), findsOneWidget);
      expect(find.textContaining("Couldn't refresh"), findsNothing);
    });

    testWidgets('slow then failed: the note appears only at the end', (
      tester,
    ) async {
      final s = FakeServer();
      final gate = await reopenSlow(tester, s);
      expect(find.textContaining("Couldn't refresh"), findsNothing);

      s.offline = true;
      gate.complete();
      await _waitOutRetries(tester);
      expect(find.text('DSA'), findsOneWidget);
      expect(
        find.text("Couldn't refresh, last updated 2:00 PM"),
        findsOneWidget,
      );
    });

    testWidgets('an older response arriving late changes nothing', (
      tester,
    ) async {
      final s = FakeServer();
      final older = await reopenSlow(tester, s);
      final newer = Completer<void>();
      s.gate = newer.future;
      ProviderScope.containerOf(
        tester.element(find.byType(UpcomingEventsCard)),
      ).invalidate(upcomingEventsProvider);
      await tester.pump();
      await tester.pump();

      s.examRows = [_exam('2026-03-22')];
      newer.complete();
      await tester.pumpAndSettle();
      expect(find.text('in 12 days'), findsOneWidget);

      s.examRows = [_exam('2026-03-15')];
      older.complete();
      await tester.pumpAndSettle();
      expect(find.text('in 12 days'), findsOneWidget);
      expect(find.text('in 5 days'), findsNothing);
      final saved = await const UpcomingEventsCache().load('user-1');
      expect(saved!.data.events.single.date, DateTime(2026, 3, 22));
    });
  });

  testWidgets('one joined query from today, ordered by date', (tester) async {
    final s = FakeServer()
      ..examRows = [_exam('2026-03-20'), _exam('2026-03-25', subject: 'OS')];
    await _pump(tester, s);

    // One for exams (no query per subject); gates are asked separately.
    final r = s.requests
        .where((r) => r.url.path.endsWith('/user_subject_exams'))
        .single;
    expect(r.url.queryParameters['exam_date'], 'gte.2026-03-10');
    expect(r.url.queryParameters['order'], startsWith('exam_date.asc'));
    expect(r.url.queryParameters['select'], contains('user_subjects!inner('));
  });

  for (final (name, hasPast, title) in [
    ('never set', false, 'Set exam dates'),
    ('all past', true, 'Add your next exam date'),
  ]) {
    testWidgets('$name: compact card opens the exam date screen', (
      tester,
    ) async {
      // The fake ignores filters, so answer the two queries separately.
      final s = FakeServer()
        ..respond = (r) => r.url.query.contains('exam_date')
            ? []
            : [
                if (hasPast) {'id': 'old'},
              ];
      await _pump(tester, s);

      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      expect(find.text('exam date screen'), findsOneWidget);
    });
  }

  testWidgets('one event: subject, type, date and countdown', (tester) async {
    await _pump(tester, FakeServer()..examRows = [_exam('2026-03-20')]);
    expect(find.text('Upcoming events'), findsOneWidget);
    expect(find.text('DSA'), findsOneWidget);
    expect(find.text('Midsem · Fri, 20 Mar'), findsOneWidget);
    expect(find.text('in 10 days'), findsOneWidget);
    expect(find.text('View all'), findsNothing);
  });

  testWidgets('today, tomorrow and 3 days are accented, 4 is not', (
    tester,
  ) async {
    await _pump(
      tester,
      FakeServer()
        ..examRows = [
          _exam('2026-03-10', subject: 'A'),
          _exam('2026-03-11', subject: 'B'),
          _exam('2026-03-13', subject: 'C'),
          _exam('2026-03-14', subject: 'D'),
        ],
    );
    Color? color(String label) =>
        tester.widget<Text>(find.text(label)).style?.color;
    expect(color('Today'), AppTheme.accent);
    expect(color('Tomorrow'), AppTheme.accent);
    expect(color('in 3 days'), AppTheme.accent);

    await tester.tap(find.text('View all'));
    await tester.pumpAndSettle();
    expect(color('in 4 days'), isNot(AppTheme.accent));
  });

  testWidgets('three fit without View all; more shows the nearest three', (
    tester,
  ) async {
    final rows = [
      for (final (i, name) in ['A', 'B', 'C', 'D'].indexed)
        _exam('2026-03-2$i', subject: name),
    ];
    final s = FakeServer()..examRows = rows.sublist(0, 3);
    await _pump(tester, s);
    expect(find.text('C'), findsOneWidget);
    expect(find.text('View all'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await _pump(tester, s..examRows = rows);
    expect(find.text('D'), findsNothing);
    expect(
      tester.getTopLeft(find.text('A')).dy,
      lessThan(tester.getTopLeft(find.text('C')).dy),
    );

    await tester.tap(find.text('View all'));
    await tester.pumpAndSettle();
    expect(find.text('D'), findsOneWidget);
  });

  testWidgets('plus opens the exam date screen', (tester) async {
    await _pump(tester, FakeServer()..examRows = [_exam('2026-03-20')]);
    await tester.tap(find.byTooltip('Add exam date'));
    await tester.pumpAndSettle();
    expect(find.text('exam date screen'), findsOneWidget);
  });

  testWidgets('loading does not look like no dates', (tester) async {
    final gate = Completer<void>();
    await _pump(tester, FakeServer()..gate = gate.future, settle: false);
    await tester.pump();
    expect(find.byType(AppLoader), findsOneWidget);
    expect(find.text('Set exam dates'), findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('error shows a message, and retry recovers', (tester) async {
    final s = FakeServer()..failing = true;
    await _pump(tester, s);
    await _waitOutRetries(tester);
    expect(
      find.text('Could not load your exams and deadlines.'),
      findsOneWidget,
    );
    expect(find.text('Set exam dates'), findsNothing);

    s
      ..failing = false
      ..examRows = [_exam('2026-03-20')];
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('in 10 days'), findsOneWidget);
  });

  testWidgets('long subject names fit at 360 px', (tester) async {
    final long = 'Advanced Topics in Distributed Systems ' * 4;
    await _pump(
      tester,
      FakeServer()..examRows = [_exam('2026-03-20', subject: long)],
    );
    expect(tester.takeException(), isNull);
    expect(find.text('in 10 days'), findsOneWidget);
    expect(tester.getRect(find.text('in 10 days')).right, lessThan(360));
  });

  testWidgets('tapping a row edits that subject and refreshes', (tester) async {
    final s = FakeServer()..examRows = [_exam('2026-03-20')];
    await _pump(tester, s);
    await tester.tap(find.text('DSA'));
    await tester.pumpAndSettle();
    expect(find.text('DSA exam dates'), findsOneWidget);

    // The sheet reads this subject's rows from the same fake table.
    s.examRows = [_exam('2026-03-12')];
    await tester.tap(find.byTooltip('Clear Midsem'));
    await tester.pumpAndSettle();

    expect(_reads(s), 2);
    expect(find.text('in 2 days'), findsOneWidget);
  });

  testWidgets('an exam stays all day and goes at midnight', (tester) async {
    var now = DateTime(2026, 3, 10, 23, 59);
    final s = FakeServer();
    s.respond = (r) => !r.url.query.contains('exam_date')
        ? [
            {'id': 'old'},
          ]
        : r.url.queryParameters['exam_date'] == 'gte.2026-03-10'
        ? [_exam('2026-03-10')]
        : [];
    await _pump(tester, s, clock: () => now);
    expect(find.text('Today'), findsOneWidget);

    now = DateTime(2026, 3, 11, 0, 0, 5);
    await tester.pump(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(find.text('Today'), findsNothing);
    expect(find.text('Add your next exam date'), findsOneWidget);
  });

  testWidgets('resume refetches only if the date changed', (tester) async {
    var now = _today;
    final s = FakeServer()..examRows = [_exam('2026-03-20')];
    await _pump(tester, s, clock: () => now);

    Future<void> resume() async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
    }

    await resume();
    expect(_reads(s), 1);
    now = DateTime(2026, 3, 12, 8);
    await resume();
    expect(_reads(s), 2);
    expect(find.text('in 8 days'), findsOneWidget);
  });
}
