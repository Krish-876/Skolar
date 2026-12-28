import 'package:Skolar/core/routing/app_shell.dart';
import 'package:Skolar/core/widgets/error_view.dart';
import 'package:Skolar/features/support/presentation/support_us_page.dart';
import 'package:Skolar/features/study_setup/presentation/pages/study_hours_page.dart';
import 'package:Skolar/features/placement/presentation/pages/level_check_pages.dart';
import 'package:Skolar/features/placement/presentation/pages/placement_pages.dart';
import 'package:Skolar/features/study_topics/presentation/pages/my_topics_page.dart';
import 'package:Skolar/features/subjects/domain/entities/subject_entity.dart';
import 'package:Skolar/features/subjects/presentation/pages/subjects_pages.dart';
import 'package:Skolar/model_viewer.dart';
// import 'package:Skolar/place_holder.dart';
import 'package:Skolar/features/dev_tools/presentation/not_found_animation_page.dart';
import 'package:Skolar/features/dev_tools/presentation/rive_preview_page.dart';
import 'package:Skolar/features/dev_tools/presentation/streak_animation_page.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:Skolar/features/auth/presentation/pages/auth_pages.dart';
import 'package:Skolar/features/onboarding/presentation/pages/onboarding_profile_page.dart';
import 'package:Skolar/features/onboarding/presentation/pages/onboarding_welcome_page.dart';
import 'package:Skolar/features/dashboard/presentation/pages/dashboard_page.dart';
import 'package:Skolar/features/mock_tests/presentation/pages/mock_tests_pages.dart';
import 'package:Skolar/features/feed/presentation/pages/feed_page.dart';
import 'package:Skolar/features/focus_session/data/models/focus_task_args.dart';
import 'package:Skolar/features/focus_session/presentation/focus_timer_page.dart';
import 'package:Skolar/features/exam_prediction_with_bank/questions_feature/exam_prediction_pages.dart';
import 'package:Skolar/features/pyq_upload/presentation/pages/pyq_upload_pages.dart';
import 'package:Skolar/features/colleges/presentation/pages/colleges_pages.dart';
import 'package:Skolar/features/analytics/presentation/pages/analytics_pages.dart';
import 'package:Skolar/features/splash%20screen/splash_screen.dart';

import 'package:Skolar/features/profile/presentation/pages/profile_page.dart';
import 'package:Skolar/features/profile/presentation/pages/settings_page.dart';
import 'package:Skolar/features/nova_chat/presentation/pages/nova_chat_page.dart';

import 'dart:async';

import 'package:Skolar/features/math_game/presentation/pages/math_game_page.dart';
import 'package:Skolar/features/road_ahead/presentation/pages/road_ahead_page.dart';

/// Lets a page know when it's covered by another route (didPushNext) or
/// becomes the topmost route again (didPopNext) — used by
/// OnboardingWelcomePage to pause/resume its background video.
final routeObserver = RouteObserver<PageRoute<void>>();

class GoRouterRefreshStream extends ChangeNotifier {
  GoRouterRefreshStream(Stream<dynamic> stream) {
    notifyListeners();
    _subscription = stream.asBroadcastStream().listen((_) => notifyListeners());
  }

  late final StreamSubscription<dynamic> _subscription;

  @override
  void dispose() {
    _subscription.cancel();
    super.dispose();
  }
}

Future<bool> _isNewUser(String userId) async {
  try {
    final response = await Supabase.instance.client
        .from('users')
        .select('full_name')
        .eq('id', userId)
        .maybeSingle();

    if (response == null) return true;
    final name = response['full_name'] as String?;
    return name == null || name.trim().isEmpty;
  } catch (_) {
    return true;
  }
}

class AppRoutes {
  static const String auth = '/auth';
  static const String onboardingWelcome = '/onboarding-welcome';
  static const String onboardingProfile = '/onboarding-profile';
  static const String dashboard = '/dashboard';
  static const String mockTests = '/mock-tests';
  static const String feed = '/feed';
  static const String focusSession = '/focus-session';
  static const String examPrediction = '/exam-prediction';
  static const String profile = '/profile';
  static const String settings = '/settings';
  static const String pyqUpload = '/pyq-upload';
  static const String colleges = '/colleges';
  static const String analytics = '/analytics';
  static const String syllabus = '/syllabus';
  static const String subjects = '/subjects';
  static const String myTopics = '/subjects/topics';
  static const String placementPrep = '/placement';
  static const String placementTrack = '/placement/track';
  static const String levelCheck = '/placement/level-check';
  static const String knowledgeTree = '/knowledge-tree';
  static const String novaChat = '/nova-chat';
  static const String mathGame = '/math-game';
  static const String studyHours = '/study-hours';
  static const String supportUs = '/support-us';

