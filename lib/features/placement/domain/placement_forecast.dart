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

enum CgpaStatus { meets, below, notKnown }

/// The student's CGPA against the cut-off most companies ask for. Only for
/// the internship gate: no cut-off is known for placements.
class CgpaCheck {
  final CgpaStatus status;
  final double? current;
  final double cutoff;

  /// When the student-reported cut-off was last checked.
  final DateTime checkedOn;

  /// The verdict was lowered because of the CGPA.
  final bool limitsVerdict;

  const CgpaCheck({
    required this.status,
    required this.current,
    required this.cutoff,
    required this.checkedOn,
    this.limitsVerdict = false,
  });
}

/// A first verdict from planned hours, while no placement time is recorded.
/// It never comes with a finish date.
class ProvisionalVerdict {
  /// likely, atRisk or behind.
  final ForecastOutlook outlook;
  final double needed;
  final double neededCautious;

  /// Every study hour the student set aside, a week.
  final double planned;

  /// Lowered: study is recorded, but none of it on placement topics.
  final bool noPlacementTime;

  /// Lowered: the CGPA is below the cut-off.
  final bool cgpaBelow;

  const ProvisionalVerdict({
    required this.outlook,
    required this.needed,
    required this.neededCautious,
    required this.planned,
    this.noPlacementTime = false,
    this.cgpaBelow = false,
  });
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

  /// Track ids the verdict counts (empty from an older server).
  final List<String> areasCounted;

  /// Null for placements, and from an older server.
  final CgpaCheck? cgpa;
  final ProvisionalVerdict? provisional;
  final NextTopic? nextTopic;

  /// Focused seconds today on placement topics (0 when none, or when an older
  /// server does not send it).
  final int placementSecondsToday;

  /// What the server says is not known about the student yet and would change
  /// the advice (empty when nothing is, or from an older server).
  final List<String> missing;

  const PlacementForecast({
    required this.outlook,
    required this.gate,
    required this.weeksToGate,
    required this.topicsLeft,
    required this.placementHoursPerWeek,
    required this.hoursPerWeekNeeded,
    this.missingCoreAreas = const [],
    this.areasCounted = const [],
    this.cgpa,
    this.provisional,
    this.nextTopic,
    this.placementSecondsToday = 0,
    this.missing = const [],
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
      areasCounted: [
        for (final a in (json['areas_counted'] as List?) ?? const [])
          if (a is String) a,
      ],
      cgpa: _cgpa(json['cgpa']),
      provisional: _provisional(json['provisional']),
      nextTopic: _nextTopic(json['next_topic']),
      placementSecondsToday: switch (json['placement_seconds_today']) {
        final int s when s > 0 => s,
        _ => 0,
      },
      missing: [
        for (final m in (json['missing'] as List?) ?? const [])
          if (m is String) m,
      ],
    );
  }

  /// What a removed alert is remembered by: it comes back when the outlook,
  /// the provisional verdict or the CGPA warning changes.
  String get alertKey => [
    outlook.name,
    if (provisional != null) 'planned_${provisional!.outlook.name}',
    if (cgpa != null && cgpa!.status != CgpaStatus.meets)
      'cgpa_${cgpa!.status.name}',
  ].join('.');

  static CgpaCheck? _cgpa(Object? c) {
    if (c is! Map) return null;
    final status = switch (c['status']) {
      'meets' => CgpaStatus.meets,
      'below' => CgpaStatus.below,
      'not_known' => CgpaStatus.notKnown,
      _ => null,
    };
    final cutoff = c['cutoff'], current = c['current'];
    final checkedOn = DateTime.tryParse('${c['checked_on']}');
    if (status == null || cutoff is! num || checkedOn == null) return null;
    if (status != CgpaStatus.notKnown && current is! num) return null;
    return CgpaCheck(
      status: status,
      current: current is num ? current.toDouble() : null,
      cutoff: cutoff.toDouble(),
      checkedOn: checkedOn,
      limitsVerdict: c['limits_verdict'] == true,
    );
  }

