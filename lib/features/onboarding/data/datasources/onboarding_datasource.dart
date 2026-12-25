import 'package:Skolar/features/study_setup/domain/entities/study_setup.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../dtos/onboarding_dto.dart';

abstract class OnboardingDataSource {
  Future<void> save(OnboardingDto dto);
}

class OnboardingRemoteDataSource implements OnboardingDataSource {
  final SupabaseClient _client;
  final String? Function()? _currentUserId;

  OnboardingRemoteDataSource({
    SupabaseClient? client,
    String? Function()? currentUserId,
  }) : _client = client ?? Supabase.instance.client,
       _currentUserId = currentUserId;

  @override
  Future<void> save(OnboardingDto dto) async {
    final userId = _currentUserId != null
        ? _currentUserId()
        : _client.auth.currentUser?.id;
    if (userId == null) throw Exception('No authenticated user');
    final minutes = dto.minutesByWeekday;
    await _client.rpc(
      'save_onboarding_seed_context',
      params: {
        'p_endgame': dto.endgame,
        'p_derailer': dto.derailer,
        'p_buffer_pref': dto.bufferPref,
        'p_prep_style': dto.prepStyle,
        'p_career_interests': dto.careerInterests,
        // Null leaves any saved hours untouched.
        'p_daily_capacity': minutes == null ? null : capacityValue(minutes),
        'p_avatar_data': dto.avatarData,
        'p_full_name': dto.name,
        'p_roll_number': dto.id,
        'p_college': dto.campus,
        'p_branch': dto.branch,
        'p_dual_branch': dto.dualBranch,
        'p_academic_year': dto.currentYear,
        'p_current_semester': dto.currentSemester,
        'p_study_capacity': dto.studyCapacity,
      },
    );
    // Onboarding creates the first semester (the open one). Run again it
    // updates the same semester's dates, or keeps it once it has subjects.
    final year = dto.currentYear, semester = dto.currentSemester;
    final start = dto.semesterStartsOn, end = dto.semesterEndsOn;
    if (year != null && semester != null && start != null && end != null) {
      await _client.rpc(
        'open_first_semester',
        params: {
          'p_year_of_study': year,
          'p_semester': semester,
          'p_starts_on': plainDate(start),
          'p_ends_on': plainDate(end),
          'p_credits': dto.semesterCredits,
        },
      );
    }
  }
}