  /// Read-only: what usually comes next at the student's college.
  static const String roadAhead = '/road-ahead';

  /// Full-screen streak animation, opened after the first task of the day.
  static const String streak = '/streak';

  /// Debug-only (registered only when kDebugMode is true).
  static const String animationPlayground = '/dev/animation-playground';

  /// Debug-only, like [animationPlayground].
  static const String notFoundAnimation = '/dev/404-animation';

  /// Debug-only preview of uploaded Rive animations.
  static const String rivePreview = '/dev/rive-preview';
}

final goRouterProvider = GoRouter(
  initialLocation: AppRoutes.onboardingWelcome,
  refreshListenable: GoRouterRefreshStream(
    Supabase.instance.client.auth.onAuthStateChange,
  ),
  redirect: (context, state) async {
    final session = Supabase.instance.client.auth.currentSession;
    final location = state.matchedLocation;
    final isPublicRoute =
        location == AppRoutes.onboardingWelcome || location == AppRoutes.auth;

    if (session == null) {
      if (!isPublicRoute) return AppRoutes.onboardingWelcome;
      return null;
    }

    if (isPublicRoute) {
      final isNew = await _isNewUser(session.user.id);
      if (isNew) {
        return AppRoutes.onboardingProfile;
      } else {
        return AppRoutes.dashboard;
      }
    }

    return null;
  },
  observers: [routeObserver],
  errorBuilder: (_, _) => const ErrorView(
    code: '404',
    title: 'Page not found',
    message: "The page you're looking for doesn't exist.",
  ),
  routes: [
    // Developer Menu preserved for testing
    GoRoute(path: '/', builder: (_, _) => const _DevMenu()),

    // Central persistent application shell with floating navigation dock
    // Tabs sit side by side in a PageView, so they can be swiped between.
    StatefulShellRoute(
      builder: (context, state, navigationShell) {
        return AppShell(navigationShell: navigationShell);
      },
      navigatorContainerBuilder: swipeTabsContainer,
      branches: [
        // Tab 0: Home / Dashboard
        TabBranch(
          routes: [
            GoRoute(
              path: AppRoutes.dashboard,
              builder: (_, _) => const DashboardPage(),
            ),
          ],
        ),
        // Tab 1: Practice / Mock Tests
        TabBranch(
          routes: [
            GoRoute(
              path: AppRoutes.mockTests,
              builder: (_, _) => const MockTestPage(),
            ),
          ],
        ),
        // Tab 2: Nova AI Assistant
        TabBranch(
          routes: [
            GoRoute(
              path: AppRoutes.novaChat,
              builder: (_, _) => const NovaChatPage(),
            ),
          ],
        ),
        // Tab 3: Campus Feed
        TabBranch(
          routes: [
            GoRoute(path: AppRoutes.feed, builder: (_, _) => const FeedPage()),
          ],
        ),
        // Tab 4: Profile
        TabBranch(
          routes: [
            GoRoute(
              path: AppRoutes.profile,
              builder: (_, _) => const ProfilePage(),
            ),
          ],
        ),
      ],
    ),

    // Public Authentication & Onboarding Routes
    GoRoute(
      path: AppRoutes.auth,
      pageBuilder: (context, state) {
        final extra = state.extra;
        final mode = extra is AuthMode ? extra : AuthMode.login;
        return CustomTransitionPage(
          key: state.pageKey,
          child: AuthScreen(initialMode: mode),
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          transitionsBuilder: (context, animation, secondaryAnimation, child) =>
              child,
        );
      },
    ),
    GoRoute(
      path: AppRoutes.onboardingWelcome,
      builder: (_, _) => const OnboardingWelcomePage(),
    ),
    GoRoute(
      path: AppRoutes.onboardingProfile,
      builder: (_, _) => const OnboardingProfilePage(),
    ),

    // Full-Screen Dedicated Feature Flows
    GoRoute(
      path: AppRoutes.focusSession,
      builder: (_, state) {
        final extra = state.extra;
        return FocusTimerPage(
          initialDuration: extra is FocusTaskArgs
              ? extra.duration
              : extra is Duration
              ? extra
              : null,
          taskId: extra is FocusTaskArgs ? extra.taskId : null,
        );
      },
    ),
    GoRoute(
      path: AppRoutes.streak,
      builder: (_, _) => const StreakAnimationPage(),
    ),
    GoRoute(path: AppRoutes.mathGame, builder: (_, _) => const MathGamePage()),
    GoRoute(
      path: AppRoutes.roadAhead,
      // No animations on this screen, its route included.
      pageBuilder: (_, state) =>
          NoTransitionPage(key: state.pageKey, child: const RoadAheadPage()),
    ),
    GoRoute(path: AppRoutes.settings, builder: (_, _) => const SettingsPage()),
    GoRoute(
      path: AppRoutes.supportUs,
      builder: (_, _) => const SupportUsPage(),
    ),
    GoRoute(path: AppRoutes.subjects, builder: (_, _) => const SubjectsPage()),
    GoRoute(
      path: AppRoutes.myTopics,
      // The subject comes from its card; without it there is nothing to show.
      builder: (_, state) => switch (state.extra) {
        final SubjectEntity subject => MyTopicsPage(subject: subject),
        _ => const ErrorView(
          code: '404',
          title: 'Topics not found',
          message: 'Open My topics from a subject card.',
        ),
      },
    ),
    GoRoute(
      path: AppRoutes.placementPrep,
      builder: (_, _) => const PlacementPrepPage(),
    ),
    GoRoute(
      path: AppRoutes.placementTrack,
      // The track id comes from its card; without it there is nothing to show.
      builder: (_, state) => switch (state.extra) {
        final String track => TrackPage(track: track),
        _ => const ErrorView(
          code: '404',
          title: 'Track not found',
          message: 'Open a track from Placement prep.',
        ),
      },
    ),
    GoRoute(
      path: AppRoutes.levelCheck,
      builder: (_, _) => const LevelCheckPage(),
    ),
    GoRoute(
      path: AppRoutes.studyHours,
      builder: (_, _) => const StudyHoursPage(),
    ),
    GoRoute(
      path: AppRoutes.examPrediction,
      builder: (_, _) => const ExamPredictionPage(),
    ),
    GoRoute(
      path: AppRoutes.pyqUpload,
      builder: (_, _) => const PyqUploadPage(),
    ),
    GoRoute(
      path: AppRoutes.knowledgeTree,
      builder: (_, _) => const KnowledgeTreeBackground(
        modelPath: 'assets/models/knowledge_tree.glb',
      ),
    ),

    // Developer-only tools: never registered in profile/release builds.
    if (kDebugMode) ...[
      GoRoute(
        path: AppRoutes.animationPlayground,
        builder: (_, _) => const StreakAnimationPage(),
      ),
      GoRoute(
        path: AppRoutes.notFoundAnimation,
        builder: (_, _) => const NotFoundAnimationPage(),
      ),
      GoRoute(
        path: AppRoutes.rivePreview,
        builder: (_, _) => const RivePreviewPage(),
      ),
    ],

    // Unimplemented skeleton routes (preserved untouched)
    GoRoute(
      path: AppRoutes.analytics,
      builder: (_, _) => const AnalyticsPage(),
    ),
    GoRoute(path: AppRoutes.colleges, builder: (_, _) => const CollegesPage()),
    GoRoute(path: AppRoutes.syllabus, builder: (_, _) => const SplashScreen()),
  ],
);

