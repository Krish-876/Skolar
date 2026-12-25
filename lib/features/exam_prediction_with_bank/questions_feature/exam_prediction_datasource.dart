import 'dart:io';
import 'package:dio/dio.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Supabase;
import 'package:Skolar/core/config/environment.dart';
import 'package:Skolar/core/network/pyq_service.dart';
import 'package:Skolar/core/network/supabase_auth_interceptor.dart';
import 'package:Skolar/features/exam_prediction_with_bank/questions_feature/exam_prediction_dto.dart';

abstract class ExamPredictionRemoteDataSource {
  Future<GeneratedQuestionDto> generateQuestion({
    required String subject,
    required String college,
    required int k,
    int? yearFrom,
    int? yearTo,
  });

  Future<UploadResultDto> uploadPyq({
    required String filePath,
    required String subject,
    required int paperYear,
    required String? examType,
    required String college,
    // ── New optional fields — wired to uploaded_pdfs + questions tables ──
    String? subjectId,
    String? campusId,
    String? docType,
  });

  Future<QuestionBankStatsDto> getStats({required String college});

  Future<QuestionsResponseDto> getQuestions({
    required String college,
    String? subject,
    int? paperYear,
    String? examType,
    String? questionType,
  });
}

class ExamPredictionRemoteDataSourceImpl
    implements ExamPredictionRemoteDataSource {
  final Dio _dio;
  final bool _pyqAvailable;

  /// [pyqAvailable] defaults to whether this build has a PYQ server; without
  /// one every call throws [PyqException] (notAvailable) and sends nothing.
  ExamPredictionRemoteDataSourceImpl({Dio? dio, bool? pyqAvailable})
    : _pyqAvailable = pyqAvailable ?? Environment.currentEnvironment().hasPyq,
      _dio =
          dio ??
          Dio(
            BaseOptions(
              baseUrl: Environment.currentEnvironment().pyqApiBaseUrl ?? '',
              connectTimeout: const Duration(seconds: 30),
              receiveTimeout: const Duration(minutes: 5),
              sendTimeout: const Duration(minutes: 2),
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
  Future<GeneratedQuestionDto> generateQuestion({
    required String subject,
    required String college,
    required int k,
    int? yearFrom,
    int? yearTo,
  }) async {
    _requirePyq();
    _requireSignedInSession();
    try {
      final body = <String, dynamic>{
        'subject': subject,
        'college': college,
        'k': k,
        'year_from': ?yearFrom,
        'year_to': ?yearTo,
      };
      final response = await _dio.post<Map<String, dynamic>>(
        '/generate',
        data: body,
      );
      return GeneratedQuestionDto.fromJson(response.data!);
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      throw pyqExceptionFrom(e);
    }
  }

  @override
  Future<UploadResultDto> uploadPyq({
    required String filePath,
    required String subject,
    required int paperYear,
    required String? examType,
    required String college,
    String? subjectId,
    String? campusId,
    String? docType,
  }) async {
    _requirePyq();
    _requireSignedInSession();
    try {
      final formData = FormData.fromMap({
        'file': await MultipartFile.fromFile(
          filePath,
          filename: File(filePath).uri.pathSegments.last,
        ),
        'subject': subject,
        'paper_year': paperYear,
        'exam_type': ?examType,
        'college': college,
        // Only include new fields if provided — backend treats them as optional
        'subject_id': ?subjectId,
        'campus_id': ?campusId,
        'doc_type': ?docType,
      });
      final response = await _dio.post<Map<String, dynamic>>(
        '/upload-pyq',
        data: formData,
      );
      return UploadResultDto.fromJson(response.data!);
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      throw pyqExceptionFrom(e);
    }
  }

  @override
  Future<QuestionBankStatsDto> getStats({required String college}) async {
    _requirePyq();
    _requireSignedInSession();
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/stats',
        queryParameters: {'college': college},
      );
      return QuestionBankStatsDto.fromJson(response.data!);
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      throw pyqExceptionFrom(e);
    }
  }

  @override
  Future<QuestionsResponseDto> getQuestions({
    required String college,
    String? subject,
    int? paperYear,
    String? examType,
    String? questionType,
  }) async {
    _requirePyq();
    _requireSignedInSession();
    try {
      final queryParams = <String, dynamic>{
        'college': college,
        'subject': ?subject,
        'paper_year': ?paperYear,
        'exam_type': ?examType,
        'question_type': ?questionType,
      };
      final response = await _dio.get<Map<String, dynamic>>(
        '/questions',
        queryParameters: queryParams,
      );
      return QuestionsResponseDto.fromJson(response.data!);
    } on DioException catch (e) {
      rethrowIfSessionExpired(e);
      throw pyqExceptionFrom(e);
    }
  }
}
