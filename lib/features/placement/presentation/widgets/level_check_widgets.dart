import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:Skolar/core/theme/app_theme.dart';

import '../../domain/level_check.dart';
import '../providers/placement_provider.dart';
import 'placement_widgets.dart';

/// One choice chip in placement screens: white text, purple when chosen.
Widget placementChip({
  required String label,
  required bool selected,
  required ValueChanged<bool>? onSelected,
  Key? key,
}) => ChoiceChip(
  key: key,
  label: Text(label),
  selected: selected,
  onSelected: onSelected,
  showCheckmark: selected,
  checkmarkColor: placementButtonText,
  selectedColor: placementButtonColor,
  backgroundColor: AppTheme.white.withValues(alpha: 0.06),
  disabledColor: AppTheme.white.withValues(alpha: 0.03),
  side: BorderSide(
    color: selected
        ? placementButtonColor
        : AppTheme.white.withValues(alpha: 0.25),
  ),
  labelStyle: placementText(
    weight: selected ? FontWeight.w600 : FontWeight.w400,
    color: onSelected == null && !selected
        ? AppTheme.white.withValues(alpha: 0.6)
        : placementButtonText,
  ),
);

/// C++, Java, Python or Other. Nothing is preselected or recommended; a tap
/// saves it at once. A failed save keeps what was there and says why.
class CodingLanguagePicker extends ConsumerStatefulWidget {
  /// Shown above the choices; null for none.
  final String? prompt;

  /// Called after a save.
  final ValueChanged<CodingLanguage>? onSaved;

  const CodingLanguagePicker({
    super.key,
    this.prompt = chooseLanguagePrompt,
    this.onSaved,
  });

  @override
  ConsumerState<CodingLanguagePicker> createState() =>
      _CodingLanguagePickerState();
}

class _CodingLanguagePickerState extends ConsumerState<CodingLanguagePicker> {
  CodingLanguage? _saving;

  Future<void> _choose(CodingLanguage language) async {
    setState(() => _saving = language);
    final error = await ref
        .read(levelCheckActionsProvider)
        .saveLanguage(language);
    if (!mounted) return;
    setState(() => _saving = null);
    if (error != null) return showPlacementSnack(context, error);
    showPlacementSnack(context, 'Saved: you code in ${language.label}.');
    widget.onSaved?.call(language);
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(codingLanguageProvider);
    final current = async.valueOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.prompt != null)
          Text(widget.prompt!, style: placementText(weight: FontWeight.w600)),
        if (async.hasError && !async.hasValue)
          Text(
            placementErrorMessage(async.error!, fallback: placementLoadError),
            style: placementMuted,
          ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final l in CodingLanguage.values)
              placementChip(
                key: ValueKey('language-${l.apiValue}'),
                label: l.label,
                selected: (_saving ?? current) == l,
                onSelected: _saving != null || async.isLoading
                    ? null
                    : (_) {
                        if (l != current) _choose(l);
                      },
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(languageExplanation, style: placementMuted),
      ],
    );
  }
}

/// The three taps: Solved alone, Needed help, Couldn't solve. [onTap] saves
/// and returns null, or a message to show. A tap saved on an earlier day is
/// shown but cannot be changed.
class OutcomeTaps extends StatefulWidget {
  final ProblemAnswer? answer;
  final String today;
  final Future<String?> Function(ProblemOutcome outcome) onTap;

  const OutcomeTaps({
    super.key,
    required this.answer,
    required this.today,
    required this.onTap,
  });

  @override
  State<OutcomeTaps> createState() => _OutcomeTapsState();
}

class _OutcomeTapsState extends State<OutcomeTaps> {
  ProblemOutcome? _saving;

  Future<void> _tap(ProblemOutcome outcome) async {
    setState(() => _saving = outcome);
    final error = await widget.onTap(outcome);
    if (!mounted) return;
    setState(() => _saving = null);
    if (error != null) showPlacementSnack(context, error);
  }

  @override
  Widget build(BuildContext context) {
    final answer = widget.answer;
    final locked = answer != null && !answer.changeableOn(widget.today);
    final shown = _saving ?? answer?.outcome;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final o in ProblemOutcome.values)
              placementChip(
                label: o.label,
                selected: shown == o,
                onSelected: locked || _saving != null
                    ? null
                    : (_) {
                        if (o != answer?.outcome) _tap(o);
                      },
              ),
          ],
        ),
        if (locked)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(lockedNote, style: placementMuted),
          ),
      ],
    );
  }
}
