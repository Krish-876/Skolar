/// The student's CGPA target (a `student_cgpa` row) and the SGPA it needs
/// this semester. Shown on the Profile page; the Placement check also compares
/// the current CGPA with the internship cut-off. It is never turned into study
/// time.
library;

import 'package:Skolar/features/semesters/domain/student_semester.dart';

const cgpaMax = 10.0;
const cgpaMaxCreditsCompleted = 400;

class StudentCgpa {
  /// CGPA so far. Null only when [creditsCompleted] is 0.
  final double? currentCgpa;
  final int creditsCompleted;
  final double targetCgpa;

  const StudentCgpa({
    required this.currentCgpa,
    required this.creditsCompleted,
    required this.targetCgpa,
  });

  factory StudentCgpa.fromRow(Map<String, dynamic> row) => StudentCgpa(
    currentCgpa: _toDouble(row['current_cgpa']),
    creditsCompleted: (row['credits_completed'] as num?)?.toInt() ?? 0,
    targetCgpa: _toDouble(row['target_cgpa']) ?? 0,
  );

  /// The columns the student edits. With no completed credits there is no
  /// CGPA yet, so none is saved.
  Map<String, dynamic> toRow() => {
    'current_cgpa': creditsCompleted == 0 ? null : currentCgpa,
    'credits_completed': creditsCompleted,
    'target_cgpa': targetCgpa,
  };

  static double? _toDouble(Object? v) => switch (v) {
    num n => n.toDouble(),
    String s => double.tryParse(s),
    _ => null,
  };
}

/// What the card says.
sealed class CgpaOutlook {
  const CgpaOutlook();
}

/// No semester credits (missing or zero): ask for them.
class CgpaNeedsSemesterCredits extends CgpaOutlook {
  const CgpaNeedsSemesterCredits();
}

/// The target needs more than a 10 SGPA. [bestHundredths] is the highest CGPA
/// reachable this semester (all 10s), rounded down.
class CgpaOutOfReach extends CgpaOutlook {
  final int bestHundredths;
  const CgpaOutOfReach(this.bestHundredths);
}

/// The SGPA needed this semester, rounded up, above 0 and at most 10.
class CgpaRequired extends CgpaOutlook {
  final int requiredHundredths;
  const CgpaRequired(this.requiredHundredths);
}

/// Any SGPA keeps the target (the required SGPA is 0 or less).
class CgpaSafe extends CgpaOutlook {
  const CgpaSafe();
}

/// The SGPA [cgpa] needs this semester with [semesterCredits] credits.
///
///   total    = completed + semester
///   required = (target * total - current * completed) / semester
///   best     = (current * completed + 10 * semester) / total
///
/// CGPAs have two decimals, so they are worked in whole hundredths and the
/// arithmetic is exact integers: rounding up never adds 0.01 for a
/// floating-point error, and rounding down never loses one.
CgpaOutlook cgpaOutlook(StudentCgpa cgpa, {required int? semesterCredits}) {
  final semester = semesterCredits ?? 0;
  if (semester <= 0) return const CgpaNeedsSemesterCredits();

  final completed = cgpa.creditsCompleted < 0 ? 0 : cgpa.creditsCompleted;
  final current = completed == 0 ? 0 : _hundredths(cgpa.currentCgpa ?? 0);
  final target = _hundredths(cgpa.targetCgpa);
  final total = completed + semester;

  // required * semester, in hundredths.
  final needed = target * total - current * completed;
  if (needed <= 0) return const CgpaSafe();
  if (needed > 1000 * semester) {
    return CgpaOutOfReach(
      _floorDiv(current * completed + 1000 * semester, total),
    );
  }
  return CgpaRequired(_ceilDiv(needed, semester));
}

/// The closed semester whose result the card must wait for, or null when the
/// SGPA can be shown as usual.
///
/// After a semester closes, `student_cgpa` still holds the CGPA from before
/// it, and that semester's credits are in neither the CGPA nor the credits
/// completed; an SGPA worked out from them would be wrong. So while the
/// latest closed semester ([latestClosed]) has no result and the student's
/// current CGPA and credits completed are still the ones its summary saved
/// at closing, the card asks for the result instead. Once the student
/// changes either value, theirs are used. A summary with no CGPA (no target
/// at closing) changes nothing.
StudentSemester? semesterAwaitingResult(
  StudentCgpa cgpa,
  StudentSemester? latestClosed,
) {
  final summary = latestClosed?.summary;
  if (latestClosed == null || latestClosed.isOpen || summary == null)
    return null;
  if (summary.result != null) return null;
  final atClosing = summary.cgpa;
  if (atClosing == null) return null;
  final sameCgpa = switch ((cgpa.currentCgpa, atClosing.currentCgpa)) {
    (null, null) => true,
    (final double now, final double then) =>
      _hundredths(now) == _hundredths(then),
    _ => false,
  };
  final unchanged =
      sameCgpa && cgpa.creditsCompleted == atClosing.creditsCompleted;
  return unchanged ? latestClosed : null;
}

