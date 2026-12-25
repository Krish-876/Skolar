import 'package:dartz/dartz.dart';
import 'package:Skolar/core/errors/failures.dart';
import '../entities/subject_entity.dart';

abstract class SubjectsRepository {
  /// The user's subjects in semester [semester] (a label such as
  /// "2026-S1": the open semester). Nothing is added automatically: catalog
  /// subjects are only added when the student ticks them.
  Future<Either<Failure, List<SubjectEntity>>> getSubjectsForUser({
    required String userId,
    required String semester,
  });

  /// Adds a free-text elective. Not catalog-backed by design.
  Future<Either<Failure, SubjectEntity>> addCustomSubject({
    required String userId,
    required String institutionId,
    required String semester,
    required String name,
    required String courseCode,
    int? credits,
  });

  Future<Either<Failure, Unit>> deleteUserSubject({
    required String userSubjectId,
  });

  /// Uploads a handout PDF to Supabase Storage, updates user_subjects.handout_url,
  /// then calls /extract-plan on the backend to generate and persist a study plan.
  Future<Either<Failure, SubjectEntity>> uploadHandout({
    required String userSubjectId,
    required String userId,
    required String subjectName,
    required List<int> fileBytes,
    required String filename,
  });

  /// The open semester's registered credits (`student_semesters.credits`).
  /// Returns null if never set.
  Future<Either<Failure, int?>> getCreditTarget({required String userId});

  /// Sets the open semester's credits (`set_semester_credits`).
  Future<Either<Failure, Unit>> setCreditTarget({
    required String userId,
    required int value,
  });
}
