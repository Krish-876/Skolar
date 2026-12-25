import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/onboarding/domain/entities/onboarding_entity.dart';
import 'package:Skolar/features/onboarding/domain/repositories/onboarding_repository.dart';
import 'package:Skolar/features/onboarding/domain/usecases/onboarding_usecases.dart';
import 'package:Skolar/features/onboarding/presentation/pages/onboarding_profile_page.dart';
import 'package:Skolar/features/onboarding/presentation/providers/onboarding_provider.dart';
import 'package:Skolar/features/profile/domain/cgpa_target.dart';
import 'package:Skolar/features/profile/presentation/providers/cgpa_target_provider.dart';
import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../profile/cgpa_fakes.dart';
import '../semesters/fake_semester_repository.dart';
import '../study_setup/fake_server.dart';

class _Onboarding implements OnboardingRepository {
  @override
  Future<void> save(OnboardingEntity data) async {}
}

const _saved = StudentCgpa(
  currentCgpa: 8.6,
  creditsCompleted: 80,
  targetCgpa: 8.75,
);

/// Some screens animate forever, so settle for a fixed time instead.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 15; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await _settle(tester);
  await tester.tap(finder);
  await _settle(tester);
}

/// Opens onboarding at the academic step (skipping the steps before it).
Future<void> _openAcademicStep(
  WidgetTester tester,
  FakeCgpaRepository repo,
) async {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        studySetupDataSourceProvider.overrideWithValue(FakeServer().dataSource),
        saveOnboardingUseCaseProvider.overrideWithValue(
          SaveOnboardingUseCase(_Onboarding()),
        ),
        cgpaTargetRepositoryProvider.overrideWithValue(repo),
        // The usual dates prefill this semester's dates.
        semesterRepositoryProvider.overrideWithValue(FakeSemesterRepository()),
      ],
      child: MaterialApp.router(
        routerConfig: GoRouter(
          initialLocation: AppRoutes.onboardingProfile,
          routes: [
            GoRoute(
              path: AppRoutes.onboardingProfile,
              builder: (_, _) => const OnboardingProfilePage(),
            ),
            GoRoute(
              path: AppRoutes.subjects,
              builder: (_, _) => const Text('subjects'),
            ),
          ],
        ),
      ),
    ),
  );
  await _settle(tester);
  for (var i = 0; i < 3; i++) {
    await _tap(tester, find.text('Skip'));
  }
  // Drop anything the earlier steps reported (avatar package teardown).
  tester.takeException();
  expect(find.text('Academic Details'), findsOneWidget);
}

/// What the academic step handed to onboarding (saved at the end).
OnboardingEntity _entity(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(OnboardingProfilePage)),
).read(onboardingProvider);

/// Fills the required academic fields so Continue is enabled.
Future<void> _pickAcademics(
  WidgetTester tester, {
  int year = 2,
  int semester = 1,
}) async {
  Future<void> pick(String label, String item) async {
    final dropdown = find.ancestor(
      of: find.text(label),
      matching: find.byType(Column),
    );
    await _tap(
      tester,
      find.descendant(of: dropdown.first, matching: find.text('Select one')),
    );
    await _tap(tester, find.text(item).last);
  }

  await pick('Branch / Programme', 'Computer Science');
  await pick('Year', '$year');
  await pick('Semester', '$semester');
}

Finder _field(CgpaField f) => find.byKey(ValueKey('cgpa-${f.name}'));

Future<void> _enter(WidgetTester tester, CgpaField f, String text) async {
  await tester.ensureVisible(_field(f));
  await tester.enterText(_field(f), text);
  await tester.pump();
}

Future<void> _openSection(WidgetTester tester) =>
    _tap(tester, find.byKey(const ValueKey('cgpa-section-toggle')));

Future<void> _continue(WidgetTester tester) =>
    _tap(tester, find.text('Continue →'));

