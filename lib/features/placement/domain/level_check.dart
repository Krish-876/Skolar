/// The level check for programming and DSA, the student's coding language,
/// and one-tap problem results. The rules live on the server
/// (backend/nova/services/level_check.py, GET /level-check); the app shows
/// the content, saves the taps and the language, and reads the outcome.
library;

/// The one coding language setting (student_coding_language.language).
/// Shown in this order. None is preselected or recommended.
enum CodingLanguage {
  cpp('cpp', 'C++'),
  java('java', 'Java'),
  python('python', 'Python'),
  other('other', 'Other');

  const CodingLanguage(this.apiValue, this.label);
  final String apiValue;
  final String label;

  static CodingLanguage? fromApi(Object? value) {
    for (final l in values) {
      if (l.apiValue == value) return l;
    }
    return null;
  }
}

/// One tap (student_problem_results.outcome).
enum ProblemOutcome {
  alone('alone', 'Solved alone'),
  withHelp('with_help', 'Needed help'),
  couldNot('could_not', "Couldn't solve");

  const ProblemOutcome(this.apiValue, this.label);
  final String apiValue;
  final String label;

  static ProblemOutcome? fromApi(Object? value) {
    for (final o in values) {
      if (o.apiValue == value) return o;
    }
    return null;
  }
}

