/// The Placement check on Home: what GET /forecast/{user_id} says, and the
/// rules that put it in plain words. Gate dates are always the usual timing,
/// never a confirmed date, and an unknown outlook is never worded as good or
/// bad news.
library;

import 'placement.dart';

/// Short track names for one line of text. The same list as
/// backend/nova/services/knowledge_tracks.py (SHORT_NAMES).
const placementTrackShortNames = <String, String>{
  'programming': 'Programming',
  'dsa': 'DSA',
  'os': 'OS',
  'dbms': 'DBMS',
  'cn': 'Computer Networks',
  'oop': 'OOP',
  'aptitude': 'Aptitude',
  'system_design': 'System Design',
};

enum ForecastOutlook {
  done,
  safe,
  likely,
  atRisk,
  behind,
  unknown;

  static ForecastOutlook fromApi(Object? value) => switch (value) {
    'done' => done,
    'safe' => safe,
    'likely' => likely,
    'at_risk' => atRisk,
    'behind' => behind,
    _ => unknown,
  };
}

enum GateKind { internship, placement }

class ForecastGate {
  final GateKind kind;
  final DateTime date;
  final bool passed;

  const ForecastGate({
    required this.kind,
    required this.date,
    required this.passed,
  });
}

/// Why the next topic was chosen.
enum NextTopicSource {
  /// From a track the student is working on.
  activeTrack,

  /// From DSA, because no track is active.
  firstTrack,

  /// The tracks above are finished: from the next core track with work left.
  nextTrack,
}

/// The one problem that confirms a topic the level check made likely known.
class ConfirmProblem {
  final String title;
  final String url;
  final int minutes;

  const ConfirmProblem({
    required this.title,
    required this.url,
    required this.minutes,
  });
}

class NextTopic {
  final String id;
  final String name;
  final String track;
  final TrackState trackState;
  final int minutes;
  final NextTopicSource source;

  /// Set only for a likely known topic: it is suggested as this problem.
  final ConfirmProblem? confirm;

  const NextTopic({
    required this.id,
    required this.name,
    required this.track,
    required this.trackState,
    required this.minutes,
    this.source = NextTopicSource.activeTrack,
    this.confirm,
  });

  /// The card's line for this topic: `Confirm: <problem>` for a likely known
  /// topic, else its name.
  String get title => confirm == null ? name : 'Confirm: ${confirm!.title}';

  /// "New to coding? Start with Programming" is offered only to a student
  /// with no active track who is being offered to start DSA.
  bool get offersProgramming =>
      source == NextTopicSource.firstTrack &&
      trackState == TrackState.notStarted;
}

class PlacementForecast {
  final ForecastOutlook outlook;
  final ForecastGate? gate;
  final double? weeksToGate;
  final int topicsLeft;

  /// Hours a week on placement topics really studied; null when no week has
  /// a record (unknown, not zero).
  final double? placementHoursPerWeek;
  final double? hoursPerWeekNeeded;

  /// Core track ids with no must-have topics yet.
  final List<String> missingCoreAreas;
  final NextTopic? nextTopic;

  /// Focused seconds today on placement topics (0 when none, or when an older
  /// server does not send it).
  final int placementSecondsToday;

  const PlacementForecast({
    required this.outlook,
    required this.gate,
    required this.weeksToGate,
    required this.topicsLeft,
    required this.placementHoursPerWeek,
    required this.hoursPerWeekNeeded,
    this.missingCoreAreas = const [],
    this.nextTopic,
    this.placementSecondsToday = 0,
  });

  /// Throws [FormatException] when [json] is not a forecast.
  factory PlacementForecast.fromJson(Map<String, dynamic> json) {
    double? num_(Object? v) => v is num ? v.toDouble() : null;
    final hours = json['hours_per_week'];
    final topicsLeft = json['topics_left'];
    if (topicsLeft is! int || hours is! Map) {
      throw const FormatException('The response was not a forecast.');
    }
    return PlacementForecast(
      outlook: ForecastOutlook.fromApi(json['outlook']),
      gate: _gate(json['gate']),
      weeksToGate: num_(json['weeks_to_gate']),
      topicsLeft: topicsLeft,
      placementHoursPerWeek: num_(hours['placement']),
      hoursPerWeekNeeded: num_(json['hours_per_week_needed']),
      missingCoreAreas: [
        for (final a in (json['missing_core_areas'] as List?) ?? const [])
          if (a is String) a,
      ],
      nextTopic: _nextTopic(json['next_topic']),
      placementSecondsToday: switch (json['placement_seconds_today']) {
        final int s when s > 0 => s,
        _ => 0,
      },
    );
  }

  static ForecastGate? _gate(Object? g) {
    if (g is! Map) return null;
    final kind = switch (g['kind']) {
      'internship' => GateKind.internship,
      'placement' => GateKind.placement,
      _ => null,
    };
    final date = DateTime.tryParse('${g['date']}');
    if (kind == null || date == null) return null;
    return ForecastGate(kind: kind, date: date, passed: g['passed'] == true);
  }

