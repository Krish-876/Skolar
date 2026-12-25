/// "Road ahead": what usually comes next at the student's college, by
/// semester. Pure Dart: the entries come from a bundled JSON asset and are
/// placed by [planRoadAhead].
library;

/// A year of study and semester, such as 2-1.
class SemesterPoint implements Comparable<SemesterPoint> {
  final int year;
  final int semester;

  const SemesterPoint(this.year, this.semester);

  factory SemesterPoint.fromJson(Map<String, dynamic> j) =>
      SemesterPoint((j['year'] as num).toInt(), (j['semester'] as num).toInt());

  /// 1-1 is 0, 1-2 is 1, 2-1 is 2, and so on.
  int get index => (year - 1) * 2 + (semester - 1);

  @override
  int compareTo(SemesterPoint other) => index.compareTo(other.index);

  @override
  bool operator ==(Object other) =>
      other is SemesterPoint && other.index == index;

  @override
  int get hashCode => index.hashCode;

  @override
  String toString() => '$year-$semester';
}

/// How sure the entry is.
enum RoadStatus { confirmed, usual, studentsSay }

RoadStatus _status(Object? v) => switch (v) {
  'confirmed' => RoadStatus.confirmed,
  'usual' => RoadStatus.usual,
  'students_say' => RoadStatus.studentsSay,
  _ => throw FormatException('Unknown road ahead status: $v'),
};

/// The status in plain words.
String roadStatusLabel(RoadStatus s) => switch (s) {
  RoadStatus.confirmed => 'Confirmed',
  RoadStatus.usual => 'Usually',
  RoadStatus.studentsSay => 'Students say',
};

DateTime _date(String v) {
  final d = DateTime.parse(v);
  return DateTime(d.year, d.month, d.day);
}

DateTime? _optionalDate(Object? v) => v is String ? _date(v) : null;

SemesterPoint? _optionalPoint(Object? v) =>
    v is Map ? SemesterPoint.fromJson(Map<String, dynamic>.from(v)) : null;

/// The last semester an entry can apply to: 5-2, for dual degrees.
const roadLastSemester = SemesterPoint(5, 2);

class RoadEntry {
  final String id;
  final String title;

  /// When it happens, as students say it: "End of 2-2".
  final String when;
  final String body;

  /// The semesters it applies to, both included. Null for an entry that
  /// happens in a break, which has [breakBefore] instead.
  final SemesterPoint? from;
  final SemesterPoint? to;

  /// For an entry that happens in the break before this semester, such as
  /// PS-I in the break before 3-1. Used instead of [from] and [to].
  final SemesterPoint? breakBefore;
  final RoadStatus status;
  final String? sourceUrl;
  final DateTime checkedOn;
  final DateTime? opensOn;

  /// The last day it is open. Only these entries offer "Add deadline".
  final DateTime? closesOn;

  const RoadEntry({
    required this.id,
    required this.title,
    required this.when,
    required this.body,
    this.from,
    this.to,
    this.breakBefore,
    required this.status,
    required this.checkedOn,
    this.sourceUrl,
    this.opensOn,
    this.closesOn,
  }) : assert(
         (breakBefore == null) == (from != null && to != null),
         'Give either break_before, or from and to.',
       );

  factory RoadEntry.fromJson(Map<String, dynamic> j) => RoadEntry(
    id: j['id'] as String,
    title: j['title'] as String,
    when: j['when'] as String,
    body: j['body'] as String,
    from: _optionalPoint(j['from']),
    to: _optionalPoint(j['to']),
    breakBefore: _optionalPoint(j['break_before']),
    status: _status(j['status']),
    sourceUrl: j['source_url'] as String?,
    checkedOn: _date(j['checked_on'] as String),
    opensOn: _optionalDate(j['opens_on']),
    closesOn: _optionalDate(j['closes_on']),
  );

  bool get isDated => opensOn != null || closesOn != null;

  /// How many semesters it applies to; a break counts as one.
  int get span => breakBefore != null ? 1 : to!.index - from!.index + 1;

  /// Undated and for every semester, like the minimum CGPA: never the home
  /// card's entry.
  bool get isEverySemester =>
      !isDated &&
      breakBefore == null &&
      from!.index <= 0 &&
      to!.index >= roadLastSemester.index;

  /// Whether "Add deadline" makes sense on [today]: it has not closed yet.
  bool canAddDeadline(DateTime today) =>
      closesOn != null && !_dateOnly(today).isAfter(closesOn!);
}

/// Every entry in an asset.
List<RoadEntry> parseRoadEntries(Map<String, dynamic> json) => [
  for (final e in json['entries'] as List)
    RoadEntry.fromJson(Map<String, dynamic>.from(e as Map)),
];

/// The asset of the student's campus, or null when there is none yet.
/// [college] is the campus short name stored on the user, such as 'BPHC'.
String? roadAheadAssetFor(String college) {
  final c = college.trim().toLowerCase();
  if (c == 'bphc' || c.contains('hyderabad')) {
    return 'assets/data/road_ahead_bphc.json';
  }
  return null;
}

