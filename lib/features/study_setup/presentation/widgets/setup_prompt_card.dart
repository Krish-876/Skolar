import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';

import '../providers/study_setup_provider.dart';

/// A one-line nudge to set study hours; takes no space when not needed.
class SetupPromptCard extends ConsumerWidget {
  const SetupPromptCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(hoursPromptProvider).valueOrNull != true) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Material(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
        child: ListTile(
          leading: const Icon(
            Icons.edit_calendar_rounded,
            color: AppTheme.accentPurple,
          ),
          title: Text(
            'Set your study hours',
            style: GoogleFonts.googleSans(color: Colors.white, fontSize: 14),
          ),
          trailing: IconButton(
            tooltip: 'Dismiss',
            icon: const Icon(Icons.close_rounded, color: Colors.white54),
            onPressed: () => dismissHoursPrompt(ref),
          ),
          onTap: () => context.push(AppRoutes.studyHours),
        ),
      ),
    );
  }
}
