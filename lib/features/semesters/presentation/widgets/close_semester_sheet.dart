import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/app_loader.dart';
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart'
    show ChunkyButton;

import '../../data/semester_repository.dart';
import '../../domain/student_semester.dart';
import '../../domain/usual_semester_dates.dart';
import '../providers/semester_providers.dart';
import '../semester_refresh.dart';
import 'semester_dates_field.dart';

const _title = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 18,
  fontWeight: FontWeight.w700,
  color: AppTheme.onBackground,
);
const _body = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 14,
  color: AppTheme.onBackground,
  height: 1.35,
);
final _label = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 11,
  fontWeight: FontWeight.w700,
  color: Colors.white.withValues(alpha: 0.40),
  letterSpacing: 1.1,
);

/// "OS Compre on 3 Jan" (and "+ 2 more").
String examsAheadText(List<ExamAhead> exams) {
  if (exams.isEmpty) return '';
  final e = exams.first;
  final first =
      '${e.subject} ${examTypeName(e.examType)} on ${formatSemesterDay(e.date)}';
  return exams.length == 1 ? first : '$first (+${exams.length - 1} more)';
}

/// Ends the open semester: when an exam is still ahead (and the caller has not
/// shown it already) says so first, then asks for the next semester.
Future<void> endSemesterFlow(
  BuildContext context,
  WidgetRef ref,
  StudentSemester open, {
  bool examsAlreadyShown = false,
}) async {
  if (!examsAlreadyShown) {
    List<ExamAhead> exams = const [];
    try {
      exams = await ref.read(openSemesterExamsAheadProvider.future);
    } catch (_) {}
    if (!context.mounted) return;
    if (exams.isNotEmpty) {
      final go = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text('An exam is still ahead', style: _title),
          content: Text(
            'You still have ${examsAheadText(exams)}. It stays in your plan '
            'after you end ${open.name}. End ${open.name} now?',
            style: _body,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Not yet'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text('End ${open.name}'),
            ),
          ],
        ),
      );
      if (go != true || !context.mounted) return;
    }
  }
  final result = await showModalBottomSheet<CloseSemesterResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: AppTheme.surface,
    builder: (_) => CloseSemesterSheet(open: open),
  );
  if (result == null || !context.mounted) return;
  final next = result.open;
  final today = dateOnly(ref.read(semesterClockProvider)());
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        result.closed
            ? '${open.name} closed. ${next.name} '
                  '${next.isOnBreak(today) ? 'starts' : 'started'} on ${formatSemesterDay(next.startsOn)}.'
            : '${next.name} is already your current semester.',
      ),
    ),
  );
}

/// Confirms the next semester, its dates and its subjects, then closes the
/// open one. Pops with the [CloseSemesterResult].
class CloseSemesterSheet extends ConsumerStatefulWidget {
  final StudentSemester open;

  const CloseSemesterSheet({super.key, required this.open});

  @override
  ConsumerState<CloseSemesterSheet> createState() => _CloseSemesterSheetState();
}

