import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:Skolar/core/errors/failures.dart';
import 'package:Skolar/core/network/pyq_service.dart';
import 'package:Skolar/core/network/supabase_auth_interceptor.dart';
import 'package:Skolar/features/exam_prediction_with_bank/questions_feature/exam_prediction_datasource.dart';
import 'package:Skolar/features/exam_prediction_with_bank/questions_feature/exam_prediction_dto.dart';
import 'package:Skolar/features/exam_prediction_with_bank/questions_feature/exam_prediction_pages.dart';
import 'package:Skolar/features/exam_prediction_with_bank/questions_feature/exam_prediction_provider.dart';
import 'package:Skolar/features/exam_prediction_with_bank/questions_feature/exam_prediction_widgets.dart';
import 'package:Skolar/features/mock_tests/data/datasources/mock_test_datasource.dart';
import 'package:Skolar/features/mock_tests/data/dtos/mock_test_dto.dart';
import 'package:Skolar/features/mock_tests/data/repository_impl/mock_test_repository_impl.dart';
import 'package:Skolar/features/mock_tests/presentation/pages/mock_tests_pages.dart';
import 'package:Skolar/features/pyq_upload/presentation/pages/pyq_upload_pages.dart';

DioException _dio(DioExceptionType type, {int? status}) {
  final options = RequestOptions(path: '/generate');
  return DioException(
    requestOptions: options,
    type: type,
    response: status == null
        ? null
        : Response<dynamic>(requestOptions: options, statusCode: status),
  );
}

/// A Dio that records every request and never sends one.
(Dio, List<RequestOptions>) _recordingDio() {
  final sent = <RequestOptions>[];
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        sent.add(options);
        handler.reject(
          DioException(
            requestOptions: options,
            type: DioExceptionType.connectionError,
          ),
        );
      },
    ),
  );
  return (dio, sent);
}

