import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/add_task_sheet.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/plan_week_sheet.dart';

class DashboardQuickActions extends StatelessWidget {
  /// [showDevTools] is injectable for tests; it defaults to [kDebugMode] so
  /// the dev-only test cards never appear in release builds.
  const DashboardQuickActions({super.key, this.showDevTools = kDebugMode});

  final bool showDevTools;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'QUICK ACTIONS',
                style: TextStyle(
                  fontFamily: 'GoogleSans',
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Colors.white.withValues(alpha: 0.40),
                  letterSpacing: 1.1,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          // Grows with large text so the two lines of each card still fit.
          height: math.max(72, 20 + MediaQuery.textScalerOf(context).scale(40)),
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            physics: const BouncingScrollPhysics(),
            children: [
              _ActionCard(
                title: 'Add Task',
                subtitle: 'Plan your day',
                icon: Icons.add_task_outlined,
                onTap: () => showAddTaskSheet(context),
              ),
              const SizedBox(width: 10),
              _ActionCard(
                title: 'Plan my week',
                subtitle: 'Next 7 days',
                icon: Icons.calendar_view_week_rounded,
                onTap: () => showPlanWeekSheet(context),
              ),
              const SizedBox(width: 10),
              const _ActionCard(
                title: 'Mock Tests',
                subtitle: 'Exam simulations',
                icon: Icons.quiz_outlined,
                route: AppRoutes.mockTests,
              ),
              SizedBox(width: 10),
              _ActionCard(
                title: 'Focus Timer',
                subtitle: 'Study sessions',
                icon: Icons.hourglass_top_outlined,
                route: AppRoutes.focusSession,
              ),
              SizedBox(width: 10),
              _ActionCard(
                title: 'Matiks',
                subtitle: 'Speedrun math',
                icon: Icons.bolt_rounded,
                route: AppRoutes.mathGame,
              ),
              SizedBox(width: 10),
              _ActionCard(
                title: 'Subjects',
                subtitle: 'Credits and plans',
                icon: Icons.menu_book_outlined,
                route: AppRoutes.subjects,
              ),
              SizedBox(width: 10),
              _ActionCard(
                title: 'Support us',
                subtitle: 'Star us on GitHub',
                icon: Icons.favorite_border_rounded,
                route: AppRoutes.supportUs,
              ),
              if (showDevTools) ...[
                const SizedBox(width: 10),
                const _ActionCard(
                  title: 'Animation test',
                  subtitle: 'Streak animation',
                  icon: Icons.animation_outlined,
                  route: AppRoutes.animationPlayground,
                ),
                const SizedBox(width: 10),
                const _ActionCard(
                  title: '404 test',
                  subtitle: 'Bird animation',
                  icon: Icons.error_outline,
                  route: AppRoutes.notFoundAnimation,
                ),
                const SizedBox(width: 10),
                const _ActionCard(
                  title: 'Rive preview',
                  subtitle: 'Blur & toggle',
                  icon: Icons.auto_awesome_outlined,
                  route: AppRoutes.rivePreview,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _ActionCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final String? route;
  final VoidCallback? onTap;

  const _ActionCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    this.route,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        HapticFeedback.lightImpact();
        if (onTap != null) {
          onTap!();
        } else if (route != null) {
          context.push(route!);
        }
      },
      child: Container(
        width: 174,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.07),
            width: 1,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: AppTheme.accentPurple.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: AppTheme.accentPurple, size: 20),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'GoogleSans',
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.onBackground,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'GoogleSans',
                      fontSize: 10,
                      fontWeight: FontWeight.w400,
                      color: Colors.white.withValues(alpha: 0.45),
                    ),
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