class _CloseSemesterSheetState extends ConsumerState<CloseSemesterSheet> {
  late int _year;
  late int _semester;
  DateTime? _start;
  DateTime? _end;
  bool _datesTouched = false;
  bool _prefilled = false;
  Future<List<CatalogSubject>>? _catalog;
  Set<String>? _ticked;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _semester = widget.open.semester == 1 ? 2 : 1;
    _year = widget.open.semester == 1
        ? widget.open.yearOfStudy
        : (widget.open.yearOfStudy + 1).clamp(1, 5);
    _loadCatalog();
  }

  void _prefill(UsualSemesterDates? usual) {
    if (_prefilled || usual == null) return;
    _prefilled = true;
    final next = usual.next(widget.open);
    _start = next.startsOn;
    _end = next.endsOn;
  }

  void _resuggestDates() {
    final usual = ref.read(usualSemesterDatesProvider).valueOrNull;
    if (_datesTouched || usual == null) return;
    // From the open semester's start, as UsualSemesterDates.next does.
    final w = usual.firstAfter(_semester, widget.open.startsOn);
    _start = w.start;
    _end = w.end;
  }

  void _loadCatalog() {
    _ticked = null;
    _catalog = ref
        .read(semesterRepositoryProvider)
        .getCatalog(yearOfStudy: _year, semester: _semester);
  }

  String get _nextName => semesterName(_year, _semester);

  Future<void> _confirm(List<CatalogSubject> catalog) async {
    if (_start == null || _end == null) {
      setState(() => _error = 'Pick both dates.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await ref
          .read(semesterRepositoryProvider)
          .closeSemester(
            SemesterChoice(
              yearOfStudy: _year,
              semester: _semester,
              startsOn: _start!,
              endsOn: _end!,
            ),
            subjectIds: [
              for (final s in catalog)
                if (_ticked?.contains(s.id) ?? false) s.id,
            ],
          );
      await refreshAfterSemesterChange(ref);
      if (mounted) Navigator.of(context).pop(result);
    } on SemesterException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted)
        setState(
          () => _error =
              'Could not close ${widget.open.name}. Check your connection.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final usualAsync = ref.watch(usualSemesterDatesProvider);
    final usual = usualAsync.valueOrNull;
    _prefill(usual);

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: 20 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: FutureBuilder<List<CatalogSubject>>(
        future: _catalog,
        builder: (context, snap) {
          final catalog = snap.data ?? const <CatalogSubject>[];
          if (snap.hasData && _ticked == null) {
            _ticked = {for (final s in catalog) s.id}; // ticked by default
          }
          return SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('End ${widget.open.name}', style: _title),
                const SizedBox(height: 4),
                Text(
                  'Its summary is saved and its subjects stay in Past semesters.',
                  style: _body.copyWith(color: Colors.white70, fontSize: 13),
                ),
                const SizedBox(height: 20),
                Text('NEXT SEMESTER', style: _label),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _Picker(
                        key: const Key('next-year'),
                        label: 'Year',
                        value: _year,
                        items: const [1, 2, 3, 4, 5],
                        onChanged: (v) => setState(() {
                          _year = v;
                          _loadCatalog();
                        }),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _Picker(
                        key: const Key('next-semester'),
                        label: 'Semester',
                        value: _semester,
                        items: const [1, 2],
                        onChanged: (v) => setState(() {
                          _semester = v;
                          _resuggestDates();
                          _loadCatalog();
                        }),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SemesterDatesField(
                  semester: _semester,
                  start: _start,
                  end: _end,
                  usual: usual,
                  onStartChanged: (s, e) => setState(() {
                    _datesTouched = true;
                    _start = s;
                    _end = e;
                  }),
                  onEndChanged: (e) => setState(() {
                    _datesTouched = true;
                    _end = e;
                  }),
                ),
                const SizedBox(height: 20),
                Text('SUBJECTS FOR $_nextName', style: _label),
                const SizedBox(height: 4),
                if (snap.connectionState != ConnectionState.done)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: AppLoader(size: 64)),
                  )
                else if (snap.hasError)
                  Text(
                    'Could not load the catalog. You can add subjects later.',
                    style: _body,
                  )
                else if (catalog.isEmpty)
                  Text(
                    'No catalog subjects for $_nextName. You can add subjects later.',
                    style: _body,
                  )
                else
                  for (final s in catalog)
                    CheckboxListTile(
                      key: Key('catalog-${s.id}'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: _ticked!.contains(s.id),
                      onChanged: _busy
                          ? null
                          : (v) => setState(() {
                              v == true
                                  ? _ticked!.add(s.id)
                                  : _ticked!.remove(s.id);
                            }),
                      title: Text(s.name, style: _body),
                      subtitle: s.credits == null
                          ? null
                          : Text(
                              '${s.credits} credits',
                              style: _body.copyWith(
                                fontSize: 12,
                                color: Colors.white54,
                              ),
                            ),
                    ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: _body.copyWith(color: AppTheme.wishlist),
                  ),
                ],
                const SizedBox(height: 20),
                ChunkyButton(
                  key: const Key('confirm-close-semester'),
                  label: _busy ? 'Saving…' : 'Start $_nextName',
                  enabled:
                      !_busy && snap.connectionState == ConnectionState.done,
                  onTap: _busy ? null : () => _confirm(catalog),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Picker extends StatelessWidget {
  final String label;
  final int value;
  final List<int> items;
  final ValueChanged<int> onChanged;

  const _Picker({
    super.key,
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: value,
          isDense: true,
          isExpanded: true,
          dropdownColor: AppTheme.surface,
          items: [
            for (final i in items)
              DropdownMenuItem(
                value: i,
                child: Text('$i', style: _body),
              ),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }
}
