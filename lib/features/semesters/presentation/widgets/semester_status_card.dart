import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';

import '../../domain/student_semester.dart';
import '../providers/semester_providers.dart';
import 'close_semester_sheet.dart';
import 'semester_dates_field.dart';

const _title = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 15,
  fontWeight: FontWeight.w600,
  color: AppTheme.onBackground,
);
final _muted = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 13,
  color: Colors.white.withValues(alpha: 0.65),
  height: 1.35,
);

/// The dashboard's semester line: after the open semester's end date "Has
/// 3-1 ended?" (Not yet / Yes), before its start "On break before 3-2" with a
/// link to the study hours. Takes no space otherwise.
class SemesterStatusCard extends ConsumerWidget {
  const SemesterStatusCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(semesterStatusProvider).valueOrNull;
    return switch (status) {
      SemesterAskEnded(:final open) => _AskEnded(open: open),
      SemesterOnBreak(:final open) => _OnBreak(open: open),
      _ => const SizedBox.shrink(),
    };
  }
}

class _Frame extends StatelessWidget {
  final IconData icon;
  final List<Widget> children;

  const _Frame({required this.icon, required this.children});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Material(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: AppTheme.accentPurple),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: children,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AskEnded extends ConsumerWidget {
  final StudentSemester open;

  const _AskEnded({required this.open});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final exams =
        ref.watch(openSemesterExamsAheadProvider).valueOrNull ?? const [];
    return _Frame(
      icon: Icons.event_available_rounded,
      children: [
        if (exams.isNotEmpty) ...[
          Text(
            'You still have ${examsAheadText(exams)}.',
            key: const Key('semester-exam-ahead'),
            style: _muted,
          ),
          const SizedBox(height: 4),
        ],
        Text('Has ${open.name} ended?', style: _title),
        Text(
          'It was due to end on ${formatSemesterDay(open.endsOn)}.',
          style: _muted,
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              key: const Key('semester-not-yet'),
              onPressed: () => snoozeSemesterEnd(ref, open),
              child: const Text('Not yet'),
            ),
            TextButton(
              key: const Key('semester-yes'),
              onPressed: () =>
                  endSemesterFlow(context, ref, open, examsAlreadyShown: true),
              child: const Text('Yes'),
            ),
          ],
        ),
      ],
    );
  }
}

class _OnBreak extends StatelessWidget {
  final StudentSemester open;

  const _OnBreak({required this.open});

  @override
  Widget build(BuildContext context) {
    return _Frame(
      icon: Icons.beach_access_rounded,
      children: [
        Text('On break before ${open.name}', style: _title),
        Text(
          '${open.name} starts on ${formatSemesterDay(open.startsOn)}. Until then Nova plans '
          'no college subjects; goals, deadlines and tracks continue.',
          style: _muted,
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            key: const Key('semester-break-hours'),
            onPressed: () => context.push(AppRoutes.studyHours),
            child: const Text('Edit study hours'),
          ),
        ),
      ],
    );
  }
}
