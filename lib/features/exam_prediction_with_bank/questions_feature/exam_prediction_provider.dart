import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/core/network/pyq_service.dart';
import 'package:Skolar/features/exam_prediction_with_bank/questions_feature/exam_prediction_datasource.dart';
import 'package:Skolar/features/exam_prediction_with_bank/questions_feature/exam_prediction_entity.dart';
import 'package:Skolar/features/exam_prediction_with_bank/questions_feature/exam_prediction_repository_impl.dart';
import 'package:Skolar/features/exam_prediction_with_bank/questions_feature/exam_prediction_usecases.dart';

import 'package:Skolar/shared/providers/global_providers.dart'
    show userProvider;

// ---------------------------------------------------------------------------
// Infrastructure providers
// ---------------------------------------------------------------------------

final examPredictionDataSourceProvider =
    Provider<ExamPredictionRemoteDataSource>(
      (_) => ExamPredictionRemoteDataSourceImpl(),
    );

final examPredictionRepositoryProvider = Provider<ExamPredictionRepositoryImpl>(
  (ref) =>
      ExamPredictionRepositoryImpl(ref.read(examPredictionDataSourceProvider)),
);

// ---------------------------------------------------------------------------
// Use-case providers
// ---------------------------------------------------------------------------

final generateQuestionUseCaseProvider = Provider<GenerateQuestionUseCase>(
  (ref) => GenerateQuestionUseCase(ref.read(examPredictionRepositoryProvider)),
);

final uploadPyqUseCaseProvider = Provider<UploadPyqUseCase>(
  (ref) => UploadPyqUseCase(ref.read(examPredictionRepositoryProvider)),
);

final getStatsUseCaseProvider = Provider<GetStatsUseCase>(
  (ref) => GetStatsUseCase(ref.read(examPredictionRepositoryProvider)),
);

final getQuestionsUseCaseProvider = Provider<GetQuestionsUseCase>(
  (ref) => GetQuestionsUseCase(ref.read(examPredictionRepositoryProvider)),
);

// ---------------------------------------------------------------------------
// Stats notifier
// ---------------------------------------------------------------------------

class StatsNotifier extends AsyncNotifier<QuestionBankStats?> {
  @override
  Future<QuestionBankStats?> build() async {
    if (!ref.read(pyqAvailableProvider)) return null; // nothing to ask
    final college = ref.read(userProvider).college;
    final result = await ref
        .read(getStatsUseCaseProvider)
        .call(college: college);
    return result.fold((_) => null, (s) => s);
  }

  Future<void> refresh() async {
    if (!ref.read(pyqAvailableProvider)) return;
    state = const AsyncLoading();
    final college = ref.read(userProvider).college;
    final result = await ref
        .read(getStatsUseCaseProvider)
        .call(college: college);
    state = result.fold(
      (f) => AsyncError(f, StackTrace.current),
      (s) => AsyncData(s),
    );
  }
}

final statsProvider = AsyncNotifierProvider<StatsNotifier, QuestionBankStats?>(
  StatsNotifier.new,
);

// ---------------------------------------------------------------------------
// Generate question notifier
// ---------------------------------------------------------------------------

class GenerateQuestionNotifier extends AsyncNotifier<GeneratedQuestion?> {
  Future<void> Function()? _last;

  @override
  Future<GeneratedQuestion?> build() async => null;

  /// Repeats the last request (after a failure).
  Future<void> retry() async => _last?.call();

  Future<void> generate({
    required String subject,
    required int k,
    int? yearFrom,
    int? yearTo,
  }) async {
    _last = () =>
        generate(subject: subject, k: k, yearFrom: yearFrom, yearTo: yearTo);
    state = const AsyncLoading();
    final college = ref.read(userProvider).college;
    final result = await ref
        .read(generateQuestionUseCaseProvider)
        .call(
          subject: subject,
          college: college,
          k: k,
          yearFrom: yearFrom,
          yearTo: yearTo,
        );
    state = result.fold(
      (f) => AsyncError(f, StackTrace.current),
      (q) => AsyncData(q),
    );
  }
}

final generateQuestionProvider =
    AsyncNotifierProvider<GenerateQuestionNotifier, GeneratedQuestion?>(
      GenerateQuestionNotifier.new,
    );

// ---------------------------------------------------------------------------
// Upload PYQ notifier
// Passes subjectId and campusId through so the backend can populate the
// corresponding question-bank references. Identity comes from the auth token.
// All new params are optional — existing call sites that don't supply them
// continue to work unchanged.
// ---------------------------------------------------------------------------

class UploadPyqNotifier extends AsyncNotifier<UploadResult?> {
  Future<void> Function()? _last;

  @override
  Future<UploadResult?> build() async => null;

  /// Repeats the last upload (after a failure).
  Future<void> retry() async => _last?.call();

  Future<void> upload({
    required String filePath,
    required String subject,
    required int paperYear,
    required String examType,
    String? subjectId,
    String? campusId,
    String? docType,
  }) async {
    _last = () => upload(
      filePath: filePath,
      subject: subject,
      paperYear: paperYear,
      examType: examType,
      subjectId: subjectId,
      campusId: campusId,
      docType: docType,
    );
    state = const AsyncLoading();
    final user = ref.read(userProvider);
    final college = user.college;

    final result = await ref
        .read(uploadPyqUseCaseProvider)
        .call(
          filePath: filePath,
          subject: subject,
          year: paperYear,
          examType: examType,
          college: college,
          subjectId: subjectId,
          campusId: campusId ?? user.campusId,
          docType: docType ?? 'pyq',
        );
    state = result.fold(
      (f) => AsyncError(f, StackTrace.current),
      (r) => AsyncData(r),
    );
  }
}

final uploadPyqProvider =
    AsyncNotifierProvider<UploadPyqNotifier, UploadResult?>(
      UploadPyqNotifier.new,
    );

// ---------------------------------------------------------------------------
// Questions bank notifier
// ---------------------------------------------------------------------------

class QuestionsNotifier extends AsyncNotifier<QuestionsResponse?> {
  Future<void> Function()? _last;

  @override
  Future<QuestionsResponse?> build() async {
    if (!ref.read(pyqAvailableProvider)) return null; // nothing to ask
    final college = ref.read(userProvider).college;
    final result = await ref
        .read(getQuestionsUseCaseProvider)
        .call(college: college);
    return result.fold((_) => null, (q) => q);
  }

  /// Repeats the last filter (after a failure), or loads everything.
  Future<void> retry() async {
    final last = _last;
    if (last != null) return last();
    return filter();
  }

  Future<void> filter({
    String? subject,
    int? paperYear,
    String? examType,
    String? questionType,
  }) async {
    if (!ref.read(pyqAvailableProvider)) return;
    _last = () => filter(
      subject: subject,
      paperYear: paperYear,
      examType: examType,
      questionType: questionType,
    );
    state = const AsyncLoading();
    final college = ref.read(userProvider).college;
    final result = await ref
        .read(getQuestionsUseCaseProvider)
        .call(
          college: college,
          subject: subject,
          year: paperYear,
          examType: examType,
          questionType: questionType,
        );
    state = result.fold(
      (f) => AsyncError(f, StackTrace.current),
      (q) => AsyncData(q),
    );
  }
}

final questionsProvider =
    AsyncNotifierProvider<QuestionsNotifier, QuestionsResponse?>(
      QuestionsNotifier.new,
    );
