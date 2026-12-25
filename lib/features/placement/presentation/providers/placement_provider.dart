import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../nova_chat/data/datasources/nova_chat_remote_datasource.dart'
    show createNovaApiClient;
import '../../data/level_check_datasource.dart';
import '../../data/placement_datasource.dart';
import '../../data/placement_forecast_datasource.dart';
import '../../domain/level_check.dart';
import '../../domain/placement.dart';
import '../../domain/placement_forecast.dart';

/// Overridable in tests.
final placementDataSourceProvider = Provider<PlacementDataSource>(
  (_) => PlacementDataSource(Supabase.instance.client),
);

const placementOfflineError =
    'You seem to be offline. Check your connection and try again.';
const placementServerError = "That didn't save. Please try again.";
const placementSignedOutError = 'You are signed out. Sign in and try again.';
const placementLoadError = "We couldn't load placement prep. Please try again.";

/// What a failed request means for the student, in plain words.
String placementErrorMessage(Object error, {String? fallback}) {
  if (error is TimeoutException || error is http.ClientException) {
    return placementOfflineError;
  }
  if (error is StateError) return placementSignedOutError;
  if (error is PostgrestException) {
    debugPrint('placement request failed: ${error.code} ${error.message}');
    if (error.code == '23514') return proofUrlError;
    if (error.code == 'PR001') return earlierDayError;
  } else {
    debugPrint('placement request failed: $error');
  }
  return fallback ?? placementServerError;
}

/// The Placement prep list.
final placementTracksProvider = FutureProvider.autoDispose<List<TrackSummary>>(
  (ref) => ref.watch(placementDataSourceProvider).loadTracks(),
);

/// One track's page.
final trackDetailProvider = FutureProvider.autoDispose
    .family<TrackDetail, String>(
      (ref, track) => ref.watch(placementDataSourceProvider).loadTrack(track),
    );

/// Overridable in tests.
final placementForecastDataSourceProvider =
    Provider<PlacementForecastDataSource>(
      (_) => PlacementForecastDataSource(
        createNovaApiClient(),
        currentUserId: () => Supabase.instance.client.auth.currentUser?.id,
      ),
    );

/// The Placement check on Home, one per signed-in user id, so a student
/// never sees the result of whoever was signed in before (not even while
/// their own loads), and it is dropped once nothing shows it. Loaded again
/// after any placement change (a track started, paused or resumed, a topic
/// done or not done), after a focus session or task timer is saved, and on
/// pull to refresh: `ref.invalidate(placementForecastProvider)` reloads it
/// for every user id.
final placementForecastProvider = FutureProvider.autoDispose
    .family<PlacementForecast, String>(
      (ref, userId) =>
          ref.watch(placementForecastDataSourceProvider).load(userId),
    );

final placementActionsProvider = Provider<PlacementActions>(
  PlacementActions.new,
);

/// Every change returns null when it was saved, or a message to show. After a
/// save the list, the track page and the Placement check load again, so they
/// show what the server has. A failed save changes nothing on screen.
class PlacementActions {
  PlacementActions(this._ref);
  final Ref _ref;

  PlacementDataSource get _source => _ref.read(placementDataSourceProvider);

  Future<String?> _run(String track, Future<void> Function() change) async {
    try {
      await change();
    } catch (e) {
      return placementErrorMessage(e);
    }
    _ref
      ..invalidate(placementTracksProvider)
      ..invalidate(trackDetailProvider(track))
      ..invalidate(placementForecastProvider);
    return null;
  }

  Future<String?> start(String track, {KnowledgeLevel? level}) =>
      _run(track, () => _source.startTrack(track, level: level));

  Future<String?> pause(String track) =>
      _run(track, () => _source.pauseTrack(track));

  Future<String?> resume(String track) =>
      _run(track, () => _source.resumeTrack(track));

  Future<String?> setLevel(String track, KnowledgeLevel level) =>
      _run(track, () => _source.setLevel(track, level));

  Future<String?> markDone(
    String track,
    String topicId, {
    String? proofUrl,
    String? proofNote,
  }) {
    final problem = proofProblem(url: proofUrl, note: proofNote);
    if (problem != null) return Future.value(problem);
    return _run(
      track,
      () => _source.markDone(topicId, proofUrl: proofUrl, proofNote: proofNote),
    );
  }

