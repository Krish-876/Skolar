import 'package:supabase_flutter/supabase_flutter.dart';

import '../../study_setup/domain/entities/study_setup.dart' show plainDate;
import '../domain/holiday.dart';

/// A refusal from `start_holiday` or `end_holiday`, with a message to show.
class HolidayException implements Exception {
  final String? code;
  final String message;

  const HolidayException(this.message, {this.code});

  /// Maps the error codes of 20270104090000_student_holidays.sql.
  static HolidayException fromPostgrest(PostgrestException e) {
    final message = switch (e.code) {
      'HD001' => 'Holiday mode is already on.',
      'HD002' => 'Holiday mode is already off.',
      '28000' => 'Please sign in again.',
      '42501' => 'One of those exams is not yours to change.',
      '22023' || '22004' => e.message,
      _ => 'Something went wrong. Please try again.',
    };
    return HolidayException(message, code: e.code);
  }

  @override
  String toString() => message;
}

/// The student's holidays. Every write is one of the SECURITY DEFINER
/// functions; the tables are read-only to the app.
abstract class HolidayRepository {
  /// The holiday that is on now, or null.
  Future<Holiday?> current();

  /// Every holiday that covers a day on or after [from], the open one
  /// included. For the streak, which skips holiday days.
  Future<List<Holiday>> since(DateTime from);

  /// Turns holiday mode on. Throws [HolidayException].
  Future<Holiday> start(HolidayChoice choice);

  /// Turns holiday mode off: today is a normal day. Throws [HolidayException].
  Future<void> end();
}

class HolidaySupabaseRepository implements HolidayRepository {
  final SupabaseClient _client;

  HolidaySupabaseRepository(this._client);

  static const _columns =
      'id, started_on, ended_on, keep_prep, prep_minutes_per_week, '
      'student_holiday_exams(exam_id, keep_prep)';

  String get _userId {
    final id = _client.auth.currentUser?.id;
    if (id == null) throw StateError('Not signed in');
    return id;
  }

  @override
  Future<Holiday?> current() async {
    final row = await _client
        .from('student_holidays')
        .select(_columns)
        .eq('user_id', _userId)
        .isFilter('ended_on', null)
        .maybeSingle();
    return row == null ? null : Holiday.fromRow(row);
  }

  @override
  Future<List<Holiday>> since(DateTime from) async {
    // A holiday covers up to the day before ended_on.
    final rows = await _client
        .from('student_holidays')
        .select('id, started_on, ended_on, keep_prep, prep_minutes_per_week')
        .eq('user_id', _userId)
        .or('ended_on.is.null,ended_on.gt.${plainDate(from)}');
    return [
      for (final r in rows as List<dynamic>)
        Holiday.fromRow(Map<String, dynamic>.from(r as Map)),
    ];
  }

  Future<Map<String, dynamic>> _rpc(
    String fn, [
    Map<String, dynamic>? params,
  ]) async {
    try {
      final res = await _client.rpc(fn, params: params);
      return Map<String, dynamic>.from(res as Map);
    } on PostgrestException catch (e) {
      throw HolidayException.fromPostgrest(e);
    }
  }

  @override
  Future<Holiday> start(HolidayChoice choice) async {
    final res = await _rpc('start_holiday', {
      'p_keep_prep': choice.keepPrep,
      'p_prep_minutes_per_week': choice.prepMinutesPerWeek,
      'p_exams': [
        for (final e in choice.exams.entries)
          {'exam_id': e.key, 'keep_prep': e.value},
      ],
    });
    return Holiday.fromRow(Map<String, dynamic>.from(res['holiday'] as Map));
  }

  @override
  Future<void> end() => _rpc('end_holiday');
}
