import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/features/onboarding/data/datasources/onboarding_datasource.dart';
import 'package:Skolar/features/onboarding/data/repository_impl/onboarding_repository_impl.dart';
import 'package:Skolar/features/onboarding/domain/entities/onboarding_entity.dart';
import 'package:Skolar/features/onboarding/domain/usecases/onboarding_usecases.dart';
import 'package:Skolar/features/study_setup/presentation/providers/study_setup_provider.dart';
import 'package:Skolar/shared/providers/global_providers.dart';

final _onboardingDataSourceProvider = Provider<OnboardingDataSource>(
  (_) => OnboardingRemoteDataSource(),
);

final _onboardingRepositoryProvider = Provider<OnboardingRepositoryImpl>(
  (ref) => OnboardingRepositoryImpl(ref.read(_onboardingDataSourceProvider)),
);

final saveOnboardingUseCaseProvider = Provider<SaveOnboardingUseCase>(
  (ref) => SaveOnboardingUseCase(ref.read(_onboardingRepositoryProvider)),
);

class OnboardingNotifier extends Notifier<OnboardingEntity> {
  @override
  OnboardingEntity build() => const OnboardingEntity();

  void setAvatarData(String value) => state = state.copyWith(avatarData: value);
  void setName(String value) => state = state.copyWith(name: value);
  void setId(String value) => state = state.copyWith(id: value);
  void setCampus(String value) => state = state.copyWith(campus: value);
  void setBranch(String value) => state = state.copyWith(branch: value);
  void setDualBranch(String? value) =>
      state = state.copyWith(dualBranch: value);
  void setCurrentYear(int value) => state = state.copyWith(currentYear: value);
  void setSemesterDates(DateTime start, DateTime end) =>
      state = state.copyWith(semesterStartsOn: start, semesterEndsOn: end);
  void setSemesterCredits(int value) =>
      state = state.copyWith(semesterCredits: value);
  void setCurrentSemester(int value) =>
      state = state.copyWith(currentSemester: value);
  void setStudyCapacity(String value) =>
      state = state.copyWith(studyCapacity: value);

  void setEndgame(String value) => state = state.copyWith(endgame: value);
  void setPrepStyle(String value) => state = state.copyWith(prepStyle: value);
  void setDerailer(String value) => state = state.copyWith(derailer: value);
  void setBufferPref(String value) => state = state.copyWith(bufferPref: value);
  void setDailyCapacity(String value) =>
      state = state.copyWith(dailyCapacity: value);

  void setMinutesByWeekday(Map<int, int> value) =>
      state = state.copyWith(minutesByWeekday: value);
  void clearMinutesByWeekday() =>
      state = state.copyWith(clearMinutesByWeekday: true);

  void toggleCareerInterest(String interest) {
    final current = List<String>.from(state.careerInterests);
    if (current.contains(interest)) {
      current.remove(interest);
    } else {
      current.add(interest);
    }
    state = state.copyWith(careerInterests: current);
  }

  Future<void> complete() async {
    await ref.read(saveOnboardingUseCaseProvider).call(state);
    // Refresh userProvider so dashboard reads real data immediately
    await ref.read(userProvider.notifier).refresh();
    ref.invalidate(hoursPromptProvider);
    ref.invalidate(semestersProvider);
  }
}

final onboardingProvider =
    NotifierProvider<OnboardingNotifier, OnboardingEntity>(
      OnboardingNotifier.new,
    );
