import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/streak_flame.dart';
import 'package:Skolar/features/holiday/presentation/providers/holiday_providers.dart';
import 'package:Skolar/features/profile/presentation/pages/profile_page.dart';
import 'package:Skolar/features/profile/presentation/providers/cgpa_target_provider.dart';
import 'package:Skolar/features/profile/presentation/providers/profile_provider.dart';
import 'package:Skolar/features/profile/presentation/widgets/profile_clock_icon.dart';
import 'package:Skolar/features/profile/presentation/widgets/profile_list.dart';
import 'package:Skolar/shared/models/user_model.dart';
import 'package:Skolar/shared/providers/global_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:lottie/lottie.dart';

import '../holiday/fake_holiday_repository.dart';

/// Holds a fixed user; never reads Supabase.
class _FakeUserNotifier extends StateNotifier<UserModel>
    implements UserNotifier {
  _FakeUserNotifier(super.state);

  @override
  Future<void> refresh() async {}

  @override
  void update(UserModel user) => state = user;
}

const _stats = ProgressStats(
  tasksCompletedThisWeek: 0,
  tasksPlannedThisWeek: 1,
  focusSecondsThisSemester: 0,
  focusSecondsThisWeek: 0,
  focusSecondsToday: 0,
  dailyCompletions: [],
  currentStreak: 4,
);

