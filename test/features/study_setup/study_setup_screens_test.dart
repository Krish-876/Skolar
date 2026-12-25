import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:dartz/dartz.dart' show Either, Right;
import 'package:Skolar/core/errors/failures.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/onboarding/domain/entities/onboarding_entity.dart';
import 'package:Skolar/features/onboarding/domain/repositories/onboarding_repository.dart';
import 'package:Skolar/features/onboarding/domain/usecases/onboarding_usecases.dart';
import 'package:Skolar/features/onboarding/presentation/pages/onboarding_profile_page.dart';
import 'package:Skolar/features/onboarding/presentation/providers/onboarding_provider.dart';
import 'package:Skolar/features/study_setup/domain/entities/study_setup.dart';
import 'package:Skolar/features/study_setup/presentation/pages/study_hours_page.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';
import 'package:Skolar/features/study_setup/presentation/widgets/week_minutes_editor.dart';
import 'package:Skolar/features/subjects/domain/entities/subject_entity.dart';
import 'package:Skolar/features/subjects/domain/repositories/subjects_repository.dart';
import 'package:Skolar/features/subjects/domain/usecases/subjects_usecases.dart';
import 'package:Skolar/features/subjects/presentation/pages/subjects_pages.dart';
import 'package:Skolar/features/subjects/presentation/providers/subjects_provider.dart';
import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../semesters/fake_semester_repository.dart';
import 'fake_server.dart';

final _saved = {for (var d = 1; d <= 7; d++) d: d * 30};

List<Map<String, dynamic>> _rows(WeekMinutes minutes) => [
  {'value': capacityValue(minutes)},
];

class _Onboarding implements OnboardingRepository {
  OnboardingEntity? saved;

  @override
  Future<void> save(OnboardingEntity data) async => saved = data;
}

class _Subjects implements SubjectsRepository {
  @override
  Future<Either<Failure, int?>> getCreditTarget({
    required String userId,
  }) async => Right(20);

