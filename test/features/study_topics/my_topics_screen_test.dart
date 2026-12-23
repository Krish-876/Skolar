import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/study_topics/domain/entities/study_topic.dart';
import 'package:Skolar/features/study_topics/presentation/pages/my_topics_page.dart';
import 'package:Skolar/features/study_topics/presentation/providers/study_topics_provider.dart';
import 'package:Skolar/features/subjects/domain/entities/subject_entity.dart';

import 'topics_fakes.dart';

const _subject = SubjectEntity(
  userSubjectId: 'us-1',
  subjectId: 'sub-1',
  name: 'Theory of Computation',
);

final _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

/// Opens the screen from a subject card's "My topics" line.
Future<void> _open(
  WidgetTester tester,
  FakeServer s, {
  SubjectEntity subject = _subject,
  double textScale = 1,
  Size size = const Size(360, 640),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => Scaffold(body: MyTopicsLine(subject: subject)),
      ),
      GoRoute(
        path: AppRoutes.myTopics,
        builder: (_, state) =>
            MyTopicsPage(subject: state.extra! as SubjectEntity),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        studyTopicsDataSourceProvider.overrideWithValue(topicsDataSource(s)),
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
  await tester.tap(find.text('My topics'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _menu(WidgetTester tester, String topic, String item) async {
  await _tap(tester, find.byTooltip('More for $topic'));
  await tester.tap(find.text(item).last);
  await tester.pumpAndSettle();
}

/// Opens quick add, picks [exam], types [text] and previews it.
Future<void> _preview(
  WidgetTester tester,
  String text, {
  String exam = 'Midsem',
  bool open = true,
}) async {
  if (open) await _tap(tester, find.text('Add topics'));
  await _tap(tester, find.widgetWithText(ChoiceChip, exam));
  await tester.enterText(find.byType(TextField), text);
  await tester.pump();
  await _tap(tester, find.text('Preview'));
}

List<Map<String, dynamic>> _posted(FakeServer s, String table) => [
  for (final r in s.requests)
    if (r.method == 'POST' && r.url.path.endsWith('/$table'))
      for (final row in [jsonDecode(r.body)].expand((b) => b is List ? b : [b]))
        Map<String, dynamic>.from(row),
];

Finder _statusItem(String label) =>
    find.widgetWithText(CheckedPopupMenuItem<TopicStatus>, label);

double _top(WidgetTester tester, Finder f) => tester.getTopLeft(f).dy;

void main() {
  testWidgets('groups topics by exam in order, with time and status', (
    tester,
  ) async {
    final s = FakeServer();
    TopicsTable(s, [
      topicRow('c', 'Turing machines', exam: 'compre'),
      topicRow('n', 'Revision', minutes: 30),
      topicRow('a', 'DFA', minutes: 90, exam: 'quiz1', status: 'done'),
      topicRow('b', 'NFA', exam: 'quiz1', order: 1, status: 'in_progress'),
      topicRow('m', 'CFG', minutes: 120, exam: 'midsem'),
    ]);
    // Tall enough that the whole list is built.
    await _open(tester, s, size: const Size(360, 1400));

    expect(find.text('Theory of Computation'), findsOneWidget);
    final headers = [
      for (final label in ['Quiz 1', 'Midsem', 'Compre', 'No exam'])
        find.textContaining(RegExp('^$label  ·')),
    ];
    for (final h in headers) {
      expect(h, findsOneWidget);
    }
    final tops = [for (final h in headers) _top(tester, h)];
    expect(tops, [...tops]..sort());
    expect(find.textContaining('2 topics · 2h 30m'), findsOneWidget);

    expect(
      _top(tester, find.text('DFA')),
      lessThan(_top(tester, find.text('NFA'))),
    );
    expect(find.text('1h 30m'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
    expect(find.text('In progress'), findsOneWidget);
    expect(find.text('To do'), findsNWidgets(3));
    expect(find.text('30m'), findsOneWidget);
  });

  testWidgets('a failed load says so and retries, never an empty list', (
    tester,
  ) async {
    final s = FakeServer()..offline = true;
    TopicsTable(s, [topicRow('a', 'DFA')]);
    await _open(tester, s);
    // The client retries a dropped connection a few times, with waits in
    // between, before it gives up. Let those waits pass.
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();

    expect(find.text('Could not load your topics'), findsOneWidget);
    expect(find.textContaining('Check your connection'), findsOneWidget);
    expect(find.textContaining('No topics yet'), findsNothing);
    expect(find.text('Add topics'), findsNothing);

    s.offline = false;
    await _tap(tester, find.text('Retry'));
    expect(find.text('DFA'), findsOneWidget);
    expect(find.text('Add topics'), findsOneWidget);
  });

  testWidgets('a server error on load is not an empty list either', (
    tester,
  ) async {
    final s = FakeServer()..failing = true;
    await _open(tester, s);
    expect(find.text('Could not load your topics'), findsOneWidget);
    expect(find.textContaining('No topics yet'), findsNothing);
  });

  testWidgets('no topics yet says so', (tester) async {
    final s = FakeServer();
    TopicsTable(s, []);
    await _open(tester, s);
    expect(find.textContaining('No topics yet'), findsOneWidget);
  });

  testWidgets('quick add previews, then saves every topic in one request', (
    tester,
  ) async {
    final s = FakeServer();
    final table = TopicsTable(s, [topicRow('old', 'Old', exam: 'midsem')]);
    await _open(tester, s);

    await _tap(tester, find.text('Add topics'));
    expect(find.text('Choose the exam these topics are for.'), findsOneWidget);
    await _preview(
      tester,
      'DFA 60\n\nNFA 1h 30m\nRegular expressions',
      open: false,
    );
    expect(find.text('3 topics · 3h 30m for Midsem'), findsOneWidget);
    expect(find.text('Regular expressions'), findsOneWidget);
    expect(find.text('1h 30m'), findsOneWidget);
    expect(s.requests.where((r) => r.method == 'POST'), isEmpty);

    await _tap(tester, find.text('Save 3 topics'));
    final rows = _posted(s, 'study_topics');
    expect(s.requests.where((r) => r.method == 'POST'), hasLength(1));
    expect(
      [for (final r in rows) (r['name'], r['est_minutes'], r['sort_order'])],
      [('DFA', 60, 1), ('NFA', 90, 2), ('Regular expressions', 60, 3)],
    );
    for (final row in rows) {
      expect(row['id'], matches(_uuid));
      expect(row, containsPair('scope', 'student'));
      expect(row, containsPair('user_id', 'user-1'));
      expect(row, containsPair('subject_id', 'sub-1'));
      expect(row, containsPair('exam_type', 'midsem'));
    }
    expect({for (final r in rows) r['id']}, hasLength(3));

    expect(find.text('Added 3 topics'), findsOneWidget);
    expect(find.text('NFA'), findsOneWidget);
    expect(find.textContaining('4 topics · 4h 30m'), findsOneWidget);
    expect(table.active, hasLength(4));
  });

  testWidgets('the preview marks topics that get the default time', (
    tester,
  ) async {
    final s = FakeServer();
    TopicsTable(s, []);
    await _open(tester, s);
    await _preview(tester, 'Chapter 3\nDFA 60\nDFA 5\nUnit 12 45m');

    expect(
      find.text('2 lines have no time and get the default 1h.'),
      findsOneWidget,
    );
    expect(find.text('Chapter 3'), findsOneWidget);
    expect(find.text('DFA 5'), findsOneWidget);
    expect(find.text('1h · default'), findsNWidgets(2));
    expect(find.text('1h'), findsOneWidget); // DFA 60
    expect(find.text('45m'), findsOneWidget);
    expect(find.text('4 topics · 3h 45m for Midsem'), findsOneWidget);

    await _tap(tester, find.text('Save 4 topics'));
    expect(
      [
        for (final r in _posted(s, 'study_topics'))
          (r['name'], r['est_minutes']),
      ],
      [('Chapter 3', 60), ('DFA', 60), ('DFA 5', 60), ('Unit 12', 45)],
    );
  });

  testWidgets(
    'a failed save keeps what was typed; the retry adds no duplicates',
    (tester) async {
      final s = FakeServer();
      final table = TopicsTable(s, []);
      await _open(tester, s);
      await _preview(tester, 'DFA 60\nNFA 1h 30m', exam: 'Quiz 1');

      s.offline = true;
      await _tap(tester, find.text('Save 2 topics'));
      expect(find.textContaining('Check your connection'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);

      // Going back to the text finds it as typed.
      await _tap(tester, find.text('Edit'));
      expect(find.text('DFA 60\nNFA 1h 30m'), findsOneWidget);
      // Closing the sheet keeps it too.
      await tester.tapAt(const Offset(180, 20));
      await tester.pumpAndSettle();
      await _tap(tester, find.text('Add topics'));
      expect(find.text('DFA 60\nNFA 1h 30m'), findsOneWidget);
      await _tap(tester, find.text('Preview'));

      s.offline = false;
      await _tap(tester, find.text('Save 2 topics'));
      final posts = s.requests.where((r) => r.method == 'POST').toList();
      expect(posts, hasLength(2));
      expect(posts.last.body, posts.first.body);
      expect(table.active, hasLength(2));
      expect(find.text('DFA'), findsOneWidget);
      expect(find.text('NFA'), findsOneWidget);
    },
  );

  testWidgets('the retry is safe even if the first save did arrive', (
    tester,
  ) async {
    final s = FakeServer();
    final table = TopicsTable(s, []);
    await _open(tester, s);
    await _preview(tester, 'DFA 60\nNFA');

    // The server stores the rows but the answer is lost.
    s.onWrite = (r) {
      table.apply(r);
      throw http.ClientException('connection reset');
    };
    await _tap(tester, find.text('Save 2 topics'));
    expect(find.text('Try again'), findsOneWidget);
    expect(table.rows, hasLength(2));

    s.onWrite = table.apply;
    await _tap(tester, find.text('Try again'));
    expect(table.rows, hasLength(2));
    expect(find.text('DFA'), findsOneWidget);
    expect(find.text('NFA'), findsOneWidget);
  });

  testWidgets('lines with errors block saving and say which line', (
    tester,
  ) async {
    final s = FakeServer();
    TopicsTable(s, []);
    await _open(tester, s);
    await _preview(tester, 'DFA 60\n90\n${'x' * 121} 30\nNFA 6001');

    expect(
      find.text('3 lines need fixing before you can save.'),
      findsOneWidget,
    );
    expect(find.text('Line 2: Add a name before the time.'), findsOneWidget);
    expect(
      find.textContaining('Line 3: Names can be at most 120 characters'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Line 4: Time can be at most 6000 minutes'),
      findsOneWidget,
    );
    await _tap(tester, find.text('Save 1 topic'));
    expect(s.requests.where((r) => r.method == 'POST'), isEmpty);
  });

  testWidgets('the 500 topic limit is explained before saving', (tester) async {
    final s = FakeServer();
    TopicsTable(s, [], otherOwnTopics: 499);
    await _open(tester, s);
    expect(find.textContaining('You can add 1 more topic'), findsOneWidget);

    await _preview(tester, 'DFA\nNFA');
    expect(find.textContaining('removed topics included'), findsWidgets);
    await _tap(tester, find.text('Save 2 topics'));
    expect(s.requests.where((r) => r.method == 'POST'), isEmpty);
  });

  testWidgets('the server refusing at the limit is explained too', (
    tester,
  ) async {
    final s = FakeServer();
    TopicsTable(s, []);
    await _open(tester, s);
    await _preview(tester, 'DFA');
    s
      ..failing = true
      ..failCode = '54000';
    await _tap(tester, find.text('Save 1 topic'));
    expect(find.textContaining('limit of 500 topics'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets('at the limit Add topics is off', (tester) async {
    final s = FakeServer();
    TopicsTable(s, [topicRow('a', 'DFA')], otherOwnTopics: 499);
    await _open(tester, s);
    expect(find.textContaining('limit of 500 topics'), findsOneWidget);
    await _tap(tester, find.text('Add topics'));
    expect(find.text('Preview'), findsNothing);
  });

  testWidgets('every status can be chosen and is saved', (tester) async {
    final s = FakeServer();
    final table = TopicsTable(s, [topicRow('a', 'DFA')]);
    await _open(tester, s);

    var current = 'To do';
    for (final next in ['In progress', 'Done', 'Skipped', 'To do']) {
      await _tap(tester, find.byTooltip('Status: $current. Change status'));
      await tester.tap(_statusItem(next));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Status: $next. Change status'), findsOneWidget);
      current = next;
    }
    expect(
      [for (final row in _posted(s, 'study_progress')) row['status']],
      ['in_progress', 'done', 'skipped', 'todo'],
    );
    expect(table.status['a'], 'todo');
  });

  testWidgets('a status that fails to save goes back and says why', (
    tester,
  ) async {
    final s = FakeServer();
    TopicsTable(s, [topicRow('a', 'DFA')]);
    await _open(tester, s);
    s.offline = true;
    await _tap(tester, find.byTooltip('Status: To do. Change status'));
    await tester.tap(_statusItem('Done'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Status: To do. Change status'), findsOneWidget);
    expect(find.textContaining('Check your connection'), findsOneWidget);
  });

  testWidgets('remove hides the topic and Undo brings it back', (tester) async {
    final s = FakeServer();
    final table = TopicsTable(s, [
      topicRow('a', 'DFA'),
      topicRow('b', 'NFA', order: 1),
    ]);
    await _open(tester, s);

    await _menu(tester, 'DFA', 'Remove');
    expect(find.text('DFA'), findsNothing);
    expect(find.text('Removed "DFA"'), findsOneWidget);
    expect(table.rows.first['is_active'], isFalse);
    expect(table.rows, hasLength(2), reason: 'the row and its history stay');

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('DFA'), findsOneWidget);
    expect(
      _top(tester, find.text('DFA')),
      lessThan(_top(tester, find.text('NFA'))),
    );
    expect(table.rows.first['is_active'], isTrue);
    expect(s.requests.where((r) => r.method == 'DELETE'), isEmpty);
  });

  testWidgets('a remove that fails puts the topic back', (tester) async {
    final s = FakeServer();
    TopicsTable(s, [topicRow('a', 'DFA')]);
    await _open(tester, s);
    s.offline = true;
    await _menu(tester, 'DFA', 'Remove');
    expect(find.text('DFA'), findsOneWidget);
    expect(find.textContaining('Check your connection'), findsOneWidget);
    expect(find.text('Undo'), findsNothing);
  });

  testWidgets('move up and down within an exam', (tester) async {
    final s = FakeServer();
    final table = TopicsTable(s, [
      topicRow('a', 'DFA', exam: 'quiz1'),
      topicRow('b', 'NFA', exam: 'quiz1', order: 1),
    ]);
    await _open(tester, s);
    await _menu(tester, 'NFA', 'Move up');
    expect(
      _top(tester, find.text('NFA')),
      lessThan(_top(tester, find.text('DFA'))),
    );
    expect(
      {for (final r in table.rows) r['id']: r['sort_order']},
      {'a': 1, 'b': 0},
    );
  });

  testWidgets('edit name, time and exam; a failed save keeps the typing', (
    tester,
  ) async {
    final s = FakeServer();
    final table = TopicsTable(s, [topicRow('a', 'DFA', exam: 'quiz1')]);
    await _open(tester, s);
    await _menu(tester, 'DFA', 'Edit');

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(1), 'soon');
    await _tap(tester, find.text('Save'));
    expect(find.textContaining('Enter a time such as'), findsOneWidget);
    expect(s.requests.where((r) => r.method == 'PATCH'), isEmpty);

    await tester.enterText(fields.at(0), 'Pumping lemma');
    await tester.enterText(fields.at(1), '1h 15m');
    await _tap(tester, find.widgetWithText(ChoiceChip, 'Compre'));
    s.offline = true;
    await _tap(tester, find.text('Save'));
    expect(find.textContaining('Check your connection'), findsOneWidget);
    expect(find.text('Pumping lemma'), findsOneWidget);
    expect(find.text('1h 15m'), findsOneWidget);

    s.offline = false;
    await _tap(tester, find.text('Save'));
    expect(find.text('Edit topic'), findsNothing);
    expect(find.text('Pumping lemma'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^Compre  ·')), findsOneWidget);
    expect(table.rows.single, containsPair('est_minutes', 75));
    expect(table.rows.single, containsPair('exam_type', 'compre'));
  });

  testWidgets('a name over 120 characters is refused with a reason', (
    tester,
  ) async {
    final s = FakeServer();
    TopicsTable(s, [topicRow('a', 'DFA')]);
    await _open(tester, s);
    await _menu(tester, 'DFA', 'Edit');
    await tester.enterText(find.byType(TextField).at(0), 'x' * 121);
    await _tap(tester, find.text('Save'));
    expect(
      find.textContaining('at most 120 characters (this one has 121)'),
      findsOneWidget,
    );
    expect(s.requests.where((r) => r.method == 'PATCH'), isEmpty);
  });

  testWidgets('a custom subject writes custom_subject_id', (tester) async {
    final s = FakeServer();
    TopicsTable(s, []);
    await _open(
      tester,
      s,
      subject: const SubjectEntity(
        userSubjectId: 'us-2',
        customSubjectId: 'custom-1',
        name: 'Elective',
        isCustom: true,
      ),
    );
    await _preview(tester, 'DFA', exam: 'No exam');
    await _tap(tester, find.text('Save 1 topic'));
    final row = _posted(s, 'study_topics').single;
    expect(row['custom_subject_id'], 'custom-1');
    expect(row.containsKey('subject_id'), isFalse);
    expect(row['exam_type'], isNull);
  });

  testWidgets('a subject without ids shows no My topics line', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: MyTopicsLine(
            subject: SubjectEntity(userSubjectId: 'us-3', name: 'Broken'),
          ),
        ),
      ),
    );
    expect(find.text('My topics'), findsNothing);
  });

  testWidgets('fits 360 px with large text', (tester) async {
    final s = FakeServer();
    TopicsTable(s, [
      topicRow(
        'a',
        'Equivalence of deterministic and non-deterministic finite automata',
        minutes: 95,
        exam: 'quiz1',
        status: 'in_progress',
      ),
      topicRow('b', 'NFA', exam: 'quiz1', order: 1, status: 'skipped'),
      topicRow('c', 'Revision', minutes: 6000),
    ], otherOwnTopics: 480);
    await _open(tester, s, textScale: 2);
    expect(tester.takeException(), isNull);

    await _tap(tester, find.byTooltip('Status: In progress. Change status'));
    expect(tester.takeException(), isNull);
    await tester.tap(_statusItem('Done'));
    await tester.pumpAndSettle();

    await _menu(tester, 'NFA', 'Edit');
    expect(tester.takeException(), isNull);
    // The sheet fills the screen at this size, so close it with Back.
    Navigator.of(tester.element(find.text('Edit topic'))).pop();
    await tester.pumpAndSettle();

    await _preview(
      tester,
      'Pumping lemma for regular languages 1h 30m\n60\nNFA',
      exam: 'Quiz 2',
    );
    expect(
      find.text('1 line needs fixing before you can save.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
