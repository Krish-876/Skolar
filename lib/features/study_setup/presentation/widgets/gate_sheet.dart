import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:Skolar/core/errors/either.dart';
import 'package:Skolar/core/errors/failures.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/domain/entities/student_goal.dart';
import 'package:Skolar/features/dashboard/presentation/providers/student_goals_provider.dart';
import 'package:Skolar/features/deadline_reminders/deadline_reminders.dart';
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart'
    show ChunkyButton;

import '../../domain/entities/upcoming_event.dart';
import '../../domain/repositories/study_setup_repository.dart';
import '../providers/study_setup_provider.dart';

/// Opens [GateSheet] to add a deadline, or to edit [gate].
Future<void> showGateSheet(BuildContext context, {StudentGate? gate}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppTheme.surface,
      builder: (_) => GateSheet(gate: gate),
    );

/// Add or edit one window gate: a registration, proposal or form deadline.
/// An existing gate can also be marked done or deleted from here. An optional
/// "Goal" links it to one of the student's confirmed, unpaused goals (when
/// editing, also to its linked goal if that one is paused).

class GateSheet extends ConsumerStatefulWidget {
  /// Null to add a new one.
  final StudentGate? gate;

  const GateSheet({super.key, this.gate});

  @override
  ConsumerState<GateSheet> createState() => _GateSheetState();
}

class _GateSheetState extends ConsumerState<GateSheet> {
  late final _title = TextEditingController(text: widget.gate?.title);
  late final _leadDays = TextEditingController(
    text: '${widget.gate?.leadDays ?? gateDefaultLeadDays}',
  );
  late final _sourceUrl = TextEditingController(text: widget.gate?.sourceUrl);
  late GateKind _kind = widget.gate?.kind ?? GateKind.registration;
  late DateTime? _dueDate = widget.gate?.dueDate;
  late DateTime? _checkedOn = widget.gate?.checkedOn;
  late String? _careerUnitId = widget.gate?.careerUnitId;

