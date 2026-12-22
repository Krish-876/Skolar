import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/entities/study_topic.dart';

abstract class StudyTopicsDataSource {
  /// Null when nobody is signed in.
  String? get userId;
  Future<TopicsSnapshot> getTopics(TopicSubject subject);

  /// Inserts every topic in one request. Rows whose id already exists are
  /// left alone, so sending the same topics again never makes duplicates.
  Future<void> addTopics(TopicSubject subject, List<StudyTopic> topics);

  Future<void> updateTopic(StudyTopic topic);

  /// Writes the sort_order of [topics] in one request.
  Future<void> saveOrder(TopicSubject subject, List<StudyTopic> topics);
  Future<void> setActive(String topicId, bool active);
  Future<void> setStatus(String topicId, TopicStatus status);
}

class StudyTopicsSupabaseDataSource implements StudyTopicsDataSource {
  final SupabaseClient _client;
  final String? Function()? _currentUserId;

  StudyTopicsSupabaseDataSource(
    this._client, {
    String? Function()? currentUserId,
  }) : _currentUserId = currentUserId;

  @override
  String? get userId =>
      _currentUserId != null ? _currentUserId() : _client.auth.currentUser?.id;

  String get _signedInUserId =>
      userId ?? (throw StateError('No authenticated user'));

  /// subject_id or custom_subject_id, whichever the enrolled subject has.
  static Map<String, String> _subjectColumn(TopicSubject subject) =>
      subject.subjectId != null
      ? {'subject_id': subject.subjectId!}
      : subject.customSubjectId != null
      ? {'custom_subject_id': subject.customSubjectId!}
      : throw ArgumentError('The subject has no subject id');

  Map<String, dynamic> _row(TopicSubject subject, StudyTopic topic) => {
    'id': topic.id,
    'scope': 'student',
    'user_id': _signedInUserId,
    ..._subjectColumn(subject),
    'name': topic.name,
    'est_minutes': topic.estMinutes,
    'exam_type': topic.exam?.apiValue,
    'sort_order': topic.sortOrder,
  };

  @override
  Future<TopicsSnapshot> getTopics(TopicSubject subject) async {
    final userId = _signedInUserId;
    final column = _subjectColumn(subject).entries.single;
    // Own student topics only: RLS would also return base and college ones.
    final topics = _client
        .from('study_topics')
        .select(
          'id, name, est_minutes, exam_type, sort_order, '
          'study_progress(status)',
        )
        .eq('scope', 'student')
        .eq('user_id', userId)
        .eq(column.key, column.value)
        .eq('is_active', true)
        .eq('study_progress.user_id', userId)
        // order() is descending unless told otherwise.
        .order('sort_order', ascending: true)
        .order('created_at', ascending: true);
    // Every own topic counts towards the limit, removed or not.
    final ids = _client
        .from('study_topics')
        .select('id')
        .eq('scope', 'student')
        .eq('user_id', userId);
    final rows = await topics;
    final count = (await ids).length;
    return (
      topics: [
        for (final row in rows)
          StudyTopic(
            id: row['id'] as String,
            name: row['name'] as String,
            estMinutes: (row['est_minutes'] as num).toInt(),
            exam: examFromApi(row['exam_type']),
            sortOrder: (row['sort_order'] as num).toInt(),
            status: TopicStatus.fromApi(
              (row['study_progress'] as List?)?.firstOrNull?['status'],
            ),
          ),
      ],
      ownTopicCount: count,
    );
  }

  @override
  Future<void> addTopics(TopicSubject subject, List<StudyTopic> topics) async {
    await _client
        .from('study_topics')
        .upsert(
          [for (final t in topics) _row(subject, t)],
          onConflict: 'id',
          ignoreDuplicates: true,
        );
  }

  @override
  Future<void> updateTopic(StudyTopic topic) async {
    await _client
        .from('study_topics')
        .update({
          'name': topic.name,
          'est_minutes': topic.estMinutes,
          'exam_type': topic.exam?.apiValue,
          'sort_order': topic.sortOrder,
        })
        .eq('id', topic.id)
        .eq('user_id', _signedInUserId);
  }

  @override
  Future<void> saveOrder(TopicSubject subject, List<StudyTopic> topics) async {
    // Whole rows: an upsert must satisfy the insert rules even when every row
    // already exists.
    await _client.from('study_topics').upsert([
      for (final t in topics) _row(subject, t),
    ], onConflict: 'id');
  }

  @override
  Future<void> setActive(String topicId, bool active) async {
    await _client
        .from('study_topics')
        .update({'is_active': active})
        .eq('id', topicId)
        .eq('user_id', _signedInUserId);
  }

  @override
  Future<void> setStatus(String topicId, TopicStatus status) async {
    await _client.from('study_progress').upsert({
      'user_id': _signedInUserId,
      'study_topic_id': topicId,
      'status': status.apiValue,
    }, onConflict: 'user_id,study_topic_id');
  }
}
