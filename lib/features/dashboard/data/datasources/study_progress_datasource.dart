import 'package:supabase_flutter/supabase_flutter.dart';

/// Writes the student's own `study_progress` rows (RLS: own rows on readable
/// topics only).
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
}
