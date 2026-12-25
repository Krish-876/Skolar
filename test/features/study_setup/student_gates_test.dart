import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/core/errors/failures.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/domain/entities/student_goal.dart';
import 'package:Skolar/features/dashboard/presentation/providers/student_goals_provider.dart';
import 'package:Skolar/features/study_setup/data/datasources/upcoming_events_cache.dart';
import 'package:Skolar/features/study_setup/data/repository_impl/study_setup_repository_impl.dart';
import 'package:Skolar/features/study_setup/domain/entities/upcoming_event.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';
import 'package:Skolar/features/study_setup/presentation/widgets/upcoming_events_card.dart';

import 'fake_server.dart';

final _today = DateTime(2026, 3, 10, 14);

Map<String, dynamic> _exam(String date, {String subject = 'DSA'}) => {
  'user_subject_id': 'us-$subject',
  'exam_type': 'midsem',
  'exam_date': date,
  'user_subjects': {
    'subjects': {'name': '$subject full name', 'short_name': subject},
    'custom_subjects': null,
  },
};

Map<String, dynamic> _gate(
  String date, {
  String title = 'Course registration',
  String kind = 'registration',
  int leadDays = 7,
  String id = 'g-1',
  String? careerUnitId,
}) => {
  'id': id,
  'title': title,
  'kind': kind,
  'due_date': date,
  'lead_days': leadDays,
  'source_url': null,
  'checked_on': null,
  'career_unit_id': careerUnitId,
};

UpcomingEvent _gateEvent(String date, int leadDays) => UpcomingEvent.fromGate(
  StudentGate.fromRow(_gate(date, leadDays: leadDays)),
);

UpcomingEvent _examEvent(String date, [String title = 'DSA']) => UpcomingEvent(
  title: title,
  subtitle: 'Midsem',
  date: DateTime.parse(date),
  type: UpcomingEventType.exam,
  sourceId: 'us-$title',
);

Future<void> _pump(
  WidgetTester tester,
  FakeServer s, {
  DateTime Function()? clock,
  List<GoalOption> goals = const [],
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
        goalOptionsProvider.overrideWith((ref) async => goals),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _waitOutRetries(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(seconds: 10));
  }
  await tester.pumpAndSettle();
}

Iterable<http.Request> _gateWrites(FakeServer s) => s.requests.where(
  (r) => r.method != 'GET' && r.url.path.endsWith('/student_gates'),
);

