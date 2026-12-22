import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/shared/models/exam_type.dart';

import '../../domain/entities/study_setup.dart';
import '../providers/study_setup_provider.dart';

String _daysLeft(int days) => switch (days) {
  0 => 'today',
  1 => 'tomorrow',
  _ => 'in $days days',
};

/// One line on a subject card: the next exam, tap to edit all four dates.
class ExamDatesLine extends ConsumerWidget {
  final String userSubjectId;
  final String subjectName;

  const ExamDatesLine({
    super.key,
    required this.userSubjectId,
    required this.subjectName,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(examDatesProvider);
    final dates = async.valueOrNull?[userSubjectId] ?? const {};
    final next = nextExam(dates, DateTime.now());
    final warning = examOrderWarning(dates);

    final String label;
    if (async.hasError && !async.hasValue) {
      label = 'Could not load exam dates';
    } else if (!async.hasValue) {
      label = 'Loading exam dates...';
    } else if (next != null) {
      label =
          '${examLabel(next.type)} · ${DateFormat('d MMM').format(next.date)} · ${_daysLeft(next.days)}';
    } else {
      label = dates.isEmpty ? 'Add exam dates' : 'No upcoming exams';
    }

    return InkWell(
      onTap: () => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: AppTheme.surface,
        builder: (_) => ExamDatesSheet(
          userSubjectId: userSubjectId,
          subjectName: subjectName,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(
              warning == null
                  ? Icons.event_outlined
                  : Icons.warning_amber_rounded,
              size: 16,
              color: warning == null ? Colors.white54 : Colors.amber,
            ),
            const SizedBox(width: AppTheme.sm),
            Expanded(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.googleSans(
                  color: Colors.white70,
                  fontSize: 13,
                ),
              ),
            ),
            const Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: Colors.white38,
            ),
          ],
        ),
      ),
    );
  }
}

class ExamDatesSheet extends ConsumerStatefulWidget {
  final String userSubjectId;
  final String subjectName;

  const ExamDatesSheet({
    super.key,
    required this.userSubjectId,
    required this.subjectName,
  });

  @override
  ConsumerState<ExamDatesSheet> createState() => _ExamDatesSheetState();
}

class _ExamDatesSheetState extends ConsumerState<ExamDatesSheet> {
  bool _saving = false;
  String? _error;

  Future<void> _set(ExamType type, DateTime? date) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final result = await ref
        .read(studySetupRepositoryProvider)
        .setExamDate(
          userSubjectId: widget.userSubjectId,
          type: type,
          date: date,
        );
    if (!mounted) return;
    result.fold((failure) => _error = failure.message, (_) {
      ref.invalidate(examDatesProvider);
      ref.invalidate(upcomingEventsProvider);
    });
    setState(() => _saving = false);
  }

  Future<void> _pick(ExamType type, DateTime? current) async {
    final now = DateTime.now();
    final first = DateTime(now.year - 1, now.month, now.day);
    final last = DateTime(now.year + 2, now.month, now.day);
    var initial = current ?? DateTime(now.year, now.month, now.day);
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(last)) initial = last;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
    );
    if (picked != null && mounted) await _set(type, picked);
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(examDatesProvider);
    final dates = async.valueOrNull?[widget.userSubjectId] ?? const {};
    final warning = examOrderWarning(dates);
    final text = GoogleFonts.googleSans(color: Colors.white, fontSize: 14);
    // Editing blind would hide what is already saved.
    final enabled = async.hasValue && !_saving;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppTheme.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${widget.subjectName} exam dates',
              style: text.copyWith(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            Text('All optional.', style: text.copyWith(color: Colors.white54)),
            const SizedBox(height: AppTheme.sm),
            if (async.hasError && !async.hasValue)
              TextButton(
                onPressed: () => ref.invalidate(examDatesProvider),
                child: const Text('Could not load your dates. Retry'),
              ),
            for (final type in examSlots)
              ListTile(
                contentPadding: EdgeInsets.zero,
                enabled: enabled,
                title: Text(examLabel(type), style: text),
                subtitle: Text(
                  dates[type] == null
                      ? 'Not set'
                      : DateFormat('EEE, d MMM yyyy').format(dates[type]!),
                  style: text.copyWith(color: Colors.white54),
                ),
                trailing: dates[type] == null
                    ? const Icon(Icons.add_rounded, color: Colors.white54)
                    : IconButton(
                        tooltip: 'Clear ${examLabel(type)}',
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white54,
                        ),
                        onPressed: enabled ? () => _set(type, null) : null,
                      ),
                onTap: () => _pick(type, dates[type]),
              ),
            if (warning != null)
              Text(warning, style: text.copyWith(color: Colors.amber)),
            if (_error != null)
              Text(_error!, style: text.copyWith(color: AppTheme.wishlist)),
          ],
        ),
      ),
    );
  }
}
