import 'package:Skolar/shared/models/exam_type.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/entities/study_setup.dart';
import '../../domain/entities/upcoming_event.dart';
import '../../domain/repositories/study_setup_repository.dart' show ExamDates;

const _capacityKey = 'capacity_hour_mapping';
const _gatesTable = 'student_gates';

abstract class StudySetupDataSource {
  /// Null when nobody is signed in.
  String? get userId;
  Future<WeekMinutes?> getStudyMinutes();
  Future<void> saveStudyMinutes(WeekMinutes minutes);
  Future<ExamDates> getExamDates();
  Future<void> saveExamDate(String userSubjectId, ExamType type, DateTime date);
  Future<void> clearExamDate(String userSubjectId, ExamType type);
  Future<UpcomingEvents> getUpcomingExams(DateTime today);

  /// Every gate not yet done, past ones included, soonest first.
  Future<List<StudentGate>> getOpenGates();

  /// Inserts [gate] when it has no id, else updates it. An update sends
  /// `career_unit_id` only when [goalChanged]; an insert always sends it.
  Future<void> saveGate(StudentGate gate, {bool goalChanged = true});
  Future<void> markGateDone(String gateId, DateTime at);
  Future<void> deleteGate(String gateId);
}

class StudySetupSupabaseDataSource implements StudySetupDataSource {
  final SupabaseClient _client;
  final String? Function()? _currentUserId;

  StudySetupSupabaseDataSource(
    this._client, {
    String? Function()? currentUserId,
  }) : _currentUserId = currentUserId;

  @override
  String? get userId =>
      _currentUserId != null ? _currentUserId() : _client.auth.currentUser?.id;

  String get _signedInUserId =>
      userId ?? (throw StateError('No authenticated user'));

  @override
  Future<WeekMinutes?> getStudyMinutes() async {
    // RLS also exposes global rows (user_id IS NULL), so filter to our own.
    final row = await _client
        .from('nova_config')
        .select('value')
        .eq('user_id', _signedInUserId)
        .eq('key', _capacityKey)
        .maybeSingle();
    return parseCapacityValue(row?['value']);
  }

  @override
  Future<void> saveStudyMinutes(WeekMinutes minutes) async {
    await _client.from('nova_config').upsert({
      'user_id': _signedInUserId,
      'key': _capacityKey,
      'value': capacityValue(minutes),
    }, onConflict: 'user_id,key');
  }

  @override
  Future<ExamDates> getExamDates() async {
    // RLS limits these rows to the student's own subjects.
    final rows = await _client
        .from('user_subject_exams')
        .select('user_subject_id, exam_type, exam_date');
    final dates = <String, Map<ExamType, DateTime>>{};
    for (final row in rows) {
      for (final type in examSlots) {
        if (type.apiValue != row['exam_type']) continue;
        (dates[row['user_subject_id'] as String] ??= {})[type] = DateTime.parse(
          row['exam_date'] as String,
        );
      }
    }
    return dates;
  }

  @override
  Future<void> saveExamDate(
    String userSubjectId,
    ExamType type,
    DateTime date,
  ) async {
    await _client.from('user_subject_exams').upsert({
      'user_subject_id': userSubjectId,
      'exam_type': type.apiValue,
      'exam_date': plainDate(date),
    }, onConflict: 'user_subject_id,exam_type');
  }

  @override
  Future<void> clearExamDate(String userSubjectId, ExamType type) async {
    await _client
        .from('user_subject_exams')
        .delete()
        .eq('user_subject_id', userSubjectId)
        .eq('exam_type', type.apiValue);
  }

  @override
  Future<UpcomingEvents> getUpcomingExams(DateTime today) async {
    _signedInUserId; // signed out is an error, not "no exams"
    // One query for every subject; RLS limits it to the student's own.
    final rows = await _client
        .from('user_subject_exams')
        .select(
          'user_subject_id, exam_type, exam_date, '
          'user_subjects!inner(subjects(name, short_name), '
          'custom_subjects(name, course_code))',
        )
        .gte('exam_date', plainDate(today))
        .order('exam_date', ascending: true);

    final events = [
      for (final row in rows)
        for (final type in examSlots)
          if (type.apiValue == row['exam_type'])
            UpcomingEvent(
              title: _subjectShortName(row['user_subjects']),
              subtitle: examLabel(type),
              date: DateTime.parse(row['exam_date'] as String),
              type: UpcomingEventType.exam,
              sourceId: row['user_subject_id'] as String,
            ),
    ];
    if (events.isNotEmpty) return (events: events, hasPast: false);

    // Nothing ahead: check once whether any date was ever set.
    final any = await _client.from('user_subject_exams').select('id').limit(1);
    return (events: events, hasPast: any.isNotEmpty);
  }

  @override
  Future<List<StudentGate>> getOpenGates() async {
    _signedInUserId; // signed out is an error, not "no gates"
    final rows = await _client
        .from(_gatesTable)
        .select(
          'id, title, kind, due_date, lead_days, source_url, checked_on, '
          'career_unit_id',
        )
        .eq('user_id', _signedInUserId)
        // No date filter: a missed gate stays until marked done or deleted.
        .isFilter('done_at', null)
        .order('due_date', ascending: true);
    return [for (final row in rows) StudentGate.fromRow(row)];
  }

  @override
  Future<void> saveGate(StudentGate gate, {bool goalChanged = true}) async {
    final userId = _signedInUserId;
    final id = gate.id;
    if (id == null) {
      await _client.from(_gatesTable).insert({
        'user_id': userId,
        ...gate.toRow(),
      });
    } else {
      final row = gate.toRow();
      if (!goalChanged) row.remove('career_unit_id');
      await _client
          .from(_gatesTable)
          .update(row)
          .eq('id', id)
          .eq('user_id', userId);
    }
  }

  @override
  Future<void> markGateDone(String gateId, DateTime at) async {
    await _client
        .from(_gatesTable)
        .update({'done_at': at.toUtc().toIso8601String()})
        .eq('id', gateId)
        .eq('user_id', _signedInUserId);
  }

  @override
  Future<void> deleteGate(String gateId) async {
    await _client
        .from(_gatesTable)
        .delete()
        .eq('id', gateId)
        .eq('user_id', _signedInUserId);
  }

  static String _subjectShortName(Object? userSubject) {
    final row = userSubject as Map<String, dynamic>;
    final catalog = row['subjects'] as Map<String, dynamic>?;
    final custom = row['custom_subjects'] as Map<String, dynamic>?;
    for (final name in [
      catalog?['short_name'],
      catalog?['name'],
      custom?['course_code'],
      custom?['name'],
    ]) {
      if (name is String && name.trim().isNotEmpty) return name.trim();
    }
    return 'Subject';
  }
}
