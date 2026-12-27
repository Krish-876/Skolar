/// Placement tracks: groups of base study topics (study_topics.track) that a
/// student chooses to start. Skolar links out to free pages for each topic; it
/// does not host lessons.
library;

/// Track id -> the name shown to students. The same list as
/// backend/nova/services/knowledge_tracks.py (TRACKS). A track that is not
/// listed here is never shown: the app never shows a raw id.
const placementTrackNames = <String, String>{
  'programming': 'Programming',
  'dsa': 'Data Structures and Algorithms',
  'os': 'Operating Systems',
  'dbms': 'Database Management Systems',
  'cn': 'Computer Networks',
  'oop': 'Object-Oriented Programming',
  'aptitude': 'Aptitude',
  'system_design': 'System Design',
};

String? placementTrackName(String? track) => placementTrackNames[track];

/// A student's own level in a track (student_knowledge.level). No row means
/// unknown, which is null wherever a level is held.
enum KnowledgeLevel {
  notStarted('not_started', 'Never learnt'),
  learning('learning', 'Still learning'),
  comfortable('comfortable', 'Comfortable');

  const KnowledgeLevel(this.apiValue, this.label);
  final String apiValue;
  final String label;

  static KnowledgeLevel? fromApi(Object? value) {
    for (final l in values) {
      if (l.apiValue == value) return l;
    }
    return null;
  }
}

enum TopicStage { foundation, interview }

TopicStage? stageFromApi(Object? value) => switch (value) {
  'foundation' => TopicStage.foundation,
  'interview' => TopicStage.interview,
  _ => null,
};

enum TrackTopicStatus {
  todo('To do'),
  inProgress('In progress'),
  done('Done'),
  skipped('Skipped');

  const TrackTopicStatus(this.label);
  final String label;

  static TrackTopicStatus fromApi(Object? value) => switch (value) {
    'in_progress' => TrackTopicStatus.inProgress,
    'done' => TrackTopicStatus.done,
    'skipped' => TrackTopicStatus.skipped,
    _ => TrackTopicStatus.todo,
  };
}

/// Where the student is with a track.
enum TrackState { notStarted, active, paused }

/// One row of the Placement prep list.
class TrackSummary {
  final String track;
  final String name;
  final int foundationCount;
  final int interviewCount;
  final int totalMinutes;
  final TrackState state;
  final DateTime? startedOn;
  final KnowledgeLevel? level;

  const TrackSummary({
    required this.track,
    required this.name,
    required this.foundationCount,
    required this.interviewCount,
    required this.totalMinutes,
    required this.state,
    this.startedOn,
    this.level,
  });

  int get topicCount => foundationCount + interviewCount;
}

/// "About 16 hours (an estimate)": whole hours, rounded to the nearest; under
/// an hour in minutes.
String estimateText(int minutes) {
  if (minutes < 60) return 'About $minutes minutes (an estimate)';
  final hours = (minutes / 60).round();
  return 'About $hours ${hours == 1 ? 'hour' : 'hours'} (an estimate)';
}

/// "12 basics and 6 interview topics"
String topicCountText(TrackSummary t) {
  String n(int count, String one, String many) =>
      '$count ${count == 1 ? one : many}';
  final parts = [
    if (t.foundationCount > 0) n(t.foundationCount, 'basic', 'basics'),
    if (t.interviewCount > 0)
      n(t.interviewCount, 'interview topic', 'interview topics'),
  ];
  if (parts.isEmpty) return n(t.topicCount, 'topic', 'topics');
  return parts.join(' and ');
}

/// What starting does, in one line.
const startExplanation =
    'Starting lets Plan my week include these topics. Your current plan '
    "doesn't change until you plan your week.";

const pausedExplanation =
    'Paused. Your plans leave these topics out until you resume. Your '
    'progress is kept.';

class StudyLink {
  final String title;
  final String url;
  final bool primary;
  final String? source;

  const StudyLink({
    required this.title,
    required this.url,
    required this.primary,
    this.source,
  });
}

/// A linked problem of a topic (a 'practice' study_resources row).
class PracticeProblem {
  final String id;
  final String title;
  final String url;
  final String? source;

  /// Null = any language, else the one it is written for (e.g. 'cpp').
  final String? language;
  final int? minutes;
  final int sortOrder;

  const PracticeProblem({
    required this.id,
    required this.title,
    required this.url,
    this.source,
    this.language,
    this.minutes,
    this.sortOrder = 0,
  });

