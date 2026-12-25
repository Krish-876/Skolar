import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/semesters/data/semester_repository.dart';
import 'package:Skolar/features/semesters/domain/student_semester.dart';
import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';
import 'package:Skolar/features/semesters/presentation/widgets/close_semester_sheet.dart';
import 'package:Skolar/features/semesters/presentation/widgets/past_semesters_section.dart';
import 'package:Skolar/features/semesters/presentation/widgets/semester_profile_card.dart';
import 'package:Skolar/features/semesters/presentation/widgets/semester_status_card.dart';

import 'fake_semester_repository.dart';

Future<void> _pump(
  WidgetTester tester,
  FakeSemesterRepository repo,
  Widget child, {
  DateTime? today,
}) async {
  tester.view.physicalSize = const Size(900, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => Scaffold(body: SingleChildScrollView(child: child)),
      ),
      GoRoute(
        path: AppRoutes.studyHours,
        builder: (_, _) => const Text('study hours page'),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        semesterRepositoryProvider.overrideWithValue(repo),
        semesterClockProvider.overrideWithValue(
          () => today ?? DateTime(2026, 12, 25),
        ),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('SemesterStatusCard', () {
    testWidgets('in progress: nothing shown', (tester) async {
      await _pump(
        tester,
        FakeSemesterRepository(),
        const SemesterStatusCard(),
        today: DateTime(2026, 9, 1),
      );
      expect(find.textContaining('ended?'), findsNothing);
      expect(find.textContaining('On break'), findsNothing);
    });

    testWidgets(
      'after ends_on asks; an exam ahead is said first; Not yet hides it',
      (tester) async {
        final repo = FakeSemesterRepository(
          exams: [ExamAhead('OS', 'compre', DateTime(2027, 1, 3))],
        );
        await _pump(tester, repo, const SemesterStatusCard());
        expect(find.text('Has 3-1 ended?'), findsOneWidget);
        expect(find.text('You still have OS Compre on 3 Jan.'), findsOneWidget);
        final examY = tester
            .getTopLeft(find.byKey(const Key('semester-exam-ahead')))
            .dy;
        expect(
          examY < tester.getTopLeft(find.text('Has 3-1 ended?')).dy,
          isTrue,
        );

        await tester.tap(find.byKey(const Key('semester-not-yet')));
        await tester.pumpAndSettle();
        expect(find.text('Has 3-1 ended?'), findsNothing);
      },
    );

    testWidgets('Yes: confirm next semester, dates and ticked subjects', (
      tester,
    ) async {
      final repo = FakeSemesterRepository(
        catalog: const [
          CatalogSubject(id: 'a', name: 'Compiler Construction', credits: 4),
          CatalogSubject(id: 'b', name: 'Computer Networks', credits: 3),
        ],
      );
      await _pump(tester, repo, const SemesterStatusCard());
      await tester.tap(find.byKey(const Key('semester-yes')));
      await tester.pumpAndSettle();

      expect(find.text('End 3-1'), findsOneWidget);
      expect(
        find.text('These are the usual dates. Change them if yours differ.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('catalog-b'))); // untick
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('confirm-close-semester')),
      );
      await tester.tap(find.byKey(const Key('confirm-close-semester')));
      await tester.pumpAndSettle();

      final close = repo.lastClose!;
      expect((close.next.yearOfStudy, close.next.semester), (3, 2));
      expect(close.next.startsOn, DateTime(2027, 1, 6));
      expect(close.next.endsOn, DateTime(2027, 5, 15));
      expect(close.subjectIds, ['a']);
      // Now on break before 3-2.
      expect(find.text('On break before 3-2'), findsOneWidget);
    });

    testWidgets('on break: links to study hours', (tester) async {
      final repo = FakeSemesterRepository(
        semesters: [
          semester(
            label: '2027-S2',
            semester: 2,
            startsOn: DateTime(2027, 1, 6),
            endsOn: DateTime(2027, 5, 15),
          ),
        ],
      );
      await _pump(tester, repo, const SemesterStatusCard());
      expect(find.text('On break before 3-2'), findsOneWidget);
      await tester.tap(find.byKey(const Key('semester-break-hours')));
      await tester.pumpAndSettle();
      expect(find.text('study hours page'), findsOneWidget);
    });
  });

  test('exams ahead text', () {
    expect(
      examsAheadText([
        ExamAhead('OS', 'quiz1', DateTime(2027, 1, 3)),
        ExamAhead('CN', 'compre', DateTime(2027, 1, 5)),
      ]),
      'OS Quiz 1 on 3 Jan (+1 more)',
    );
  });

  group('Past semesters', () {
    final closed = semester(
      id: 'sem-old',
      credits: 20,
      closedAt: DateTime(2027, 1, 2),
      summary: SemesterSummary.fromJson({
        'subjects': [
          {
            'name': 'Operating Systems',
            'short_name': 'OS',
            'credits': 4,
            'focused_minutes': 120,
            'topics_done': 3,
            'exams': [
              {'type': 'quiz1', 'date': '2026-09-10'},
              {'type': 'compre', 'date': '2026-12-10'},
            ],
          },
        ],
        'total_focused_minutes': 120,
        'tasks_done': 7,
        'cgpa': {
          'current_cgpa': 8.0,
          'credits_completed': 60,
          'target_cgpa': 8.5,
        },
      }),
    );
    final open = semester(
      id: 'sem-next',
      label: '2027-S2',
      semester: 2,
      startsOn: DateTime(2027, 1, 6),
      endsOn: DateTime(2027, 5, 15),
    );

    testWidgets('card shows exam names, not raw types', (tester) async {
      await _pump(
        tester,
        FakeSemesterRepository(semesters: [open, closed]),
        const PastSemestersSection(),
      );
      expect(find.text('3-1'), findsOneWidget);
      expect(find.textContaining('Quiz 1 10 Sep'), findsOneWidget);
      expect(find.textContaining('Compre 10 Dec'), findsOneWidget);
      expect(find.textContaining('quiz1'), findsNothing);
      expect(find.textContaining('compre'), findsNothing);
      expect(find.text('2.0 h focused · 7 tasks done'), findsOneWidget);
    });

    testWidgets('Add result: CGPA and credits as entered, SGPA optional', (
      tester,
    ) async {
      final repo = FakeSemesterRepository(semesters: [open, closed]);
      await _pump(tester, repo, const PastSemestersSection());
      await tester.tap(find.byKey(const Key('add-result-2026-S1')));
      await tester.pumpAndSettle();

      // Credits prefilled with completed (60) + this semester's (20).
      expect(find.widgetWithText(TextField, '80'), findsOneWidget);
      expect(
        find.text('Your CGPA target uses this CGPA and these credits.'),
        findsOneWidget,
      );

      await tester.enterText(find.byKey(const Key('result-cgpa')), '10.5');
      await tester.tap(find.byKey(const Key('result-save')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('result-error')), findsOneWidget);
      expect(repo.lastResult, isNull);

      await tester.enterText(find.byKey(const Key('result-cgpa')), '8.42');
      await tester.enterText(find.byKey(const Key('result-credits')), '81');
      await tester.tap(find.byKey(const Key('result-save')));
      await tester.pumpAndSettle();
      expect(repo.lastResult, (
        id: 'sem-old',
        cgpa: 8.42,
        credits: 81,
        sgpa: null,
      ));
    });

    testWidgets('an older semester says it only stores its result', (
      tester,
    ) async {
      final older = semester(
        id: 'sem-older',
        label: '2026-S2',
        semester: 2,
        year: 2,
        startsOn: DateTime(2026, 1, 6),
        endsOn: DateTime(2026, 5, 15),
        closedAt: DateTime(2026, 6, 1),
        summary: const SemesterSummary(),
      );
      await _pump(
        tester,
        FakeSemesterRepository(semesters: [open, closed, older]),
        const PastSemestersSection(),
      );
      await tester.tap(find.byKey(const Key('add-result-2026-S2')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Only your latest semester'), findsOneWidget);
    });
  });

  group('Profile semester card', () {
    testWidgets('reopen refused because of subjects says to remove them first', (
      tester,
    ) async {
      final repo = FakeSemesterRepository(
        semesters: [
          semester(
            id: 'sem-next',
            label: '2027-S2',
            semester: 2,
            startsOn: DateTime(2027, 1, 6),
            endsOn: DateTime(2027, 5, 15),
          ),
          semester(
            id: 'sem-old',
            closedAt: DateTime(2027, 1, 2),
            summary: const SemesterSummary(),
          ),
        ],
        reopenError: const SemesterException('refused', code: 'SM003'),
      );
      await _pump(tester, repo, const SemesterProfileCard());
      expect(find.text('Semester 3-2'), findsOneWidget);
      expect(find.text('End 3-2'), findsOneWidget);
      await tester.tap(find.byKey(const Key('profile-reopen')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reopen'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'You have added subjects to 3-2. Remove them on the Subjects page first, '
          'then reopen 3-1.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('no semester yet: set one up', (tester) async {
      final repo = FakeSemesterRepository(semesters: []);
      await _pump(
        tester,
        repo,
        const SemesterProfileCard(),
        today: DateTime(2026, 9, 1),
      );
      expect(find.text('No current semester yet.'), findsOneWidget);
      await tester.tap(find.byKey(const Key('profile-first-semester')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(repo.calls, contains('openFirstSemester'));
      expect(repo.semesters.single.startsOn, DateTime(2026, 8, 1));
      expect(find.text('Semester 1-1'), findsOneWidget);
    });

    testWidgets('End is offered any time, with the exam-ahead warning first', (
      tester,
    ) async {
      final repo = FakeSemesterRepository(
        exams: [ExamAhead('OS', 'compre', DateTime(2026, 12, 10))],
      );
      await _pump(
        tester,
        repo,
        const SemesterProfileCard(),
        today: DateTime(2026, 10, 1),
      );
      await tester.tap(find.byKey(const Key('profile-end-semester')));
      await tester.pumpAndSettle();
      expect(find.text('An exam is still ahead'), findsOneWidget);
      await tester.tap(find.text('Not yet'));
      await tester.pumpAndSettle();
      expect(repo.calls, isNot(contains('closeSemester')));
    });
  });
}