  static NextTopic? _nextTopic(Object? t) {
    if (t is! Map) return null;
    final id = t['id'], name = t['name'], track = t['track'];
    // A track the app cannot name is never shown.
    if (id is! String || name is! String || name.trim().isEmpty) return null;
    if (track is! String || placementTrackName(track) == null) return null;
    return NextTopic(
      id: id,
      name: name.trim(),
      track: track,
      trackState: switch (t['track_state']) {
        'active' => TrackState.active,
        'paused' => TrackState.paused,
        _ => TrackState.notStarted,
      },
      minutes: (t['est_minutes'] as num?)?.toInt() ?? 0,
      source: switch (t['source']) {
        'first_track' => NextTopicSource.firstTrack,
        'next_track' => NextTopicSource.nextTrack,
        _ => NextTopicSource.activeTrack,
      },
      confirm: _confirm(t['confirm_problem']),
    );
  }

  static ConfirmProblem? _confirm(Object? c) {
    if (c is! Map) return null;
    final title = c['title'], url = c['url'];
    if (title is! String || title.trim().isEmpty || url is! String) return null;
    return ConfirmProblem(
      title: title.trim(),
      url: url,
      minutes: (c['minutes'] as num?)?.toInt() ?? 0,
    );
  }

  bool get _studiedPlacement => (placementHoursPerWeek ?? 0) > 0;
}

const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// "1 week", "27 weeks"
String _weeks(int n) => '$n ${n == 1 ? 'week' : 'weeks'}';

/// "2.5", "4", from one decimal place.
String hoursText(double hours) {
  final r = (hours * 10).round() / 10;
  return r == r.roundToDouble() ? '${r.toInt()}' : r.toStringAsFixed(1);
}

/// 1. What is coming: the next gate and the weeks left, as the usual timing.
String gateLine(PlacementForecast f) {
  final gate = f.gate;
  if (gate == null) {
    return 'Add your semester dates to see when internships and placements '
        'usually begin.';
  }
  final season = gate.kind == GateKind.internship
      ? 'Internship season'
      : 'Placement season';
  final when = '${_months[gate.date.month - 1]} ${gate.date.year}';
  if (gate.passed) return '$season usually began around $when.';
  final weeks = f.weeksToGate?.round();
  if (weeks == null || weeks < 1) {
    return '$season usually begins around now ($when).';
  }
  return '$season usually begins around $when, about ${_weeks(weeks)} from '
      'now.';
}

/// 2. Where the student stands, in plain words. An unknown outlook says what
/// is missing and nothing else.
String outlookLine(PlacementForecast f) => switch (f.outlook) {
  ForecastOutlook.done => "You've finished every must-have topic.",
  ForecastOutlook.safe => 'On track, with room to spare at your pace.',
  ForecastOutlook.likely => 'Likely on track at your current pace.',
  ForecastOutlook.atRisk => 'It could be tight at your current pace.',
  ForecastOutlook.behind => 'Behind at your current pace.',
  ForecastOutlook.unknown => _unknownLine(f),
};

String _unknownLine(PlacementForecast f) {
  final missing = <String>[
    if (f.gate == null) 'your semester dates',
    if (!f._studiedPlacement && f.topicsLeft > 0)
      'some time logged on placement topics',
  ];
  if (missing.isNotEmpty) {
    return "We don't have enough information to tell yet. We need "
        '${missing.join(' and ')}.';
  }
  if (f.gate?.passed ?? false) {
    return "We can't tell yet: there's no usual season ahead to compare "
        'with.';
  }
  return "We don't have enough information to tell yet.";
}

/// Hours a week needed next to the placement hours really studied. Null
/// when neither is known.
String? hoursLine(PlacementForecast f) {
  final needed = f.hoursPerWeekNeeded;
  final studied = f.placementHoursPerWeek;
  final parts = [
    if (needed != null) 'Needed: about ${hoursText(needed)} h a week',
    if (studied == null)
      'Studied: no placement time recorded yet'
    else
      'Studied: ${hoursText(studied)} h a week on placement topics',
  ];
  if (needed == null && studied == null && f.topicsLeft == 0) return null;
  return parts.join(' · ');
}

/// Said when some core areas have no topics yet, so the check covers only
/// the areas it has.
String? coverageLine(PlacementForecast f) {
  final names = [
    for (final a in f.missingCoreAreas) placementTrackShortNames[a] ?? a,
  ];
  if (names.isEmpty) return null;
  final list = names.length == 1
      ? names.first
      : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
  return 'This check covers only the areas that have topics so far. Not '
      'included yet: $list.';
}

/// Above the topic when the student's tracks are finished and the next core
/// track is offered.
const nextTrackLine = 'Ready for your next track.';

/// When there is no topic to name.
const nothingToSuggestLine =
    'Nothing left to suggest in the tracks that have topics so far.';

/// Under Details (and on the level check's first screen) while no track is
/// started.
const startProgrammingLabel = 'New to coding? Start with Programming';

/// The one link under the button while no track is started, shown only to a
/// student with no level-check result.
const checkLevelLabel = 'Already know some DSA? Check your level';

/// Behind, or it could be tight: said without opening Details.
bool showsOutlookUpFront(PlacementForecast f) =>
    f.outlook == ForecastOutlook.behind || f.outlook == ForecastOutlook.atRisk;

/// The button under "Next".
/// Track started and active: open the topic. Not started: start the track.
/// Paused: open the track's page, where it can be resumed.
String nextButtonLabel(NextTopic? t) {
  if (t == null) return 'Open Placement prep';
  final short =
      placementTrackShortNames[t.track] ?? placementTrackName(t.track);
  return switch (t.trackState) {
    TrackState.active => 'Open topic',
    TrackState.notStarted => 'Start $short',
    TrackState.paused => 'Open $short',
  };
}