void _expectPlain(String message) {
  for (final word in [
    'http',
    'Dio',
    'Exception',
    'status code',
    'Instance of',
    'Failed to',
  ]) {
    expect(message, isNot(contains(word)), reason: message);
  }
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-anon-key',
      authOptions: const FlutterAuthClientOptions(detectSessionInUri: false),
    );
  });

  group('errors are plain', () {
    test('timeouts, no connection and 5xx get their own messages', () {
      expect(
        pyqExceptionFrom(_dio(DioExceptionType.receiveTimeout)).kind,
        PyqErrorKind.slow,
      );
      expect(
        pyqExceptionFrom(_dio(DioExceptionType.connectionError)).kind,
        PyqErrorKind.unreachable,
      );
      expect(
        pyqExceptionFrom(_dio(DioExceptionType.unknown)).kind,
        PyqErrorKind.unreachable,
      );
      final server = pyqExceptionFrom(
        _dio(DioExceptionType.badResponse, status: 503),
      );
      expect(server.kind, PyqErrorKind.server);
      final rejected = pyqExceptionFrom(
        _dio(DioExceptionType.badResponse, status: 422),
      );
      expect(rejected.kind, PyqErrorKind.rejected);
      expect(rejected.status, 422);
    });

    test('every message is plain', () {
      for (final kind in PyqErrorKind.values) {
        _expectPlain(PyqException(kind).message);
      }
      expect(
        const PyqException(PyqErrorKind.notAvailable).message,
        'Not available yet',
      );
    });

    test('technical text never reaches the screen', () {
      final technical = Exception(
        'DioException [connection error]: http://10.0.0.5:8090/generate',
      );
      final m = pyqErrorMessage(technical);
      _expectPlain(m);
      expect(m, 'Something went wrong. Please try again.');
      expect(
        pyqErrorMessage(const ServerFailure('Plain text.')),
        'Plain text.',
      );
      expect(
        pyqErrorMessage(const PleaseSignInAgainException()),
        'Please sign in again.',
      );
    });

    test('upload failures say what is wrong with the file, plainly', () {
      expect(
        pyqUploadErrorMessage(
          const PyqException(PyqErrorKind.rejected, status: 422),
        ),
        'No questions were found in this PDF.',
      );
      expect(
        pyqUploadErrorMessage(
          const PyqException(PyqErrorKind.rejected, status: 413),
        ),
        'This file is too large.',
      );
      expect(
        pyqUploadErrorMessage(const PyqException(PyqErrorKind.server)),
        const PyqException(PyqErrorKind.server).message,
      );
      _expectPlain(
        pyqUploadErrorMessage(Exception('SocketException: refused 10.0.0.5')),
      );
    });

    test('mock test failures are stored as plain text', () async {
      final repo = MockTestRepositoryImpl(
        _FakeMockSource(const PyqException(PyqErrorKind.slow)),
      );
      final result = await repo.fetchMcqQuestions(
        subject: 'OS',
        college: 'BPHC',
        examType: 'quiz1',
        count: 5,
        k: 5,
      );
      expect(
        result.fold((f) => f.message, (_) => 'ok'),
        const PyqException(PyqErrorKind.slow).message,
      );
    });
  });

  group('without PYQ no request is sent', () {
    test('exam prediction datasource', () async {
      final (dio, sent) = _recordingDio();
      final source = ExamPredictionRemoteDataSourceImpl(
        dio: dio,
        pyqAvailable: false,
      );
      final calls = <Future<Object?> Function()>[
        () => source.getStats(college: 'BPHC'),
        () => source.getQuestions(college: 'BPHC'),
        () => source.generateQuestion(subject: 'OS', college: 'BPHC', k: 5),
        () => source.uploadPyq(
          filePath: 'paper.pdf',
          subject: 'OS',
          paperYear: 2025,
          examType: 'compre',
          college: 'BPHC',
        ),
      ];
      for (final call in calls) {
        await expectLater(
          call(),
          throwsA(
            isA<PyqException>().having(
              (e) => e.kind,
              'kind',
              PyqErrorKind.notAvailable,
            ),
          ),
        );
      }
      expect(sent, isEmpty);
    });

    test('mock test datasource', () async {
      final (dio, sent) = _recordingDio();
      final source = MockTestRemoteDataSourceImpl(
        dio: dio,
        pyqAvailable: false,
      );
      await expectLater(
        source.fetchMcqQuestions(
          subject: 'OS',
          college: 'BPHC',
          examType: 'quiz1',
          count: 5,
          k: 5,
        ),
        throwsA(isA<PyqException>()),
      );
      await expectLater(
        source.fetchOpenQuestions(
          subject: 'OS',
          college: 'BPHC',
          examType: 'quiz1',
          count: 5,
          k: 5,
        ),
        throwsA(isA<PyqException>()),
      );
      expect(sent, isEmpty);
    });
  });

  group('screens without PYQ say "Not available yet"', () {
    Future<_FakeExamSource> pump(
      WidgetTester tester,
      Widget page, {
      bool available = false,
      Object? failure,
    }) async {
      final source = _FakeExamSource(failure);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            pyqAvailableProvider.overrideWithValue(available),
            examPredictionDataSourceProvider.overrideWithValue(source),
          ],
          child: MaterialApp(home: page),
        ),
      );
      await tester.pump();
      await tester.pump();
      return source;
    }

    testWidgets('Exam Prediction', (tester) async {
      final source = await pump(tester, const ExamPredictionPage());
      expect(find.text(pyqNotAvailableTitle), findsOneWidget);
      expect(source.calls, 0);
    });

    testWidgets('Mock Tests', (tester) async {
      await pump(tester, const MockTestPage());
      expect(find.text(pyqNotAvailableTitle), findsOneWidget);
    });

    testWidgets('PYQ upload', (tester) async {
      final source = await pump(tester, const PyqUploadPage());
      expect(find.text(pyqNotAvailableTitle), findsOneWidget);
      expect(source.calls, 0);
    });

    testWidgets('a PYQ that fails shows a plain message and retries', (
      tester,
    ) async {
      final source = await pump(
        tester,
        const ExamPredictionPage(),
        available: true,
        failure: const PyqException(PyqErrorKind.server),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final message = const PyqException(PyqErrorKind.server).message;
      expect(find.text(message), findsWidgets);
      expect(find.textContaining('Instance of'), findsNothing);
      expect(find.textContaining('Exception'), findsNothing);

      final before = source.statsCalls;
      await tester.tap(find.text('Try again').first);
      await tester.pump();
      await tester.pump();
      expect(source.statsCalls, greaterThan(before));
    });
  });

  testWidgets('ErrorCard offers Try again only with a retry', (tester) async {
    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              ErrorCard(message: 'Plain.', onRetry: () => tapped++),
              const ErrorCard(message: 'No retry.'),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Try again'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    expect(tapped, 1);
  });
}

class _FakeExamSource implements ExamPredictionRemoteDataSource {
  _FakeExamSource(this.failure);

  final Object? failure;
  int calls = 0;
  int statsCalls = 0;

  Never _fail() => throw failure ?? StateError('not expected in this test');

  @override
  Future<QuestionBankStatsDto> getStats({required String college}) async {
    calls++;
    statsCalls++;
    _fail();
  }

  @override
  Future<QuestionsResponseDto> getQuestions({
    required String college,
    String? subject,
    int? paperYear,
    String? examType,
    String? questionType,
  }) async {
    calls++;
    _fail();
  }

  @override
  Future<GeneratedQuestionDto> generateQuestion({
    required String subject,
    required String college,
    required int k,
    int? yearFrom,
    int? yearTo,
  }) async {
    calls++;
    _fail();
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
    calls++;
    _fail();
  }
}

class _FakeMockSource implements MockTestRemoteDataSource {
  _FakeMockSource(this.failure);

  final Object failure;

  @override
  Future<List<QuizQuestionDto>> fetchMcqQuestions({
    required String subject,
    required String college,
    required String examType,
    required int count,
    required int k,
    int? yearFrom,
    int? yearTo,
  }) async => throw failure;

  @override
  Future<List<OpenQuestionDto>> fetchOpenQuestions({
    required String subject,
    required String college,
    required String examType,
    required int count,
    required int k,
    int? yearFrom,
    int? yearTo,
  }) async => throw failure;

  @override
  Future<List<OpenQuestionDto>> fetchQuestionsByIds({
    required List<String> questionIds,
  }) async => throw failure;
}