  /// Usable in [language] (the server's rule, level_check.usable): with no
  /// language or C++, every problem; otherwise only problems for any language
  /// or for that one.
  bool usableIn(String? language) =>
      language == null ||
      language == 'cpp' ||
      this.language == null ||
      this.language == language;
}

/// Marks a topic only for C++ ("why it matters" starts with it).
const cppOnlyMark = 'C++ only.';

class TrackTopic {
  final String id;
  final String name;
  final TopicStage? stage;
  final int minutes;
  final int sortOrder;
  final List<String> prereqIds;
  final TrackTopicStatus status;
  final String? proofUrl;
  final String? proofNote;
  final List<StudyLink> links;

  /// The topic page's notes (programming and DSA topics have them).
  final String? whyItMatters;
  final String? howDeep;
  final String? whatToSkip;
  final String? moveOnCheck;

  /// The move-on check for students not working in C++, where it differs.
  final String? moveOnCheckNotCpp;

  /// In order.
  final List<PracticeProblem> practice;

  const TrackTopic({
    required this.id,
    required this.name,
    required this.stage,
    required this.minutes,
    required this.sortOrder,
    this.prereqIds = const [],
    this.status = TrackTopicStatus.todo,
    this.proofUrl,
    this.proofNote,
    this.links = const [],
    this.whyItMatters,
    this.howDeep,
    this.whatToSkip,
    this.moveOnCheck,
    this.moveOnCheckNotCpp,
    this.practice = const [],
  });

  bool get done => status == TrackTopicStatus.done;

  bool get cppOnly => whyItMatters?.startsWith(cppOnlyMark) ?? false;

  /// The move-on check for [language] (the server's rule).
  String? moveOnCheckFor(String? language) =>
      language != null && language != 'cpp' && moveOnCheckNotCpp != null
      ? moveOnCheckNotCpp
      : moveOnCheck;

  /// The linked problems usable in [language], in order.
  List<PracticeProblem> practiceFor(String? language) => [
    for (final p in practice)
      if (p.usableIn(language)) p,
  ];

  StudyLink? get primaryLink => _link(true);
  StudyLink? get backupLink => _link(false);

  StudyLink? _link(bool primary) {
    for (final l in links) {
      if (l.primary == primary) return l;
    }
    return null;
  }
}

class TrackDetail {
  final TrackSummary summary;

  /// In sort_order.
  final List<TrackTopic> topics;

  const TrackDetail({required this.summary, required this.topics});

  List<TrackTopic> get foundations => [
    for (final t in topics)
      if (t.stage != TopicStage.interview) t,
  ];

  List<TrackTopic> get interview => [
    for (final t in topics)
      if (t.stage == TopicStage.interview) t,
  ];

  TrackTopic? byId(String id) {
    for (final t in topics) {
      if (t.id == id) return t;
    }
    return null;
  }

  /// Names of [topic]'s prerequisites in this track that are not done yet,
  /// in track order.
  List<String> stillNeeded(TrackTopic topic) => [
    for (final t in topics)
      if (topic.prereqIds.contains(t.id) && !t.done) t.name,
  ];

  /// What [topic] still needs, in plain words, or null when nothing.
  ///
  /// Interview topics wait for their basics unless the student said they are
  /// comfortable (the planner's rule); basics are only suggested in order.
  String? waitingText(TrackTopic topic) {
    if (topic.done) return null;
    final needed = stillNeeded(topic);
    if (needed.isEmpty) return null;
    final list = needed.join(', ');
    if (topic.stage == TopicStage.interview &&
        summary.level != KnowledgeLevel.comfortable) {
      return 'Waiting until you finish: $list.';
    }
    return 'Best after: $list.';
  }
}

/// The study_progress proof rules (CHECK constraints in
/// supabase/migrations/20261222120000_study_topics_and_apply_study_plan.sql).
const maxProofUrlLength = 2000;
const maxProofNoteLength = 1000;
final _proofUrlPattern = RegExp(r'^https://\S+$');

const proofUrlError =
    'A proof link must start with https:// and have no spaces.';
const proofNoteError = 'A note can be at most $maxProofNoteLength characters.';

/// Null when the optional proof is fine to save, else why not.
String? proofProblem({String? url, String? note}) {
  final u = url?.trim() ?? '';
  if (u.isNotEmpty &&
      (!_proofUrlPattern.hasMatch(u) || u.length > maxProofUrlLength)) {
    return proofUrlError;
  }
  if ((note?.trim().length ?? 0) > maxProofNoteLength) return proofNoteError;
  return null;
}
