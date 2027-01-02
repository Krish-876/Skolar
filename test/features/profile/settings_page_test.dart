import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/streak_flame.dart';
import 'package:Skolar/features/profile/presentation/pages/settings_page.dart';
import 'package:Skolar/features/profile/presentation/providers/cgpa_target_provider.dart';
import 'package:Skolar/features/profile/presentation/providers/profile_provider.dart';
import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';
import 'package:Skolar/shared/models/user_model.dart';
import 'package:Skolar/shared/providers/global_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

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
  Future<ProfileDetails> Function()? loadDetails,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        userProvider.overrideWith(
          (ref) => _FakeUserNotifier(
            const UserModel(
              id: 'u1',
              name: 'Asha Rao',
              email: 'a@example.com',
              college: 'BPHC',
              rollNumber: '2024A7PS0001H',
              academicYear: 2,
              branch: 'Computer Science',
              studyCapacity: 'Normal',
            ),
          ),
        ),
        profileDetailsProvider.overrideWith(
          (ref) =>
              loadDetails?.call() ??
              Future.value(
                const ProfileDetails(
                  endgame: 'Placement',
                  prepStyle: 'Steady',
                  careerInterests: ['Software'],
                ),
              ),
        ),
        progressStatsProvider.overrideWith((ref) async => _stats),
        cgpaCardProvider.overrideWith((ref) async => const CgpaCardData()),
        semestersProvider.overrideWith((ref) async => const []),
        streakFlameAssetProvider.overrideWithValue('no_rive_in_tests'),
      ],
      child: MaterialApp.router(
        routerConfig: GoRouter(
          routes: [
            GoRoute(path: '/', builder: (_, _) => const SettingsPage()),
            GoRoute(
              path: AppRoutes.supportUs,
              builder: (_, _) => const Scaffold(body: Text('support us page')),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('details that fail to load show Retry in About you', (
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

    final error = find.byKey(const Key('settings-details-error'));
    await tester.scrollUntilVisible(error, 200);
    expect(find.text("Couldn't load your details"), findsOneWidget);
    // Branch and study pace come from the user record: still there.
    expect(find.text('Computer Science'), findsOneWidget);
    expect(find.text('Normal · 15–25 h/wk'), findsOneWidget);
    expect(find.text('Career interests'), findsNothing);
    expect(find.text('Not selected yet.'), findsNothing);
    // The rest of the page still works: no full-page error.
    expect(find.text('ABOUT YOU'), findsOneWidget);

    final retry = find.widgetWithText(TextButton, 'Retry');
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(error, findsNothing);
    expect(find.text('Placement'), findsOneWidget);
    expect(find.text('Steady'), findsOneWidget);
    expect(find.text('Software'), findsOneWidget);
  });
}
