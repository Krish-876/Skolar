import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/app_loader.dart';
import 'package:Skolar/features/profile/presentation/providers/cgpa_target_provider.dart';
import 'package:Skolar/features/profile/presentation/providers/profile_provider.dart';
import 'package:Skolar/features/profile/presentation/widgets/cgpa_target_card.dart';
import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';
import 'package:Skolar/features/semesters/presentation/widgets/semester_profile_card.dart';
import 'package:Skolar/shared/components/framed_avatar.dart';
import 'package:Skolar/shared/models/user_model.dart';
import 'package:Skolar/shared/providers/global_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class ProfilePage extends ConsumerWidget {
  const ProfilePage({super.key});

  void _showSignOutDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: AppTheme.white.withValues(alpha: 0.08)),
        ),
        title: const Text(
          'Sign Out',
          style: TextStyle(
            fontFamily: 'GoogleSans',
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: const Text(
          'Are you sure you want to sign out of your account?',
          style: TextStyle(
            fontFamily: 'GoogleSans',
            color: AppTheme.textMuted,
            fontSize: 14,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text(
              'Cancel',
              style: TextStyle(
                fontFamily: 'GoogleSans',
                color: AppTheme.textMuted,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await Supabase.instance.client.auth.signOut();
              if (context.mounted) context.go(AppRoutes.onboardingWelcome);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.wishlist,
              foregroundColor: AppTheme.onPrimary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: const Text(
              'Sign Out',
              style: TextStyle(
                fontFamily: 'GoogleSans',
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(userProvider);
    final detailsAsync = ref.watch(profileDetailsProvider);

    final sections = <Widget>[
      // 1. Identity & Avatar Header
      _ProfileSectionAnim(index: 0, child: _UserHeaderCard(user: user)),
      // 2. Academic Setup Card
      _ProfileSectionAnim(index: 1, child: _AcademicCard(user: user)),
      // 2a. Semester: the open one, end it, reopen the last one
      const _ProfileSectionAnim(index: 1, child: SemesterProfileCard()),
      // 2b. CGPA target
      const _ProfileSectionAnim(index: 2, child: CgpaTargetCard()),
      // 3. Study Capacity & Prep Style Card
      _ProfileSectionAnim(
        index: 2,
        child: detailsAsync.when(
          data: (details) => _StrategyCard(
            user: user,
            endgame: details.endgame,
            prepStyle: details.prepStyle,
          ),
          loading: () => const _LoadingCard(height: 160),
          error: (_, _) => _StrategyCard(user: user),
        ),
      ),
      // 4. Career Interests Card
      _ProfileSectionAnim(
        index: 3,
        child: detailsAsync.when(
          data: (details) => _InterestsCard(interests: details.careerInterests),
          loading: () => const _LoadingCard(height: 120),
          error: (_, _) => const _InterestsCard(interests: []),
        ),
      ),
      // 5. Account & Quick Actions
      _ProfileSectionAnim(
        index: 4,
        child: _AccountActionsCard(
          user: user,
          onSignOut: () => _showSignOutDialog(context),
        ),
      ),
    ];

    return Scaffold(
      backgroundColor: AppTheme.pureBlack,
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          color: AppTheme.accent,
          backgroundColor: AppTheme.surface,
          onRefresh: () async {
            await ref.read(userProvider.notifier).refresh();
            ref.invalidate(profileDetailsProvider);
            ref.invalidate(cgpaCardProvider);
            ref.invalidate(semestersProvider);
          },
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: [
              SliverToBoxAdapter(
                child: _ProfileHeader(
                  onSignOut: () => _showSignOutDialog(context),
                ),
              ),
              for (final section in sections)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                    child: RepaintBoundary(child: section),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 96)),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Header (mirrors DashboardHeader spacing and styling)
// ─────────────────────────────────────────────────────────────────────────────

class _ProfileHeader extends StatelessWidget {
  final VoidCallback onSignOut;

  const _ProfileHeader({required this.onSignOut});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 14),
      child: Row(
        children: [
          const Expanded(
            child: Text(
              'My Profile',
              style: TextStyle(
                fontFamily: 'GoogleSans',
                color: AppTheme.textPrimary,
                fontSize: 22,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              border: Border.all(
                color: AppTheme.white.withValues(alpha: 0.08),
                width: 1,
              ),
            ),
            child: IconButton(
              padding: EdgeInsets.zero,
              icon: const Icon(
                Icons.logout_rounded,
                color: AppTheme.textMuted,
                size: 18,
              ),
              tooltip: 'Sign Out',
              onPressed: onSignOut,
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Staggered Entrance Animation Wrapper
// ─────────────────────────────────────────────────────────────────────────────

class _ProfileSectionAnim extends StatelessWidget {
  final int index;
  final Widget child;

  const _ProfileSectionAnim({required this.index, required this.child});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: Duration(milliseconds: 360 + (index * 70)),
      curve: Curves.easeOutCubic,
      builder: (_, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(
          offset: Offset(0, 18 * (1 - v)),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Loading Placeholder Card
// ─────────────────────────────────────────────────────────────────────────────

class _LoadingCard extends StatelessWidget {
  final double height;
  const _LoadingCard({required this.height});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      child: SizedBox(
        width: double.infinity,
        height: height,
        child: const Center(child: AppLoader(size: 24)),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 1. User Header Card
// ─────────────────────────────────────────────────────────────────────────────

class _UserHeaderCard extends StatelessWidget {
  final UserModel user;

  const _UserHeaderCard({required this.user});

  String _formatCampus(String college) {
    final lc = college.toLowerCase();
    if (lc.contains('hyderabad') || lc == 'bphc') return 'Hyderabad Campus';
    if (lc.contains('goa') || lc == 'bpgc') return 'Goa Campus';
    return 'Pilani Campus';
  }

  @override
  Widget build(BuildContext context) {
    final campus = _formatCampus(user.college);
    final initial = user.name.isNotEmpty ? user.name[0].toUpperCase() : 'S';

    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.md),
        child: Row(
          children: [
            // Avatar circle matching DashboardHeader framing
            Container(
              width: 72,
              height: 72,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppTheme.surfaceLight,
                border: Border.all(
                  color: AppTheme.accentPurple.withValues(alpha: 0.35),
                  width: 1.5,
                ),
              ),
              alignment: Alignment.center,
              child:
                  (user.avatarData != null &&
                      user.avatarData!.trim().isNotEmpty)
                  ? FramedAvatar(
                      size: 72,
                      backgroundColor: AppTheme.surfaceLight,
                      svgString: user.avatarData!,
                    )
                  : Text(
                      initial,
                      style: const TextStyle(
                        fontFamily: 'GoogleSans',
                        color: AppTheme.accentPurple,
                        fontSize: 28,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
            ),
            const SizedBox(width: 18),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          user.name,
                          style: const TextStyle(
                            fontFamily: 'GoogleSans',
                            color: AppTheme.textPrimary,
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: AppTheme.accent.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Text(
                          user.plan.toUpperCase(),
                          style: const TextStyle(
                            fontFamily: 'GoogleSans',
                            color: AppTheme.accent,
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.6,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (user.rollNumber.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      user.rollNumber,
                      style: const TextStyle(
                        fontFamily: 'GoogleSans',
                        color: AppTheme.textSecondary,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Icon(
                        Icons.location_on_rounded,
                        color: AppTheme.accentPurple,
                        size: 14,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        campus,
                        style: const TextStyle(
                          fontFamily: 'GoogleSans',
                          color: AppTheme.textMuted,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 2. Academic Card
// ─────────────────────────────────────────────────────────────────────────────

class _AcademicCard extends StatelessWidget {
  final UserModel user;

  const _AcademicCard({required this.user});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(
                  Icons.school_rounded,
                  color: AppTheme.accentPurple,
                  size: 20,
                ),
                SizedBox(width: AppTheme.sm),
                Text(
                  'Academic Details',
                  style: TextStyle(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _InfoRow(
              icon: Icons.account_balance_rounded,
              label: 'Branch',
              value: user.branch ?? 'Not specified',
            ),
            if (user.dualBranch != null && user.dualBranch!.isNotEmpty) ...[
              const SizedBox(height: 12),
              _InfoRow(
                icon: Icons.menu_book_rounded,
                label: 'MSc Dual Branch',
                value: user.dualBranch!,
              ),
            ],
            // Year and semester come from the open semester (see the Semester
            // card); the users columns are only kept in step for older readers.
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 3. Strategy & Pace Card
// ─────────────────────────────────────────────────────────────────────────────

class _StrategyCard extends StatelessWidget {
  final UserModel user;
  final String? endgame;
  final String? prepStyle;

  const _StrategyCard({required this.user, this.endgame, this.prepStyle});

  String _hoursForPace(String? pace) {
    switch (pace) {
      case 'Light':
        return '5 – 10 hrs / week';
      case 'Normal':
        return '15 – 25 hrs / week';
      case 'Packed':
        return '30+ hrs / week';
      default:
        return '15 – 25 hrs / week';
    }
  }

  @override
  Widget build(BuildContext context) {
    final capacity = user.studyCapacity ?? 'Normal';
    final hours = _hoursForPace(capacity);

    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(
                  Icons.bolt_outlined,
                  color: AppTheme.accentPurple,
                  size: 20,
                ),
                SizedBox(width: AppTheme.sm),
                Text(
                  'Study Strategy',
                  style: TextStyle(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                const Icon(
                  Icons.speed_rounded,
                  color: AppTheme.textMuted,
                  size: 16,
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Study Pace',
                    style: TextStyle(
                      fontFamily: 'GoogleSans',
                      color: AppTheme.textMuted,
                      fontSize: 13,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: AppTheme.accent.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    '$capacity Pace ($hours)',
                    style: const TextStyle(
                      fontFamily: 'GoogleSans',
                      color: AppTheme.accent,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            if (endgame != null && endgame!.isNotEmpty) ...[
              const SizedBox(height: 12),
              _InfoRow(
                icon: Icons.track_changes_rounded,
                label: 'Endgame Goal',
                value: endgame!,
              ),
            ],
            if (prepStyle != null && prepStyle!.isNotEmpty) ...[
              const SizedBox(height: 12),
              _InfoRow(
                icon: Icons.psychology_rounded,
                label: 'Exam Prep Style',
                value: prepStyle!,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 4. Career Interests Card
// ─────────────────────────────────────────────────────────────────────────────

class _InterestsCard extends StatelessWidget {
  final List<String> interests;

  const _InterestsCard({required this.interests});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(
                  Icons.work_outline_rounded,
                  color: AppTheme.accentPurple,
                  size: 20,
                ),
                SizedBox(width: AppTheme.sm),
                Text(
                  'Career Interests',
                  style: TextStyle(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            interests.isEmpty
                ? const Text(
                    'No career interests selected yet.',
                    style: TextStyle(
                      fontFamily: 'GoogleSans',
                      color: AppTheme.textMuted,
                      fontSize: 13,
                    ),
                  )
                : Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: interests.map((interest) {
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: AppTheme.accent.withValues(alpha: 0.35),
                            width: 1.0,
                          ),
                        ),
                        child: Text(
                          interest,
                          style: const TextStyle(
                            fontFamily: 'GoogleSans',
                            color: AppTheme.accent,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      );
                    }).toList(),
                  ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 5. Account & Actions Card
// ─────────────────────────────────────────────────────────────────────────────

class _AccountActionsCard extends StatelessWidget {
  final UserModel user;
  final VoidCallback onSignOut;

  const _AccountActionsCard({required this.user, required this.onSignOut});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(
                  Icons.settings_outlined,
                  color: AppTheme.accentPurple,
                  size: 20,
                ),
                SizedBox(width: AppTheme.sm),
                Text(
                  'Account Settings',
                  style: TextStyle(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _InfoRow(
              icon: Icons.mail_outline_rounded,
              label: 'Email',
              value: user.email.isNotEmpty ? user.email : 'Not set',
            ),
            const SizedBox(height: 18),
            Divider(color: AppTheme.white.withValues(alpha: 0.08), height: 1),
            const SizedBox(height: 6),

            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(
                Icons.schedule_rounded,
                color: AppTheme.textMuted,
              ),
              title: const Text(
                'Weekly study hours',
                style: TextStyle(
                  fontFamily: 'GoogleSans',
                  color: AppTheme.textPrimary,
                  fontSize: 14,
                ),
              ),
              trailing: const Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () => context.push(AppRoutes.studyHours),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(
                Icons.event_outlined,
                color: AppTheme.textMuted,
              ),
              title: const Text(
                'Subjects & exam dates',
                style: TextStyle(
                  fontFamily: 'GoogleSans',
                  color: AppTheme.textPrimary,
                  fontSize: 14,
                ),
              ),
              trailing: const Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () => context.push(AppRoutes.subjects),
            ),
            const SizedBox(height: 10),

            // Edit / Re-run Onboarding button (mirrors Dashboard's outline button)
            Material(
              color: AppTheme.surface.withValues(alpha: 0.6),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: AppTheme.white.withValues(alpha: 0.12)),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => context.go(AppRoutes.onboardingProfile),
                child: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 14),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.edit_note_rounded,
                        color: AppTheme.textPrimary,
                        size: 18,
                      ),
                      SizedBox(width: 8),
                      Text(
                        'Update Profile & Preferences',
                        style: TextStyle(
                          fontFamily: 'GoogleSans',
                          color: AppTheme.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            const SizedBox(height: 12),

            // Sign Out button
            Material(
              color: AppTheme.wishlist.withValues(alpha: 0.12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(
                  color: AppTheme.wishlist.withValues(alpha: 0.30),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onSignOut,
                child: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 14),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.logout_rounded,
                        color: AppTheme.wishlist,
                        size: 18,
                      ),
                      SizedBox(width: 8),
                      Text(
                        'Sign Out',
                        style: TextStyle(
                          fontFamily: 'GoogleSans',
                          color: AppTheme.wishlist,
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Shared Info Row Helper
// ─────────────────────────────────────────────────────────────────────────────

class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;

  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, color: AppTheme.textMuted, size: 16),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            label,
            style: const TextStyle(
              fontFamily: 'GoogleSans',
              color: AppTheme.textMuted,
              fontSize: 13,
            ),
          ),
        ),
        Text(
          value,
          style: const TextStyle(
            fontFamily: 'GoogleSans',
            color: AppTheme.textPrimary,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
