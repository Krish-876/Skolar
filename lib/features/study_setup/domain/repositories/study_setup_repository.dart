import 'package:Skolar/core/errors/either.dart';
import 'package:Skolar/core/errors/failures.dart';
import 'package:Skolar/shared/models/exam_type.dart';

import '../entities/study_setup.dart';
import '../entities/upcoming_event.dart';

/// Exam dates per `user_subjects.id`.
typedef ExamDates = Map<String, Map<ExamType, DateTime>>;

abstract class StudySetupRepository {
  Future<Either<Failure, WeekMinutes?>> getStudyMinutes();
  Future<Either<Failure, void>> saveStudyMinutes(WeekMinutes minutes);
  Future<Either<Failure, ExamDates>> getExamDates();

  /// A null [date] clears that exam.
  Future<Either<Failure, void>> setExamDate({
    required String userSubjectId,
    required ExamType type,
    required DateTime? date,
  });
  Future<Either<Failure, UpcomingEvents>> getUpcomingExams(DateTime today);

  /// Upcoming exams and every open gate (missed ones too) together, by date. Fails if either fails,
  /// so a missing half never looks like "nothing coming up".
  Future<Either<Failure, UpcomingEvents>> getUpcomingEvents(DateTime today);

  /// Inserts [gate] when it has no id, else updates it.
  /// When editing, `career_unit_id` is sent only if [goalChanged].
  Future<Either<Failure, void>> saveGate(
    StudentGate gate, {
    bool goalChanged = true,
  });
  Future<Either<Failure, void>> markGateDone(String gateId);
  Future<Either<Failure, void>> deleteGate(String gateId);
}