class _DevMenu extends StatelessWidget {
  const _DevMenu();

  static const _pages = [
    ('Matiks Mental Math Game (Dev)', AppRoutes.mathGame),
    ('Nova AI Chat Window (Dev)', AppRoutes.novaChat),
    ('Onboarding Welcome', AppRoutes.onboardingWelcome),
    ('Onboarding', AppRoutes.onboardingProfile),
    ('Auth', AppRoutes.auth),
    ('Dashboard', AppRoutes.dashboard),
    ('Analytics', AppRoutes.analytics),
    ('Colleges', AppRoutes.colleges),
    ('Exam Prediction', AppRoutes.examPrediction),
    ('Mock Tests', AppRoutes.mockTests),
    ('Profile', AppRoutes.profile),
    ('Settings', AppRoutes.settings),
    ('PYQ Upload', AppRoutes.pyqUpload),
    ('Subjects', AppRoutes.subjects),
    ('Syllabus', AppRoutes.syllabus),
    ('Feed', AppRoutes.feed),
    ('Focus Session', AppRoutes.focusSession),
    ('Knowledge Tree', AppRoutes.knowledgeTree),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Nova – Dev Menu'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: _pages.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, i) {
          final (label, route) = _pages[i];
          return ListTile(
            title: Text(label),
            trailing: const Icon(Icons.arrow_forward_ios, size: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: Colors.grey.shade300),
            ),
            onTap: () => context.push(route),
          );
        },
      ),
    );
  }
}
