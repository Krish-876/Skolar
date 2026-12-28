import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/glass_background.dart';

import '../../data/semester_repository.dart';
import '../../domain/student_semester.dart';
import '../../domain/usual_semester_dates.dart';
import '../providers/semester_providers.dart';
import '../semester_refresh.dart';
import 'close_semester_sheet.dart';
import 'semester_dates_field.dart';

const _title = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 16,
  fontWeight: FontWeight.bold,
  color: Colors.white,
);
const _body = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 14,
  color: Colors.white,
  height: 1.35,
);
const _muted = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 13,
  color: AppTheme.textMuted,
  height: 1.35,
);

/// Opens the dialog to set up a student's first semester.
Future<void> showFirstSemesterDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => const _FirstSemesterDialog(),
  );
  if (saved == true) await refreshAfterSemesterChange(ref);
}

/// Opens the dialog to edit the open semester's start and end dates.
Future<void> showEditSemesterDatesDialog(
  BuildContext context,
  WidgetRef ref,
  StudentSemester open,
) async {
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _EditDatesDialog(open: open),
  );
  if (saved == true) await refreshAfterSemesterChange(ref);
}

/// Confirms and reopens [last] semester while [open] has no subjects.
Future<void> showReopenSemesterDialog(
  BuildContext context,
  WidgetRef ref,
  StudentSemester open,
  StudentSemester last,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Text('Reopen ${last.name}?', style: _title),
      content: Text(
        '${open.name} is removed and ${last.name} becomes your current semester again. '
        'This only works while ${open.name} has no subjects.',
        style: _body,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(c, true),
          child: const Text('Reopen'),
        ),
      ],
    ),
  );
  if (ok != true) return;
  try {
    await ref.read(semesterRepositoryProvider).reopenLastSemester();
    await refreshAfterSemesterChange(ref);
    messenger.showSnackBar(
      SnackBar(content: Text('${last.name} is your current semester again.')),
    );
  } on SemesterException catch (e) {
    messenger.showSnackBar(
      SnackBar(
        key: const Key('reopen-refused'),
        content: Text(
          e.code == 'SM003'
              ? 'You have added subjects to ${open.name}. Remove them on the Subjects page first, '
                    'then reopen ${last.name}.'
              : e.message,
        ),
      ),
    );
  } catch (_) {
    messenger.showSnackBar(
      const SnackBar(content: Text('Could not reopen. Check your connection.')),
    );
  }
}

/// The Profile page's "Semester" card: the open semester and its dates, with
/// "Edit dates", "End 3-1" (available at any time) and "Reopen 3-0".
class SemesterProfileCard extends ConsumerWidget {
  const SemesterProfileCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(semestersProvider);
    final open = ref.watch(openSemesterProvider).valueOrNull;
    final past = ref.watch(pastSemestersProvider).valueOrNull ?? const [];
    final today = dateOnly(ref.watch(semesterClockProvider)());