  @override
  Future<Either<Failure, List<SubjectEntity>>> getSubjectsForUser({
    required String userId,
    required String semester,
  }) async => Right(const []);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Some screens animate forever, so settle for a fixed time instead.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 15; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

GoRouter _router(String start, Map<String, Widget> pages) => GoRouter(
  initialLocation: start,
  routes: [
    for (final MapEntry(key: path, value: page) in pages.entries)
      GoRoute(path: path, builder: (_, _) => page),
  ],
);

Widget _app(FakeServer s, GoRouter router, {List<Override> more = const []}) =>
    ProviderScope(
      overrides: [
        studySetupDataSourceProvider.overrideWithValue(s.dataSource),
        ...more,
      ],
      child: MaterialApp.router(routerConfig: router),
    );

WeekMinutes _editorMinutes(WidgetTester tester) =>
    tester.widget<WeekMinutesEditor>(find.byType(WeekMinutesEditor)).minutes;

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-anon-key',
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        // No deep-link listener: tests have no app_links plugin, and its failed
        // `listen` call lands later, in whichever test then runs real async code.
        detectSessionInUri: false,
      ),
    );
  });

  group('study hours screen', () {
    Future<void> open(WidgetTester tester, FakeServer s) async {
      final router = _router('/', {
        '/': const Text('home'),
        AppRoutes.studyHours: const StudyHoursPage(),
      });
      await tester.pumpWidget(_app(s, router));
      router.push(AppRoutes.studyHours);
      await tester.pumpAndSettle();
    }

    Future<void> save(WidgetTester tester) async {
      await tester.scrollUntilVisible(find.text('Save'), 200);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
    }

    testWidgets('nothing saved: shows a guess and says so', (tester) async {
      await open(tester, FakeServer());
      expect(find.textContaining('starting guess'), findsOneWidget);
      expect(_editorMinutes(tester), prefillMinutes(null));
    });

    testWidgets('saves what is shown and goes back', (tester) async {
      final s = FakeServer()..configRows = _rows(_saved);
      await open(tester, s);
      expect(find.textContaining('starting guess'), findsNothing);
      expect(_editorMinutes(tester), _saved);

      await save(tester);
      final post = s.requests.singleWhere((r) => r.method == 'POST');
      expect((jsonDecode(post.body) as Map)['value'], capacityValue(_saved));
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('offline save says so and stays', (tester) async {
      final s = FakeServer();
      await open(tester, s);
      s.offline = true;
      await save(tester);
      expect(find.textContaining('Check your connection'), findsOneWidget);
      expect(find.byType(StudyHoursPage), findsOneWidget);
    });

    testWidgets('failed load offers retry and no editor', (tester) async {
      final s = FakeServer()..failing = true;
      await open(tester, s);
      expect(find.byType(WeekMinutesEditor), findsNothing);
      expect(find.text('Save'), findsNothing);

      s.failing = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.byType(WeekMinutesEditor), findsOneWidget);
    });
  });

  group('onboarding hours step on 360x640', () {
    late _Onboarding repository;

    Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
      await tester.tap(finder);
      await _settle(tester);
    }

    /// Opens onboarding and skips to the pace step, on a large view: the
    /// steps before the hours step are not what is under test here.
    Future<void> openPaceStep(WidgetTester tester, FakeServer s) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      repository = _Onboarding();
      await tester.pumpWidget(
        _app(
          s,
          _router(AppRoutes.onboardingProfile, {
            AppRoutes.onboardingProfile: const OnboardingProfilePage(),
            AppRoutes.subjects: const Text('subjects'),
          }),
          more: [
            saveOnboardingUseCaseProvider.overrideWithValue(
              SaveOnboardingUseCase(repository),
            ),
          ],
        ),
      );
      await _settle(tester);
      for (var i = 0; i < 4; i++) {
        await tapAndSettle(tester, find.text('Skip'));
      }
      // Drop anything the earlier steps reported (avatar package teardown).
      tester.takeException();
    }

    /// Moves to the hours step, then shrinks to a small phone.
    Future<void> openHoursStep(WidgetTester tester) async {
      await tapAndSettle(tester, find.text('Skip'));
      expect(tester.takeException(), isNull);
      tester.view.physicalSize = const Size(360, 640);
      await _settle(tester);
      expect(tester.takeException(), isNull, reason: 'overflow at 360x640');
    }

    /// Skips the remaining steps, which saves the form.
    Future<void> finish(WidgetTester tester) async {
      for (var i = 0; i < 3; i++) {
        await tapAndSettle(tester, find.text('Skip'));
      }
    }

    Future<void> tapReset(WidgetTester tester) async {
      final reset = find.text('Reset to suggested hours');
      await tester.ensureVisible(reset);
      await _settle(tester);
      await tapAndSettle(tester, reset);
    }

    testWidgets('nothing saved: prefills the guess, fits, and saves it', (
      tester,
    ) async {
      await openPaceStep(tester, FakeServer());
      await openHoursStep(tester);
      expect(find.textContaining('starting guess'), findsOneWidget);
      expect(_editorMinutes(tester), prefillMinutes(null));
      expect(find.text('Reset to suggested hours'), findsNothing);

      await tapAndSettle(tester, find.text('Continue →'));
      await finish(tester);
      expect(repository.saved?.minutesByWeekday, prefillMinutes(null));
    });

    testWidgets('saved hours win, and reset is explicit', (tester) async {
      final s = FakeServer()..configRows = _rows(_saved);
      await openPaceStep(tester, s);
      await openHoursStep(tester);
      expect(_editorMinutes(tester), _saved);

      await tapReset(tester);
      expect(_editorMinutes(tester), prefillMinutes(null));
    });

    testWidgets('changing pace keeps saved hours', (tester) async {
      await openPaceStep(tester, FakeServer()..configRows = _rows(_saved));
      // Light is centred; its button picks the pace and advances.
      final buttons = find.text('Select');
      final centred = List.generate(
        buttons.evaluate().length,
        buttons.at,
      ).firstWhere((b) => (tester.getCenter(b).dx - 400).abs() < 40);
      await tapAndSettle(tester, centred);
      expect(_editorMinutes(tester), _saved);

      await tapReset(tester);
      expect(_editorMinutes(tester), prefillMinutes('Light'));
    });

    testWidgets('a failed load never writes a guess over saved hours', (
      tester,
    ) async {
      await openPaceStep(tester, FakeServer()..failing = true);
      await openHoursStep(tester);
      expect(find.byType(WeekMinutesEditor), findsNothing);

      await tapAndSettle(tester, find.text('Continue →'));
      await finish(tester);
      expect(repository.saved, isNotNull);
      expect(repository.saved!.minutesByWeekday, isNull);
    });

    testWidgets('skipping the step saves no hours', (tester) async {
      await openPaceStep(tester, FakeServer()..configRows = _rows(_saved));
      await openHoursStep(tester);
      await tapAndSettle(tester, find.text('Skip'));
      await finish(tester);
      expect(repository.saved!.minutesByWeekday, isNull);
    });
  });

  group('subjects page', () {
    Future<GoRouter> open(WidgetTester tester, String start) async {
      final router = _router(start, {
        '/': const Text('previous page'),
        AppRoutes.subjects: const SubjectsPage(),
        AppRoutes.dashboard: const Text('dashboard'),
      });
      final repository = _Subjects();
      await tester.pumpWidget(
        _app(
          FakeServer(),
          router,
          more: [
            getCreditTargetUseCaseProvider.overrideWithValue(
              GetCreditTargetUseCase(repository),
            ),
            getSubjectsForUserUseCaseProvider.overrideWithValue(
              GetSubjectsForUserUseCase(repository),
            ),
            semesterRepositoryProvider.overrideWithValue(
              FakeSemesterRepository(),
            ),
          ],
        ),
      );
      await _settle(tester);
      return router;
    }

    for (final (name, finder) in [
      ('back button', find.byType(BackButton)),
      ('Done', find.text('Done')),
    ]) {
      testWidgets('pushed: $name returns without the animation', (
        tester,
      ) async {
        final router = await open(tester, '/');
        router.push(AppRoutes.subjects);
        await _settle(tester);

        await tester.tap(finder);
        await tester.pump();
        expect(find.text("You're all set!"), findsNothing);
        await _settle(tester);
        expect(find.text('previous page'), findsOneWidget);
      });
    }

    testWidgets('onboarding: no back button, Continue animates to dashboard', (
      tester,
    ) async {
      await open(tester, AppRoutes.subjects);
      expect(find.byType(BackButton), findsNothing);

      await tester.tap(find.text('Continue'));
      await tester.pump();
      expect(find.text("You're all set!"), findsOneWidget);
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('dashboard'), findsOneWidget);
    });
  });
}
