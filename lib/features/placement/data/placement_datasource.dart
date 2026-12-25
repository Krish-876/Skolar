import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/placement.dart';

/// Reads the placement tracks and writes the student's own rows: student_tracks
/// (start, pause, resume), student_knowledge (level) and study_progress (done,
/// with optional proof). RLS lets a student write only their own rows; every
/// query here also filters by the signed-in user's id.
class PlacementDataSource {
  final SupabaseClient _client;
  final String? Function() _currentUserId;
  final DateTime Function() _now;

  PlacementDataSource(
    this._client, {
    String? Function()? currentUserId,
    DateTime Function()? now,
  }) : _currentUserId = currentUserId ?? (() => _client.auth.currentUser?.id),
       _now = now ?? DateTime.now;

  String get _userId =>
      _currentUserId() ?? (throw StateError('No authenticated user'));

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// Tracks with at least one active base topic and a known name, in the
  /// order of [placementTrackNames].
  Future<List<TrackSummary>> loadTracks() async {
    final userId = _userId;
    final topics = _client
        .from('study_topics')
        .select('track, stage, est_minutes')
        .eq('scope', 'base')
        .eq('is_active', true)
        .not('track', 'is', null);
    final tracks = _client
        .from('student_tracks')
        .select('track, started_on, paused_at')
        .eq('user_id', userId);
    final levels = _client
        .from('student_knowledge')
        .select('track, level')
        .eq('user_id', userId);
    final topicRows = await topics;
    final trackRows = await tracks;
    final levelRows = await levels;

    final out = <TrackSummary>[];
    for (final track in placementTrackNames.keys) {
      final rows = [
        for (final r in topicRows)
          if (r['track'] == track) r,
      ];
      if (rows.isEmpty) continue;
      out.add(
        _summary(
          track,
          rows,
          trackRows.where((r) => r['track'] == track).firstOrNull,
          levelRows.where((r) => r['track'] == track).firstOrNull,
        ),
      );
    }
    return out;
  }

  static TrackSummary _summary(
    String track,
    List<Map<String, dynamic>> topics,
    Map<String, dynamic>? trackRow,
    Map<String, dynamic>? levelRow,
  ) {
    final interview = topics.where((r) => r['stage'] == 'interview').length;
    final started = trackRow == null
        ? null
        : DateTime.tryParse('${trackRow['started_on']}');
    return TrackSummary(
      track: track,
      name: placementTrackNames[track]!,
      foundationCount: topics.length - interview,
      interviewCount: interview,
      totalMinutes: topics.fold(
        0,
        (sum, r) => sum + ((r['est_minutes'] as num?)?.toInt() ?? 0),
      ),
      state: trackRow == null
          ? TrackState.notStarted
          : trackRow['paused_at'] == null
          ? TrackState.active
          : TrackState.paused,
      startedOn: started,
      level: KnowledgeLevel.fromApi(levelRow?['level']),
    );
  }

  /// One track's topics, in order, with this student's progress and links.
  Future<TrackDetail> loadTrack(String track) async {
    final userId = _userId;
    final name = placementTrackNames[track];
    if (name == null) throw ArgumentError('Unknown track');
    final topics = _client
        .from('study_topics')
        .select(
          'id, name, stage, est_minutes, sort_order, why_it_matters, '
          'how_deep, what_to_skip, move_on_check, move_on_check_not_cpp, '
          'study_topic_prereqs!topic_id(prereq_id), '
          'study_resources(id, title, url, kind, source, language, '
          'est_minutes, sort_order), '
          'study_progress(status, proof_url, proof_note)',
        )
        .eq('scope', 'base')
        .eq('track', track)
        .eq('is_active', true)
        .eq('study_progress.user_id', userId)
        .order('sort_order', ascending: true)
        .order('id', ascending: true);
    final trackRow = _client
        .from('student_tracks')
        .select('track, started_on, paused_at')
        .eq('user_id', userId)
        .eq('track', track)
        .maybeSingle();
    final levelRow = _client
        .from('student_knowledge')
        .select('track, level')
        .eq('user_id', userId)
        .eq('track', track)
        .maybeSingle();
    final rows = await topics;
    final summary = _summary(track, rows, await trackRow, await levelRow);
    return TrackDetail(
      summary: summary,
      topics: [for (final r in rows) _topic(r)],
    );
  }

