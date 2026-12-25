import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;
import 'package:Skolar/core/errors/either.dart';
import 'package:Skolar/core/errors/failures.dart';
import 'package:Skolar/shared/models/exam_type.dart';

import '../../domain/entities/study_setup.dart';
import '../../domain/entities/upcoming_event.dart';
import '../../domain/repositories/study_setup_repository.dart';
import '../datasources/study_setup_datasource.dart';

const studySetupNetworkError =
    'Could not reach the server. Check your connection and try again.';
const studySetupServerError = 'Something went wrong on our side. Try again.';

class StudySetupRepositoryImpl implements StudySetupRepository {
  final StudySetupDataSource dataSource;
  final DateTime Function() _now;
  const StudySetupRepositoryImpl(
    this.dataSource, {
    DateTime Function() now = DateTime.now,
  }) : _now = now;

  Future<Either<Failure, T>> _guard<T>(Future<T> Function() run) async {
    try {
      return Right(await run());
    } on TimeoutException {
      return Left(NetworkFailure(studySetupNetworkError));
    } on http.ClientException {
      return Left(NetworkFailure(studySetupNetworkError));
    } catch (e) {
      debugPrint('study setup request failed: $e');
      return Left(ServerFailure(studySetupServerError));
    }
  }

  @override
  Future<Either<Failure, WeekMinutes?>> getStudyMinutes() =>
      _guard(dataSource.getStudyMinutes);

  @override
  Future<Either<Failure, void>> saveStudyMinutes(WeekMinutes minutes) =>
      _guard(() => dataSource.saveStudyMinutes(minutes));

  @override
  Future<Either<Failure, ExamDates>> getExamDates() =>
      _guard(dataSource.getExamDates);

  @override
  Future<Either<Failure, void>> setExamDate({
    required String userSubjectId,
    required ExamType type,
    required DateTime? date,
  }) => _guard(
    () => date == null
        ? dataSource.clearExamDate(userSubjectId, type)
        : dataSource.saveExamDate(userSubjectId, type, date),
  );

  @override
  Future<Either<Failure, UpcomingEvents>> getUpcomingExams(DateTime today) =>
      _guard(() => dataSource.getUpcomingExams(today));

  @override
  Future<Either<Failure, UpcomingEvents>> getUpcomingEvents(DateTime today) =>
      _guard(() async {
        // Asked together so the card waits for the slower one only.
        // Future.wait rethrows the first error as it was, so offline stays a
        // network failure.
        final examsRequest = dataSource.getUpcomingExams(today);
        final gatesRequest = dataSource.getOpenGates();
        await Future.wait([examsRequest, gatesRequest]);
        final exams = await examsRequest;
        final gates = await gatesRequest;
        // Exams before gates on the same day, each in the order it came.
        final indexed = [
          ...exams.events,
          ...gates.map(UpcomingEvent.fromGate),
        ].indexed.toList();
        indexed.sort((a, b) {
          final byDate = a.$2.date.compareTo(b.$2.date);
          return byDate != 0 ? byDate : a.$1.compareTo(b.$1);
        });
        return (
          events: [for (final (_, e) in indexed) e],
          hasPast: exams.hasPast,
        );
      });

  @override
  Future<Either<Failure, void>> saveGate(
    StudentGate gate, {
    bool goalChanged = true,
  }) => _guard(() => dataSource.saveGate(gate, goalChanged: goalChanged));

  @override
  Future<Either<Failure, void>> markGateDone(String gateId) =>
      _guard(() => dataSource.markGateDone(gateId, _now()));

  @override
  Future<Either<Failure, void>> deleteGate(String gateId) =>
      _guard(() => dataSource.deleteGate(gateId));
}