    return GlassCard(
      borderRadius: 24,
      enableBlur: false,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.all(AppTheme.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.timeline_rounded,
                    color: AppTheme.accentPurple,
                    size: 20,
                  ),
                  const SizedBox(width: AppTheme.sm),
                  Text(
                    open == null ? 'Semester' : 'Semester ${open.name}',
                    style: _title,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (all.isLoading && open == null)
                const LinearProgressIndicator(
                  color: AppTheme.accent,
                  backgroundColor: AppTheme.surfaceLight,
                )
              else if (open == null) ...[
                const Text('No current semester yet.', style: _muted),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    key: const Key('profile-first-semester'),
                    style: TextButton.styleFrom(
                      foregroundColor: AppTheme.accent,
                    ),
                    onPressed: () => showFirstSemesterDialog(context, ref),
                    child: const Text(
                      'Set up semester',
                      style: TextStyle(fontFamily: 'GoogleSans'),
                    ),
                  ),
                ),
              ] else ...[
                Text(
                  formatSemesterRange(open.startsOn, open.endsOn),
                  key: const Key('profile-semester-dates'),
                  style: _body,
                ),
                Text(
                  open.isOnBreak(today)
                      ? 'On break until it starts.'
                      : open.hasEnded(today)
                      ? 'Its end date has passed.'
                      : 'In progress.',
                  style: _muted,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 4,
                  children: [
                    TextButton(
                      key: const Key('profile-edit-dates'),
                      style: TextButton.styleFrom(
                        foregroundColor: AppTheme.accent,
                      ),
                      onPressed: () => _editDates(context, ref, open),
                      child: const Text(
                        'Edit dates',
                        style: TextStyle(fontFamily: 'GoogleSans'),
                      ),
                    ),
                    TextButton(
                      key: const Key('profile-end-semester'),
                      style: TextButton.styleFrom(
                        foregroundColor: AppTheme.accent,
                      ),
                      onPressed: () => endSemesterFlow(context, ref, open),
                      child: Text(
                        'End ${open.name}',
                        style: const TextStyle(fontFamily: 'GoogleSans'),
                      ),
                    ),
                    if (past.isNotEmpty)
                      TextButton(
                        key: const Key('profile-reopen'),
                        style: TextButton.styleFrom(
                          foregroundColor: AppTheme.accent,
                        ),
                        onPressed: () =>
                            _reopen(context, ref, open, past.first),
                        child: Text(
                          'Reopen ${past.first.name}',
                          style: const TextStyle(fontFamily: 'GoogleSans'),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _reopen(
    BuildContext context,
    WidgetRef ref,
    StudentSemester open,
    StudentSemester last,
  ) => showReopenSemesterDialog(context, ref, open, last);

  Future<void> _editDates(
    BuildContext context,
    WidgetRef ref,
    StudentSemester open,
  ) => showEditSemesterDatesDialog(context, ref, open);
}

class _EditDatesDialog extends ConsumerStatefulWidget {
  final StudentSemester open;

  const _EditDatesDialog({required this.open});

  @override
  ConsumerState<_EditDatesDialog> createState() => _EditDatesDialogState();
}

class _EditDatesDialogState extends ConsumerState<_EditDatesDialog> {
  late DateTime _start = widget.open.startsOn;
  DateTime? _end;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _end = widget.open.endsOn;
  }

  Future<void> _save() async {
    if (_end == null) {
      setState(() => _error = 'Pick an end date.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(semesterRepositoryProvider).updateDates(_start, _end!);
      if (mounted) Navigator.of(context).pop(true);
    } on SemesterException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted)
        setState(() => _error = 'Could not save. Check your connection.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final usual = ref.watch(usualSemesterDatesProvider).valueOrNull;
    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Text('Dates of ${widget.open.name}', style: _title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SemesterDatesField(
            semester: widget.open.semester,
            start: _start,
            end: _end,
            usual: usual,
            onStartChanged: (s, e) => setState(() {
              _start = s;
              _end = e;
            }),
            onEndChanged: (e) => setState(() => _end = e),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: _body.copyWith(color: AppTheme.wishlist)),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(onPressed: _busy ? null : _save, child: const Text('Save')),
      ],
    );
  }
}

/// Creates the first semester for a student who skipped it in onboarding.
class _FirstSemesterDialog extends ConsumerStatefulWidget {
  const _FirstSemesterDialog();

  @override
  ConsumerState<_FirstSemesterDialog> createState() =>
      _FirstSemesterDialogState();
}

class _FirstSemesterDialogState extends ConsumerState<_FirstSemesterDialog> {
  int _year = 1;
  int _semester = 1;
  DateTime? _start;
  DateTime? _end;
  String? _error;
  bool _busy = false;

  ({DateTime? start, DateTime? end}) _shown(UsualSemesterDates? usual) {
    if (_start != null || _end != null || usual == null)
      return (start: _start, end: _end);
    final w = usual.current(_semester, ref.read(semesterClockProvider)());
    return (start: w.start, end: w.end);
  }

  Future<void> _save(({DateTime? start, DateTime? end}) d) async {
    if (d.start == null || d.end == null) {
      setState(() => _error = 'Pick both dates.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(semesterRepositoryProvider)
          .openFirstSemester(
            SemesterChoice(
              yearOfStudy: _year,
              semester: _semester,
              startsOn: d.start!,
              endsOn: d.end!,
            ),
          );
      if (mounted) Navigator.of(context).pop(true);
    } on SemesterException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted)
        setState(() => _error = 'Could not save. Check your connection.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _picker(
    String label,
    int value,
    List<int> items,
    ValueChanged<int> onChanged,
  ) => Expanded(
    child: DropdownButtonFormField<int>(
      initialValue: value,
      dropdownColor: AppTheme.surface,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      items: [
        for (final i in items)
          DropdownMenuItem(
            value: i,
            child: Text('$i', style: _body),
          ),
      ],
      onChanged: _busy ? null : (v) => v == null ? null : onChanged(v),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final usual = ref.watch(usualSemesterDatesProvider).valueOrNull;
    final d = _shown(usual);
    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: const Text('Your current semester', style: _title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              _picker('Year', _year, const [
                1,
                2,
                3,
                4,
                5,
              ], (v) => setState(() => _year = v)),
              const SizedBox(width: 12),
              _picker(
                'Semester',
                _semester,
                const [1, 2],
                (v) => setState(() {
                  if (v != _semester) _start = _end = null;
                  _semester = v;
                }),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SemesterDatesField(
            semester: _semester,
            start: d.start,
            end: d.end,
            usual: usual,
            onStartChanged: (s, e) => setState(() {
              _start = s;
              _end = e;
            }),
            onEndChanged: (e) => setState(() {
              _start ??= d.start;
              _end = e;
            }),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: _body.copyWith(color: AppTheme.wishlist)),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: _busy ? null : () => _save(d),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
