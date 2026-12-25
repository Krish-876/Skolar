import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../nova_chat/data/datasources/nova_chat_remote_datasource.dart'
    show createNovaApiClient;
import '../../data/placement_datasource.dart';
import '../../data/placement_forecast_datasource.dart';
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
