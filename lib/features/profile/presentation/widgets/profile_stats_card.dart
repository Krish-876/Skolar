import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/streak_flame.dart';
import 'package:Skolar/features/profile/domain/cgpa_target.dart';
import 'package:Skolar/features/profile/presentation/providers/cgpa_target_provider.dart';
import 'package:Skolar/features/profile/presentation/widgets/cgpa_target_card.dart';
import 'package:Skolar/features/profile/presentation/widgets/profile_clock_icon.dart';
import 'package:Skolar/features/profile/presentation/widgets/profile_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Streak, the CGPA goal and hours this week in one row on the page
/// background. Tapping the goal opens the CGPA target sheet.
class ProfileStatsCard extends ConsumerWidget {
  const ProfileStatsCard({super.key});

  Future<void> _editCgpaTarget(
    BuildContext context,
    WidgetRef ref,
    CgpaCardData? data,
  ) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CgpaTargetSheet(
        repository: ref.read(cgpaTargetRepositoryProvider),
        initial: data?.target,
        semesterCredits: data?.semesterCredits,
      ),
    );
    if (saved == true) ref.invalidate(cgpaCardProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(progressStatsProvider).valueOrNull;
    final cgpaData = ref.watch(cgpaCardProvider).valueOrNull;
    final cgpaTarget = cgpaData?.target;

    final streakValue = stats == null ? '—' : '${stats.currentStreak}';
    final weekValue = stats == null
        ? '—'
        : '${stats.hoursThisWeek.toStringAsFixed(1)}h';
    final goalValue = cgpaTarget == null
        ? '—'
        : formatHundredths((cgpaTarget.targetCgpa * 100).round());

    // No card: the stats sit straight on the page background.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      child: Row(
        children: [
          _StatItem(
            leading: StreakFlame(
              assetPath: ref.watch(streakFlameAssetProvider),
              size: 22,
            ),
            value: streakValue,
            label: 'Streak',
          ),
          _StatItem(
            value: goalValue,
            label: 'CGPA goal',
            showEdit: true,
            onTap: () => _editCgpaTarget(context, ref, cgpaData),
          ),
          _StatItem(
            leading: const ProfileClockIcon(
              size: 17,
              fallback: Icon(
                Icons.timer_outlined,
                color: ProfileStyle.text,
                size: 17,
              ),
            ),
            value: weekValue,
            label: 'This week',
          ),
        ],
      ),
    );
  }
}

class _StatItem extends StatelessWidget {
  /// Shown before the value; none for the CGPA goal.
  final Widget? leading;
  final String value;
  final String label;
  final bool showEdit;
  final VoidCallback? onTap;

  const _StatItem({
    this.leading,
    required this.value,
    required this.label,
    this.showEdit = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 24,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (leading case final leading?) ...[
                  leading,
                  const SizedBox(width: 4),
                ],
                Flexible(
                  child: Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'GoogleSans',
                      color: ProfileStyle.text,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (showEdit) ...[
                  const SizedBox(width: 4),
                  const Icon(
                    Icons.edit_outlined,
                    color: ProfileStyle.secondary,
                    size: 13,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontFamily: 'GoogleSans',
              color: ProfileStyle.secondary,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );

    if (onTap == null) return Expanded(child: content);
    return Expanded(
      child: InkWell(
        key: const Key('profile-edit-cgpa-goal'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        child: content,
      ),
    );
  }
}
