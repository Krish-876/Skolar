import 'package:flutter/material.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/placement/presentation/providers/placement_provider.dart'
    show placementForecastProvider;
import 'package:Skolar/core/widgets/app_loader.dart';
import 'package:Skolar/core/widgets/glass_background.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/features/semesters/presentation/widgets/past_semesters_section.dart'
    show showAddResultDialog;
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart'
    show CreditTargetSheet;

import '../../data/datasources/cgpa_target_datasource.dart';
import '../../domain/cgpa_target.dart';
import '../providers/cgpa_target_provider.dart';
import 'cgpa_target_form.dart';

/// The Profile page's "CGPA target" card: the SGPA needed this semester.
class CgpaTargetCard extends ConsumerWidget {
  const CgpaTargetCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(cgpaCardProvider);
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
              const Row(
                children: [
                  Icon(
                    Icons.flag_outlined,
                    color: AppTheme.accentPurple,
                    size: 20,
                  ),
                  SizedBox(width: AppTheme.sm),
                  Text(
                    'CGPA target',
                    style: TextStyle(
                      fontFamily: 'GoogleSans',
                      color: AppTheme.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              async.when(
                loading: () => const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Center(child: AppLoader(size: 24)),
                ),
                error: (_, _) => _Body(
                  message: 'Could not load your CGPA target.',
                  actions: [
                    _Action('Retry', () => ref.invalidate(cgpaCardProvider)),
                  ],
                ),
                data: (data) => _content(context, ref, data),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, WidgetRef ref, CgpaCardData data) {
    final target = data.target;
    if (target == null) {
      return _Body(
        message: 'Set a CGPA target to see the SGPA you need this semester.',
        actions: [_Action('Add target', () => _edit(context, ref, data))],
      );
    }

    final edit = _Action('Edit', () => _edit(context, ref, data));
    final remove = _Action('Remove', () => _remove(context, ref));
    final targetText = formatHundredths((target.targetCgpa * 100).round());

    // Closed, no result yet, CGPA unchanged since: any SGPA would be wrong.
    final awaiting = data.awaitingResult;
    if (awaiting != null) {
      return _Body(
        message: 'Add your ${awaiting.name} result to see the SGPA you need',
        actions: [
          _Action(
            'Add result',
            () => showAddResultDialog(context, ref, awaiting, latest: true),
          ),
          edit,
          remove,
        ],
      );
    }

    final outlook = cgpaOutlook(target, semesterCredits: data.semesterCredits);
    return switch (outlook) {
      CgpaNeedsSemesterCredits() => _Body(
        message:
            'Add your credits this semester to see the SGPA you need for $targetText.',
        actions: [
          _Action('Add credits', () => _askCredits(context, ref)),
          edit,
          remove,
        ],
      ),
      CgpaRequired(:final requiredHundredths) => _Body(
        headline:
            'You need an SGPA of ${formatHundredths(requiredHundredths)} this semester',
        message: _details(target, data.semesterCredits!),
        actions: [edit, remove],
      ),
      CgpaOutOfReach(:final bestHundredths) => _Body(
        headline: 'A CGPA of $targetText is out of reach this semester',
        message:
            'The best you can reach is ${formatHundredths(bestHundredths)}, '
            'with a 10 SGPA. ${_details(target, data.semesterCredits!)}',
        actions: [edit, remove],
      ),
      CgpaSafe() => _Body(
        headline: 'Your target of $targetText is safe this semester',
        message: _details(target, data.semesterCredits!),
        actions: [edit, remove],
      ),
    };
  }

  static String _details(StudentCgpa t, int semester) {
    final target = formatHundredths((t.targetCgpa * 100).round());
    final current = t.creditsCompleted == 0 || t.currentCgpa == null
        ? 'No credits completed yet'
        : 'Current ${formatHundredths((t.currentCgpa! * 100).round())} over '
              '${t.creditsCompleted} credits';
    return 'Target $target · $current · $semester credits this semester.';
  }

  Future<void> _edit(
    BuildContext context,
    WidgetRef ref,
    CgpaCardData data,
  ) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CgpaTargetSheet(
        repository: ref.read(cgpaTargetRepositoryProvider),
        initial: data.target,
        semesterCredits: data.semesterCredits,
      ),
    );
    if (saved == true) {
      ref.invalidate(cgpaCardProvider);
      ref.invalidate(placementForecastProvider); // its CGPA check
    }
  }

  void _askCredits(BuildContext context, WidgetRef ref) {
    final repo = ref.read(cgpaTargetRepositoryProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CreditTargetSheet(
        onConfirm: (value) async {
          try {
            await repo.setSemesterCredits(value);
          } catch (_) {
            messenger?.showSnackBar(
              const SnackBar(content: Text('Could not save your credits.')),
            );
          }
          ref.invalidate(cgpaCardProvider);
          ref.invalidate(placementForecastProvider);
        },
      ),
    );
  }

  Future<void> _remove(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: AppTheme.white.withValues(alpha: 0.08)),
        ),
        title: const Text(
          'Remove CGPA target?',
          style: TextStyle(
            fontFamily: 'GoogleSans',
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: const Text(
          'Your target, current CGPA and credits completed are deleted.',
          style: TextStyle(fontFamily: 'GoogleSans', color: AppTheme.textMuted),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            style: TextButton.styleFrom(foregroundColor: AppTheme.textMuted),
            child: const Text(
              'Cancel',
              style: TextStyle(fontFamily: 'GoogleSans'),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: AppTheme.wishlist),
            child: const Text(
              'Remove',
              style: TextStyle(fontFamily: 'GoogleSans'),
            ),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await ref.read(cgpaTargetRepositoryProvider).deleteTarget();
    } catch (_) {
      messenger?.showSnackBar(
        const SnackBar(content: Text('Could not remove your target.')),
      );
    }
    ref.invalidate(cgpaCardProvider);
    ref.invalidate(placementForecastProvider);
  }
}

class _Action {
  final String label;
  final VoidCallback onTap;
  const _Action(this.label, this.onTap);
}

class _Body extends StatelessWidget {
  final String? headline;
  final String message;
  final List<_Action> actions;

