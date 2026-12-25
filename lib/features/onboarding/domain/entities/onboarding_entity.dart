class OnboardingEntity {
  // Pre-Questionnaire fields
  final String? avatarData;
  final String? name;
  final String? id;
  final String? campus;
  final String? branch;
  final String? dualBranch;
  final int? currentYear;
  final int? currentSemester;

  /// Dates of the first semester (the open one onboarding creates).
  final DateTime? semesterStartsOn;
  final DateTime? semesterEndsOn;

  /// This semester's credits from the optional CGPA target, saved on the
  /// open semester once it exists.
  final int? semesterCredits;
  final String? studyCapacity;

  // Questionnaire fields
  final String? endgame;
  final List<String> careerInterests;
  final String? prepStyle;
  final String? derailer;
  final String? bufferPref;
  final String? dailyCapacity;
  final Map<int, int>? minutesByWeekday;

  const OnboardingEntity({
    this.avatarData,
    this.name,
    this.id,
    this.campus,
    this.branch,
    this.dualBranch,
    this.currentYear,
    this.currentSemester,
    this.semesterStartsOn,
    this.semesterEndsOn,
    this.semesterCredits,
    this.studyCapacity,
    this.endgame,
    this.careerInterests = const [],
    this.prepStyle,
    this.derailer,
    this.bufferPref,
    this.dailyCapacity,
    this.minutesByWeekday,
  });

  OnboardingEntity copyWith({
    String? avatarData,
    String? name,
    String? id,
    String? campus,
    String? branch,
    String? dualBranch,
    int? currentYear,
    int? currentSemester,
    DateTime? semesterStartsOn,
    DateTime? semesterEndsOn,
    int? semesterCredits,
    String? studyCapacity,
    String? endgame,
    List<String>? careerInterests,
    String? prepStyle,
    String? derailer,
    String? bufferPref,
    String? dailyCapacity,
    Map<int, int>? minutesByWeekday,
    bool clearMinutesByWeekday = false,
  }) => OnboardingEntity(
    avatarData: avatarData ?? this.avatarData,
    name: name ?? this.name,
    id: id ?? this.id,
    campus: campus ?? this.campus,
    branch: branch ?? this.branch,
    dualBranch: dualBranch ?? this.dualBranch,
    currentYear: currentYear ?? this.currentYear,
    currentSemester: currentSemester ?? this.currentSemester,
    semesterStartsOn: semesterStartsOn ?? this.semesterStartsOn,
    semesterEndsOn: semesterEndsOn ?? this.semesterEndsOn,
    semesterCredits: semesterCredits ?? this.semesterCredits,
    studyCapacity: studyCapacity ?? this.studyCapacity,
    endgame: endgame ?? this.endgame,
    careerInterests: careerInterests ?? this.careerInterests,
    prepStyle: prepStyle ?? this.prepStyle,
    derailer: derailer ?? this.derailer,
    bufferPref: bufferPref ?? this.bufferPref,
    dailyCapacity: dailyCapacity ?? this.dailyCapacity,
    minutesByWeekday: clearMinutesByWeekday
        ? null
        : minutesByWeekday ?? this.minutesByWeekday,
  );

  bool get isComplete =>
      endgame != null &&
      careerInterests.isNotEmpty &&
      prepStyle != null &&
      derailer != null &&
      bufferPref != null &&
      (dailyCapacity != null || studyCapacity != null);
}
