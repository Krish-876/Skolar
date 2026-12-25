import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';

import '../../domain/road_ahead.dart';
import '../providers/road_ahead_providers.dart';

/// The home page's one line about the road ahead: the single most relevant
/// entry for Now or Next. Opens the Road ahead screen. Takes no space when
/// there is nothing to show (other campus, no open semester, loading).
class RoadAheadHomeCard extends ConsumerWidget {
  const RoadAheadHomeCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final plan = ref.watch(roadAheadProvider).valueOrNull?.plan;
    if (plan is! RoadAheadPlaced) return const SizedBox.shrink();
    final entry = plan.highlight;
    if (entry == null) return const SizedBox.shrink();
    final label = plan.highlightSection == RoadSection.now ? 'Now' : 'Next';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Material(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
        child: InkWell(
          key: const Key('road-ahead-home-card'),
          borderRadius: BorderRadius.circular(AppTheme.radiusXl),
          onTap: () => context.push(AppRoutes.roadAhead),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
            child: Row(
              children: [
                const Icon(
                  Icons.signpost_outlined,
                  color: AppTheme.accentPurple,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Road ahead · $label',
                        style: TextStyle(
                          fontFamily: 'GoogleSans',
                          fontSize: 12,
                          color: Colors.white.withValues(alpha: 0.65),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        entry.title,
                        style: const TextStyle(
                          fontFamily: 'GoogleSans',
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.onBackground,
                        ),
                      ),
                      Text(
                        entry.when,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'GoogleSans',
                          fontSize: 13,
                          color: Colors.white.withValues(alpha: 0.65),
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right_rounded, color: Colors.white54),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
