import 'package:supabase_flutter/supabase_flutter.dart';

import '../../study_setup/domain/entities/study_setup.dart' show plainDate;
import '../domain/student_semester.dart';
import '../domain/usual_semester_dates.dart';

/// A refusal from one of the semester functions, with a message to show.
class SemesterException implements Exception {
  final String? code;
  final String message;

  const SemesterException(this.message, {this.code});

  /// Maps the error codes of 20261230090000_student_semesters.sql.
  static SemesterException fromPostgrest(PostgrestException e) {
    final message = switch (e.code) {
      'SM001' => 'You have no open semester.',
      'SM002' => 'The next semester has to come after the current one.',
      'SM003' =>
        'You have added subjects to the new semester. Remove them first, then reopen the last one.',
      'SM004' => 'There is no earlier semester to reopen.',
      'SM005' => 'Those dates belong to a different semester.',
      'SM006' => 'Close the semester before adding its result.',
      '42501' => 'That is not allowed.',
      '22023' || '22004' => e.message,
      _ => 'Something went wrong. Please try again.',
    };
    return SemesterException(message, code: e.code);
  }

  @override
  String toString() => message;
}

/// What `close_semester` did.
class CloseSemesterResult {
  /// False when the next semester was already the open one (a repeated tap).
  final bool closed;
  final StudentSemester open;
  final int tasksDropped;

  const CloseSemesterResult({
    required this.closed,
    required this.open,
    required this.tasksDropped,
  });
}

/// The student's semesters. Every write is one of the SECURITY DEFINER
/// functions; the table itself is read-only to the app.
abstract class SemesterRepository {
  /// Every semester of the signed-in student, newest first.
  Future<List<StudentSemester>> getSemesters();

  /// Null when the config row is missing or unreadable.
  Future<UsualSemesterDates?> getUsualDates();

  /// Catalog subjects of the student's campus for a year and semester.
  Future<List<CatalogSubject>> getCatalog({
    required int yearOfStudy,
    required int semester,
  });

  /// How many subjects the semester [label] has.
  Future<int> countSubjects(String label);

  /// Exams on or after [today] of the subjects in semester [label].
  Future<List<ExamAhead>> examsAhead(String label, DateTime today);

  /// Adds catalog subjects to the open semester [label].
  Future<void> addSubjects(String label, List<String> subjectIds);

  Future<StudentSemester> openFirstSemester(
    SemesterChoice choice, {
    int? credits,
  });

  Future<CloseSemesterResult> closeSemester(
    SemesterChoice next, {
    List<String> subjectIds = const [],
  });

  Future<StudentSemester> reopenLastSemester();

  Future<StudentSemester> updateDates(DateTime startsOn, DateTime endsOn);

  Future<StudentSemester> setCredits(int? credits);

  /// Records a closed semester's result from the grade sheet: the new CGPA
  /// and total credits completed (SGPA optional, stored only). Returns
  /// whether the CGPA target data was replaced with them.
  Future<bool> addResult(
    String semesterId, {
    required double cgpa,
    required int creditsCompleted,
    double? sgpa,
  });
}

class SemesterSupabaseRepository implements SemesterRepository {
  final SupabaseClient _client;

  SemesterSupabaseRepository(this._client);

  String get _userId {
    final id = _client.auth.currentUser?.id;
    if (id == null) throw StateError('Not signed in');
    return id;
  }

  Future<Map<String, dynamic>> _rpc(
    String fn,
    Map<String, dynamic> params,
  ) async {
    try {
      final res = await _client.rpc(fn, params: params);
      return Map<String, dynamic>.from(res as Map);
    } on PostgrestException catch (e) {
      throw SemesterException.fromPostgrest(e);
    }
  }

  StudentSemester _semester(
    Map<String, dynamic> res, [
    String key = 'semester',
  ]) => StudentSemester.fromRow(Map<String, dynamic>.from(res[key] as Map));

  @override
  Future<List<StudentSemester>> getSemesters() async {
    final rows = await _client
        .from('student_semesters')
        .select(
          'id, label, year_of_study, semester, starts_on, ends_on, credits, closed_at, summary',
        )
        .eq('user_id', _userId);
    final list = [
      for (final r in rows as List<dynamic>)
        StudentSemester.fromRow(Map<String, dynamic>.from(r as Map)),
    ]..sort((a, b) => b.sortKey.compareTo(a.sortKey));
    return list;
  }

  @override
  Future<UsualSemesterDates?> getUsualDates() async {
    final row = await _client
        .from('nova_config')
        .select('value')
        .eq('key', UsualSemesterDates.configKey)
        .isFilter('user_id', null)
        .maybeSingle();
    return UsualSemesterDates.fromConfig(row?['value']);
  }