  static ProvisionalVerdict? _provisional(Object? p) {
    if (p is! Map) return null;
    final outlook = ForecastOutlook.fromApi(p['outlook']);
    final needed = p['hours_per_week_needed'];
    final cautious = p['hours_per_week_needed_cautious'];
    final planned = p['hours_per_week_planned'];
    const allowed = {
      ForecastOutlook.likely,
      ForecastOutlook.atRisk,
      ForecastOutlook.behind,
    };
    if (!allowed.contains(outlook) ||
        needed is! num ||
        cautious is! num ||
        planned is! num) {
      return null;
    }
    final because = p['because'] is List ? p['because'] as List : const [];
    return ProvisionalVerdict(
      outlook: outlook,
      needed: needed.toDouble(),
      neededCautious: cautious.toDouble(),
      planned: planned.toDouble(),
      noPlacementTime: because.contains('no_placement_time'),
      cgpaBelow: because.contains('cgpa_below'),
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
  ForecastOutlook.atRisk when f.cgpa?.limitsVerdict ?? false =>
    'At risk because of your CGPA, not your study pace.',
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

/// The provisional verdict in plain words: always a first estimate from the
/// hours planned.
String provisionalLine(ProvisionalVerdict p) => switch (p.outlook) {
  ForecastOutlook.likely =>
    'First estimate: likely on track, if you keep to the hours you planned.',
  ForecastOutlook.behind =>
    'First estimate: behind. The hours you planned are not enough.',
  _ when p.noPlacementTime && p.cgpaBelow =>
    'First estimate: at risk. None of your recorded weeks has placement '
        'time, and your CGPA is low for internships.',
  _ when p.noPlacementTime =>
    'First estimate: at risk. None of your recorded weeks has placement '
        'time.',
  _ when p.cgpaBelow => 'First estimate: at risk because of your CGPA.',
  _ => 'First estimate: it could be tight with the hours you planned.',
};

/// Always shown with [provisionalLine].
const provisionalBasisLine =
    'Based on the hours you planned, not hours studied, and only if they all '
    'go to placement topics.';

/// Hours needed against hours set aside, and the gap when there is one.
String provisionalHoursLine(ProvisionalVerdict p) {
  final low = hoursText(p.needed), high = hoursText(p.neededCautious);
  final short = hoursText(p.needed - p.planned);
  return [
    'Needed: about ${low == high ? low : '$low to $high'} h a week',
    'Set aside: ${hoursText(p.planned)} h a week',
    if (p.needed > p.planned && short != '0') 'Short by $short h a week',
  ].join(' · ');
}

/// "6.99", "8.2", "7": never rounded up to the cut-off.
String _cgpaText(double v) =>
    v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');

/// The CGPA against the internship cut-off and where that cut-off comes
/// from. Null for placements.
String? cgpaLine(PlacementForecast f) {
  final c = f.cgpa;
  if (c == null) return null;
  final day = c.checkedOn;
  final month = _months[day.month - 1].substring(0, 3);
  final asked =
      'Most companies ask for ${_cgpaText(c.cutoff)}+ for internships '
      '(student-reported, checked ${day.day} $month ${day.year}).';
  return switch (c.status) {
    CgpaStatus.meets => 'Your CGPA is ${_cgpaText(c.current!)}. $asked',
    CgpaStatus.below =>
      'Your CGPA is ${_cgpaText(c.current!)}, below the cut-off. $asked',
    CgpaStatus.notKnown =>
      'CGPA: not known. $asked Once you have one, add it in Profile, on the '
          'CGPA target card (it also asks for a target).',
  };
}

/// Below the cut-off or not known: said without opening Details, whatever
/// the outlook.
String? cgpaWarning(PlacementForecast f) =>
    f.cgpa?.status == CgpaStatus.meets ? null : cgpaLine(f);

/// "DSA", "DSA and OS", "DSA, OS and DBMS".
String _list(List<String> names) => names.length == 1
    ? names.first
    : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';

/// Which areas the verdict counts and what it leaves out. Areas are listed
/// from the forecast, so one that gets topics moves over by itself. From an
/// older server, only the core areas with no topics yet are known.
String? coverageLine(PlacementForecast f) {
  final names = [
    for (final a in f.missingCoreAreas) placementTrackShortNames[a] ?? a,
  ];
  if (f.areasCounted.isNotEmpty) {
    final counted = [
      for (final t in placementTrackShortNames.keys)
        if (f.areasCounted.contains(t)) placementTrackShortNames[t]!,
      for (final a in f.areasCounted)
        if (!placementTrackShortNames.containsKey(a)) a,
    ];
    return 'This counts ${_list(counted)} only. Not included: '
        '${_list([...names, 'projects', 'revision'])}.';
  }
  if (names.isEmpty) return null;
  final list = _list(names);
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
