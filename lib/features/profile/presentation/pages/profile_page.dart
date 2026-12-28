import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/routing/app_shell.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/app_loader.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/streak_flame.dart';
import 'package:Skolar/features/profile/domain/cgpa_target.dart';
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
              backgroundColor: AppTheme.alertRed.withValues(alpha: 0.18),
              foregroundColor: AppTheme.alertRed,
              elevation: 0,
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
    final backdropOffset = AppShell.profileScrollOffsetOf(context);

    final topInset = MediaQuery.paddingOf(context).top;
    final sections = <Widget>[
      // Zone 2: Highlighted live status (translucent GlassCard).
      const _ProfileSectionAnim(index: 1, child: SemesterProfileCard()),

      // Zone 3: Grouped details & prep (solid borderless AppTheme.surface).
      const _SectionHeading('ACADEMICS & PREP'),
      _ProfileSectionAnim(index: 3, child: _AcademicCard(user: user)),
      _ProfileSectionAnim(
        index: 3,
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
      _ProfileSectionAnim(
        index: 4,
        child: detailsAsync.when(
          data: (details) => _InterestsCard(interests: details.careerInterests),
          loading: () => const _LoadingCard(height: 120),
          error: (_, _) => const _InterestsCard(interests: []),
        ),
      ),

      // Zone 4: Account & settings (solid borderless AppTheme.surface).
      const _SectionHeading('ACCOUNT'),
      _ProfileSectionAnim(
        index: 4,
        child: _AccountActionsCard(
          user: user,
          onSignOut: () => _showSignOutDialog(context),
        ),
      ),
    ];

    return Scaffold(
      // Transparent so AppShell's shared top purple gradient shows through and
      // persists across the swipe between Community Feed and Profile.
      backgroundColor: Colors.transparent,
      body: RefreshIndicator(
        edgeOffset: topInset,
        color: AppTheme.textPrimary,
        backgroundColor: const Color(0xFF2E1159),
        onRefresh: () async {
          await ref.read(userProvider.notifier).refresh();
          ref.invalidate(progressStatsProvider);
          ref.invalidate(profileDetailsProvider);
          ref.invalidate(cgpaCardProvider);
          ref.invalidate(semestersProvider);
        },
        child: NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (backdropOffset != null &&
                n.depth == 0 &&
                n.metrics.axis == Axis.vertical) {
              final next = n.metrics.pixels < 0 ? 0.0 : n.metrics.pixels;
              if (backdropOffset.value != next) backdropOffset.value = next;
            }
            return false;
          },
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: [
              SliverToBoxAdapter(
                child: Column(
                  children: [
                    _ProfileHero(
                      user: user,
                      topInset: topInset,
                      onSignOut: () => _showSignOutDialog(context),
                      onEdit: () => context.go(AppRoutes.onboardingProfile),
                    ),
                    const _ProfileSectionAnim(
                      index: 0,
                      child: _ProfileStatsStrip(),
                    ),
                  ],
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
// Hero Header
// ─────────────────────────────────────────────────────────────────────────────

class _ProfileHero extends StatelessWidget {
  final UserModel user;
  final double topInset;
  final VoidCallback onSignOut;
  final VoidCallback onEdit;

  const _ProfileHero({
    required this.user,
    required this.topInset,
    required this.onSignOut,
    required this.onEdit,
  });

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
    final subtitle = user.rollNumber.isNotEmpty
        ? '${user.rollNumber} · $campus'
        : campus;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(20, topInset + 14, 20, 20),
      child: Column(
        children: [
          // Top row: centered "Profile" title + subtle sign-out action
          SizedBox(
            height: 40,
            child: Stack(
              alignment: Alignment.center,
              children: [
                const Text(
                  'Profile',
                  style: TextStyle(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: AppTheme.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                    ),
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      icon: const Icon(
                        Icons.logout_rounded,
                        color: AppTheme.textPrimary,
                        size: 18,
                      ),
                      tooltip: 'Sign Out',
                      onPressed: onSignOut,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),

          // Centered avatar with floating edit pencil badge
          Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 112,
                height: 112,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [AppTheme.primary, AppTheme.accentPurpleDark],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: AppTheme.primary.withValues(alpha: 0.35),
                      blurRadius: 24,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                alignment: Alignment.center,
                child:
                    (user.avatarData != null &&
                        user.avatarData!.trim().isNotEmpty)
                    ? FramedAvatar(
                        size: 112,
                        backgroundColor: Colors.transparent,
                        svgString: user.avatarData!,
                      )
                    : Text(
                        initial,
                        style: const TextStyle(
                          fontFamily: 'GoogleSans',
                          color: AppTheme.textPrimary,
                          fontSize: 42,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
              ),
              Positioned(
                right: 0,
                bottom: 2,
                child: Material(
                  color: const Color(0xFF5D4678),
                  shape: const CircleBorder(),
                  elevation: 0,
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: onEdit,
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.black.withValues(alpha: 0.55),
                          width: 2,
                        ),
                      ),
                      child: const Icon(
                        Icons.edit_outlined,
                        color: AppTheme.textPrimary,
                        size: 16,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Centered name + subtle plan badge
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  user.name,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textPrimary,
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppTheme.accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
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
          const SizedBox(height: 4),

          // Centered roll number & campus subtitle
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'GoogleSans',
              color: AppTheme.white.withValues(alpha: 0.68),
              fontSize: 13,
              fontWeight: FontWeight.w500,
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
// Quick Stats Strip (mirrors compact 4-column social stats layout)
// ─────────────────────────────────────────────────────────────────────────────

class _ProfileStatsStrip extends ConsumerWidget {
  const _ProfileStatsStrip();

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

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
      child: Row(
        children: [
          _StatStripItem(
            leading: StreakFlame(
              assetPath: ref.watch(streakFlameAssetProvider),
              size: 22,
            ),
            value: streakValue,
            label: 'Streak',
          ),
          _StatStripItem(
            leading: const Icon(
              Icons.timer_outlined,
              color: AppTheme.textSecondary,
              size: 16,
            ),
            value: weekValue,
            label: 'This week',
          ),
          _StatStripItem(
            leading: const Icon(
              Icons.flag_outlined,
              color: AppTheme.progressRing,
              size: 16,
            ),
            value: goalValue,
            label: 'CGPA goal',
            showEdit: true,
            onTap: () => _editCgpaTarget(context, ref, cgpaData),
          ),
        ],
      ),
    );
  }
}

class _StatStripItem extends StatelessWidget {
  final Widget leading;
  final String value;
  final String label;
  final bool showEdit;
  final VoidCallback? onTap;

  const _StatStripItem({
    required this.leading,
    required this.value,
    required this.label,
    this.showEdit = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 24,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              leading,
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (showEdit) ...[
                const SizedBox(width: 4),
                const Icon(
                  Icons.edit_outlined,
                  color: AppTheme.textMuted,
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
            color: AppTheme.textMuted,
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );

    if (onTap == null) return Expanded(child: content);
    return Expanded(
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: const Key('profile-edit-cgpa-goal'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: content,
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Section Heading (mirrors Dashboard's uppercase tracked labels)
// ─────────────────────────────────────────────────────────────────────────────

class _SectionHeading extends StatelessWidget {
  final String text;
  const _SectionHeading(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
      child: Text(
        text,
        style: TextStyle(
          fontFamily: 'GoogleSans',
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.1,
          color: AppTheme.white.withValues(alpha: 0.40),
        ),
      ),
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

            // Edit / Re-run Onboarding button
            Material(
              color: AppTheme.white.withValues(alpha: 0.05),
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

            // Softened destructive Sign Out button for dark mode readability
            Material(
              color: AppTheme.alertRed.withValues(alpha: 0.12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(
                  color: AppTheme.alertRed.withValues(alpha: 0.28),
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
                        color: AppTheme.alertRed,
                        size: 18,
                      ),
                      SizedBox(width: 8),
                      Text(
                        'Sign Out',
                        style: TextStyle(
                          fontFamily: 'GoogleSans',
                          color: AppTheme.alertRed,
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