  @override
  Future<List<CatalogSubject>> getCatalog({
    required int yearOfStudy,
    required int semester,
  }) async {
    final user = await _client
        .from('users')
        .select('campus_id')
        .eq('id', _userId)
        .maybeSingle();
    final campus = user?['campus_id'] as String?;
    if (campus == null) return const [];
    final rows = await _client
        .from('subjects')
        .select('id, name, short_name, credits')
        .eq('campus_id', campus)
        .eq('academic_year', yearOfStudy)
        .eq('semester', semester)
        .order('name');
    return [
      for (final r in rows as List<dynamic>)
        CatalogSubject(
          id: r['id'] as String,
          name: r['name'] as String,
          shortName: r['short_name'] as String?,
          credits: (r['credits'] as num?)?.toInt(),
        ),
    ];
  }

  @override
  Future<int> countSubjects(String label) async {
    final rows = await _client
        .from('user_subjects')
        .select('id')
        .eq('user_id', _userId)
        .eq('semester', label);
    return (rows as List<dynamic>).length;
  }

  @override
  Future<List<ExamAhead>> examsAhead(String label, DateTime today) async {
    final rows = await _client
        .from('user_subject_exams')
        .select(
          'id, exam_type, exam_date, '
          'user_subjects!inner(semester, subjects(name, short_name), custom_subjects(name, course_code))',
        )
        .eq('user_subjects.semester', label)
        .gte('exam_date', plainDate(today))
        .order('exam_date');
    return [
      for (final r in rows as List<dynamic>)
        ExamAhead(
          _subjectName(r['user_subjects']),
          r['exam_type'] as String,
          DateTime.parse(r['exam_date'] as String),
          id: r['id'] as String?,
        ),
    ];
  }

  static String _subjectName(Object? us) {
    if (us is! Map) return 'A subject';
    final s = us['subjects'], c = us['custom_subjects'];
    if (s is Map)
      return (s['short_name'] ?? s['name'] ?? 'A subject') as String;
    if (c is Map)
      return (c['course_code'] ?? c['name'] ?? 'A subject') as String;
    return 'A subject';
  }

  @override
  Future<void> addSubjects(String label, List<String> subjectIds) async {
    if (subjectIds.isEmpty) return;
    await _client.from('user_subjects').insert([
      for (final id in subjectIds.toSet())
        {'user_id': _userId, 'subject_id': id, 'semester': label},
    ]);
  }

  @override
  Future<StudentSemester> openFirstSemester(
    SemesterChoice choice, {
    int? credits,
  }) async => _semester(
    await _rpc('open_first_semester', {
      'p_year_of_study': choice.yearOfStudy,
      'p_semester': choice.semester,
      'p_starts_on': plainDate(choice.startsOn),
      'p_ends_on': plainDate(choice.endsOn),
      'p_credits': credits,
    }),
  );

  @override
  Future<CloseSemesterResult> closeSemester(
    SemesterChoice next, {
    List<String> subjectIds = const [],
  }) async {
    final res = await _rpc('close_semester', {
      'p_year_of_study': next.yearOfStudy,
      'p_semester': next.semester,
      'p_starts_on': plainDate(next.startsOn),
      'p_ends_on': plainDate(next.endsOn),
      'p_subject_ids': subjectIds,
    });
    return CloseSemesterResult(
      closed: res['status'] == 'closed',
      open: _semester(res),
      tasksDropped: (res['tasks_dropped'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<StudentSemester> reopenLastSemester() async =>
      _semester(await _rpc('reopen_last_semester', {}));

  @override
  Future<StudentSemester> updateDates(
    DateTime startsOn,
    DateTime endsOn,
  ) async => _semester(
    await _rpc('update_semester_dates', {
      'p_starts_on': plainDate(startsOn),
      'p_ends_on': plainDate(endsOn),
    }),
  );

  @override
  Future<StudentSemester> setCredits(int? credits) async =>
      _semester(await _rpc('set_semester_credits', {'p_credits': credits}));

  @override
  Future<bool> addResult(
    String semesterId, {
    required double cgpa,
    required int creditsCompleted,
    double? sgpa,
  }) async {
    final res = await _rpc('add_semester_result', {
      'p_semester_id': semesterId,
      'p_cgpa': cgpa,
      'p_credits_completed': creditsCompleted,
      'p_sgpa': sgpa,
    });
    return res['cgpa_updated'] == true;
  }
}