  const _Body({this.headline, required this.message, required this.actions});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (headline != null) ...[
          Text(
            headline!,
            style: const TextStyle(
              fontFamily: 'GoogleSans',
              color: AppTheme.accent,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
        ],
        Text(
          message,
          style: const TextStyle(
            fontFamily: 'GoogleSans',
            color: AppTheme.textMuted,
            fontSize: 13,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 4,
          children: [
            for (final a in actions)
              TextButton(
                onPressed: a.onTap,
                style: TextButton.styleFrom(foregroundColor: AppTheme.accent),
                child: Text(
                  a.label,
                  style: const TextStyle(fontFamily: 'GoogleSans'),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// Adds or edits the target. Pops true once saved.
class CgpaTargetSheet extends StatefulWidget {
  final CgpaTargetRepository repository;
  final StudentCgpa? initial;
  final int? semesterCredits;

  const CgpaTargetSheet({
    super.key,
    required this.repository,
    this.initial,
    this.semesterCredits,
  });

  @override
  State<CgpaTargetSheet> createState() => _CgpaTargetSheetState();
}

class _CgpaTargetSheetState extends State<CgpaTargetSheet> {
  late final _controllers = CgpaFormControllers(
    initial: widget.initial,
    semesterCredits: widget.semesterCredits,
  );
  Map<CgpaField, String> _errors = const {};
  bool _tried = false;
  bool _saving = false;
  String? _failure;

  @override
  void dispose() {
    _controllers.dispose();
    super.dispose();
  }

  CgpaValidation _validate() => validateCgpaEntries(
    _controllers.entries,
    firstSemester: false,
    requireSemesterCredits: false,
  );

  Future<void> _save() async {
    final v = _validate();
    setState(() {
      _tried = true;
      _errors = v.errors;
      _failure = null;
    });
    if (!v.isValid) return;
    setState(() => _saving = true);
    try {
      await saveCgpaTarget(widget.repository, v);
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _failure = 'Could not save. Check your connection and try again.';
        });
      }
    }
  }

  Future<void> _remove() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: AppTheme.white.withValues(alpha: 0.08)),
        ),
        title: const Text(
          'Remove CGPA target?',
          style: TextStyle(
            fontFamily: 'GoogleSans',
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: const Text(
          'Your target, current CGPA and credits completed are deleted.',
          style: TextStyle(fontFamily: 'GoogleSans', color: AppTheme.textMuted),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            style: TextButton.styleFrom(foregroundColor: AppTheme.textMuted),
            child: const Text(
              'Cancel',
              style: TextStyle(fontFamily: 'GoogleSans'),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: AppTheme.alertRed),
            child: const Text(
              'Remove',
              style: TextStyle(fontFamily: 'GoogleSans'),
            ),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _saving = true;
      _failure = null;
    });
    try {
      await widget.repository.deleteTarget();
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _failure = 'Could not remove your target.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(
            top: BorderSide(color: AppTheme.white.withValues(alpha: 0.08)),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.initial == null ? 'Add CGPA target' : 'Edit CGPA target',
                style: const TextStyle(
                  fontFamily: 'GoogleSans',
                  color: AppTheme.textPrimary,
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Leave current CGPA empty if you have no completed credits.',
                style: TextStyle(
                  fontFamily: 'GoogleSans',
                  color: AppTheme.textMuted,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 16),
              CgpaTargetFields(
                controllers: _controllers,
                firstSemester: false,
                errors: _errors,
                onChanged: _tried
                    ? () => setState(() => _errors = _validate().errors)
                    : null,
              ),
              if (_failure != null) ...[
                Text(
                  _failure!,
                  style: const TextStyle(
                    fontFamily: 'GoogleSans',
                    color: AppTheme.wishlist,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              FilledButton(
                onPressed: _saving ? null : _save,
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                ),
                child: Text(
                  _saving ? 'Saving…' : 'Save',
                  style: const TextStyle(fontFamily: 'GoogleSans'),
                ),
              ),
              if (widget.initial != null) ...[
                const SizedBox(height: 6),
                TextButton(
                  key: const Key('cgpa-sheet-remove'),
                  onPressed: _saving ? null : _remove,
                  style: TextButton.styleFrom(
                    foregroundColor: AppTheme.alertRed,
                  ),
                  child: const Text(
                    'Remove target',
                    style: TextStyle(
                      fontFamily: 'GoogleSans',
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
