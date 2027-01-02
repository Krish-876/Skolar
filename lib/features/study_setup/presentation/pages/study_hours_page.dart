import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart'
    show placementForecastProvider;
import 'package:Skolar/core/loading/loading_screen.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart'
    show progressStatsProvider;
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart'
    show ChunkyButton;
import 'package:Skolar/shared/providers/global_providers.dart';

import '../../domain/entities/study_setup.dart';
import '../providers/study_setup_provider.dart';
import '../widgets/week_minutes_editor.dart';
import 'package:Skolar/core/widgets/app_loader.dart';

class StudyHoursPage extends ConsumerStatefulWidget {
  const StudyHoursPage({super.key});

  @override
  ConsumerState<StudyHoursPage> createState() => _StudyHoursPageState();
}

class _StudyHoursPageState extends ConsumerState<StudyHoursPage> {
  WeekMinutes? _edited;
  bool _saving = false;
  String? _error;

  Future<void> _save(WeekMinutes minutes) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final result = await ref
        .read(studySetupRepositoryProvider)
        .saveStudyMinutes(minutes);
    if (!mounted) return;
    result.fold(
      (failure) => setState(() {
        _saving = false;
        _error = failure.message;
      }),
      (_) {
        ref.invalidate(studyMinutesProvider);
        ref.invalidate(hoursPromptProvider);
        ref.invalidate(placementForecastProvider); // hours set aside
        ref.invalidate(progressStatsProvider); // rest days affect the streak
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).maybePop();
        setState(() => _saving = false);
        messenger.showSnackBar(
          const SnackBar(content: Text('Study hours saved')),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final saved = ref.watch(studyMinutesProvider);
    final capacity = ref.watch(userProvider.select((u) => u.studyCapacity));
    final text = GoogleFonts.googleSans(color: Colors.white70, fontSize: 14);
    // Until the saved hours arrive, only the loading animation.
    if (saved.isFirstLoad) return const LoadingScreen();

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: Text(
          'Study hours',
          style: GoogleFonts.googleSans(
            color: Colors.white,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
      body: SafeArea(
        child: saved.when(
          loading: () => const FullPageLoader(),
          // Never offer the editor when we could not read what is saved:
          // saving a guess would overwrite it.
          error: (_, _) => Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Could not load your study hours.', style: text),
                TextButton(
                  onPressed: () => ref.invalidate(studyMinutesProvider),
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
          data: (stored) {
            final minutes = _edited ?? stored ?? prefillMinutes(capacity);
            return ListView(
              padding: const EdgeInsets.all(AppTheme.lg),
              children: [
                Text(
                  stored == null
                      ? 'This is a starting guess from your study pace. Edit it to match your real week.'
                      : 'How long can you study on each day?',
                  textAlign: TextAlign.center,
                  style: text,
                ),
                const SizedBox(height: AppTheme.md),
                WeekMinutesEditor(
                  minutes: minutes,
                  onChanged: (v) => setState(() => _edited = v),
                ),
                if (_error != null) ...[
                  const SizedBox(height: AppTheme.md),
                  Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: text.copyWith(color: AppTheme.wishlist),
                  ),
                ],
                const SizedBox(height: AppTheme.lg),
                ChunkyButton(
                  label: _saving ? 'Saving...' : 'Save',
                  onTap: _saving ? null : () => _save(minutes),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