/// "9.35" for 935.
String formatHundredths(int hundredths) {
  final whole = hundredths ~/ 100;
  final cents = (hundredths % 100).toString().padLeft(2, '0');
  return '$whole.$cents';
}

int _hundredths(double v) => (v * 100).round();

// Both for a positive divisor and a non-negative dividend.
int _floorDiv(int a, int b) => a ~/ b;
int _ceilDiv(int a, int b) => (a + b - 1) ~/ b;

// ── Entries ──────────────────────────────────────────────────────────────────
//
// The Profile card's sheet and the onboarding academic step take the same
// four entries and check them here.

const cgpaMaxSemesterCredits = 100;

enum CgpaField { current, completed, semesterCredits, target }

/// What the student typed, untrimmed.
class CgpaEntries {
  final String current;
  final String completed;
  final String semesterCredits;
  final String target;

  const CgpaEntries({
    this.current = '',
    this.completed = '',
    this.semesterCredits = '',
    this.target = '',
  });

  /// True when the fields a student can see are all empty. In the first
  /// semester current CGPA and credits completed are hidden, so whatever
  /// they hold does not count.
  bool isBlank({required bool firstSemester}) =>
      target.trim().isEmpty &&
      semesterCredits.trim().isEmpty &&
      (firstSemester || (current.trim().isEmpty && completed.trim().isEmpty));
}

class CgpaValidation {
  /// Set only when there are no errors.
  final StudentCgpa? cgpa;

  /// Null when left empty where that is allowed.
  final int? semesterCredits;
  final Map<CgpaField, String> errors;

  const CgpaValidation._(this.cgpa, this.semesterCredits, this.errors);

  bool get isValid => cgpa != null;
}

final _cgpaPattern = RegExp(r'^(\d{1,2}(\.\d{0,2})?|\.\d{1,2})$');

/// Checks [e]. In the [firstSemester] (year 1, semester 1) there is no CGPA
/// yet: credits completed are 0 and current CGPA is not asked for. With
/// [requireSemesterCredits] false an empty semester-credits entry is allowed
/// and left unsaved.
CgpaValidation validateCgpaEntries(
  CgpaEntries e, {
  required bool firstSemester,
  required bool requireSemesterCredits,
}) {
  final errors = <CgpaField, String>{};

  double? cgpaValue(String raw, CgpaField field, String name) {
    final s = raw.trim();
    if (s.isEmpty) {
      errors[field] = 'Enter your $name';
      return null;
    }
    final v = _cgpaPattern.hasMatch(s) ? double.tryParse(s) : null;
    if (v == null || v > cgpaMax) {
      errors[field] = 'Enter a CGPA from 0 to 10, up to 2 decimals';
      return null;
    }
    return v;
  }

  int? intValue(String raw, CgpaField field, int min, int max, String name) {
    final s = raw.trim();
    if (s.isEmpty) {
      errors[field] = 'Enter $name';
      return null;
    }
    final v = RegExp(r'^\d{1,4}$').hasMatch(s) ? int.parse(s) : null;
    if (v == null || v < min || v > max) {
      errors[field] = 'Enter a whole number from $min to $max';
      return null;
    }
    return v;
  }

  final target = cgpaValue(e.target, CgpaField.target, 'target CGPA');

  int? completed = 0;
  double? current;
  if (!firstSemester) {
    completed = intValue(
      e.completed,
      CgpaField.completed,
      0,
      cgpaMaxCreditsCompleted,
      'credits completed',
    );
    // Needed with completed credits; checked whenever it is filled in.
    if ((completed != null && completed > 0) || e.current.trim().isNotEmpty) {
      current = cgpaValue(e.current, CgpaField.current, 'current CGPA');
    }
    if (completed == 0) current = null;
  }

  int? semester;
  if (requireSemesterCredits || e.semesterCredits.trim().isNotEmpty) {
    semester = intValue(
      e.semesterCredits,
      CgpaField.semesterCredits,
      1,
      cgpaMaxSemesterCredits,
      'credits this semester',
    );
  }

  if (errors.isNotEmpty || target == null || completed == null) {
    return CgpaValidation._(null, null, errors);
  }
  return CgpaValidation._(
    StudentCgpa(
      currentCgpa: current,
      creditsCompleted: completed,
      targetCgpa: target,
    ),
    semester,
    const {},
  );
}
