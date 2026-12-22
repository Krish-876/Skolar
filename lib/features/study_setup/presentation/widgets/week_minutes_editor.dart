import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:Skolar/core/theme/app_theme.dart';

import '../../domain/entities/study_setup.dart';

const _dayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// Seven sliders, 0 to 12 hours in 15-minute steps. Tap a day name to choose
/// which day the copy buttons copy from.
class WeekMinutesEditor extends StatefulWidget {
  final WeekMinutes minutes;
  final ValueChanged<WeekMinutes> onChanged;

  const WeekMinutesEditor({
    super.key,
    required this.minutes,
    required this.onChanged,
  });

  @override
  State<WeekMinutesEditor> createState() => _WeekMinutesEditorState();
}

class _WeekMinutesEditorState extends State<WeekMinutesEditor> {
  int _source = 1;

  void _copy(int lastDay) {
    final value = widget.minutes[_source] ?? 0;
    widget.onChanged({
      ...widget.minutes,
      for (var day = 1; day <= lastDay; day++) day: value,
    });
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.minutes.values.fold(0, (sum, m) => sum + m);
    final source = _dayNames[_source - 1];
    final text = GoogleFonts.googleSans(color: Colors.white, fontSize: 13);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var day = 1; day <= 7; day++)
          Row(
            children: [
              SizedBox(
                width: 56,
                child: TextButton(
                  onPressed: () => setState(() => _source = day),
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  child: Text(
                    _dayNames[day - 1],
                    style: text.copyWith(
                      color: day == _source
                          ? AppTheme.accentPurple
                          : Colors.white70,
                      fontWeight: day == _source
                          ? FontWeight.bold
                          : FontWeight.w500,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Slider(
                  key: Key('minutes_day_$day'),
                  value: (widget.minutes[day] ?? 0).toDouble(),
                  max: maxDayMinutes.toDouble(),
                  divisions: maxDayMinutes ~/ minutesStep,
                  activeColor: AppTheme.accentPurple,
                  label: formatMinutes(widget.minutes[day] ?? 0),
                  onChanged: (v) =>
                      widget.onChanged({...widget.minutes, day: v.round()}),
                ),
              ),
              SizedBox(
                width: 64,
                child: Text(
                  formatMinutes(widget.minutes[day] ?? 0),
                  textAlign: TextAlign.end,
                  style: text,
                ),
              ),
            ],
          ),
        const SizedBox(height: AppTheme.sm),
        Text(
          '${formatMinutes(total)} per week',
          textAlign: TextAlign.center,
          style: text.copyWith(color: Colors.white54),
        ),
        const SizedBox(height: AppTheme.sm),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: AppTheme.sm,
          children: [
            OutlinedButton(
              onPressed: () => _copy(5),
              child: Text('Copy $source to weekdays', style: text),
            ),
            OutlinedButton(
              onPressed: () => _copy(7),
              child: Text('Copy $source to all', style: text),
            ),
          ],
        ),
      ],
    );
  }
}
