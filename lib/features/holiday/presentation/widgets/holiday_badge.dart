import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_theme.dart';
import '../providers/holiday_providers.dart';

/// "Holiday" beside Today's Tasks while holiday mode is on; nothing otherwise
/// (or while it is loading, or if it failed to load). Debug builds only, like
/// the switch on Profile.
class HolidayBadge extends ConsumerWidget {
  const HolidayBadge({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!kDebugMode) return const SizedBox.shrink();
    final on = ref.watch(currentHolidayProvider).valueOrNull?.isOn ?? false;
    if (!on) return const SizedBox.shrink();
    return Container(
      key: const Key('holiday-badge'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: AppTheme.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.beach_access_outlined,
            size: 14,
            color: AppTheme.textSecondary,
          ),
          SizedBox(width: 5),
          Text(
            'Holiday',
            style: TextStyle(
              fontFamily: 'GoogleSans',
              color: AppTheme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
