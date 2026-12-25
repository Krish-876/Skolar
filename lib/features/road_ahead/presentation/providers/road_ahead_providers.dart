import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/features/semesters/domain/student_semester.dart';
import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';
import 'package:Skolar/shared/providers/global_providers.dart';

import '../../domain/road_ahead.dart';

/// Overridable in tests.
final roadAheadBundleProvider = Provider<AssetBundle>((ref) => rootBundle);

/// Today, overridable in tests.
final roadAheadClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

/// The campus short name of the student, such as 'BPHC'.
final roadAheadCollegeProvider = Provider<String>(
  (ref) => ref.watch(userProvider).college,
);

/// The entries of [asset], read once.
final roadAheadEntriesProvider = FutureProvider.family<List<RoadEntry>, String>(
  (ref, asset) async {
    final raw = await ref.watch(roadAheadBundleProvider).loadString(asset);
    return parseRoadEntries(jsonDecode(raw) as Map<String, dynamic>);
  },
);

class RoadAheadView {
  final RoadAheadPlan plan;

  /// The open semester when it has not started yet ("On break before 3-2").
  final StudentSemester? onBreakBefore;

  const RoadAheadView(this.plan, {this.onBreakBefore});
}

/// The road ahead for the signed-in student.
final roadAheadProvider = FutureProvider<RoadAheadView>((ref) async {
  final college = ref.watch(roadAheadCollegeProvider);
  final asset = roadAheadAssetFor(college);
  final today = ref.watch(roadAheadClockProvider)();
  if (asset == null) {
    return RoadAheadView(
      planRoadAhead(
        college: college,
        open: null,
        today: today,
        onBreak: false,
        entries: [],
      ),
    );
  }
  final open = await ref.watch(openSemesterProvider.future);
  final entries = await ref.watch(roadAheadEntriesProvider(asset).future);
  final onBreak = open != null && open.isOnBreak(today);
  return RoadAheadView(
    planRoadAhead(
      college: college,
      open: open == null
          ? null
          : SemesterPoint(open.yearOfStudy, open.semester),
      today: today,
      onBreak: onBreak,
      entries: entries,
    ),
    onBreakBefore: onBreak ? open : null,
  );
});
