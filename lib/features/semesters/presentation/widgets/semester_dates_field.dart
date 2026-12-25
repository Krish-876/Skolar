import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:Skolar/core/theme/app_theme.dart';

import '../../domain/usual_semester_dates.dart';

final _fmt = DateFormat('d MMM y');

String formatSemesterDay(DateTime d) => DateFormat('d MMM').format(d);

String formatSemesterRange(DateTime start, DateTime end) =>
    start.year == end.year
    ? '${formatSemesterDay(start)} – ${formatSemesterDay(end)} ${end.year}'
    : '${_fmt.format(start)} – ${_fmt.format(end)}';

/// Start and end date of a semester, each with a date picker. When they are
/// the usual dates of [semester] they are labelled "usual".
class SemesterDatesField extends StatelessWidget {
  final int semester;
  final DateTime? start;
  final DateTime? end;
  final UsualSemesterDates? usual;
  final void Function(DateTime start, DateTime? end) onStartChanged;
  final ValueChanged<DateTime> onEndChanged;

  const SemesterDatesField({
    super.key,
    required this.semester,
    required this.start,
    required this.end,
    required this.usual,
    required this.onStartChanged,
    required this.onEndChanged,
  });

  bool get _isUsual =>
      start != null &&
      end != null &&
      usual != null &&
      usual!.isUsual(semester, start!, end!);

  Future<DateTime?> _pick(
    BuildContext context,
    DateTime? initial,
    DateTime? first,
  ) {
    final now = DateTime.now();
    final base = initial ?? first ?? now;
    return showDatePicker(
      context: context,
      initialDate: first != null && base.isBefore(first) ? first : base,
      firstDate: first ?? DateTime(now.year - 2),
      lastDate: DateTime(now.year + 3),
    );
  }

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(
      fontFamily: 'GoogleSans',
      fontSize: 12,
      color: Colors.white.withValues(alpha: 0.6),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: _DateTile(
                key: const Key('semester-start'),
                label: 'Starts',
                value: start,
                onTap: () async {
                  final d = await _pick(context, start, null);
                  if (d == null) return;
                  // Keep the end after the start.
                  onStartChanged(
                    d,
                    end != null && !end!.isAfter(d) ? null : end,
                  );
                },
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _DateTile(
                key: const Key('semester-end'),
                label: 'Ends',
                value: end,
                onTap: () async {
                  final first = start?.add(const Duration(days: 1));
                  final d = await _pick(context, end, first);
                  if (d != null) onEndChanged(d);
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          _isUsual
              ? 'These are the usual dates. Change them if yours differ.'
              : usual == null
              ? 'Pick the dates of your semester.'
              : 'Your own dates.',
          style: muted,
        ),
      ],
    );
  }
}

class _DateTile extends StatelessWidget {
  final String label;
  final DateTime? value;
  final VoidCallback onTap;

  const _DateTile({
    super.key,
    required this.label,
    required this.value,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontFamily: 'GoogleSans',
                  fontSize: 11,
                  color: Colors.white.withValues(alpha: 0.5),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                value == null ? 'Pick a date' : _fmt.format(value!),
                style: const TextStyle(
                  fontFamily: 'GoogleSans',
                  fontSize: 15,
                  color: AppTheme.onBackground,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