Future<void> _tapVisible(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('urgency', () {
    test('a gate is urgent from exactly lead_days out', () {
      final today = DateTime(2026, 3, 10);
      expect(isUrgent(_gateEvent('2026-03-15', 5), today), isTrue);
      expect(isUrgent(_gateEvent('2026-03-16', 5), today), isFalse);
      expect(isUrgent(_gateEvent('2026-03-10', 0), today), isTrue);
      expect(isUrgent(_gateEvent('2026-03-11', 0), today), isFalse);
      expect(isUrgent(_gateEvent('2026-09-06', 180), today), isTrue);
    });

    test('exams keep the three-day rule', () {
      final today = DateTime(2026, 3, 10);
      expect(isUrgent(_examEvent('2026-03-13'), today), isTrue);
      expect(isUrgent(_examEvent('2026-03-14'), today), isFalse);
    });

    testWidgets('the card accents a gate at its boundary, not a day before', (
      tester,
    ) async {
      await _pump(
        tester,
        FakeServer()
          ..gateRows = [
            _gate('2026-03-15', title: 'On the line', leadDays: 5, id: 'a'),
            _gate('2026-03-16', title: 'One day out', leadDays: 5, id: 'b'),
          ],
      );
      Color? color(String label) =>
          tester.widget<Text>(find.text(label)).style?.color;
      expect(color('in 5 days'), AppTheme.accent);
      expect(color('in 6 days'), isNot(AppTheme.accent));
    });
  });

  group('order', () {
    test('urgent first, then by date, ties kept in order', () {
      final today = DateTime(2026, 3, 10);
      final order = cardOrder([
        _examEvent('2026-03-09', 'PAST'),
        _examEvent('2026-03-12', 'A'), // urgent exam
        _examEvent('2026-03-15', 'B'),
        _examEvent('2026-03-15', 'C'),
        _examEvent('2026-03-18', 'D'),
        _gateEvent('2026-03-30', 30), // urgent gate, latest date
      ], today);
      expect(order.map((e) => e.title), [
        'A',
        'Course registration',
        'B',
        'C',
        'D',
      ]);
    });

    testWidgets('an open window is shown ahead of nearer exams', (
      tester,
    ) async {
      final s = FakeServer()
        ..examRows = [
          _exam('2026-03-11', subject: 'A'),
          _exam('2026-03-15', subject: 'B'),
          _exam('2026-03-16', subject: 'C'),
          _exam('2026-03-17', subject: 'D'),
        ]
        ..gateRows = [
          _gate('2026-03-25', title: 'Thesis proposal', leadDays: 20),
        ];
      await _pump(tester, s);

      expect(find.text('A'), findsOneWidget);
      expect(find.text('Thesis proposal'), findsOneWidget);
      expect(find.text('B'), findsOneWidget);
      expect(find.text('C'), findsNothing);
      double y(String t) => tester.getTopLeft(find.text(t)).dy;
      expect(y('A'), lessThan(y('Thesis proposal')));
      expect(y('Thesis proposal'), lessThan(y('B')));
      expect(find.text('Registration · Wed, 25 Mar'), findsOneWidget);

      await tester.tap(find.text('View all'));
      await tester.pumpAndSettle();
      expect(find.text('C'), findsOneWidget);
      expect(find.text('D'), findsOneWidget);
      expect(y('C'), lessThan(y('D')));
    });

    testWidgets('a far-off gate does not jump ahead of nearer exams', (
      tester,
    ) async {
      await _pump(
        tester,
        FakeServer()
          ..examRows = [
            _exam('2026-03-15', subject: 'A'),
            _exam('2026-03-16', subject: 'B'),
            _exam('2026-03-17', subject: 'C'),
          ]
          ..gateRows = [_gate('2026-04-20', title: 'Later form')],
      );
      expect(find.text('Later form'), findsNothing);
      expect(find.text('View all'), findsOneWidget);
    });
  });

  group('done gates', () {
    testWidgets('are not asked for; past open ones still are', (tester) async {
      final s = FakeServer();
      await _pump(tester, s);
      final r = s.requests.singleWhere(
        (r) => r.url.path.endsWith('/student_gates'),
      );
      expect(r.url.queryParameters['done_at'], 'is.null');
      expect(r.url.queryParameters.containsKey('due_date'), isFalse);
      expect(r.url.queryParameters['user_id'], 'eq.user-1');
      expect(r.url.queryParameters['order'], startsWith('due_date.asc'));
    });

    testWidgets('marking one done hides it from the card', (tester) async {
      final s = FakeServer()..gateRows = [_gate('2026-03-20')];
      s.onWrite = (r) => s.gateRows = []; // the server now filters it out
      await _pump(tester, s);

      await tester.tap(find.text('Course registration'));
      await tester.pumpAndSettle();
      expect(find.text('Edit deadline'), findsOneWidget);
      await _tapVisible(tester, find.text('Mark done'));

      final write = _gateWrites(s).single;
      expect(write.method, 'PATCH');
      expect(write.url.queryParameters['id'], 'eq.g-1');
      expect(write.url.queryParameters['user_id'], 'eq.user-1');
      final body = jsonDecode(write.body) as Map<String, dynamic>;
      expect(body.keys, ['done_at']);
      expect(find.text('Edit deadline'), findsNothing);
      expect(find.text('Course registration'), findsNothing);
    });
  });

  group('add, edit, delete', () {
    testWidgets('adds a gate from the card', (tester) async {
      final s = FakeServer()..examRows = [_exam('2026-03-20')];
      s.onWrite = (_) =>
          s.gateRows = [_gate('2026-03-24', title: 'Hostel form')];
      await _pump(tester, s);

      await tester.tap(find.byTooltip('Add deadline'));
      await tester.pumpAndSettle();
      expect(find.text('Add a deadline'), findsOneWidget);
      expect(find.text('Mark done'), findsNothing);

      await tester.enterText(
        find.byKey(const Key('gate_title')),
        '  Hostel form ',
      );
      await tester.tap(find.text('Form'));
      await tester.tap(find.text('Closes on'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('24'));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('gate_lead_days')), '10');
      // No goals: the form, still open, has no goal picker.
      expect(find.text('Add a deadline'), findsOneWidget);
      expect(find.byKey(const Key('gate_goal')), findsNothing);
      await _tapVisible(tester, find.text('Save'));

      final write = _gateWrites(s).single;
      expect(write.method, 'POST');
      expect(jsonDecode(write.body), {
        'user_id': 'user-1',
        'title': 'Hostel form',
        'kind': 'form',
        'due_date': '2026-03-24',
        'lead_days': 10,
        'source_url': null,
        'checked_on': null,
        'career_unit_id': null, // a new deadline always sends its goal
      });
      expect(find.text('Add a deadline'), findsNothing);
      expect(find.text('Hostel form'), findsOneWidget);
    });

    testWidgets('the empty card also offers it', (tester) async {
      await _pump(tester, FakeServer());
      expect(find.text('Set exam dates'), findsOneWidget);
      await tester.tap(find.byTooltip('Add deadline'));
      await tester.pumpAndSettle();
      expect(find.text('Add a deadline'), findsOneWidget);
    });

    testWidgets('checks the form before sending anything', (tester) async {
      final s = FakeServer();
      await _pump(tester, s);
      await tester.tap(find.byTooltip('Add deadline'));
      await tester.pumpAndSettle();

      await _tapVisible(tester, find.text('Save'));
      expect(find.text('Give it a name.'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('gate_title')), 'Form');
      await _tapVisible(tester, find.text('Save'));
      expect(find.text('Pick the date it closes.'), findsOneWidget);

      await tester.tap(find.text('Closes on'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('gate_lead_days')), '181');
      await _tapVisible(tester, find.text('Save'));
      expect(find.text('Days of warning must be 0 to 180.'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('gate_lead_days')), '3');
      await tester.enterText(
        find.byKey(const Key('gate_source_url')),
        'javascript:alert(1)',
      );
      await _tapVisible(tester, find.text('Save'));
      expect(find.text('The link must start with https://'), findsOneWidget);
      expect(_gateWrites(s), isEmpty);
    });

    testWidgets('edits a gate by its id', (tester) async {
      final s = FakeServer()..gateRows = [_gate('2026-03-20', leadDays: 4)];
      await _pump(tester, s);
      await tester.tap(find.text('Course registration'));
      await tester.pumpAndSettle();

      expect(find.text('4'), findsOneWidget); // lead days filled in
      await tester.enterText(
        find.byKey(const Key('gate_title')),
        'Elective registration',
      );
      await _tapVisible(tester, find.text('Save'));

      final write = _gateWrites(s).single;
      expect(write.method, 'PATCH');
      expect(write.url.queryParameters['id'], 'eq.g-1');
      final body = jsonDecode(write.body) as Map<String, dynamic>;
      expect(body['title'], 'Elective registration');
      expect(body['lead_days'], 4);
      expect(body.containsKey('user_id'), isFalse);
      expect(body.containsKey('career_unit_id'), isFalse); // goal not changed
    });

    testWidgets('deletes only after confirming', (tester) async {
      final s = FakeServer()..gateRows = [_gate('2026-03-20')];
      await _pump(tester, s);
      await tester.tap(find.text('Course registration'));
      await tester.pumpAndSettle();

      await _tapVisible(tester, find.text('Delete'));
      expect(find.text('Delete this deadline?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(_gateWrites(s), isEmpty);

      await _tapVisible(tester, find.text('Delete'));
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      final write = _gateWrites(s).single;
      expect(write.method, 'DELETE');
      expect(write.url.queryParameters['id'], 'eq.g-1');
    });

    testWidgets('a failed save keeps the sheet open with the message', (
      tester,
    ) async {
      final s = FakeServer()..gateRows = [_gate('2026-03-20')];
      await _pump(tester, s);
      await tester.tap(find.text('Course registration'));
      await tester.pumpAndSettle();
      s.offline = true;
      await _tapVisible(tester, find.text('Save'));
      expect(find.text('Edit deadline'), findsOneWidget);
      expect(find.text(studySetupNetworkError), findsOneWidget);
    });
  });

  group('goal', () {
    const goals = [
      GoalOption(id: 'cu-1', name: 'Research'),
      GoalOption(id: 'cu-2', name: 'Reading', paused: true),
      GoalOption(id: 'cu-3', name: 'Draft', confirmed: false),
      GoalOption(id: 'cu-4', name: 'Backend roles'),
    ];

    Future<void> openPicker(WidgetTester tester) async {
      await _tapVisible(tester, find.byKey(const Key('gate_goal')));
    }

    testWidgets('offers confirmed, unpaused goals and saves the one picked', (
      tester,
    ) async {
      final s = FakeServer();
      await _pump(tester, s, goals: goals);
      await tester.tap(find.byTooltip('Add deadline'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('gate_title')), 'Paper');
      await tester.tap(find.text('Closes on'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('24'));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      expect(find.text('No goal'), findsOneWidget);
      await openPicker(tester);
      expect(find.text('Research'), findsWidgets);
      expect(find.text('Backend roles'), findsWidgets);
      expect(find.text('Reading'), findsNothing);
      expect(find.text('Reading (paused)'), findsNothing);
      expect(find.text('Draft'), findsNothing);
      await tester.tap(find.text('Research').last);
      await tester.pumpAndSettle();
      await _tapVisible(tester, find.text('Save'));

      final body = jsonDecode(_gateWrites(s).single.body) as Map;
      expect(body['career_unit_id'], 'cu-1');
    });

    testWidgets('editing shows its paused goal; the goal is sent only when '
        'changed', (tester) async {
      final s = FakeServer()
        ..gateRows = [_gate('2026-03-20', careerUnitId: 'cu-2')];
      await _pump(tester, s, goals: goals);
      await tester.tap(find.text('Course registration'));
      await tester.pumpAndSettle();
      expect(find.text('Reading (paused)'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('gate_title')), 'Renamed');
      await _tapVisible(tester, find.text('Save'));
      final untouched = jsonDecode(_gateWrites(s).last.body) as Map;
      expect(untouched['title'], 'Renamed');
      expect(untouched.containsKey('career_unit_id'), isFalse);

      // Picking the goal it already has is no change either.
      await tester.tap(find.text('Course registration'));
      await tester.pumpAndSettle();
      await openPicker(tester);
      await tester.tap(find.text('Reading (paused)').last);
      await tester.pumpAndSettle();
      await _tapVisible(tester, find.text('Save'));
      expect(
        (jsonDecode(_gateWrites(s).last.body) as Map).containsKey(
          'career_unit_id',
        ),
        isFalse,
      );

      // Another goal is sent.
      await tester.tap(find.text('Course registration'));
      await tester.pumpAndSettle();
      await openPicker(tester);
      await tester.tap(find.text('Research').last);
      await tester.pumpAndSettle();
      await _tapVisible(tester, find.text('Save'));
      expect(jsonDecode(_gateWrites(s).last.body)['career_unit_id'], 'cu-1');

      await tester.tap(find.text('Course registration'));
      await tester.pumpAndSettle();
      await openPicker(tester);
      await tester.tap(find.text('No goal').last);
      await tester.pumpAndSettle();
      await _tapVisible(tester, find.text('Save'));
      expect(jsonDecode(_gateWrites(s).last.body)['career_unit_id'], isNull);
    });

    testWidgets('a paused goal is not offered for another deadline', (
      tester,
    ) async {
      final s = FakeServer()
        ..gateRows = [_gate('2026-03-20', careerUnitId: 'cu-1')];
      await _pump(tester, s, goals: goals);
      await tester.tap(find.text('Course registration'));
      await tester.pumpAndSettle();
      expect(find.text('Research'), findsOneWidget);
      await openPicker(tester);
      expect(find.text('Reading (paused)'), findsNothing);
    });

    test('a gate row keeps its goal through fromRow and toRow', () {
      final gate = StudentGate.fromRow(
        _gate('2026-03-20', careerUnitId: 'cu-1'),
      );
      expect(gate.careerUnitId, 'cu-1');
      expect(gate.toRow()['career_unit_id'], 'cu-1');
      expect(StudentGate.fromRow(_gate('2026-03-20')).careerUnitId, isNull);
    });
  });

  group('missed gates', () {
    // _today is Tue 10 March 2026.
    final missedRows = [
      _gate('2026-03-01', title: 'Oldest missed', id: 'm1'),
      _gate('2026-03-08', title: 'Newest missed', id: 'm3'),
      _gate('2026-03-05', title: 'Middle missed', id: 'm2'),
    ];

    test('a past gate is missed, never urgent; a past exam is not shown', () {
      final today = DateTime(2026, 3, 10);
      final gate = _gateEvent('2026-03-09', 7);
      expect(isMissed(gate, today), isTrue);
      expect(isUrgent(gate, today), isFalse);
      expect(isShown(gate, today), isTrue);
      expect(isMissed(_gateEvent('2026-03-10', 0), today), isFalse);
      final exam = _examEvent('2026-03-09');
      expect(isMissed(exam, today), isFalse);
      expect(isUrgent(exam, today), isFalse);
      expect(isShown(exam, today), isFalse);
    });

    test('order: urgent open, then missed newest first, then the rest', () {
      final today = DateTime(2026, 3, 10);
      final order = cardOrder([
        _examEvent('2026-03-25', 'LATER EXAM'),
        _examEvent('2026-03-08', 'PAST EXAM'),
        for (final row in missedRows)
          UpcomingEvent.fromGate(StudentGate.fromRow(row)),
        _examEvent('2026-03-12', 'URGENT EXAM'),
        UpcomingEvent.fromGate(
          StudentGate.fromRow(
            _gate('2026-03-14', title: 'Open gate', leadDays: 7, id: 'o'),
          ),
        ),
      ], today);
      expect(order.map((e) => e.title), [
        'URGENT EXAM',
        'Open gate',
        'Newest missed',
        'Middle missed',
        'Oldest missed',
        'LATER EXAM',
      ]);
    });

    testWidgets('three missed and one urgent open: the open one shows first', (
      tester,
    ) async {
      final s = FakeServer()
        ..examRows = [_exam('2026-03-08', subject: 'PAST')]
        ..gateRows = [
          ...missedRows,
          _gate('2026-03-14', title: 'Open gate', leadDays: 7, id: 'o'),
        ];
      await _pump(tester, s);

      double y(String t) => tester.getTopLeft(find.text(t)).dy;
      expect(find.text('Open gate'), findsOneWidget);
      expect(find.text('in 4 days'), findsOneWidget);
      expect(find.text('Newest missed'), findsOneWidget);
      expect(find.text('Middle missed'), findsOneWidget);
      expect(find.text('Oldest missed'), findsNothing); // fourth: View all
      expect(y('Open gate'), lessThan(y('Newest missed')));
      expect(y('Newest missed'), lessThan(y('Middle missed')));
      expect(find.text('Missed'), findsNWidgets(2));
      expect(
        tester.widget<Text>(find.text('Missed').first).style?.color,
        AppTheme.wishlist,
      );
      expect(find.textContaining('in -'), findsNothing);
      expect(find.text('PAST'), findsNothing);

      await tester.tap(find.text('View all'));
      await tester.pumpAndSettle();
      final sheet = find.byType(BottomSheet);
      Finder inSheet(String t) =>
          find.descendant(of: sheet, matching: find.text(t));
      expect(inSheet('Missed'), findsNWidgets(3));
      expect(inSheet('Oldest missed'), findsOneWidget);
      expect(
        tester.getTopLeft(inSheet('Middle missed')).dy,
        lessThan(tester.getTopLeft(inSheet('Oldest missed')).dy),
      );
      expect(inSheet('PAST'), findsNothing);
      expect(find.textContaining('in -'), findsNothing);
    });

    testWidgets('the tile says Missed too', (tester) async {
      final s = FakeServer()..gateRows = [missedRows.first];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            studySetupDataSourceProvider.overrideWithValue(s.dataSource),
            setupClockProvider.overrideWithValue(() => _today),
          ],
          child: const MaterialApp(
            home: Scaffold(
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
      expect(find.text('Oldest missed'), findsOneWidget);
      expect(find.text('Missed'), findsOneWidget);
      expect(find.textContaining('in -'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a gate passing its date offline stays, as Missed', (
      tester,
    ) async {
      // Saved while still open, reopened offline the week after.
      final s = FakeServer()
        ..examRows = [_exam('2026-03-12', subject: 'EXAM')]
        ..gateRows = [_gate('2026-03-12', title: 'Proposal', leadDays: 5)];
      await _pump(tester, s);
      expect(find.text('Proposal'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());

      s.offline = true;
      await _pump(tester, s, clock: () => DateTime(2026, 3, 17, 9));
      await _waitOutRetries(tester);
      expect(find.textContaining("Couldn't refresh"), findsOneWidget);
      expect(find.text('Proposal'), findsOneWidget);
      expect(find.text('Missed'), findsOneWidget);
      expect(find.text('EXAM'), findsNothing); // the exam went with its date
    });

    testWidgets('marking a missed gate done removes it', (tester) async {
      final s = FakeServer()..gateRows = [missedRows.first];
      s.onWrite = (_) => s.gateRows = [];
      await _pump(tester, s);
      await tester.tap(find.text('Oldest missed'));
      await tester.pumpAndSettle();
      await _tapVisible(tester, find.text('Mark done'));
      expect(_gateWrites(s).single.method, 'PATCH');
      expect(find.text('Oldest missed'), findsNothing);
      expect(find.text('Missed'), findsNothing);
    });
  });

  group('saved copy', () {
    test('a save from before gates still loads', () async {
      SharedPreferences.setMockInitialValues({
        'upcoming_events_user-1': jsonEncode({
          'savedAt': '2026-03-09T10:00:00.000',
          'hasPast': false,
          'events': [
            {
              'title': 'DSA',
              'subtitle': 'Midsem',
              'date': '2026-03-20',
              'type': 'exam',
              'sourceId': 'us-DSA',
            },
          ],
        }),
      });
      final saved = await const UpcomingEventsCache().load('user-1');
      final e = saved!.data.events.single;
      expect(e.type, UpcomingEventType.exam);
      expect(e.gate, isNull);
      expect(e.date, DateTime(2026, 3, 20));
      expect(isUrgent(e, DateTime(2026, 3, 17)), isTrue);
    });

    test('a gate keeps its lead days through a save', () async {
      const cache = UpcomingEventsCache();
      await cache.save(
        'user-1',
        (
          events: [_examEvent('2026-03-20'), _gateEvent('2026-04-01', 30)],
          hasPast: false,
        ),
        _today,
        stillSignedIn: () => true,
      );
      final events = (await cache.load('user-1'))!.data.events;
      expect(events.map((e) => e.type), [
        UpcomingEventType.exam,
        UpcomingEventType.gate,
      ]);
      expect(events.last.gate!.leadDays, 30);
      expect(events.last.gate!.kind, GateKind.registration);
      expect(events.last.sourceId, 'g-1');
    });

    test('a gate keeps its goal through a save', () async {
      const cache = UpcomingEventsCache();
      final linked = UpcomingEvent.fromGate(
        StudentGate.fromRow(_gate('2026-04-01', careerUnitId: 'cu-1')),
      );
      final unlinked = UpcomingEvent.fromGate(
        StudentGate.fromRow(_gate('2026-04-02', id: 'g-2')),
      );
      await cache.save(
        'user-1',
        (events: [linked, unlinked], hasPast: false),
        _today,
        stillSignedIn: () => true,
      );
      final events = (await cache.load('user-1'))!.data.events;
      expect(events.map((e) => e.gate!.careerUnitId), ['cu-1', null]);
    });

    test('a gate saved without its details is dropped, not the rest', () async {
      SharedPreferences.setMockInitialValues({
        'upcoming_events_user-1': jsonEncode({
          'savedAt': '2026-03-09T10:00:00.000',
          'hasPast': false,
          'events': [
            {
              'title': 'DSA',
              'subtitle': 'Midsem',
              'date': '2026-03-20',
              'type': 'exam',
              'sourceId': 'us-DSA',
            },
            {
              'title': 'Form',
              'subtitle': 'Form',
              'date': '2026-03-21',
              'type': 'gate',
              'sourceId': 'g-9',
            },
          ],
        }),
      });
      final saved = await const UpcomingEventsCache().load('user-1');
      expect(saved!.data.events.map((e) => e.title), ['DSA']);
    });

    testWidgets('offline, saved gates still show and stay urgent', (
      tester,
    ) async {
      final s = FakeServer()
        ..gateRows = [_gate('2026-03-15', title: 'Proposal', leadDays: 5)];
      await _pump(tester, s);
      await tester.pumpWidget(const SizedBox());
      s.offline = true;
      await _pump(tester, s);
      await _waitOutRetries(tester);
      expect(find.text('Proposal'), findsOneWidget);
      expect(find.textContaining("Couldn't refresh"), findsOneWidget);
      expect(
        tester.widget<Text>(find.text('in 5 days')).style?.color,
        AppTheme.accent,
      );
    });
  });

  group('signed out', () {
    testWidgets('the card is an error, never an empty list', (tester) async {
      final s = FakeServer(userId: null)..gateRows = [_gate('2026-03-20')];
      await _pump(tester, s);
      await _waitOutRetries(tester);
      expect(
        find.text('Could not load your exams and deadlines.'),
        findsOneWidget,
      );
      expect(find.text('Set exam dates'), findsNothing);
      expect(find.text('Course registration'), findsNothing);
      expect(s.requests, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), isEmpty);
    });

    test('gate calls fail without a request', () async {
      final s = FakeServer(userId: null);
      final repo = StudySetupRepositoryImpl(s.dataSource);
      final gate = StudentGate.fromRow(_gate('2026-03-20'));
      for (final result in [
        await repo.getUpcomingEvents(_today),
        await repo.saveGate(gate),
        await repo.saveGate(
          StudentGate(title: 'New', kind: GateKind.form, dueDate: _today),
        ),
        await repo.markGateDone('g-1'),
        await repo.deleteGate('g-1'),
      ]) {
        expect(result.fold((f) => f, (_) => null), isA<ServerFailure>());
      }
      expect(s.requests, isEmpty);
    });
  });

  test('offline is a network failure for the combined load', () async {
    final s = FakeServer()..offline = true;
    final repo = StudySetupRepositoryImpl(s.dataSource);
    for (final result in [
      await repo.getUpcomingEvents(_today),
      await repo.saveGate(StudentGate.fromRow(_gate('2026-03-20'))),
      await repo.markGateDone('g-1'),
      await repo.deleteGate('g-1'),
    ]) {
      expect(result.fold((f) => f, (_) => null), isA<NetworkFailure>());
    }
  });
}
