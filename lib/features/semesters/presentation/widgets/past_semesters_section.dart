import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/core/theme/app_theme.dart';

import '../../data/semester_repository.dart';
import '../../domain/student_semester.dart';
import '../providers/semester_providers.dart';
import '../semester_refresh.dart';
import 'semester_dates_field.dart';

const _title = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 16,
  fontWeight: FontWeight.w700,
  color: AppTheme.onBackground,
);
const _body = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 13,
  color: AppTheme.onBackground,
  height: 1.4,
);
final _muted = _body.copyWith(color: Colors.white.withValues(alpha: 0.6));
final _label = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 11,
  fontWeight: FontWeight.w700,
  color: Colors.white.withValues(alpha: 0.40),
  letterSpacing: 1.1,
);

String _hours(int minutes) =>
    minutes < 60 ? '$minutes min' : '${(minutes / 60).toStringAsFixed(1)} h';

String _gpa(double v) => v.toStringAsFixed(2);

/// "Past semesters" on the Subjects page: one summary card per closed
/// semester, newest first, each with "Add result".
class PastSemestersSection extends ConsumerWidget {
  const PastSemestersSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final past = ref.watch(pastSemestersProvider).valueOrNull ?? const [];
    if (past.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 24, 4, 8),
          child: Text('PAST SEMESTERS', style: _label),
        ),
        for (final (i, s) in past.indexed)
          PastSemesterCard(semester: s, latest: i == 0),
      ],
    );
  }
}

class PastSemesterCard extends ConsumerWidget {
  final StudentSemester semester;

  /// The latest closed semester: only its result updates the CGPA data.
  final bool latest;

  const PastSemesterCard({
    super.key,
    required this.semester,
    required this.latest,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sum = semester.summary ?? const SemesterSummary();
    final result = sum.result;
    return Card(
      key: Key('past-${semester.label}'),
      color: AppTheme.surface,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(semester.name, style: _title),
            Text(
              formatSemesterRange(semester.startsOn, semester.endsOn),
              style: _muted,
            ),
            const SizedBox(height: 10),
            Text(
              '${_hours(sum.totalFocusedMinutes)} focused · ${sum.tasksDone} tasks done',
              style: _body,
            ),
            if (sum.subjects.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final s in sum.subjects)
                Text(
                  [
                    s.shortName ?? s.name,
                    if (s.credits != null) '${s.credits} cr',
                    _hours(s.focusedMinutes),
                    '${s.topicsDone} topics',
                    for (final e in s.exams)
                      '${examTypeName(e.type)} ${formatSemesterDay(e.date)}',
                  ].join(' · '),
                  style: _muted,
                ),
            ],
            if (sum.goals.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final g in sum.goals)
                Text(
                  '${g.title}: ${_hours(g.focusedMinutes)} (goal ${g.weeklyMinutes} min a week)',
                  style: _muted,
                ),
            ],
            if (sum.deadlinesDone.isNotEmpty ||
                sum.deadlinesMissed.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Deadlines: ${sum.deadlinesDone.length} done, ${sum.deadlinesMissed.length} missed',
                style: _muted,
              ),
            ],
            if (sum.cgpa?.currentCgpa != null) ...[
              const SizedBox(height: 8),
              Text(
                'CGPA at closing: ${_gpa(sum.cgpa!.currentCgpa!)} over ${sum.cgpa!.creditsCompleted} credits',
                style: _muted,
              ),
            ],
            if (result != null) ...[
              const SizedBox(height: 8),
              Text(
                'Result: CGPA ${_gpa(result.cgpa)} over ${result.creditsCompleted} credits'
                '${result.sgpa == null ? '' : ' · SGPA ${_gpa(result.sgpa!)}'}',
                key: Key('result-${semester.label}'),
                style: _body,
              ),
            ],
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: Key('add-result-${semester.label}'),
                onPressed: () =>
                    showAddResultDialog(context, ref, semester, latest: latest),
                child: Text(result == null ? 'Add result' : 'Edit result'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Credits to prefill: completed at closing plus this semester's credits.
int? prefillCreditsCompleted(StudentSemester s) {
  final sum = s.summary;
  if (sum?.result != null) return sum!.result!.creditsCompleted;
  final semesterCredits = s.credits ?? sum?.subjectCredits;
  final completed = sum?.cgpa?.creditsCompleted;
  if (completed == null && semesterCredits == null) return null;
  return (completed ?? 0) + (semesterCredits ?? 0);
}

final _decimal = RegExp(r'^\d{1,2}(\.\d{1,2})?$');

/// Asks for the grade sheet's new CGPA and total credits completed (SGPA
/// optional). Nothing is calculated: the values are saved as entered.
Future<void> showAddResultDialog(
  BuildContext context,
  WidgetRef ref,
  StudentSemester semester, {
  required bool latest,
}) async {
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _AddResultDialog(semester: semester, latest: latest),
  );
  if (saved != true || !context.mounted) return;
  await refreshAfterSemesterChange(ref);
  if (!context.mounted) return;
  final past = await ref.read(pastSemestersProvider.future);
  final now = past.where((p) => p.id == semester.id).firstOrNull;
  final inCgpa = now?.summary?.result?.inCgpa ?? false;
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        inCgpa
            ? 'Result saved. Your CGPA target now uses it.'
            : latest
            ? 'Result saved. Set a CGPA target on Profile to use it.'
            : 'Result saved for ${semester.name}.',
      ),
    ),
  );
}

