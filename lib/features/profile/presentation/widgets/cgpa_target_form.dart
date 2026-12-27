import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:Skolar/core/theme/app_theme.dart';

import '../../domain/cgpa_target.dart';

/// The text controllers behind [CgpaTargetFields].
class CgpaFormControllers {
  final current = TextEditingController();
  final completed = TextEditingController();
  final semesterCredits = TextEditingController();
  final target = TextEditingController();

  CgpaFormControllers({StudentCgpa? initial, int? semesterCredits}) {
    if (initial != null) {
      final c = initial.currentCgpa;
      if (c != null && initial.creditsCompleted > 0) {
        current.text = c.toStringAsFixed(2);
      }
      completed.text = '${initial.creditsCompleted}';
      target.text = initial.targetCgpa.toStringAsFixed(2);
    }
    if (semesterCredits != null && semesterCredits > 0) {
      this.semesterCredits.text = '$semesterCredits';
    }
  }

  CgpaEntries get entries => CgpaEntries(
    current: current.text,
    completed: completed.text,
    semesterCredits: semesterCredits.text,
    target: target.text,
  );

  void dispose() {
    current.dispose();
    completed.dispose();
    semesterCredits.dispose();
    target.dispose();
  }
}

/// Current CGPA, credits completed, credits this semester and target CGPA.
/// In the [firstSemester] the first two are hidden.
class CgpaTargetFields extends StatelessWidget {
  final CgpaFormControllers controllers;
  final bool firstSemester;
  final Map<CgpaField, String> errors;
  final VoidCallback? onChanged;

  const CgpaTargetFields({
    super.key,
    required this.controllers,
    required this.firstSemester,
    this.errors = const {},
    this.onChanged,
  });

  static const _decimal = TextInputType.numberWithOptions(decimal: true);

  @override
  Widget build(BuildContext context) {
    Widget field(
      CgpaField f,
      TextEditingController c,
      String label,
      String hint, {
      bool decimal = false,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        key: ValueKey('cgpa-${f.name}'),
        controller: c,
        onChanged: (_) => onChanged?.call(),
        keyboardType: decimal ? _decimal : TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.allow(
            decimal ? RegExp(r'[0-9.]') : RegExp(r'[0-9]'),
          ),
          LengthLimitingTextInputFormatter(decimal ? 5 : 3),
        ],
        style: const TextStyle(
          fontFamily: 'GoogleSans',
          color: AppTheme.textPrimary,
        ),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          errorText: errors[f],
          errorMaxLines: 2,
          errorStyle: const TextStyle(
            fontFamily: 'GoogleSans',
            color: AppTheme.wishlist,
          ),
          labelStyle: const TextStyle(
            fontFamily: 'GoogleSans',
            color: AppTheme.textMuted,
          ),
          hintStyle: TextStyle(
            fontFamily: 'GoogleSans',
            color: AppTheme.white.withValues(alpha: 0.24),
          ),
          filled: true,
          fillColor: AppTheme.white.withValues(alpha: 0.05),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(
              color: AppTheme.white.withValues(alpha: 0.08),
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(
              color: AppTheme.accentPurple.withValues(alpha: 0.5),
            ),
          ),
          errorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: AppTheme.wishlist),
          ),
          focusedErrorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: AppTheme.wishlist),
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!firstSemester) ...[
          field(
            CgpaField.current,
            controllers.current,
            'Current CGPA',
            '8.60',
            decimal: true,
          ),
          field(
            CgpaField.completed,
            controllers.completed,
            'Credits completed',
            '80',
          ),
        ],
        field(
          CgpaField.semesterCredits,
          controllers.semesterCredits,
          'Credits this semester',
          '20',
        ),
        field(
          CgpaField.target,
          controllers.target,
          'Target CGPA',
          '8.75',
          decimal: true,
        ),
      ],
    );
  }
}
