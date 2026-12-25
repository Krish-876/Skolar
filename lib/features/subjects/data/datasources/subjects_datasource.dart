import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../dtos/subject_dto.dart';

const _userSubjectSelect =
    'id, subject_id, custom_subject_id, semester, '
    'handout_url, handout_filename, '
    'subjects(name, short_name, academic_year, semester, credits, institution_id), '
    'custom_subjects(name, course_code, credits)';

abstract class SubjectsDataSource {
  /// The user's subjects in semester [semester] (a `student_semesters`
  /// label: the open one).
  Future<List<SubjectDto>> getSubjectsForUser({
    required String userId,
    required String semester,
  });

  Future<SubjectDto> addCustomSubject({
    required String userId,
    required String institutionId,
    required String semester,
    required String name,
    required String courseCode,
    int? credits,
  });

  Future<void> deleteUserSubject({required String userSubjectId});

  Future<SubjectDto> uploadHandout({
    required String userSubjectId,
    required String userId,
    required String subjectName,
    required List<int> fileBytes,
    required String filename,
  });

  Future<int?> getCreditTarget({required String userId});

  Future<void> setCreditTarget({required String userId, required int value});
}

class SubjectsRemoteDataSource implements SubjectsDataSource {
  final _client = Supabase.instance.client;

  @override
  Future<List<SubjectDto>> getSubjectsForUser({
    required String userId,
    required String semester,
  }) async {
    // Only the open semester's rows. Catalog subjects are no longer seeded
    // here: the student ticks them (a semester may have none).
    final rows = await _client
        .from('user_subjects')
        .select(_userSubjectSelect)
        .eq('user_id', userId)
        .eq('semester', semester);
    return (rows as List<dynamic>)
        .map((e) => SubjectDto.fromUserSubjectJson(e))
        .toList();
  }

  @override
  Future<SubjectDto> addCustomSubject({
    required String userId,
    required String institutionId,
    required String semester,
    required String name,
    required String courseCode,
    int? credits,
  }) async {
    String resolvedInstitutionId = institutionId.trim();

    if (resolvedInstitutionId.isEmpty) {
      final userRow = await _client
          .from('users')
          .select('institution_id')
          .eq('id', userId)
          .maybeSingle();

      if (userRow != null && userRow['institution_id'] != null) {
        resolvedInstitutionId = userRow['institution_id'] as String;
      }
    }

    if (resolvedInstitutionId.isEmpty) {
      final subjectRow = await _client
          .from('subjects')
          .select('institution_id')
          .not('institution_id', 'is', null)
          .limit(1)
          .maybeSingle();

      if (subjectRow != null && subjectRow['institution_id'] != null) {
        resolvedInstitutionId = subjectRow['institution_id'] as String;
      }
    }

    if (resolvedInstitutionId.isEmpty) {
      final campusRow = await _client
          .from('campuses')
          .select('institution_id')
          .limit(1)
          .maybeSingle();

      if (campusRow != null && campusRow['institution_id'] != null) {
        resolvedInstitutionId = campusRow['institution_id'] as String;
      }
    }

    if (resolvedInstitutionId.isEmpty) {
      final instRow = await _client
          .from('institutions')
          .select('id')
          .limit(1)
          .maybeSingle();

      if (instRow != null && instRow['id'] != null) {
        resolvedInstitutionId = instRow['id'] as String;
      }
    }

    if (resolvedInstitutionId.isEmpty) {
      throw Exception('Could not determine institution ID for custom subject.');
    }

    final customSubjectId =
        await _client.rpc(
              'get_or_create_custom_subject',
              params: {
                'p_institution_id': resolvedInstitutionId,
                'p_course_code': courseCode,
                'p_name': name,
                'p_credits': credits,
              },
            )
            as String;

    final response = await _client
        .from('user_subjects')
        .insert({
          'user_id': userId,
          'subject_id': null,
          'semester': semester,
          'custom_subject_id': customSubjectId,
        })
        .select(_userSubjectSelect)
        .single();

    return SubjectDto.fromUserSubjectJson(response);
  }

  @override
  Future<void> deleteUserSubject({required String userSubjectId}) async {
    await _client.from('user_subjects').delete().eq('id', userSubjectId);
  }

  @override
  Future<SubjectDto> uploadHandout({
    required String userSubjectId,
    required String userId,
    required String subjectName,
    required List<int> fileBytes,
    required String filename,
  }) async {
    final storagePath = 'handouts/$userId/$userSubjectId/$filename';
    await _client.storage
        .from('handouts')
        .uploadBinary(
          storagePath,
          Uint8List.fromList(fileBytes),
          fileOptions: const FileOptions(
            contentType: 'application/pdf',
            upsert: true,
          ),
        );

    final publicUrl = _client.storage
        .from('handouts')
        .getPublicUrl(storagePath);

    final updated = await _client
        .from('user_subjects')
        .update({'handout_url': publicUrl, 'handout_filename': filename})
        .eq('id', userSubjectId)
        .select(_userSubjectSelect)
        .single();

    _triggerPlanExtraction(
      userSubjectId: userSubjectId,
      userId: userId,
      subjectName: subjectName,
      handoutUrl: publicUrl,
    );

    return SubjectDto.fromUserSubjectJson(updated);
  }

  @override
  Future<int?> getCreditTarget({required String userId}) async {
    final row = await _client
        .from('student_semesters')
        .select('credits')
        .eq('user_id', userId)
        .isFilter('closed_at', null)
        .maybeSingle();
    return (row?['credits'] as num?)?.toInt();
  }

  /// Writes go through `set_semester_credits` (the open semester; it keeps
  /// `users.semester_credits` in step). [userId] is the signed-in student.
  @override
  Future<void> setCreditTarget({
    required String userId,
    required int value,
  }) async {
    await _client.rpc('set_semester_credits', params: {'p_credits': value});
  }

  void _triggerPlanExtraction({
    required String userSubjectId,
    required String userId,
    required String subjectName,
    required String handoutUrl,
  }) {
    Future(() async {
      try {
        await _client.functions.invoke(
          'extract-plan-proxy',
          body: {
            'user_subject_id': userSubjectId,
            'user_id': userId,
            'subject_name': subjectName,
            'handout_url': handoutUrl,
          },
        );
      } catch (e) {
        debugPrint('[uploadHandout] plan trigger failed: $e');
      }
    });
  }
}