class _AddResultDialog extends ConsumerStatefulWidget {
  final StudentSemester semester;
  final bool latest;

  const _AddResultDialog({required this.semester, required this.latest});

  @override
  ConsumerState<_AddResultDialog> createState() => _AddResultDialogState();
}

class _AddResultDialogState extends ConsumerState<_AddResultDialog> {
  late final TextEditingController _cgpa;
  late final TextEditingController _credits;
  late final TextEditingController _sgpa;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final r = widget.semester.summary?.result;
    _cgpa = TextEditingController(text: r == null ? '' : _gpa(r.cgpa));
    final credits = prefillCreditsCompleted(widget.semester);
    _credits = TextEditingController(text: credits == null ? '' : '$credits');
    _sgpa = TextEditingController(text: r?.sgpa == null ? '' : _gpa(r!.sgpa!));
  }

  @override
  void dispose() {
    _cgpa.dispose();
    _credits.dispose();
    _sgpa.dispose();
    super.dispose();
  }

  /// Null with [_error] set when an entry is not valid.
  ({double cgpa, int credits, double? sgpa})? _validate() {
    double? gpa(String text) {
      final t = text.trim();
      if (!_decimal.hasMatch(t)) return null;
      final v = double.parse(t);
      return v <= 10 ? v : null;
    }

    final cgpa = gpa(_cgpa.text);
    if (cgpa == null) {
      _error = 'Enter your CGPA, 0 to 10 with at most 2 decimals.';
      return null;
    }
    final credits = int.tryParse(_credits.text.trim());
    if (credits == null || credits < 1 || credits > 400) {
      _error = 'Enter your total credits completed, 1 to 400.';
      return null;
    }
    double? sgpa;
    if (_sgpa.text.trim().isNotEmpty) {
      sgpa = gpa(_sgpa.text);
      if (sgpa == null) {
        _error = 'SGPA is 0 to 10 with at most 2 decimals, or leave it empty.';
        return null;
      }
    }
    return (cgpa: cgpa, credits: credits, sgpa: sgpa);
  }

  Future<void> _save() async {
    final v = _validate();
    if (v == null) {
      setState(() {});
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(semesterRepositoryProvider)
          .addResult(
            widget.semester.id,
            cgpa: v.cgpa,
            creditsCompleted: v.credits,
            sgpa: v.sgpa,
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

  Widget _field(
    String key,
    String label,
    TextEditingController c, {
    bool decimal = true,
  }) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: TextField(
      key: Key(key),
      controller: c,
      enabled: !_busy,
      keyboardType: TextInputType.numberWithOptions(decimal: decimal),
      inputFormatters: [
        FilteringTextInputFormatter.allow(
          decimal ? RegExp(r'[0-9.]') : RegExp(r'[0-9]'),
        ),
      ],
      style: _body.copyWith(fontSize: 15),
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Text('Result of ${widget.semester.name}', style: _title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Enter what your grade sheet shows.', style: _muted),
            _field('result-cgpa', 'New CGPA', _cgpa),
            _field(
              'result-credits',
              'Total credits completed',
              _credits,
              decimal: false,
            ),
            _field('result-sgpa', 'SGPA (optional)', _sgpa),
            const SizedBox(height: 10),
            Text(
              widget.latest
                  ? 'Your CGPA target uses this CGPA and these credits.'
                  : 'Only your latest semester\'s result updates your CGPA target; '
                        'this one is kept with ${widget.semester.name}.',
              style: _muted,
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                key: const Key('result-error'),
                style: _body.copyWith(color: AppTheme.wishlist),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: const Key('result-save'),
          onPressed: _busy ? null : _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