/// Today in India as yyyy-mm-dd: the day a result is recorded on, and the
/// only day it can be changed (the database's rule).
String indiaToday(DateTime now) {
  final d = now.toUtc().add(const Duration(hours: 5, minutes: 30));
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

/// A saved tap: for a level-check problem or for a topic's linked problem.
class ProblemAnswer {
  final String id;
  final String? checkProblemId;
  final String? resourceId;
  final ProblemOutcome outcome;

  /// yyyy-mm-dd, the day in India it was recorded.
  final String recordedOn;
  final String createdAt;

  const ProblemAnswer({
    required this.id,
    required this.outcome,
    required this.recordedOn,
    this.checkProblemId,
    this.resourceId,
    this.createdAt = '',
  });

  /// Can still be changed: it was recorded today (in India).
  bool changeableOn(String today) => recordedOn == today;

  static ProblemAnswer? fromRow(Object? r) {
    if (r is! Map) return null;
    final id = r['id'], outcome = ProblemOutcome.fromApi(r['outcome']);
    final day = r['recorded_on'];
    if (id is! String || outcome == null || day is! String) return null;
    final check = r['level_check_problem_id'], res = r['study_resource_id'];
    if (check is! String && res is! String) return null;
    return ProblemAnswer(
      id: id,
      outcome: outcome,
      recordedOn: day.length >= 10 ? day.substring(0, 10) : day,
      checkProblemId: check is String ? check : null,
      resourceId: res is String ? res : null,
      createdAt: '${r['created_at'] ?? ''}',
    );
  }
}

class CheckProblem {
  final String id;
  final String part;
  final int position;
  final String title;
  final String url;
  final String? source;

  const CheckProblem({
    required this.id,
    required this.part,
    required this.position,
    required this.title,
    required this.url,
    this.source,
  });
}

class CheckPart {
  final String id;
  final int position;
  final String name;
  final int minutes;

  /// In order.
  final List<CheckProblem> problems;

  const CheckPart({
    required this.id,
    required this.position,
    required this.name,
    required this.minutes,
    required this.problems,
  });

  /// "About 75 minutes for all three"
  String get timeText {
    final n = problems.length;
    final all = switch (n) {
      1 => 'for it',
      2 => 'for both',
      3 => 'for all three',
      _ => 'for all $n',
    };
    return 'About $minutes minutes $all';
  }
}

/// The level check's content and this student's own rows.
class LevelCheckData {
  /// In order (position).
  final List<CheckPart> parts;
  final CodingLanguage? language;

  /// Level-check problem id -> its saved tap.
  final Map<String, ProblemAnswer> answers;

  const LevelCheckData({
    required this.parts,
    required this.language,
    required this.answers,
  });

  bool get hasResults => answers.isNotEmpty;

  CheckPart? part(String? id) {
    for (final p in parts) {
      if (p.id == id) return p;
    }
    return null;
  }

  int answeredIn(CheckPart part) =>
      part.problems.where((p) => answers.containsKey(p.id)).length;

  bool allAnswered(CheckPart part) =>
      part.problems.isNotEmpty && answeredIn(part) == part.problems.length;
}

/// A topic that needs one problem to confirm it.
class LikelyTopic {
  final String id;
  final String name;
  final String? problemId;
  final String? problemTitle;
  final String? url;
  final int? minutes;

  const LikelyTopic({
    required this.id,
    required this.name,
    this.problemId,
    this.problemTitle,
    this.url,
    this.minutes,
  });
}

/// What a topic is for this student (GET /level-check `topics`).
enum TopicStanding { known, likelyKnown, notForLanguage, failed }

/// The outcome the server works out from the taps and the language.
class LevelCheckOutcome {
  final CodingLanguage? language;

  /// Part id -> untried | in_progress | passed | failed.
  final Map<String, String> parts;
  final String? nextPart;
  final bool ended;
  final String? endReason;

  /// In the server's order. id -> name.
  final List<({String id, String name})> known;
  final List<LikelyTopic> likely;
  final List<({String id, String name})> notForLanguage;

  /// Topic ids answered on the check but not solved alone.
  final List<String> failed;

  /// Topic id -> name, track and standing, for every programming and DSA
  /// topic (empty for a student with no language and no result).
  final Map<String, ({String name, String track, TopicStanding? standing})>
  topics;

  const LevelCheckOutcome({
    this.language,
    this.parts = const {},
    this.nextPart,
    this.ended = false,
    this.endReason,
    this.known = const [],
    this.likely = const [],
    this.notForLanguage = const [],
    this.failed = const [],
    this.topics = const {},
  });

  static const empty = LevelCheckOutcome();

  bool get hasResults => parts.values.any((s) => s != 'untried');

  TopicStanding? standingOf(String topicId) {
    if (failed.contains(topicId)) return TopicStanding.failed;
    return topics[topicId]?.standing;
  }

  LikelyTopic? likelyOf(String topicId) {
    for (final l in likely) {
      if (l.id == topicId) return l;
    }
    return null;
  }

  String nameOf(String topicId) => topics[topicId]?.name ?? '';

  String? _trackOf(String topicId) => topics[topicId]?.track;

  /// Where the student should begin: Programming unless the check showed they
  /// can already program (the part passed, or proved by DSA problems solved
  /// alone) and left no Programming topic to learn; otherwise DSA.
  String get beginWith {
    final canProgram =
        parts['programming'] == 'passed' ||
        endReason == 'programming_proved' ||
        known.any((k) => _trackOf(k.id) == 'programming');
    final programmingLeft = failed.any((id) => _trackOf(id) == 'programming');
    return canProgram && !programmingLeft ? 'dsa' : 'programming';
  }

  /// One line for a track page: what the check shows for [track].
  String summaryFor(String track) {
    if (!hasResults) return 'Level check: not taken yet.';
    final known = this.known.where((k) => _trackOf(k.id) == track).length;
    final likely = this.likely.where((l) => _trackOf(l.id) == track).length;
    final learn = failed.where((id) => _trackOf(id) == track).length;
    final bits = [
      if (known > 0) '$known ${known == 1 ? 'topic' : 'topics'} known',
      if (likely > 0) '$likely to confirm with one problem',
      if (learn > 0) '$learn to learn properly',
    ];
    if (bits.isEmpty) return 'Level check: nothing shown for this track yet.';
    return 'Level check: ${bits.join(', ')}.';
  }

  factory LevelCheckOutcome.fromJson(Map<String, dynamic> j) {
    List<({String id, String name})> named(Object? rows) => [
      for (final r in (rows as List?) ?? const [])
        if (r is Map && r['id'] is String && r['name'] is String)
          (id: r['id'] as String, name: (r['name'] as String).trim()),
    ];
    final parts = <String, String>{};
    final rawParts = j['parts'];
    if (rawParts is Map) {
      rawParts.forEach((k, v) {
        if (k is String && v is String) parts[k] = v;
      });
    }
    final topics =
        <String, ({String name, String track, TopicStanding? standing})>{};
    for (final t in (j['topics'] as List?) ?? const []) {
      if (t is! Map || t['id'] is! String) continue;
      topics[t['id'] as String] = (
        name: '${t['name'] ?? ''}'.trim(),
        track: '${t['track'] ?? ''}',
        standing: switch (t['standing']) {
          'known' => TopicStanding.known,
          'likely_known' => TopicStanding.likelyKnown,
          'not_for_language' => TopicStanding.notForLanguage,
          _ => null,
        },
      );
    }
    return LevelCheckOutcome(
      language: CodingLanguage.fromApi(j['language']),
      parts: parts,
      nextPart: j['next_part'] is String ? j['next_part'] as String : null,
      ended: j['ended'] == true,
      endReason: j['end_reason'] is String ? j['end_reason'] as String : null,
      known: named(j['known']),
      likely: [
        for (final r in (j['likely_known'] as List?) ?? const [])
          if (r is Map && r['id'] is String && r['topic'] is String)
            LikelyTopic(
              id: r['id'] as String,
              name: (r['topic'] as String).trim(),
              problemId: r['problem_id'] as String?,
              problemTitle: r['confirm_with'] as String?,
              url: r['url'] as String?,
              minutes: (r['minutes'] as num?)?.toInt(),
            ),
      ],
      notForLanguage: named(j['not_for_language']),
      failed: [
        for (final f in (j['failed'] as List?) ?? const [])
          if (f is String) f,
      ],
      topics: topics,
    );
  }
}

// --------------------------------------------------------------------------
// Words. A part not passed is never called failed: the check only shows
// where to start.

const levelCheckTitle = 'Check your level';

/// The two lines that explain the check.
const levelCheckIntro =
    'Solve a few problems to show what you already know. Skolar then skips '
    'what you know and plans the rest.';
const levelCheckIntro2 =
    'Stop whenever you like. Your answers are kept, and you can carry on '
    'later.';

const chooseLanguagePrompt = 'Which language do you code in?';
const languageExplanation =
    'Links, problems and your plan follow this. You can change it later.';

const pickPartPrompt = 'Where do you want to start?';

/// What "Solved alone" means, said on every problem screen.
const aloneMeaning =
    '"Solved alone" means accepted with no hints, no solutions and no AI '
    'help, within the time shown.';
const sameDayNote = 'You can change a tap on the same day.';
const lockedNote =
    'Saved on an earlier day, so it stays: a problem seen before is no '
    'longer a fresh test.';

const seeResultLabel = 'See what this shows';
const stopLabel = 'Stop here';

/// The result screen's line about how the check went, in plain words.
String resultLead(LevelCheckOutcome o) {
  if (o.ended) {
    return switch (o.endReason) {
      'passed_top' => "That's the whole check: you solved every part alone.",
      _ => "That's the check done. Here is where to start.",
    };
  }
  return 'Here is what your answers show so far.';
}

/// "Next: DSA patterns"
String nextPartLabel(CheckPart part) => 'Next: ${part.name}';

/// Why a part that was not passed is still useful.
const notPassedNote =
    'Topics you did not solve alone stay in your plan, so you learn them '
    'properly.';

/// The level-check save rule's error, in plain words.
const earlierDayError =
    "That result was saved on an earlier day, so it can't be changed.";
