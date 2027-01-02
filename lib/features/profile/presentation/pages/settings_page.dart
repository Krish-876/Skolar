import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/app_loader.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/streak_flame.dart';
import 'package:Skolar/features/profile/domain/cgpa_target.dart';
import 'package:Skolar/features/profile/presentation/providers/cgpa_target_provider.dart';
import 'package:Skolar/features/profile/presentation/providers/profile_provider.dart';
import 'package:Skolar/features/profile/presentation/widgets/cgpa_target_card.dart';
import 'package:Skolar/features/semesters/domain/student_semester.dart';
import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';
import 'package:Skolar/features/semesters/presentation/widgets/close_semester_sheet.dart';
import 'package:Skolar/features/semesters/presentation/widgets/semester_dates_field.dart';
import 'package:Skolar/features/semesters/presentation/widgets/semester_profile_card.dart';
import 'package:Skolar/shared/components/framed_avatar.dart';
import 'package:Skolar/shared/models/user_model.dart';
import 'package:Skolar/shared/providers/global_providers.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Settings: the student's details, study setup and account, opened from
/// the Settings button on Profile.
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  /// Scroll offset that moves the backdrop gradient up with the page.
  final _ownBackdropOffset = ValueNotifier<double>(0.0);

  @override
  void dispose() {
    _ownBackdropOffset.dispose();
    super.dispose();
  }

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
  Widget build(BuildContext context) {
    final user = ref.watch(userProvider);
    final detailsAsync = ref.watch(profileDetailsProvider);

    final topInset = MediaQuery.paddingOf(context).top;
    final sections = <Widget>[
      // Zone 2: Read-only academic & study profile summary (first!).
      const _SectionHeading('ABOUT YOU'),
      _ProfileSectionAnim(
        index: 1,
        child: detailsAsync.when(
          data: (details) => _AboutYouCard(
            user: user,
            endgame: details.endgame,
            prepStyle: details.prepStyle,
            interests: details.careerInterests,
          ),
          loading: () => const _LoadingCard(height: 180),
          error: (_, _) => _AboutYouCard(
            user: user,
            onRetry: () => ref.invalidate(profileDetailsProvider),
          ),
        ),
      ),

      // Zone 3: Actionable study setup links, including the active semester.
      const _SectionHeading('STUDY SETUP'),
      _ProfileSectionAnim(
        index: 2,
        child: _ProfileGroupCard(
          children: [
            const _SemesterRow(),
            _ProfileRow(
              icon: Icons.schedule_rounded,
              label: 'Weekly study hours',
              onTap: () => context.push(AppRoutes.studyHours),
            ),
            _ProfileRow(
              icon: Icons.event_outlined,
              label: 'Subjects & exam dates',
              onTap: () => context.push(AppRoutes.subjects),
            ),
            _ProfileRow(
              icon: Icons.tune_rounded,
              label: 'Update preferences',
              onTap: () => context.go(AppRoutes.onboardingProfile),
            ),
          ],
        ),
      ),

      // Zone 4: Account info & support.
      const _SectionHeading('ACCOUNT'),
      _ProfileSectionAnim(
        index: 3,
        child: _ProfileGroupCard(
          children: [
            _ProfileRow(
              icon: Icons.mail_outline_rounded,
              label: 'Email',
              value: user.email.isNotEmpty ? user.email : 'Not set',
            ),
            _ProfileRow(
              icon: Icons.favorite_outline_rounded,
              label: 'Support us',
              onTap: () => context.push(AppRoutes.supportUs),
            ),
          ],
        ),
      ),

      // Isolated destructive action at the bottom.
      _ProfileSectionAnim(
        index: 4,
        child: Padding(
          padding: const EdgeInsets.only(top: 6),
          child: _SignOutButton(onTap: () => _showSignOutDialog(context)),
        ),
      ),
    ];

    final content = RefreshIndicator(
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
          if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
            final next = n.metrics.pixels < 0 ? 0.0 : n.metrics.pixels;
            if (_ownBackdropOffset.value != next) {
              _ownBackdropOffset.value = next;
            }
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
                    onEdit: () => context.go(AppRoutes.onboardingProfile),
                    onBack: context.canPop() ? () => context.pop() : null,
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
    );

    return Scaffold(
      backgroundColor: AppTheme.pureBlack,
      body: Stack(
        fit: StackFit.expand,
        children: [
          _OwnBackdropGradient(
            offset: _ownBackdropOffset,
            height: topInset + 390,
          ),
          content,
        ],
      ),
    );
  }
}

/// The purple top gradient behind the Settings header.
const _backdropGradient = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [
    Color(0xFF4A148C),
    Color(0xFF360F6B),
    Color(0xFF230B47),
    Color(0xFF100422),
    AppTheme.pureBlack,
  ],
  stops: [0.0, 0.28, 0.56, 0.80, 1.0],
);

/// The backdrop gradient, moving up as the page scrolls down.
class _OwnBackdropGradient extends StatelessWidget {
  final ValueListenable<double> offset;
  final double height;