  /// Whether the student picked a different goal than the deadline had. When
  /// editing, the goal is sent only then, so an untouched form never
  /// overwrites a link that changed elsewhere.
  bool _goalChanged = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _leadDays.dispose();
    _sourceUrl.dispose();
    super.dispose();
  }

  bool get _editing => widget.gate?.id != null;

  DateTime get _today {
    final now = ref.read(setupClockProvider)();
    return DateTime(now.year, now.month, now.day);
  }

  /// The gate as entered, or null with [_error] set.
  StudentGate? _validated() {
    final title = _title.text.trim();
    final leadDays = int.tryParse(_leadDays.text.trim());
    final url = _sourceUrl.text.trim();
    final uri = Uri.tryParse(url);
    final String? problem;
    if (title.isEmpty) {
      problem = 'Give it a name.';
    } else if (title.length > gateTitleMaxLength) {
      problem = 'Keep the name under $gateTitleMaxLength characters.';
    } else if (_dueDate == null) {
      problem = 'Pick the date it closes.';
    } else if (leadDays == null || leadDays > gateMaxLeadDays) {
      problem = 'Days of warning must be 0 to $gateMaxLeadDays.';
    } else if (url.isNotEmpty &&
        (uri == null || !const {'http', 'https'}.contains(uri.scheme))) {
      problem = 'The link must start with https://';
    } else {
      problem = null;
    }
    setState(() => _error = problem);
    if (problem != null) return null;
    return StudentGate(
      id: widget.gate?.id,
      title: title,
      kind: _kind,
      dueDate: _dueDate!,
      leadDays: leadDays!,
      sourceUrl: url.isEmpty ? null : url,
      checkedOn: _checkedOn,
      careerUnitId: _goalToSave(),
    );
  }

  /// Runs [action]; on success refreshes the card and the reminders, and
  /// closes the sheet. [saving] also asks for notification permission, the
  /// first time only.
  Future<void> _run(
    Future<Either<Failure, void>> Function(StudySetupRepository repository)
    action, {
    bool saving = false,
  }) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final result = await action(ref.read(studySetupRepositoryProvider));
    if (!mounted) return;
    final failure = result.fold((f) => f, (_) => null);
    if (failure != null) {
      setState(() {
        _saving = false;
        _error = failure.message;
      });
      return;
    }
    ref.invalidate(upcomingEventsProvider);
    final reminders = ref.read(deadlineRemindersProvider);
    unawaited(() async {
      if (saving) await reminders.askPermissionOnce();
      await reminders.reschedule();
    }());
    Navigator.of(context).pop();
  }

  Future<void> _save() async {
    final gate = _validated();
    if (gate != null) {
      await _run(
        (r) => r.saveGate(gate, goalChanged: !_editing || _goalChanged),
        saving: true,
      );
    }
  }

  Future<void> _delete() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text(
          'Delete this deadline?',
          style: TextStyle(
            fontFamily: 'GoogleSans',
            color: AppTheme.onBackground,
            fontWeight: FontWeight.w700,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text(
              'Delete',
              style: TextStyle(color: AppTheme.wishlist),
            ),
          ),
        ],
      ),
    );
    if (yes == true && mounted) {
      await _run((r) => r.deleteGate(widget.gate!.id!));
    }
  }

  Future<DateTime?> _pickDate(
    DateTime? current, {
    required DateTime first,
    required DateTime last,
  }) {
    var initial = current ?? _today;
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(last)) initial = last;
    return showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
    );
  }

  /// The goal to save: the one picked, unless the goals loaded and it is not
  /// among them (deleted meanwhile), which saves no goal. While they load or
  /// when they fail to load, the link stays as it was.
  String? _goalToSave() {
    final options = ref.read(goalOptionsProvider).valueOrNull;
    if (options == null || _careerUnitId == null) return _careerUnitId;
    final choices = deadlineGoalChoices(
      options,
      linkedId: widget.gate?.careerUnitId,
    );
    return choices.any((c) => c.id == _careerUnitId) ? _careerUnitId : null;
  }

  /// The optional goal. Hidden while the goals load, when they fail to load
  /// (the link is then kept as it was) and when there is nothing to pick.
  Widget _goalPicker(
    TextStyle text,
    InputDecoration Function(String label, {String? hint}) field,
  ) {
    final options = ref.watch(goalOptionsProvider).valueOrNull;
    if (options == null) return const SizedBox.shrink();
    final linked = widget.gate?.careerUnitId;
    final choices = deadlineGoalChoices(options, linkedId: linked);
    if (choices.isEmpty) return const SizedBox.shrink();
    // A link to a goal that is no longer there shows (and saves) as "No goal".
    final value = choices.any((c) => c.id == _careerUnitId)
        ? _careerUnitId
        : null;
    return Padding(
      padding: const EdgeInsets.only(top: AppTheme.sm),
      child: DropdownButtonFormField<String?>(
        key: const Key('gate_goal'),
        initialValue: value,
        isExpanded: true,
        dropdownColor: AppTheme.surfaceLight,
        style: text,
        decoration: field('Goal (optional)'),
        items: [
          DropdownMenuItem<String?>(child: Text('No goal', style: text)),
          for (final c in choices)
            DropdownMenuItem<String?>(
              value: c.id,
              child: Text(
                c.paused ? '${c.name} (paused)' : c.name,
                overflow: TextOverflow.ellipsis,
                style: text,
              ),
            ),
        ],
        onChanged: _saving
            ? null
            : (id) => setState(() {
                _careerUnitId = id;
                _goalChanged = id != widget.gate?.careerUnitId;
              }),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.gate?.id != null;
    final text = GoogleFonts.googleSans(color: Colors.white, fontSize: 14);
    final muted = text.copyWith(color: Colors.white54);
    final today = _today;
    InputDecoration field(String label, {String? hint}) => InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: muted,
      hintStyle: const TextStyle(color: Colors.white30),
      filled: true,
      fillColor: AppTheme.surfaceLight,
      counterStyle: muted,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide.none,
      ),
    );

    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          AppTheme.lg,
          AppTheme.lg,
          AppTheme.lg,
          AppTheme.lg + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              editing ? 'Edit deadline' : 'Add a deadline',
              style: text.copyWith(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            Text(
              'A registration, proposal or form window you must not miss.',
              style: muted,
            ),
            const SizedBox(height: AppTheme.md),
            TextField(
              key: const Key('gate_title'),
              controller: _title,
              enabled: !_saving,
              maxLength: gateTitleMaxLength,
              textCapitalization: TextCapitalization.sentences,
              style: text,
              decoration: field('Name', hint: 'e.g. Course registration'),
            ),
            Wrap(
              spacing: AppTheme.sm,
              children: [
                for (final kind in GateKind.values)
                  ChoiceChip(
                    label: Text(gateKindLabel(kind)),
                    selected: _kind == kind,
                    onSelected: _saving
                        ? null
                        : (_) => setState(() => _kind = kind),
                  ),
              ],
            ),
            _goalPicker(text, field),
            ListTile(
              contentPadding: EdgeInsets.zero,
              enabled: !_saving,
              title: Text('Closes on', style: text),
              subtitle: Text(
                _dueDate == null
                    ? 'Pick a date'
                    : DateFormat('EEE, d MMM yyyy').format(_dueDate!),
                style: muted,
              ),
              trailing: const Icon(Icons.event_outlined, color: Colors.white54),
              onTap: () async {
                final picked = await _pickDate(
                  _dueDate,
                  first: today,
                  last: DateTime(today.year + 2, today.month, today.day),
                );
                if (picked != null && mounted) {
                  setState(() => _dueDate = picked);
                }
              },
            ),
            TextField(
              key: const Key('gate_lead_days'),
              controller: _leadDays,
              enabled: !_saving,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              style: text,
              decoration: field('Days of warning before it closes'),
            ),
            const SizedBox(height: AppTheme.md),
            TextField(
              key: const Key('gate_source_url'),
              controller: _sourceUrl,
              enabled: !_saving,
              keyboardType: TextInputType.url,
              style: text,
              decoration: field('Link (optional)', hint: 'https://'),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              enabled: !_saving,
              title: Text('Last checked at the source', style: text),
              subtitle: Text(
                _checkedOn == null
                    ? 'Not recorded'
                    : DateFormat('EEE, d MMM yyyy').format(_checkedOn!),
                style: muted,
              ),
              trailing: _checkedOn == null
                  ? const Icon(Icons.add_rounded, color: Colors.white54)
                  : IconButton(
                      tooltip: 'Clear last checked',
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white54,
                      ),
                      onPressed: _saving
                          ? null
                          : () => setState(() => _checkedOn = null),
                    ),
              onTap: () async {
                final picked = await _pickDate(
                  _checkedOn,
                  first: DateTime(today.year - 1, today.month, today.day),
                  last: today,
                );
                if (picked != null && mounted) {
                  setState(() => _checkedOn = picked);
                }
              },
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: AppTheme.sm),
                child: Text(
                  _error!,
                  style: text.copyWith(color: AppTheme.wishlist),
                ),
              ),
            ChunkyButton(
              label: 'Save',
              enabled: !_saving,
              onTap: _saving ? null : _save,
            ),
            if (editing) ...[
              const SizedBox(height: AppTheme.md),
              ChunkyButton(
                label: 'Mark done',
                icon: Icons.check_rounded,
                enabled: !_saving,
                color: AppTheme.surface,
                border: Border.all(
                  color: AppTheme.onboardingButtonBorder,
                  width: 2,
                ),
                shadow: AppTheme.chunkyButtonShadowOutline,
                textColor: AppTheme.onSecondary,
                fontWeight: FontWeight.w600,
                onTap: _saving
                    ? null
                    : () => _run((r) => r.markGateDone(widget.gate!.id!)),
              ),
              const SizedBox(height: AppTheme.md),
              ChunkyButton(
                label: 'Delete',
                icon: Icons.delete_outline_rounded,
                enabled: !_saving,
                color: AppTheme.surface,
                border: Border.all(
                  color: AppTheme.wishlist.withValues(alpha: 0.6),
                  width: 2,
                ),
                shadow: AppTheme.chunkyButtonShadowOutline,
                textColor: AppTheme.wishlist,
                fontWeight: FontWeight.w600,
                onTap: _saving ? null : _delete,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