enum RoadSection { now, next, later, earlier }

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// The section of [entry] while [open] is the open semester; [onBreak]
/// when [open] has not started yet.
///
/// The semester alone decides it: the entry is Earlier once [open] is past
/// its last semester, Now while [open] is within it, Next when it starts in
/// the semester after [open] and Later after that. On break the open
/// semester is the upcoming one, so it counts as Now. Nothing here works the
/// semester out from the date.
///
/// An entry with [RoadEntry.breakBefore] is Now on break before that
/// semester, Next while the semester just before it is open, Later before
/// that, and Earlier once that semester has started or a later one is open.
///
/// Dated entries also use their dates: once closed they are Earlier; an
/// entry that would be Now but has not opened yet is Next.
RoadSection sectionOf(
  RoadEntry entry,
  SemesterPoint open,
  DateTime today, {
  required bool onBreak,
}) {
  final day = _dateOnly(today);
  final RoadSection bySemester;
  final gap = entry.breakBefore;
  if (gap != null) {
    if (open.index > gap.index || (open == gap && !onBreak)) {
      bySemester = RoadSection.earlier;
    } else if (open == gap) {
      bySemester = RoadSection.now;
    } else if (open.index == gap.index - 1) {
      bySemester = RoadSection.next;
    } else {
      bySemester = RoadSection.later;
    }
  } else if (open.index > entry.to!.index) {
    bySemester = RoadSection.earlier;
  } else if (open.index >= entry.from!.index) {
    bySemester = RoadSection.now;
  } else if (entry.from!.index == open.index + 1) {
    bySemester = RoadSection.next;
  } else {
    bySemester = RoadSection.later;
  }
  if (bySemester == RoadSection.earlier) return bySemester;
  if (entry.closesOn != null && day.isAfter(entry.closesOn!)) {
    return RoadSection.earlier;
  }
  if (bySemester == RoadSection.now &&
      entry.opensOn != null &&
      day.isBefore(entry.opensOn!)) {
    return RoadSection.next;
  }
  return bySemester;
}

/// What the screen shows.
sealed class RoadAheadPlan {
  const RoadAheadPlan();
}

/// "Not available for your campus yet".
class RoadAheadOtherCampus extends RoadAheadPlan {
  const RoadAheadOtherCampus();
}

/// No open semester: set it up on Profile.
class RoadAheadNoSemester extends RoadAheadPlan {
  const RoadAheadNoSemester();
}

class RoadAheadPlaced extends RoadAheadPlan {
  final SemesterPoint open;
  final List<RoadEntry> now;
  final List<RoadEntry> next;
  final List<RoadEntry> later;
  final List<RoadEntry> earlier;

  const RoadAheadPlaced({
    required this.open,
    this.now = const [],
    this.next = const [],
    this.later = const [],
    this.earlier = const [],
  });

  /// The single most relevant entry for Now or Next, for the home card: an
  /// open dated window first (closing soonest), then the Now entry that
  /// applies to the fewest semesters, then the Next one that does. Entries
  /// for every semester ([RoadEntry.isEverySemester]) are never picked. Null
  /// when nothing is left.
  RoadEntry? get highlight {
    final open = now.where((e) => e.closesOn != null).toList()
      ..sort((a, b) => a.closesOn!.compareTo(b.closesOn!));
    if (open.isNotEmpty) return open.first;
    return _fewestSemesters(now) ?? _fewestSemesters(next);
  }

  /// Ties keep file order.
  static RoadEntry? _fewestSemesters(List<RoadEntry> entries) {
    RoadEntry? best;
    for (final e in entries) {
      if (e.isEverySemester) continue;
      if (best == null || e.span < best.span) best = e;
    }
    return best;
  }

  /// The section [highlight] is in.
  RoadSection? get highlightSection {
    final h = highlight;
    if (h == null) return null;
    return now.contains(h) ? RoadSection.now : RoadSection.next;
  }
}

/// Places [entries] for a student of [college] whose open semester is
/// [open] (null when there is none), on [today]; [onBreak] when [open] has
/// not started yet. Entries keep their file order within a section.
RoadAheadPlan planRoadAhead({
  required String college,
  required SemesterPoint? open,
  required DateTime today,
  required bool onBreak,
  required List<RoadEntry> entries,
}) {
  if (roadAheadAssetFor(college) == null) return const RoadAheadOtherCampus();
  if (open == null) return const RoadAheadNoSemester();
  final now = <RoadEntry>[];
  final next = <RoadEntry>[];
  final later = <RoadEntry>[];
  final earlier = <RoadEntry>[];
  for (final e in entries) {
    switch (sectionOf(e, open, today, onBreak: onBreak)) {
      case RoadSection.now:
        now.add(e);
      case RoadSection.next:
        next.add(e);
      case RoadSection.later:
        later.add(e);
      case RoadSection.earlier:
        earlier.add(e);
    }
  }
  return RoadAheadPlaced(
    open: open,
    now: now,
    next: next,
    later: later,
    earlier: earlier,
  );
}