  const _OwnBackdropGradient({required this.offset, required this.height});

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: height,
      child: IgnorePointer(
        child: ValueListenableBuilder<double>(
          valueListenable: offset,
          builder: (_, value, child) =>
              Transform.translate(offset: Offset(0, -value), child: child),
          child: const RepaintBoundary(
            child: DecoratedBox(
              decoration: BoxDecoration(gradient: _backdropGradient),
            ),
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
  final VoidCallback onEdit;

  /// Shown as a back arrow when the page can go back.
  final VoidCallback? onBack;

  const _ProfileHero({
    required this.user,
    required this.topInset,
    required this.onEdit,
    this.onBack,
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
          // Top row: centered "Settings" title, back arrow when pushed
          SizedBox(
            height: 40,
            child: Stack(
              alignment: Alignment.center,
              children: [
                const Text(
                  'Settings',
                  style: TextStyle(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (onBack != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: IconButton(
                      tooltip: 'Back',
                      onPressed: onBack,
                      icon: const Icon(
                        Icons.arrow_back_ios_new_rounded,
                        color: AppTheme.textPrimary,
                        size: 20,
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
// Grouped Profile List Primitives (iOS / Spotify / Discord inset-grouped style)
// ─────────────────────────────────────────────────────────────────────────────

class _ProfileGroupCard extends StatelessWidget {
  final List<Widget> children;

  const _ProfileGroupCard({required this.children});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 1,
                indent: 58,
                endIndent: 16,
                color: AppTheme.white.withValues(alpha: 0.06),
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _ProfileRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? subtitle;
  final String? value;
  final VoidCallback? onTap;

  const _ProfileRow({
    super.key,
    required this.icon,
    required this.label,
    this.subtitle,
    this.value,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final labelWidget = subtitle == null
        ? Text(
            label,
            style: const TextStyle(
              fontFamily: 'GoogleSans',
              color: AppTheme.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: const TextStyle(
                  fontFamily: 'GoogleSans',
                  color: AppTheme.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'GoogleSans',
                  color: AppTheme.textMuted,
                  fontSize: 12,
                  fontWeight: FontWeight.w400,
                ),
              ),
            ],
          );

    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 54),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: AppTheme.white.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(icon, color: AppTheme.textSecondary, size: 17),
            ),
            const SizedBox(width: 12),
            if (value != null) ...[
              labelWidget,
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  value!,
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.textMuted,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ] else
              Expanded(child: labelWidget),
            if (onTap != null) ...[
              const SizedBox(width: 6),
              const Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
                size: 20,
              ),
            ],
          ],
        ),
      ),
    );

    if (onTap == null) return content;
    return InkWell(onTap: onTap, child: content);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Integrated Semester Row (opens root-navigator action sheet)
// ─────────────────────────────────────────────────────────────────────────────

class _SemesterRow extends ConsumerWidget {
  const _SemesterRow();

  void _openSheet(
    BuildContext context,
    WidgetRef ref,
    StudentSemester open,
    List<StudentSemester> past,
    String statusText,
  ) {
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Container(
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(
            top: BorderSide(color: AppTheme.white.withValues(alpha: 0.08)),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppTheme.white.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                'Semester ${open.name}',
                style: const TextStyle(
                  fontFamily: 'GoogleSans',
                  color: AppTheme.textPrimary,
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${formatSemesterRange(open.startsOn, open.endsOn)} · $statusText',
                style: const TextStyle(
                  fontFamily: 'GoogleSans',
                  color: AppTheme.textMuted,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 16),
              _ProfileGroupCard(
                children: [
                  _ProfileRow(
                    key: const Key('profile-edit-dates'),
                    icon: Icons.date_range_rounded,
                    label: 'Edit dates',
                    onTap: () {
                      Navigator.pop(sheetContext);
                      showEditSemesterDatesDialog(context, ref, open);
                    },
                  ),
                  _ProfileRow(
                    key: const Key('profile-end-semester'),
                    icon: Icons.check_circle_outline_rounded,
                    label: 'End ${open.name}',
                    onTap: () {
                      Navigator.pop(sheetContext);
                      endSemesterFlow(context, ref, open);
                    },
                  ),
                  if (past.isNotEmpty)
                    _ProfileRow(
                      key: const Key('profile-reopen'),
                      icon: Icons.restore_rounded,
                      label: 'Reopen ${past.first.name}',
                      onTap: () {
                        Navigator.pop(sheetContext);
                        showReopenSemesterDialog(
                          context,
                          ref,
                          open,
                          past.first,
                        );
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(semestersProvider);
    final open = ref.watch(openSemesterProvider).valueOrNull;
    final past = ref.watch(pastSemestersProvider).valueOrNull ?? const [];
    final today = dateOnly(ref.watch(semesterClockProvider)());

    if (all.isLoading && open == null) {
      return const _ProfileRow(
        icon: Icons.timeline_rounded,
        label: 'Semester',
        value: 'Loading…',
      );
    }

    if (open == null) {
      return _ProfileRow(
        key: const Key('profile-first-semester'),
        icon: Icons.timeline_rounded,
        label: 'Current semester',
        subtitle: 'Tap to set up',
        onTap: () => showFirstSemesterDialog(context, ref),
      );
    }

    final range = formatSemesterRange(open.startsOn, open.endsOn);
    final ended = open.hasEnded(today);
    final onBreak = open.isOnBreak(today);
    final statusText = onBreak
        ? 'On break'
        : ended
        ? 'End date passed'
        : 'In progress';

    return _ProfileRow(
      key: const Key('profile-semester-dates'),
      icon: Icons.timeline_rounded,
      label: 'Semester ${open.name}',
      subtitle: '$range · $statusText',
      onTap: () => _openSheet(context, ref, open, past, statusText),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// About You (combined academic, study pace, and career interests card)
// ─────────────────────────────────────────────────────────────────────────────

class _AboutYouCard extends StatelessWidget {
  final UserModel user;
  final String? endgame;
  final String? prepStyle;
  final List<String> interests;

  /// Set when the details failed to load: one row with Retry stands in for
  /// goal, prep style and interests (see [AboutYouCard]).
  final VoidCallback? onRetry;

  const _AboutYouCard({
    required this.user,
    this.endgame,
    this.prepStyle,
    this.interests = const [],
    this.onRetry,
  });

  String _hoursForPace(String? pace) {
    switch (pace) {
      case 'Light':
        return '5–10 h/wk';
      case 'Normal':
        return '15–25 h/wk';
      case 'Packed':
        return '30+ h/wk';
      default:
        return '15–25 h/wk';
    }
  }

  @override
  Widget build(BuildContext context) {
    final capacity = user.studyCapacity ?? 'Normal';
    final hours = _hoursForPace(capacity);

    return _ProfileGroupCard(
      children: [
        _ProfileRow(
          icon: Icons.account_balance_rounded,
          label: 'Branch',
          value: user.branch ?? 'Not specified',
        ),
        if (user.dualBranch != null && user.dualBranch!.isNotEmpty)
          _ProfileRow(
            icon: Icons.menu_book_rounded,
            label: 'MSc Dual Branch',
            value: user.dualBranch!,
          ),
        _ProfileRow(
          icon: Icons.speed_rounded,
          label: 'Study pace',
          value: '$capacity · $hours',
        ),
        if (onRetry case final retry?)
          _DetailsErrorRow(onRetry: retry)
        else ...[
          if (endgame != null && endgame!.isNotEmpty)
            _ProfileRow(
              icon: Icons.track_changes_rounded,
              label: 'Endgame goal',
              value: endgame!,
            ),
          if (prepStyle != null && prepStyle!.isNotEmpty)
            _ProfileRow(
              icon: Icons.psychology_rounded,
              label: 'Exam prep style',
              value: prepStyle!,
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: AppTheme.white.withValues(alpha: 0.05),
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: const Icon(
                        Icons.work_outline_rounded,
                        color: AppTheme.textSecondary,
                        size: 17,
                      ),
                    ),
                    const SizedBox(width: 12),
                    const Text(
                      'Career interests',
                      style: TextStyle(
                        fontFamily: 'GoogleSans',
                        color: AppTheme.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (interests.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(left: 42),
                    child: Text(
                      'Not selected yet.',
                      style: TextStyle(
                        fontFamily: 'GoogleSans',
                        color: AppTheme.textMuted,
                        fontSize: 13,
                      ),
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(left: 42),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final interest in interests)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.white.withValues(alpha: 0.06),
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Text(
                              interest,
                              style: const TextStyle(
                                fontFamily: 'GoogleSans',
                                color: AppTheme.textSecondary,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// In place of the detail rows when they failed to load, laid out like a
/// [_ProfileRow].
class _DetailsErrorRow extends StatelessWidget {
  final VoidCallback onRetry;

  const _DetailsErrorRow({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: const Key('settings-details-error'),
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: AppTheme.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(9),
            ),
            child: const Icon(
              Icons.error_outline_rounded,
              color: AppTheme.textSecondary,
              size: 17,
            ),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Text(
              "Couldn't load your details",
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'GoogleSans',
                color: AppTheme.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          TextButton(
            onPressed: onRetry,
            style: TextButton.styleFrom(foregroundColor: AppTheme.textPrimary),
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Isolated Destructive Sign Out Action
// ─────────────────────────────────────────────────────────────────────────────

class _SignOutButton extends StatelessWidget {
  final VoidCallback onTap;

  const _SignOutButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.alertRed.withValues(alpha: 0.10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
        side: BorderSide(color: AppTheme.alertRed.withValues(alpha: 0.22)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: const SizedBox(
          height: 52,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.logout_rounded, color: AppTheme.alertRed, size: 18),
              SizedBox(width: 8),
              Text(
                'Sign Out',
                style: TextStyle(
                  fontFamily: 'GoogleSans',
                  color: AppTheme.alertRed,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
