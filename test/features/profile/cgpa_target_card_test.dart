import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:Skolar/features/placement/data/placement_forecast_datasource.dart';
import 'package:Skolar/features/placement/domain/placement_forecast.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart';
import 'package:Skolar/features/profile/domain/cgpa_target.dart';
import 'package:Skolar/features/profile/presentation/providers/cgpa_target_provider.dart';
import 'package:Skolar/features/profile/presentation/widgets/cgpa_target_card.dart';
import 'package:Skolar/features/semesters/domain/student_semester.dart';
import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../semesters/fake_semester_repository.dart';
import 'cgpa_fakes.dart';

const _standard = StudentCgpa(
  currentCgpa: 8.6,
  creditsCompleted: 80,
  targetCgpa: 8.75,
);

Future<void> _pump(
  WidgetTester tester,
  FakeCgpaRepository repo, {
  FakeSemesterRepository? semesters,
  PlacementForecastDataSource? forecast,
}) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        cgpaTargetRepositoryProvider.overrideWithValue(repo),
        semesterRepositoryProvider.overrideWithValue(
          semesters ?? FakeSemesterRepository(),
        ),
        if (forecast != null)
          placementForecastDataSourceProvider.overrideWithValue(forecast),
      ],
      child: const MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: CgpaTargetCard())),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Counts the Placement check's loads.
class _CountingForecast implements PlacementForecastDataSource {
  int loads = 0;

  @override
  Future<PlacementForecast> load(String userId) async {
    loads++;
    return const PlacementForecast(
      outlook: ForecastOutlook.unknown,
      gate: null,
      weeksToGate: null,
      topicsLeft: 1,
      placementHoursPerWeek: null,
      hoursPerWeekNeeded: null,
    );
  }
}

Future<void> _enter(WidgetTester tester, CgpaField field, String text) =>
    tester.enterText(find.byKey(ValueKey('cgpa-${field.name}')), text);

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

