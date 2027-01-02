import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_loader.dart';
import '../../../profile/presentation/widgets/profile_list.dart';
import '../../../semesters/domain/student_semester.dart';
import '../../../semesters/presentation/providers/semester_providers.dart';
import '../../domain/holiday.dart';

/// Asks how the holiday should go. Returns the choice, or null when the sheet
/// is closed without turning holiday mode on (nothing is saved then).
Future<HolidayChoice?> showHolidaySheet(BuildContext context) {
  return showModalBottomSheet<HolidayChoice>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const HolidaySheet(),
  );
}

class HolidaySheet extends ConsumerStatefulWidget {
  const HolidaySheet({super.key});

  @override
  ConsumerState<HolidaySheet> createState() => _HolidaySheetState();
}

enum _Prep { keep, nothing }

class _HolidaySheetState extends ConsumerState<HolidaySheet> {
  static const _defaultHours = 6;

  _Prep? _prep;
  int _hours = _defaultHours;

  /// Exam id -> "Still prepare for this exam". Exams not in here are ticked.
  final _unticked = <String>{};

  HolidayChoice _choice(List<ExamAhead> exams) => HolidayChoice(
    keepPrep: _prep == _Prep.keep,
    prepHoursPerWeek: _prep == _Prep.keep ? _hours : null,
    exams: {for (final e in exams) ?e.id: !_unticked.contains(e.id)},
  );

  @override
  Widget build(BuildContext context) {
    final examsAsync = ref.watch(openSemesterExamsAheadProvider);
    final exams = examsAsync.valueOrNull;
    final canTurnOn = _prep != null && exams != null;

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.9,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(
            top: BorderSide(color: AppTheme.white.withValues(alpha: 0.08)),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
        // Ink for the list tiles below, over the sheet's colour.
        child: Material(
          type: MaterialType.transparency,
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
                const Text('Holiday mode', style: _title),
                const SizedBox(height: 6),
                const Text(
                  "Nova stops planning college work. Your own tasks stay, and "
                  "holiday days don't break your streak.",
                  style: _body,
                ),
                const SizedBox(height: 16),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text('During the holiday', style: _heading),
                        const SizedBox(height: 8),
                        _PrepOption(
                          key: const Key('holiday-keep-prep'),
                          title: 'Keep prepping',
                          subtitle: 'Only placement prep is planned.',
                          selected: _prep == _Prep.keep,
                          onTap: () => setState(() => _prep = _Prep.keep),
                          child: _prep == _Prep.keep
                              ? _HoursPicker(
                                  hours: _hours,
                                  onStep: (step) => setState(
                                    () => _hours = (_hours + step).clamp(
                                      HolidayChoice.minPrepHours,
                                      HolidayChoice.maxPrepHours,
                                    ),
                                  ),
                                )
                              : null,
                        ),
                        const SizedBox(height: 8),
                        _PrepOption(
                          key: const Key('holiday-nothing'),
                          title: 'Nothing at all',
                          subtitle: 'Nova plans nothing until you are back.',
                          selected: _prep == _Prep.nothing,
                          onTap: () => setState(() => _prep = _Prep.nothing),
                        ),
                        const SizedBox(height: 18),
                        const Text('Exams coming up', style: _heading),
                        const SizedBox(height: 4),
                        examsAsync.when(
                          data: (list) => _ExamList(
                            exams: list,
                            unticked: _unticked,
                            onChanged: (id, keep) => setState(
                              () => keep
                                  ? _unticked.remove(id)
                                  : _unticked.add(id),
                            ),
                          ),
                          loading: () => const Padding(
                            padding: EdgeInsets.symmetric(vertical: 8),
                            child: Center(child: AppLoader(size: 48)),
                          ),
                          error: (_, _) => Row(
                            key: const Key('holiday-exams-error'),
                            children: [
                              const Expanded(
                                child: Text(
                                  "Couldn't load your exams.",
                                  style: _body,
                                ),
                              ),
                              TextButton(
                                onPressed: () => ref.invalidate(
                                  openSemesterExamsAheadProvider,
                                ),
                                child: const Text('Retry'),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  key: const Key('holiday-turn-on'),
                  onPressed: canTurnOn
                      ? () => Navigator.of(context).pop(_choice(exams))
                      : null,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                  child: const Text('Turn on holiday mode'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PrepOption extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;
  final Widget? child;

  const _PrepOption({
    super.key,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
    this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.white.withValues(alpha: selected ? 0.08 : 0.03),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: AppTheme.white.withValues(alpha: selected ? 0.35 : 0.08),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    selected
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    color: ProfileStyle.text,
                    size: 20,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: ProfileStyle.rowLabel),
                        const SizedBox(height: 2),
                        Text(subtitle, style: _body),
                      ],
                    ),
                  ),
                ],
              ),
              ?child,
            ],
          ),
        ),
      ),
    );
  }
}

/// Whole hours a week, 1 to 70.
class _HoursPicker extends StatelessWidget {
  final int hours;

  /// +1 or -1. The sheet applies it to its current hours, so two taps before
  /// a rebuild still count twice.
  final ValueChanged<int> onStep;

  const _HoursPicker({required this.hours, required this.onStep});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          IconButton(
            key: const Key('holiday-hours-less'),
            tooltip: 'Fewer hours',
            onPressed: hours > HolidayChoice.minPrepHours
                ? () => onStep(-1)
                : null,
            icon: const Icon(Icons.remove_rounded),
          ),
          Expanded(
            child: Text(
              '$hours ${hours == 1 ? 'hour' : 'hours'} a week',
              key: const Key('holiday-hours'),
              textAlign: TextAlign.center,
              style: ProfileStyle.rowLabel,
            ),
          ),
          IconButton(
            key: const Key('holiday-hours-more'),
            tooltip: 'More hours',
            onPressed: hours < HolidayChoice.maxPrepHours
                ? () => onStep(1)
                : null,
            icon: const Icon(Icons.add_rounded),
          ),
        ],
      ),
    );
  }
}

class _ExamList extends StatelessWidget {
  final List<ExamAhead> exams;
  final Set<String> unticked;
  final void Function(String id, bool keep) onChanged;

  const _ExamList({
    required this.exams,
    required this.unticked,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final withIds = [
      for (final e in exams)
        if (e.id != null) e,
    ];
    if (withIds.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Text('No exams coming up.', style: _body),
      );
    }
    final date = DateFormat('d MMM');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Ticked exams are still prepared for during the holiday.',
          style: _body,
        ),
        for (final e in withIds)
          CheckboxListTile(
            key: Key('holiday-exam-${e.id}'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: !unticked.contains(e.id),
            onChanged: (v) => onChanged(e.id!, v ?? true),
            title: Text(
              '${e.subject} ${examTypeName(e.examType)}',
              style: ProfileStyle.rowLabel,
            ),
            subtitle: Text(date.format(e.date), style: _body),
          ),
      ],
    );
  }
}

const _title = TextStyle(
  fontFamily: 'GoogleSans',
  color: ProfileStyle.text,
  fontSize: 20,
  fontWeight: FontWeight.bold,
);
const _heading = TextStyle(
  fontFamily: 'GoogleSans',
  color: ProfileStyle.text,
  fontSize: 15,
  fontWeight: FontWeight.w600,
);
const _body = TextStyle(
  fontFamily: 'GoogleSans',
  color: ProfileStyle.secondary,
  fontSize: 13,
);