  Future<String?> markNotDone(String track, String topicId) =>
      _run(track, () => _source.markNotDone(topicId));
}

// --------------------------------------------------------------------------
// Level check and coding language

/// Overridable in tests.
final levelCheckDataSourceProvider = Provider<LevelCheckDataSource>(
  (_) => LevelCheckDataSource(Supabase.instance.client),
);

/// Overridable in tests.
final levelCheckApiProvider = Provider<LevelCheckApi>(
  (_) => LevelCheckApi(
    createNovaApiClient(),
    currentUserId: () => Supabase.instance.client.auth.currentUser?.id,
  ),
);

/// The clock for "today in India" (the day a tap can still be changed).
/// Overridable in tests.
final levelCheckClockProvider = Provider<DateTime Function()>(
  (_) => DateTime.now,
);

/// The saved coding language; null when never chosen.
final codingLanguageProvider = FutureProvider.autoDispose<CodingLanguage?>(
  (ref) => ref.watch(levelCheckDataSourceProvider).loadLanguage(),
);

/// The level check's parts and problems with this student's taps.
final levelCheckDataProvider = FutureProvider.autoDispose<LevelCheckData>(
  (ref) => ref.watch(levelCheckDataSourceProvider).loadCheck(),
);

/// The outcome the server works out, per signed-in user id (as the
/// Placement check), so one student never sees another's.
final levelCheckOutcomeProvider = FutureProvider.autoDispose
    .family<LevelCheckOutcome, String>(
      (ref, userId) => ref.watch(levelCheckApiProvider).load(userId),
    );

/// Whether this student has any level-check tap: Home offers "Check your
/// level" only when not. False when it cannot be read.
final hasLevelCheckResultProvider = FutureProvider.autoDispose
    .family<bool, String>((ref, userId) async {
      try {
        return await ref.watch(levelCheckDataSourceProvider).hasCheckResult();
      } catch (_) {
        return true; // unknown: the link stays hidden
      }
    });

/// This student's taps on linked problems, newest first.
final practiceAnswersProvider = FutureProvider.autoDispose<List<ProblemAnswer>>(
  (ref) => ref.watch(levelCheckDataSourceProvider).loadPracticeAnswers(),
);

final levelCheckActionsProvider = Provider<LevelCheckActions>(
  LevelCheckActions.new,
);

/// Each save returns null when saved, or a message to show. After a save,
/// everything that reads the language or the taps loads again: the level
/// check, Home's Placement check, the track list and every track page. A
/// failed save changes nothing on screen.
class LevelCheckActions {
  LevelCheckActions(this._ref);
  final Ref _ref;

  LevelCheckDataSource get _source => _ref.read(levelCheckDataSourceProvider);

  Future<String?> _run(Future<void> Function() change) async {
    try {
      await change();
    } catch (e) {
      return placementErrorMessage(e);
    }
    reloadAfterLevelCheckChange(_ref.invalidate);
    return null;
  }

  Future<String?> saveLanguage(CodingLanguage language) =>
      _run(() => _source.saveLanguage(language));

  Future<String?> saveCheckAnswer(String problemId, ProblemOutcome outcome) =>
      _run(() => _source.saveCheckAnswer(problemId, outcome));

  Future<String?> savePracticeAnswer(
    String resourceId,
    ProblemOutcome outcome, {
    ProblemAnswer? today,
  }) =>
      _run(() => _source.savePracticeAnswer(resourceId, outcome, today: today));
}

/// Everything that depends on the language or the taps.
void reloadAfterLevelCheckChange(void Function(ProviderOrFamily) invalidate) {
  invalidate(codingLanguageProvider);
  invalidate(levelCheckDataProvider);
  invalidate(levelCheckOutcomeProvider);
  invalidate(hasLevelCheckResultProvider);
  invalidate(practiceAnswersProvider);
  invalidate(placementForecastProvider);
  invalidate(placementTracksProvider);
  invalidate(trackDetailProvider);
}
