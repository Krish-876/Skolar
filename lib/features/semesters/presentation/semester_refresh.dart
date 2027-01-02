import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart'
    show placementForecastProvider;
import 'package:Skolar/features/profile/presentation/providers/cgpa_target_provider.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';
import 'package:Skolar/features/subjects/presentation/providers/subjects_provider.dart';
import 'package:Skolar/shared/providers/global_providers.dart';

import 'providers/semester_providers.dart';

/// Reloads everything that depends on the open semester, after a close,
/// reopen or a change of dates, credits or result.
Future<void> refreshAfterSemesterChange(WidgetRef ref) async {
  ref.invalidate(semestersProvider);
  ref.invalidate(semesterStatusProvider);
  ref.invalidate(openSemesterExamsAheadProvider);
  ref.invalidate(subjectsProvider);
  ref.invalidate(upcomingEventsProvider);
  ref.invalidate(progressStatsProvider);
  ref.invalidate(userSubjectOptionsProvider);
  ref.invalidate(cgpaCardProvider);
  ref.invalidate(placementForecastProvider); // gate dates and CGPA
  ref.invalidate(hoursPromptProvider);
  // Nova tasks of the old subjects were dropped: reload today's plan.
  // Only what is already loaded; the rest loads fresh when first shown.
  await Future.wait([
    if (ref.exists(dashboardPlanProvider))
      ref.read(dashboardPlanProvider.notifier).refresh().catchError((_) {}),
    if (ref.exists(userProvider))
      ref.read(userProvider.notifier).refresh().catchError((_) {}),
  ]);
}
