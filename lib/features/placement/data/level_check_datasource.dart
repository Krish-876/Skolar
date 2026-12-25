import 'dart:async' show TimeoutException;
import 'dart:io' show SocketException;

import 'package:dio/dio.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/network/supabase_auth_interceptor.dart';
import '../domain/level_check.dart';
import 'placement_forecast_datasource.dart'
    show ForecastErrorKind, ForecastException;

/// The level check's content (read-only for students), the student's coding
/// language and their taps. Row-level security lets a student read and write
/// only their own language and result rows; every query here also filters by
/// the signed-in user's id. The database sets the day a tap is recorded on
/// and refuses a change on a later day (PR001).
class LevelCheckDataSource {
  final SupabaseClient _client;
  final String? Function() _currentUserId;

  LevelCheckDataSource(this._client, {String? Function()? currentUserId})
    : _currentUserId = currentUserId ?? (() => _client.auth.currentUser?.id);

  String get _userId =>
      _currentUserId() ?? (throw StateError('No authenticated user'));

  static const _answerColumns =
      'id, level_check_problem_id, study_resource_id, outcome, recorded_on, '
      'created_at';

  Future<CodingLanguage?> loadLanguage() async {
    final row = await _client
        .from('student_coding_language')
        .select('language')
        .eq('user_id', _userId)
        .maybeSingle();
    return CodingLanguage.fromApi(row?['language']);
  }

  /// The parts with their active problems, the language and every
  /// level-check tap of this student.
  Future<LevelCheckData> loadCheck() async {
    final userId = _userId;
    final parts = _client
        .from('level_check_parts')
        .select(
          'part, position, name, minutes, '
          'level_check_problems(id, part, position, title, url, source, '
          'is_active)',
        )
        .order('position', ascending: true);
    final answers = _client
        .from('student_problem_results')
        .select(_answerColumns)
        .eq('user_id', userId)
        .not('level_check_problem_id', 'is', null);
    // Future.wait handles every error, not only the first one's.
    final results = await Future.wait<Object?>([
      parts,
      answers,
      loadLanguage(),
    ]);
    final partRows = results[0] as List<Map<String, dynamic>>;
    final answerRows = results[1] as List<Map<String, dynamic>>;
    return LevelCheckData(
      parts: [for (final r in partRows) ?_part(r)]
        ..sort((a, b) => a.position.compareTo(b.position)),
      language: results[2] as CodingLanguage?,
      answers: {
        for (final a in answerRows.map(ProblemAnswer.fromRow))
          if (a != null && a.checkProblemId != null) a.checkProblemId!: a,
      },
    );
  }

  static CheckPart? _part(Map<String, dynamic> r) {
    final id = r['part'], name = r['name'];
    if (id is! String || name is! String) return null;
    final problems = <CheckProblem>[
      for (final p in (r['level_check_problems'] as List?) ?? const [])
        if (p is Map &&
            p['is_active'] != false &&
            p['id'] is String &&
            p['title'] is String &&
            p['url'] is String &&
            (p['url'] as String).startsWith('https://'))
          CheckProblem(
            id: p['id'] as String,
            part: id,
            position: (p['position'] as num?)?.toInt() ?? 0,
            title: (p['title'] as String).trim(),
            url: p['url'] as String,
            source: p['source'] as String?,
          ),
    ]..sort((a, b) => a.position.compareTo(b.position));
    return CheckPart(
      id: id,
      position: (r['position'] as num?)?.toInt() ?? 0,
      name: name.trim(),
      minutes: (r['minutes'] as num?)?.toInt() ?? 0,
      problems: problems,
    );
  }

  /// Whether the student has any level-check tap (one tiny read).
  Future<bool> hasCheckResult() async {
    final rows = await _client
        .from('student_problem_results')
        .select('id')
        .eq('user_id', _userId)
        .not('level_check_problem_id', 'is', null)
        .limit(1);
    return rows.isNotEmpty;
  }

  /// This student's taps on linked problems, newest first.
  Future<List<ProblemAnswer>> loadPracticeAnswers() async {
    final rows = await _client
        .from('student_problem_results')
        .select(_answerColumns)
        .eq('user_id', _userId)
        .not('study_resource_id', 'is', null)
        .order('created_at', ascending: false);
    return [
      for (final a in rows.map(ProblemAnswer.fromRow))
        if (a != null && a.resourceId != null) a,
    ];
  }

  Future<void> saveLanguage(CodingLanguage language) =>
      _client.from('student_coding_language').upsert({
        'user_id': _userId,
        'language': language.apiValue,
      }, onConflict: 'user_id');

  /// One tap on a level-check problem: the first, or a change on the same day
  /// (one row per problem; the database refuses a later change).
  Future<void> saveCheckAnswer(String problemId, ProblemOutcome outcome) =>
      _client.from('student_problem_results').upsert({
        'user_id': _userId,
        'level_check_problem_id': problemId,
        'outcome': outcome.apiValue,
      }, onConflict: 'user_id,level_check_problem_id');

  /// One tap on a linked problem: changes [today]'s tap when there is one,
  /// else adds a new one (a linked problem may be answered on many days).
  Future<void> savePracticeAnswer(
    String resourceId,
    ProblemOutcome outcome, {
    ProblemAnswer? today,
  }) {
    final userId = _userId;
    if (today != null) {
      return _client
          .from('student_problem_results')
          .update({'outcome': outcome.apiValue})
          .eq('id', today.id)
          .eq('user_id', userId);
    }
    return _client.from('student_problem_results').insert({
      'user_id': userId,
      'study_resource_id': resourceId,
      'outcome': outcome.apiValue,
    });
  }
}

/// `GET /level-check/{user_id}` through the Nova API client: the outcome the
/// server works out (rules in backend/nova/services/level_check.py). Every
/// failure becomes a [ForecastException], as for the Placement check.
class LevelCheckApi {
  final Dio _dio;
  final String? Function() _currentUserId;

  LevelCheckApi(this._dio, {required String? Function() currentUserId})
    : _currentUserId = currentUserId;

  Future<LevelCheckOutcome> load(String userId) async {
    if (_currentUserId() != userId) {
      throw const ForecastException(ForecastErrorKind.signedOut);
    }
    final Response<dynamic> response;
    try {
      response = await _dio.get<dynamic>('/level-check/$userId');
    } on DioException catch (e) {
      if (e.error is PleaseSignInAgainException ||
          e.response?.statusCode == 401) {
        throw const ForecastException(ForecastErrorKind.signedOut);
      }
      final offline =
          e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionError ||
          e.error is SocketException;
      throw ForecastException(
        offline ? ForecastErrorKind.offline : ForecastErrorKind.server,
        e.message,
      );
    } on SocketException catch (e) {
      throw ForecastException(ForecastErrorKind.offline, e.message);
    } on TimeoutException catch (e) {
      throw ForecastException(ForecastErrorKind.offline, e.message);
    }
    final data = response.data;
    if (data is! Map) {
      throw const ForecastException(ForecastErrorKind.server, 'Not a result');
    }
    return LevelCheckOutcome.fromJson(Map<String, dynamic>.from(data));
  }
}
