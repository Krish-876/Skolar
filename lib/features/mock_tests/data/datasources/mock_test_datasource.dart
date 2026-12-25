import 'package:dio/dio.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show Supabase, SupabaseClient;
import 'package:Skolar/core/config/environment.dart';
import 'package:Skolar/core/network/pyq_service.dart';
import 'package:Skolar/core/network/supabase_auth_interceptor.dart';
import 'package:Skolar/features/mock_tests/data/dtos/mock_test_dto.dart';

abstract class MockTestRemoteDataSource {
  Future<List<QuizQuestionDto>> fetchMcqQuestions({
    required String subject,
    required String college,
    required String examType,
    required int count,
    required int k,
    int? yearFrom,
    int? yearTo,
  });

  Future<List<OpenQuestionDto>> fetchOpenQuestions({
    required String subject,
    required String college,
    required String examType,
    required int count,
    required int k,
    int? yearFrom,
    int? yearTo,
  });

  Future<List<OpenQuestionDto>> fetchQuestionsByIds({
    required List<String> questionIds,
  });
}

class MockTestRemoteDataSourceImpl implements MockTestRemoteDataSource {
  final Dio _dio;
  final bool _pyqAvailable;
  SupabaseClient get _supabase => Supabase.instance.client;

  /// [pyqAvailable] defaults to whether this build has a PYQ server; without
  /// one the PYQ calls throw [PyqException] (notAvailable) and send nothing.
  /// [fetchQuestionsByIds] reads Supabase, so it works either way.
  MockTestRemoteDataSourceImpl({Dio? dio, bool? pyqAvailable})
    : _pyqAvailable = pyqAvailable ?? Environment.currentEnvironment().hasPyq,
      _dio =
          dio ??
          Dio(
            BaseOptions(
              baseUrl: Environment.currentEnvironment().pyqApiBaseUrl ?? '',
              connectTimeout: const Duration(seconds: 30),
              receiveTimeout: const Duration(minutes: 5),
            ),
          ) {
    _dio.interceptors.add(SupabaseAuthInterceptor(dio: _dio));
  }

  void _requirePyq() {
    if (!_pyqAvailable) throw const PyqException(PyqErrorKind.notAvailable);
  }

  void _requireSignedInSession() {
    if (Supabase.instance.client.auth.currentUser == null ||
        Supabase.instance.client.auth.currentSession?.accessToken == null) {
      throw const PleaseSignInAgainException();
    }
  }

  @override
  Future<List<QuizQuestionDto>> fetchMcqQuestions({
    required String subject,
    required String college,
    required String examType,
    required int count,
    required int k,
    int? yearFrom,
    int? yearTo,
  }) async {
    _requirePyq();
    _requireSignedInSession();
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/generate-batch',
        data: {
          'subject': subject,
          'college': college,
          'exam_type': examType,
          'count': count,
          'k': k,
          'year_from': ?yearFrom,
          'year_to': ?yearTo,
        },
      );
      final rawList = response.data!['questions'] as List<dynamic>;
      return rawList
          .map((e) => QuizQuestionDto.fromJson(e as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      throw pyqExceptionFrom(e);
    }
  }

  @override
  Future<List<OpenQuestionDto>> fetchOpenQuestions({
    required String subject,
    required String college,
    required String examType,
    required int count,
    required int k,
    int? yearFrom,
    int? yearTo,
  }) async {
    _requirePyq();
    _requireSignedInSession();
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/generate-open-batch',
        data: {
          'subject': subject,
          'college': college,
          'exam_type': examType,
          'count': count,
          'k': k,
          'with_answers': false,
          'year_from': ?yearFrom,
          'year_to': ?yearTo,
        },
      );
      final rawList = response.data!['questions'] as List<dynamic>;
      return rawList
          .map((e) => OpenQuestionDto.fromJson(e as Map<String, dynamic>))
          .toList();
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      throw pyqExceptionFrom(e);
    }
  }

  @override
  Future<List<OpenQuestionDto>> fetchQuestionsByIds({
    required List<String> questionIds,
  }) async {
    try {
      final response = await _supabase
          .from('questions')
          .select('id, question_text, marks, question_type, subject, exam_type')
          .inFilter('id', questionIds);

      return (response as List<dynamic>)
          .map(
            (row) => OpenQuestionDto(
              question: row['question_text'] as String,
              subject: row['subject'] as String,
              marks: row['marks'] as int,
              modelAnswer:
                  '', // not stored — shown as "No model answer available"
            ),
          )
          .toList();
    } catch (e) {
      throw Exception('Failed to fetch questions by ids: $e');
    }
  }
}
