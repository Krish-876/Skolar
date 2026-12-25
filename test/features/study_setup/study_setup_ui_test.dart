import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';
import 'package:Skolar/features/study_setup/domain/entities/study_setup.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';
import 'package:Skolar/features/study_setup/presentation/widgets/exam_dates.dart';
import 'package:Skolar/features/study_setup/presentation/widgets/setup_prompt_card.dart';
import 'package:Skolar/features/study_setup/presentation/widgets/week_minutes_editor.dart';

import '../semesters/fake_semester_repository.dart';
import 'fake_server.dart';

const _hoursRow = {
  'value': {
    'hours': null,
    'minutes_by_weekday': {'1': 60},
  },
};

Widget _app(
  FakeServer s,
  Widget child, {
  DateTime Function()? clock,
  FakeSemesterRepository? semesters,
}) {
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => Scaffold(body: child),
      ),
      for (final path in [AppRoutes.studyHours, AppRoutes.subjects])
        GoRoute(path: path, builder: (_, _) => Text('screen $path')),
    ],
  );
  return ProviderScope(
    overrides: [
      studySetupDataSourceProvider.overrideWithValue(s.dataSource),
      if (clock != null) setupClockProvider.overrideWithValue(clock),
      semesterRepositoryProvider.overrideWithValue(
        semesters ?? FakeSemesterRepository(),
      ),
    ],
    child: MaterialApp.router(routerConfig: router),
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('study hours prompt', () {
    testWidgets('nothing saved: shows and links', (tester) async {
      await tester.pumpWidget(_app(FakeServer(), const SetupPromptCard()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Set your study hours'));
      await tester.pumpAndSettle();
      expect(find.text('screen /study-hours'), findsOneWidget);
    });

    for (final (name, server) in [
      ('hours saved', () => FakeServer()..configRows = [_hoursRow]),
      ('offline', () => FakeServer()..offline = true),
      ('server error', () => FakeServer()..failing = true),
    ]) {
      testWidgets('$name: hidden', (tester) async {
        await tester.pumpWidget(_app(server(), const SetupPromptCard()));
        await tester.pumpAndSettle();
        // postgrest retries failed reads with backoff; let that finish.
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(seconds: 10));
        }
        expect(find.byType(ListTile), findsNothing);
      });
    }

    testWidgets('dismissal lasts for the open semester, not a date', (
      tester,
    ) async {
      final s = FakeServer();
      final semesters = FakeSemesterRepository();
      var now = DateTime(2026, 9, 1);
      Future<void> restart() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          _app(
            s,
            const SetupPromptCard(),
            clock: () => now,
            semesters: semesters,
          ),
        );
        await tester.pumpAndSettle();
      }

      await restart();
      await tester.tap(find.byTooltip('Dismiss'));
      await tester.pumpAndSettle();
      expect(find.byType(ListTile), findsNothing);

      // 1 January alone changes nothing: 3-1 is still open.
      now = DateTime(2027, 1, 1);
      await restart();
      expect(find.byType(ListTile), findsNothing);

      // Closing 3-1 opens 3-2: ask again.
      semesters.semesters = [
        semester(
          id: 'sem-next',
          label: '2027-S2',
          semester: 2,
          startsOn: DateTime(2027, 1, 6),
          endsOn: DateTime(2027, 5, 15),
        ),
      ];
      await restart();
      expect(find.text('Set your study hours'), findsOneWidget);
    });
  });

  group('exam dates sheet', () {
    const sheet = ExamDatesSheet(userSubjectId: 'us-1', subjectName: 'DSA');
    final rows = [
      {
        'user_subject_id': 'us-1',
        'exam_type': 'midsem',
        'exam_date': '2026-03-05',
      },
    ];

    testWidgets('clear button deletes the row', (tester) async {
      final s = FakeServer()..examRows = rows;
      await tester.pumpWidget(_app(s, sheet));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Clear Midsem'));
      await tester.pumpAndSettle();
      expect(s.requests.where((r) => r.method == 'DELETE'), hasLength(1));
    });

    testWidgets('a failed clear says so and keeps the date', (tester) async {
      final s = FakeServer()..examRows = rows;
      await tester.pumpWidget(_app(s, sheet));
      await tester.pumpAndSettle();
      s.offline = true;
      await tester.tap(find.byTooltip('Clear Midsem'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Check your connection'), findsOneWidget);
      expect(find.byTooltip('Clear Midsem'), findsOneWidget);
    });
  });

  testWidgets('copy buttons copy the selected day', (tester) async {
    WeekMinutes minutes = {for (var d = 1; d <= 7; d++) d: d * 15};
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (_, setState) => SingleChildScrollView(
              child: WeekMinutesEditor(
                minutes: minutes,
                onChanged: (v) => setState(() => minutes = v),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Tue'));
    await tester.pump();
    await tester.tap(find.text('Copy Tue to weekdays'));
    await tester.pump();
    expect(minutes, {1: 30, 2: 30, 3: 30, 4: 30, 5: 30, 6: 90, 7: 105});

    await tester.tap(find.text('Copy Tue to all'));
    await tester.pump();
    expect(minutes.values.toSet(), {30});
  });
}