void _onPaceStep() =>
    expect(find.textContaining('How busy are you'), findsOneWidget);

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-anon-key',
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        detectSessionInUri: false,
      ),
    );
  });

  testWidgets('collapsed, and Continue works with it empty: nothing saved', (
    tester,
  ) async {
    final repo = FakeCgpaRepository();
    await _openAcademicStep(tester, repo);
    expect(find.text('Set a CGPA target'), findsOneWidget);
    expect(_field(CgpaField.target), findsNothing);

    await _pickAcademics(tester);
    await _continue(tester);
    _onPaceStep();
    expect(repo.calls, isEmpty);
  });

  testWidgets(
    'run again: opened but left blank never overwrites saved values',
    (tester) async {
      final repo = FakeCgpaRepository(target: _saved, semesterCredits: 20);
      await _openAcademicStep(tester, repo);
      await _pickAcademics(tester);
      await _openSection(tester);
      expect(_field(CgpaField.target), findsOneWidget);
      expect(find.textContaining('Not saved until'), findsNothing);

      await _continue(tester);
      _onPaceStep();
      expect(repo.calls, isEmpty);
      expect(repo.target, same(_saved));
      expect(repo.semesterCredits, 20);
    },
  );

  testWidgets('incomplete entries are not saved and do not block Continue', (
    tester,
  ) async {
    final repo = FakeCgpaRepository(target: _saved, semesterCredits: 20);
    await _openAcademicStep(tester, repo);
    await _pickAcademics(tester);
    await _openSection(tester);
    await _enter(tester, CgpaField.target, '9');
    expect(find.textContaining('Not saved until'), findsOneWidget);
    expect(find.text('Enter credits completed'), findsOneWidget);

    await _continue(tester);
    _onPaceStep();
    expect(repo.calls, isEmpty);
    expect(repo.target, same(_saved));
  });

  testWidgets('invalid entries are not saved', (tester) async {
    final repo = FakeCgpaRepository();
    await _openAcademicStep(tester, repo);
    await _pickAcademics(tester);
    await _openSection(tester);
    await _enter(tester, CgpaField.current, '8.6');
    await _enter(tester, CgpaField.completed, '80');
    await _enter(tester, CgpaField.semesterCredits, '20');
    await _enter(tester, CgpaField.target, '10.5');
    expect(
      find.text('Enter a CGPA from 0 to 10, up to 2 decimals'),
      findsOneWidget,
    );

    await _continue(tester);
    _onPaceStep();
    expect(repo.calls, isEmpty);
  });

  testWidgets('complete, valid entries are saved', (tester) async {
    final repo = FakeCgpaRepository();
    await _openAcademicStep(tester, repo);
    await _pickAcademics(tester, year: 2, semester: 1);
    await _openSection(tester);
    await _enter(tester, CgpaField.current, '8.6');
    await _enter(tester, CgpaField.completed, '80');
    await _enter(tester, CgpaField.semesterCredits, '20');
    await _enter(tester, CgpaField.target, '8.75');

    await _continue(tester);
    _onPaceStep();
    // This semester's credits wait for the semester onboarding creates.
    expect(repo.calls, ['saveTarget']);
    expect(repo.target!.currentCgpa, 8.6);
    expect(repo.target!.creditsCompleted, 80);
    expect(repo.target!.targetCgpa, 8.75);
    expect(_entity(tester).semesterCredits, 20);
  });

  testWidgets('year 1, semester 1 hides current CGPA and credits, saves 0', (
    tester,
  ) async {
    final repo = FakeCgpaRepository();
    await _openAcademicStep(tester, repo);
    await _pickAcademics(tester, year: 1, semester: 1);
    await _openSection(tester);
    expect(_field(CgpaField.current), findsNothing);
    expect(_field(CgpaField.completed), findsNothing);
    await _enter(tester, CgpaField.semesterCredits, '22');
    await _enter(tester, CgpaField.target, '9');

    await _continue(tester);
    _onPaceStep();
    expect(repo.target!.creditsCompleted, 0);
    expect(repo.target!.currentCgpa, isNull);
    expect(repo.target!.targetCgpa, 9);
    expect(_entity(tester).semesterCredits, 22);
  });

  testWidgets('the semester\'s usual dates are prefilled and handed on', (
    tester,
  ) async {
    await _openAcademicStep(tester, FakeCgpaRepository());
    await _pickAcademics(tester, year: 3, semester: 2);
    expect(
      find.text('These are the usual dates. Change them if yours differ.'),
      findsOneWidget,
    );
    await _continue(tester);
    _onPaceStep();
    final e = _entity(tester);
    expect((e.currentYear, e.currentSemester), (3, 2));
    expect(e.semesterStartsOn!.month, 1);
    expect(e.semesterStartsOn!.day, 6);
    expect(e.semesterEndsOn!.month, 5);
    expect(e.semesterEndsOn!.day, 15);
  });

  testWidgets('year 1, semester 2 still asks for current CGPA', (tester) async {
    await _openAcademicStep(tester, FakeCgpaRepository());
    await _pickAcademics(tester, year: 1, semester: 2);
    await _openSection(tester);
    expect(_field(CgpaField.current), findsOneWidget);
    expect(_field(CgpaField.completed), findsOneWidget);
  });

  testWidgets('a save failure does not block onboarding', (tester) async {
    final repo = FakeCgpaRepository()..failSave = true;
    await _openAcademicStep(tester, repo);
    await _pickAcademics(tester);
    await _openSection(tester);
    await _enter(tester, CgpaField.completed, '0');
    await _enter(tester, CgpaField.semesterCredits, '20');
    await _enter(tester, CgpaField.target, '8');

    await _continue(tester);
    _onPaceStep();
    expect(repo.calls, ['saveTarget']);
    expect(tester.takeException(), isNull);
  });
}