Future<void> _pump(
  WidgetTester tester, {
  String name = 'Asha Rao',
  String branch = 'Computer Science',
  List<String> interests = const ['Software', 'Data', 'Research'],
  Future<ProfileDetails> Function()? loadDetails,
}) async {
  final router = GoRouter(
    initialLocation: AppRoutes.profile,
    routes: [
      GoRoute(path: AppRoutes.profile, builder: (_, _) => const ProfilePage()),
      GoRoute(
        path: AppRoutes.settings,
        builder: (_, _) => const Scaffold(body: Text('settings page')),
      ),
      GoRoute(
        path: AppRoutes.subjects,
        builder: (_, _) => const Scaffold(body: Text('subjects page')),
      ),
      GoRoute(
        path: AppRoutes.roadAhead,
        builder: (_, _) => const Scaffold(body: Text('road ahead page')),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        userProvider.overrideWith(
          (ref) => _FakeUserNotifier(
            UserModel(
              id: 'u1',
              name: name,
              email: 'a@example.com',
              college: 'BPHC',
              rollNumber: '2024A7PS0001H',
              academicYear: 2,
              branch: branch,
              studyCapacity: 'Normal',
            ),
          ),
        ),
        profileDetailsProvider.overrideWith(
          (ref) =>
              loadDetails?.call() ??
              Future.value(
                ProfileDetails(
                  endgame: 'Placement',
                  prepStyle: 'Steady',
                  careerInterests: interests,
                ),
              ),
        ),
        progressStatsProvider.overrideWith((ref) async => _stats),
        cgpaCardProvider.overrideWith((ref) async => const CgpaCardData()),
        streakFlameAssetProvider.overrideWithValue('no_rive_in_tests'),
        profileClockAssetProvider.overrideWithValue('no_clock_in_tests'),
        holidayRepositoryProvider.overrideWithValue(
          InMemoryHolidayRepository(),
        ),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _rowChevron(String label) => find.descendant(
  of: find.widgetWithText(ProfileRow, label),
  matching: find.byIcon(Icons.chevron_right_rounded),
);

void main() {
  testWidgets('shows the profile card, stats and sections', (tester) async {
    await _pump(tester);
    expect(find.text('Profile'), findsOneWidget);
    expect(find.text('Asha Rao'), findsOneWidget);
    expect(find.text('FREE'), findsOneWidget);
    expect(find.text('2024A7PS0001H · Hyderabad Campus'), findsOneWidget);
    expect(find.text('Streak'), findsOneWidget);
    expect(find.text('CGPA goal'), findsOneWidget);
    expect(find.text('Your path'), findsOneWidget);
    expect(find.text('Road ahead'), findsOneWidget);
    expect(find.text('Semester records'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('3 selected'), 200);
    expect(find.text('About you'), findsOneWidget);
  });

  testWidgets('read-only rows have no chevron; tappable ones do', (
    tester,
  ) async {
    await _pump(tester);
    await tester.scrollUntilVisible(find.text('Career interests'), 200);
    for (final label in [
      'Branch',
      'Study pace',
      'Endgame goal',
      'Exam prep style',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
      expect(_rowChevron(label), findsNothing, reason: label);
    }
    expect(_rowChevron('Career interests'), findsOneWidget);
  });

  testWidgets('career interests opens the full chips', (tester) async {
    await _pump(tester);
    final row = find.byKey(const Key('profile-career-interests'));
    await tester.scrollUntilVisible(row, 200);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('Software'), findsOneWidget);
    expect(find.text('Research'), findsOneWidget);
  });

  testWidgets('no interests: no count and nothing to open', (tester) async {
    await _pump(tester, interests: const []);
    expect(_rowChevron('Career interests'), findsNothing);
  });

  testWidgets('the Settings row above About you opens Settings', (
    tester,
  ) async {
    await _pump(tester);
    final row = find.byKey(const Key('profile-open-settings'));
    // No gear in the header any more: the only one is the Settings row's.
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.byIcon(Icons.settings_outlined)),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(row, 200);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    expect(_rowChevron('Settings'), findsOneWidget);
    expect(
      tester.getTopLeft(row).dy,
      lessThan(tester.getTopLeft(find.text('About you')).dy),
    );
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('settings page'), findsOneWidget);
  });

  testWidgets('semester records opens Subjects and comes back', (tester) async {
    await _pump(tester);
    final row = find.byKey(const Key('profile-semester-records'));
    await tester.scrollUntilVisible(row, 200);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('subjects page'), findsOneWidget);
    GoRouter.of(tester.element(find.text('subjects page'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('subjects page'), findsNothing);
    expect(row, findsOneWidget);
  });

  testWidgets('long values ellipsize on a small screen', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await _pump(
      tester,
      name: 'Venkata Subrahmanya Lakshmi Narasimha Rao',
      branch: 'Electronics and Instrumentation Engineering with Minor',
    );
    expect(tester.takeException(), isNull);
    final branchText = find.text(
      'Electronics and Instrumentation Engineering with Minor',
    );
    await tester.scrollUntilVisible(branchText, 200);
    expect(tester.takeException(), isNull);
    final branch = tester.widget<Text>(branchText);
    expect(branch.overflow, TextOverflow.ellipsis);
    expect(branch.maxLines, 1);
  });

  testWidgets(
    'debug builds show the Holiday mode switch after Settings, before About you',
    (tester) async {
      await _pump(tester);
      final card = find.byKey(const Key('holiday-mode-card'));
      await tester.scrollUntilVisible(card, 200);
      // Only the switch: no heading, no other rows. Rive is off in tests, so
      // it is the plain switch.
      expect(find.text('Holiday mode'), findsOneWidget);
      expect(find.text('I want to receive newsletters'), findsNothing);
      expect(find.text('Show me on leaderboards'), findsNothing);
      expect(find.byKey(const Key('holiday-switch')), findsOneWidget);
      final cardTop = tester.getTopLeft(card).dy;
      expect(tester.getTopLeft(find.text('Your path')).dy, lessThan(cardTop));
      expect(
        tester.getTopLeft(find.byKey(const Key('profile-open-settings'))).dy,
        lessThan(cardTop),
      );
      await tester.scrollUntilVisible(find.text('About you'), 200);
      expect(
        tester.getTopLeft(find.text('About you')).dy,
        greaterThan(tester.getTopLeft(card).dy),
      );
    },
  );

  testWidgets('details that fail to load show Retry, not "Not set"', (
    tester,
  ) async {
    var calls = 0;
    await _pump(
      tester,
      loadDetails: () async {
        calls++;
        if (calls == 1) throw Exception('offline');
        return const ProfileDetails(
          endgame: 'Placement',
          prepStyle: 'Steady',
          careerInterests: ['Software'],
        );
      },
    );
    final error = find.byKey(const Key('profile-details-error'));
    await tester.scrollUntilVisible(error, 200);
    expect(find.text("Couldn't load your details"), findsOneWidget);
    // Branch and study pace come from the user record: still there.
    expect(find.text('Computer Science'), findsOneWidget);
    expect(find.text('Normal · 15–25 h/wk'), findsOneWidget);
    for (final label in [
      'Endgame goal',
      'Exam prep style',
      'Career interests',
    ]) {
      expect(find.text(label), findsNothing);
    }
    expect(find.text('Not set'), findsNothing);
    // The rest of the page still works: no full-page error.
    expect(find.text('Your path'), findsOneWidget);
    expect(find.byKey(const Key('profile-open-settings')), findsOneWidget);

    final retry = find.widgetWithText(TextButton, 'Retry');
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(error, findsNothing);
    await tester.scrollUntilVisible(find.text('1 selected'), 200);
    expect(find.text('Placement'), findsOneWidget);
    expect(find.text('Steady'), findsOneWidget);
  });

  group('clock beside "This week"', () {
    Future<void> pumpClock(
      WidgetTester tester, {
      required String asset,
      bool disableAnimations = false,
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [profileClockAssetProvider.overrideWithValue(asset)],
          child: MediaQuery(
            data: MediaQueryData(disableAnimations: disableAnimations),
            child: const MaterialApp(
              home: Center(
                child: ProfileClockIcon(
                  size: 17,
                  fallback: Icon(Icons.timer_outlined, size: 17),
                ),
              ),
            ),
          ),
        ),
      );
      // Reading and unzipping the asset is real work outside fake time.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
    }

    testWidgets('shows the old icon when the file fails to load', (
      tester,
    ) async {
      await pumpClock(tester, asset: 'assets/animations/missing.lottie');
      expect(find.byIcon(Icons.timer_outlined), findsOneWidget);
      expect(find.byType(LottieBuilder), findsNothing);
    });

    testWidgets('plays the clock, looping, in the icon\'s 17px box', (
      tester,
    ) async {
      await pumpClock(tester, asset: 'assets/animations/clock_icon.lottie');
      final clock = tester.widget<LottieBuilder>(find.byType(LottieBuilder));
      expect(clock.animate, isTrue);
      expect(clock.repeat, isTrue);
      expect(tester.getSize(find.byType(ProfileClockIcon)), const Size(17, 17));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('holds a still frame when animations are off', (tester) async {
      await pumpClock(
        tester,
        asset: 'assets/animations/clock_icon.lottie',
        disableAnimations: true,
      );
      final clock = tester.widget<LottieBuilder>(find.byType(LottieBuilder));
      expect(clock.animate, isFalse);
    });
  });
}
