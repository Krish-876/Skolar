import 'package:supabase_flutter/supabase_flutter.dart';

/// Reads and writes the student's own `study_progress` rows (RLS: own rows on
/// readable topics only).
class StudyProgressDataSource {
  final SupabaseClient _client;
  final String? Function() _currentUserId;

  StudyProgressDataSource(this._client, {String? Function()? currentUserId})
    : _currentUserId = currentUserId ?? (() => _client.auth.currentUser?.id);

  /// Marks [studyTopicId] done. An upsert on (user_id, study_topic_id), so it
  /// is safe to repeat and keeps the row's counter, date and proof.
  Future<void> markTopicDone(String studyTopicId) async {
    final userId = _currentUserId();
    if (userId == null) throw StateError('Not signed in.');
    await _client.from('study_progress').upsert({
      'user_id': userId,
      'study_topic_id': studyTopicId,
      'status': 'done',
    }, onConflict: 'user_id,study_topic_id');
  }

  /// Marks [studyTopicId] skipped, so the planner leaves it out. An upsert on
  /// (user_id, study_topic_id), like [markTopicDone].
  Future<void> markTopicSkipped(String studyTopicId) async {
    final userId = _currentUserId();
    if (userId == null) throw StateError('Not signed in.');
    await _client.from('study_progress').upsert({
      'user_id': userId,
      'study_topic_id': studyTopicId,
      'status': 'skipped',
    }, onConflict: 'user_id,study_topic_id');
  }

  /// Whether the student has marked [studyTopicId] done. No row means not
  /// done. Throws when it cannot be read.
  Future<bool> isTopicDone(String studyTopicId) async {
    final userId = _currentUserId();
    if (userId == null) throw StateError('Not signed in.');
    final row = await _client
        .from('study_progress')
        .select('status')
        .eq('user_id', userId)
        .eq('study_topic_id', studyTopicId)
        .maybeSingle();
    return row?['status'] == 'done';
  }
}
