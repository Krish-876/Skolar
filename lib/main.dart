import 'package:Skolar/core/config/config_error_app.dart';
import 'package:Skolar/core/config/environment.dart';
import 'package:Skolar/core/loading/loading_overlay.dart';
import 'package:Skolar/core/notifications/app_notifications.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/deadline_reminders/deadline_reminders.dart';
import 'package:Skolar/features/placement_warnings/data/holiday_status.dart';
import 'package:Skolar/features/placement_warnings/placement_warnings.dart';
import 'package:Skolar/features/study_setup/data/datasources/study_setup_datasource.dart';
import 'package:Skolar/features/study_setup/data/datasources/upcoming_events_cache.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

final RouteObserver<ModalRoute<void>> routeObserver =
    RouteObserver<ModalRoute<void>>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // A staging or production build without https server URLs stops here and
  // says why (see Environment and DEPLOY.md).
  final configError = Environment.configurationError();
  if (configError != null) {
    debugPrint(configError);
    runApp(ConfigErrorApp(message: configError));
    return;
  }

  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  await Supabase.initialize(
    url: 'https://nohxpwqlqdwqwptuvzyf.supabase.co',
    anonKey:
        'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Im5vaHhwd3FscWR3cXdwdHV2enlmIiwicm9sZSI6ImFub24iLCJpYXQiOjE3Nzk3Nzk2NTcsImV4cCI6MjA5NTM1NTY1N30.eKdk942COAvD7368xtGYN3I06H0TvX0-60s8p6lKHiw',
    authOptions: const FlutterAuthClientOptions(
      authFlowType: AuthFlowType.pkce,
    ),
  );

  clearSavedEventsOnSignOut(Supabase.instance.client.auth.onAuthStateChange);

  // Tapping a reminder opens the home page.
  AppNotifications.instance.onOpenHome = () {
    if (Supabase.instance.client.auth.currentSession != null) {
      goRouterProvider.go(AppRoutes.dashboard);
    }
  };
  final gates = StudySetupSupabaseDataSource(Supabase.instance.client);
  final reminders = DeadlineReminders(
    loadGates: gates.getOpenGates,
    isSignedIn: () => gates.userId != null,
  );
  syncRemindersWithAuth(
    Supabase.instance.client.auth.onAuthStateChange,
    reminders,
  );
  final placementWarnings = PlacementWarnings(
    currentUserId: () => Supabase.instance.client.auth.currentUser?.id,
    loadHolidayWithoutPrep: (userId) =>
        loadHolidayWithoutPrep(Supabase.instance.client, userId),
    remindersEnabled: reminders.enabled,
    askPermissionOnce: reminders.askPermissionOnce,
  );
  reminders.onEnabledChanged = placementWarnings.recompute;
  syncPlacementWarningsWithAuth(
    Supabase.instance.client.auth.onAuthStateChange,
    placementWarnings,
  );
  // Coming back to the app counts as opening it.
  AppLifecycleListener(onResume: placementWarnings.recompute);

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarContrastEnforced: false,
    ),
  );

  runApp(
    ProviderScope(
      overrides: [
        deadlineRemindersProvider.overrideWithValue(reminders),
        placementWarningsProvider.overrideWithValue(placementWarnings),
      ],
      child: const NovaApp(),
    ),
  );
  WidgetsBinding.instance.addPostFrameCallback(
    (_) => AppNotifications.instance.openHomeIfLaunchedFromNotification(),
  );
}

class NovaApp extends ConsumerWidget {
  const NovaApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp.router(
      routerConfig: goRouterProvider,
      title: 'Skolar',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: AppTheme.pureBlack,
        canvasColor: AppTheme.pureBlack,
        colorScheme: const ColorScheme.dark(
          primary: AppTheme.accent,
          onPrimary: AppTheme.onPrimary,
          surface: AppTheme.pureBlack,
          onSurface: AppTheme.textPrimary,
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: AppTheme.accent,
            textStyle: const TextStyle(fontFamily: 'GoogleSans'),
          ),
        ),
        useMaterial3: true,
      ),
      builder: (context, child) => LoadingOverlay(child: child!),
    );
  }
}