void _noStudyTime() {
  expect(
    find.textContaining(RegExp('hour|minute', caseSensitive: false)),
    findsNothing,
  );
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('after closing, before the result', () {
    // 3-1 closed with the CGPA card at 8.60 over 80 credits; 3-2 is open.
    FakeSemesterRepository semesters({
      bool cgpaAtClosing = true,
      Map<String, dynamic>? result,
    }) => FakeSemesterRepository(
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
          credits: 20,
          closedAt: DateTime(2027, 1, 2),
          summary: SemesterSummary.fromJson({
            'cgpa': cgpaAtClosing
                ? {
                    'current_cgpa': 8.6,
                    'credits_completed': 80,
                    'target_cgpa': 8.75,
                  }
                : null,
            'result': result,
          }),
        ),
      ],
    );

    testWidgets('unchanged since closing: no SGPA, asks for the result', (
      tester,
    ) async {
      final repo = semesters();
      await _pump(
        tester,
        FakeCgpaRepository(target: _standard, semesterCredits: 20),
        semesters: repo,
      );
      expect(
        find.text('Add your 3-1 result to see the SGPA you need'),
        findsOneWidget,
      );
      expect(find.textContaining('SGPA of'), findsNothing);

      await _tap(tester, 'Add result');
      expect(find.text('Result of 3-1'), findsOneWidget);
      // Prefilled with 80 completed + 20 this semester.
      expect(find.widgetWithText(TextField, '100'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('result-cgpa')), '8.7');
      await _tap(tester, 'Save');
      expect(repo.lastResult, (
        id: 'sem-old',
        cgpa: 8.7,
        credits: 100,
        sgpa: null,
      ));
    });

    testWidgets('changed since closing: their values, as now', (tester) async {
      await _pump(
        tester,
        FakeCgpaRepository(
          target: const StudentCgpa(
            currentCgpa: 8.6,
            creditsCompleted: 100,
            targetCgpa: 8.75,
          ),
          semesterCredits: 20,
        ),
        semesters: semesters(),
      );
      expect(find.textContaining('Add your 3-1 result'), findsNothing);
      expect(find.textContaining('You need an SGPA of'), findsOneWidget);
    });

    testWidgets('result in, or no CGPA in the summary: as now', (tester) async {
      await _pump(
        tester,
        FakeCgpaRepository(target: _standard, semesterCredits: 20),
        semesters: semesters(
          result: {'cgpa': 8.6, 'credits_completed': 80, 'in_cgpa': true},
        ),
      );
      expect(
        find.text('You need an SGPA of 9.35 this semester'),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox()); // a fresh ProviderScope
      await _pump(
        tester,
        FakeCgpaRepository(target: _standard, semesterCredits: 20),
        semesters: semesters(cgpaAtClosing: false),
      );
      expect(
        find.text('You need an SGPA of 9.35 this semester'),
        findsOneWidget,
      );
    });
  });

  testWidgets('needed SGPA', (tester) async {
    await _pump(
      tester,
      FakeCgpaRepository(target: _standard, semesterCredits: 20),
    );
    expect(find.text('You need an SGPA of 9.35 this semester'), findsOneWidget);
    expect(find.textContaining('Current 8.60 over 80 credits'), findsOneWidget);
    _noStudyTime();
  });

  testWidgets('needed SGPA of exactly 10', (tester) async {
    await _pump(
      tester,
      FakeCgpaRepository(
        target: const StudentCgpa(
          currentCgpa: 8.6,
          creditsCompleted: 80,
          targetCgpa: 8.88,
        ),
        semesterCredits: 20,
      ),
    );
    expect(
      find.text('You need an SGPA of 10.00 this semester'),
      findsOneWidget,
    );
  });

  testWidgets('out of reach shows the best, rounded down', (tester) async {
    await _pump(
      tester,
      FakeCgpaRepository(
        target: const StudentCgpa(
          currentCgpa: 8.6,
          creditsCompleted: 80,
          targetCgpa: 9,
        ),
        semesterCredits: 20,
      ),
    );
    expect(
      find.text('A CGPA of 9.00 is out of reach this semester'),
      findsOneWidget,
    );
    expect(
      find.textContaining('The best you can reach is 8.88'),
      findsOneWidget,
    );
    _noStudyTime();
  });

  testWidgets('safe target', (tester) async {
    await _pump(
      tester,
      FakeCgpaRepository(
        target: const StudentCgpa(
          currentCgpa: 8.6,
          creditsCompleted: 80,
          targetCgpa: 6,
        ),
        semesterCredits: 20,
      ),
    );
    expect(
      find.text('Your target of 6.00 is safe this semester'),
      findsOneWidget,
    );
  });

  testWidgets('no row offers to add a target, and adding saves it', (
    tester,
  ) async {
    final repo = FakeCgpaRepository(semesterCredits: 20);
    await _pump(tester, repo);
    expect(find.textContaining('Set a CGPA target'), findsOneWidget);

    await _tap(tester, 'Add target');
    expect(find.text('Add CGPA target'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('cgpa-semesterCredits')))
          .controller!
          .text,
      '20',
      reason: 'semester credits prefilled from users.semester_credits',
    );
    await _enter(tester, CgpaField.current, '8.6');
    await _enter(tester, CgpaField.completed, '80');
    await _enter(tester, CgpaField.target, '8.75');
    await _tap(tester, 'Save');

    expect(repo.target!.targetCgpa, 8.75);
    expect(find.text('You need an SGPA of 9.35 this semester'), findsOneWidget);
  });

  testWidgets('invalid entries are not saved', (tester) async {
    final repo = FakeCgpaRepository(semesterCredits: 20);
    await _pump(tester, repo);
    await _tap(tester, 'Add target');
    await _enter(tester, CgpaField.completed, '80');
    await _enter(tester, CgpaField.target, '10.5');
    await _tap(tester, 'Save');

    expect(find.text('Enter your current CGPA'), findsOneWidget);
    expect(
      find.text('Enter a CGPA from 0 to 10, up to 2 decimals'),
      findsOneWidget,
    );
    expect(repo.calls, isEmpty);
    expect(find.text('Add CGPA target'), findsOneWidget);
  });

  testWidgets('a failed save stays open and says so', (tester) async {
    final repo = FakeCgpaRepository(semesterCredits: 20)..failSave = true;
    await _pump(tester, repo);
    await _tap(tester, 'Add target');
    await _enter(tester, CgpaField.completed, '0');
    await _enter(tester, CgpaField.target, '8');
    await _tap(tester, 'Save');
    expect(find.textContaining('Could not save'), findsOneWidget);
    expect(find.text('Add CGPA target'), findsOneWidget);
  });

  testWidgets('missing semester credits asks for them', (tester) async {
    for (final credits in [null, 0]) {
      final repo = FakeCgpaRepository(
        target: _standard,
        semesterCredits: credits,
      );
      await _pump(tester, repo);
      expect(
        find.textContaining('Add your credits this semester'),
        findsOneWidget,
      );
      expect(find.textContaining('You need'), findsNothing);
    }
  });

  testWidgets('adding semester credits shows the needed SGPA', (tester) async {
    final repo = FakeCgpaRepository(target: _standard);
    await _pump(tester, repo);
    await _tap(tester, 'Add credits');
    await tester.enterText(find.byType(TextField), '20');
    await tester.pump();
    await _tap(tester, 'Set Target');

    expect(repo.semesterCredits, 20);
    expect(find.text('You need an SGPA of 9.35 this semester'), findsOneWidget);
  });

  testWidgets('edit is prefilled and saves the change', (tester) async {
    final repo = FakeCgpaRepository(target: _standard, semesterCredits: 20);
    await _pump(tester, repo);
    await _tap(tester, 'Edit');
    expect(find.text('Edit CGPA target'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('cgpa-target')))
          .controller!
          .text,
      '8.75',
    );
    await _enter(tester, CgpaField.target, '9');
    await _tap(tester, 'Save');
    expect(repo.target!.targetCgpa, 9);
    expect(
      find.text('A CGPA of 9.00 is out of reach this semester'),
      findsOneWidget,
    );
  });

  testWidgets('saving or removing the CGPA loads the Placement check again', (
    tester,
  ) async {
    final forecast = _CountingForecast();
    await _pump(
      tester,
      FakeCgpaRepository(target: _standard, semesterCredits: 20),
      forecast: forecast,
    );
    // Home stays alive under Profile and keeps listening.
    final sub = ProviderScope.containerOf(
      tester.element(find.byType(CgpaTargetCard)),
    ).listen(placementForecastProvider('user-1'), (_, _) {});
    addTearDown(sub.close);
    await tester.pumpAndSettle();
    expect(forecast.loads, 1);
    await _tap(tester, 'Edit');
    await _tap(tester, 'Save');
    expect(forecast.loads, 2);
    await _tap(tester, 'Remove');
    await _tap(tester, 'Remove');
    expect(forecast.loads, 3);
  });

  testWidgets('remove asks first, then deletes', (tester) async {
    final repo = FakeCgpaRepository(target: _standard, semesterCredits: 20);
    await _pump(tester, repo);

    await _tap(tester, 'Remove');
    await _tap(tester, 'Cancel');
    expect(repo.target, isNotNull);

    await _tap(tester, 'Remove');
    expect(find.text('Remove CGPA target?'), findsOneWidget);
    await _tap(tester, 'Remove');
    expect(repo.target, isNull);
    expect(repo.semesterCredits, 20, reason: 'credits are not the target');
    expect(find.text('Add target'), findsOneWidget);
  });

  testWidgets('a failed load offers retry', (tester) async {
    final repo = FakeCgpaRepository(target: _standard, semesterCredits: 20)
      ..failLoad = true;
    await _pump(tester, repo);
    expect(find.text('Could not load your CGPA target.'), findsOneWidget);
    repo.failLoad = false;
    await _tap(tester, 'Retry');
    expect(find.text('You need an SGPA of 9.35 this semester'), findsOneWidget);
  });
}