  static TrackTopic _topic(Map<String, dynamic> r) {
    final progress = (r['study_progress'] as List?)?.firstOrNull as Map?;
    return TrackTopic(
      id: r['id'] as String,
      name: '${r['name']}'.trim(),
      stage: stageFromApi(r['stage']),
      minutes: (r['est_minutes'] as num).toInt(),
      sortOrder: (r['sort_order'] as num?)?.toInt() ?? 0,
      prereqIds: [
        for (final p in (r['study_topic_prereqs'] as List?) ?? const [])
          if (p is Map && p['prereq_id'] is String) p['prereq_id'] as String,
      ],
      status: TrackTopicStatus.fromApi(progress?['status']),
      proofUrl: progress?['proof_url'] as String?,
      proofNote: progress?['proof_note'] as String?,
      links: _links(r['study_resources']),
      whyItMatters: _text(r['why_it_matters']),
      howDeep: _text(r['how_deep']),
      whatToSkip: _text(r['what_to_skip']),
      moveOnCheck: _text(r['move_on_check']),
      moveOnCheckNotCpp: _text(r['move_on_check_not_cpp']),
      practice: _practice(r['study_resources']),
    );
  }

  static String? _text(Object? v) =>
      v is String && v.trim().isNotEmpty ? v.trim() : null;

  static List<PracticeProblem> _practice(Object? rows) => [
    for (final l in (rows as List?) ?? const [])
      if (l is Map &&
          l['kind'] == 'practice' &&
          l['id'] is String &&
          l['url'] is String &&
          (l['url'] as String).startsWith('https://'))
        PracticeProblem(
          id: l['id'] as String,
          title: '${l['title']}'.trim(),
          url: l['url'] as String,
          source: l['source'] as String?,
          language: l['language'] as String?,
          minutes: (l['est_minutes'] as num?)?.toInt(),
          sortOrder: (l['sort_order'] as num?)?.toInt() ?? 0,
        ),
  ]..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

  static List<StudyLink> _links(Object? rows) => [
    for (final l in (rows as List?) ?? const [])
      if (l is Map &&
          l['url'] is String &&
          (l['url'] as String).startsWith('https://') &&
          (l['kind'] == 'primary' || l['kind'] == 'backup'))
        StudyLink(
          title: '${l['title']}',
          url: l['url'] as String,
          primary: l['kind'] == 'primary',
          source: l['source'] as String?,
        ),
  ];

  /// Starts [track] today. With [level], the level is saved first, so a plan
  /// made right after starting already knows it. Starting a track that has a
  /// row already changes nothing (it keeps its start date and progress).
  Future<void> startTrack(String track, {KnowledgeLevel? level}) async {
    if (level != null) await setLevel(track, level);
    await _client
        .from('student_tracks')
        .upsert(
          {'user_id': _userId, 'track': track, 'started_on': _day(_now())},
          onConflict: 'user_id,track',
          ignoreDuplicates: true,
        );
  }

  /// Pausing only sets paused_at: nothing is deleted.
  Future<void> pauseTrack(String track) => _client
      .from('student_tracks')
      .update({'paused_at': _now().toUtc().toIso8601String()})
      .eq('user_id', _userId)
      .eq('track', track);

  Future<void> resumeTrack(String track) => _client
      .from('student_tracks')
      .update({'paused_at': null})
      .eq('user_id', _userId)
      .eq('track', track);

  Future<void> setLevel(String track, KnowledgeLevel level) =>
      _client.from('student_knowledge').upsert({
        'user_id': _userId,
        'track': track,
        'level': level.apiValue,
      }, onConflict: 'user_id,track');

  /// Marks [topicId] done. Proof is optional; when given it is saved with it.
  /// When not given, a proof saved before is kept.
  Future<void> markDone(
    String topicId, {
    String? proofUrl,
    String? proofNote,
  }) async {
    final url = proofUrl?.trim() ?? '';
    final note = proofNote?.trim() ?? '';
    await _client.from('study_progress').upsert({
      'user_id': _userId,
      'study_topic_id': topicId,
      'status': 'done',
      if (url.isNotEmpty) 'proof_url': url,
      if (note.isNotEmpty) 'proof_note': note,
    }, onConflict: 'user_id,study_topic_id');
  }

  /// Back to "To do". The proof stays.
  Future<void> markNotDone(String topicId) =>
      _client.from('study_progress').upsert({
        'user_id': _userId,
        'study_topic_id': topicId,
        'status': 'todo',
      }, onConflict: 'user_id,study_topic_id');

  /// The topic's links, primary first. Empty when it has none or is not
  /// readable.
  Future<List<StudyLink>> linksFor(String topicId) async {
    final rows = await _client
        .from('study_resources')
        .select('title, url, kind, source')
        .eq('study_topic_id', topicId);
    final links = _links(rows);
    links.sort((a, b) => (a.primary ? 0 : 1) - (b.primary ? 0 : 1));
    return links;
  }
}
