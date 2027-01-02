import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/routing/app_shell.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/holiday/presentation/providers/holiday_providers.dart';
import 'package:Skolar/features/holiday/presentation/widgets/holiday_mode_card.dart';
import 'package:Skolar/features/profile/presentation/providers/cgpa_target_provider.dart';
import 'package:Skolar/features/profile/presentation/providers/profile_provider.dart';
import 'package:Skolar/features/profile/presentation/widgets/about_you_card.dart';
import 'package:Skolar/features/profile/presentation/widgets/profile_avatar.dart';
import 'package:Skolar/features/profile/presentation/widgets/profile_list.dart';
import 'package:Skolar/features/profile/presentation/widgets/profile_stats_card.dart';
import 'package:Skolar/shared/models/user_model.dart';
import 'package:Skolar/shared/providers/global_providers.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// The Profile tab: who the student is, their stats, what they told us
/// during onboarding, ways into their path, and Settings.
class ProfilePage extends ConsumerWidget {
  const ProfilePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(userProvider);
    final detailsAsync = ref.watch(profileDetailsProvider);
    final padding = MediaQuery.paddingOf(context);

    final children = <Widget>[
      const _Header(),
      const SizedBox(height: 18),
      _ProfileCard(user: user),
      const SizedBox(height: 12),
      const ProfileStatsCard(),
      const ProfileSectionHeading('Your path'),
      ProfileGroupCard(
        children: [
          ProfileRow(
            key: const Key('profile-road-ahead'),
            icon: Icons.route_outlined,
            label: 'Road ahead',
            onTap: () => context.push(AppRoutes.roadAhead),
          ),
          ProfileRow(
            key: const Key('profile-semester-records'),
            icon: Icons.history_edu_outlined,
            label: 'Semester records',
            onTap: () => context.push(AppRoutes.subjects),
          ),
        ],
      ),
      const SizedBox(height: 12),
      // A bare row, no card behind it.
      Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(ProfileStyle.radius),
        clipBehavior: Clip.antiAlias,
        child: ProfileRow(
          key: const Key('profile-open-settings'),
          icon: Icons.settings_outlined,
          label: 'Settings',
          onTap: () => context.push(AppRoutes.settings),
        ),
      ),
      // Debug builds only until holiday mode has been tried on a phone.
      if (kDebugMode) ...[const SizedBox(height: 12), const HolidayModeCard()],
      const ProfileSectionHeading('About you'),
      detailsAsync.when(
        data: (details) => AboutYouCard(
          user: user,
          endgame: details.endgame,
          prepStyle: details.prepStyle,
          interests: details.careerInterests,
        ),
        loading: () => const ProfileLoadingCard(height: 280),
        error: (_, _) => AboutYouCard(
          user: user,
          onRetry: () => ref.invalidate(profileDetailsProvider),
        ),
      ),
    ];

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
      ),
      child: Scaffold(
        // Plain black, like the Dashboard.
        backgroundColor: AppTheme.pureBlack,
        body: RefreshIndicator(
          edgeOffset: padding.top,
          color: ProfileStyle.text,
          backgroundColor: AppTheme.white,
          onRefresh: () async {
            await ref.read(userProvider.notifier).refresh();
            ref.invalidate(progressStatsProvider);
            ref.invalidate(profileDetailsProvider);
            ref.invalidate(currentHolidayProvider);
            ref.invalidate(cgpaCardProvider);
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            // Room at the bottom so the floating nav never covers a row.
            padding: EdgeInsets.fromLTRB(
              16,
              padding.top + 10,
              16,
              kDockInset + padding.bottom + 24,
            ),
            children: children,
          ),
        ),
      ),
    );
  }
}

/// "Profile" centred.
class _Header extends StatelessWidget {
  const _Header();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      height: 44,
      child: Center(
        child: Text(
          'Profile',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: 'GoogleSans',
            color: AppTheme.white,
            fontSize: 20,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// Avatar, name, plan badge and "ID · campus", on the page background.
class _ProfileCard extends StatelessWidget {
  final UserModel user;
  const _ProfileCard({required this.user});

  @override
  Widget build(BuildContext context) {
    final campus = formatCampus(user.college);
    final subtitle = user.rollNumber.isNotEmpty
        ? '${user.rollNumber} · $campus'
        : campus;

    // No card around it, like the stats row below.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Row(
        children: [
          ProfileAvatar(user: user, size: 56),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        user.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontFamily: 'GoogleSans',
                          color: ProfileStyle.text,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _PlanBadge(plan: user.plan),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: 'GoogleSans',
                    color: ProfileStyle.secondary,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PlanBadge extends StatelessWidget {
  final String plan;

  const _PlanBadge({required this.plan});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: AppTheme.accent.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        plan.toUpperCase(),
        style: const TextStyle(
          fontFamily: 'GoogleSans',
          color: AppTheme.accent,
          fontSize: 10,
          fontWeight: FontWeight.bold,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}
