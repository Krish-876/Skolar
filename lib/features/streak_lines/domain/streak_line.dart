import 'dart:math';

/// The kinds of moment a line is written for, highest priority first. A line
/// is picked from the first kind that matches today and still has a line the
/// student hasn't seen.
enum StreakSituation { milestone, comeback, exam, topical, time, general }

/// Streak values that have their own lines.
const List<int> kStreakMilestones = [1, 3, 7, 14, 30, 50, 100, 365];

/// Times of day and days of the week that have their own lines.
enum StreakMoment { lateNight, earlyMorning, monday, friday, weekend }

/// A day of the year, for lines that come back every year (New Year, the
/// monsoon). Ranges may wrap past the end of December.
class MonthDay {
  const MonthDay(this.month, this.day);
  final int month;
  final int day;

  int get _key => month * 100 + day;
}

/// One line shown under "day streak".
///
/// [tag] says when it may show: `milestone_<n>`, `comeback`, `exam`,
/// `topical`, `late_night`, `early_morning`, `monday`, `friday`, `weekend` or
/// `general`. The same tags are used in the `streak_lines` table.
///
/// It may contain `{days}` (the streak), `{next}` (the next milestone) and
/// `{name}` (the student's first name; such a line is skipped when there is
/// no name).
class StreakLine {
  const StreakLine(
    this.id,
    this.tag,
    this.text, {
    this.startsOn,
    this.endsOn,
    this.yearlyFrom,
    this.yearlyTo,
  });

  final String id;
  final String tag;
  final String text;

  /// Dates the line is live between, both included. Either may be open.
  final DateTime? startsOn;
  final DateTime? endsOn;

  /// For a line that is live on the same days every year.
  final MonthDay? yearlyFrom;
  final MonthDay? yearlyTo;

  static const _momentTags = {
    'late_night': StreakMoment.lateNight,
    'early_morning': StreakMoment.earlyMorning,
    'monday': StreakMoment.monday,
    'friday': StreakMoment.friday,
    'weekend': StreakMoment.weekend,
  };

  /// All tags a line may have.
  static final Set<String> knownTags = {
    for (final m in kStreakMilestones) 'milestone_$m',
    'comeback',
    'exam',
    'topical',
    ..._momentTags.keys,
    'general',
  };

  /// Null when the tag isn't one this version of the app knows.
  StreakSituation? get situation {
    if (tag.startsWith('milestone_')) {
      return milestone == null ? null : StreakSituation.milestone;
    }
    if (_momentTags.containsKey(tag)) return StreakSituation.time;
    return switch (tag) {
      'comeback' => StreakSituation.comeback,
      'exam' => StreakSituation.exam,
      'topical' => StreakSituation.topical,
      'general' => StreakSituation.general,
      _ => null,
    };
  }

  /// The streak a milestone line is for.
  int? get milestone {
    if (!tag.startsWith('milestone_')) return null;
    final n = int.tryParse(tag.substring('milestone_'.length));
    return kStreakMilestones.contains(n) ? n : null;
  }

  StreakMoment? get moment => _momentTags[tag];

  bool get needsName => text.contains('{name}');

  bool isLiveOn(DateTime day) {
    final d = DateTime(day.year, day.month, day.day);
    if (startsOn != null && d.isBefore(_dateOnly(startsOn!))) return false;
    if (endsOn != null && d.isAfter(_dateOnly(endsOn!))) return false;
    final from = yearlyFrom, to = yearlyTo;
    if (from != null && to != null) {
      final k = MonthDay(d.month, d.day)._key;
      return from._key <= to._key
          ? k >= from._key && k <= to._key
          : k >= from._key || k <= to._key; // wraps past December
    }
    return true;
  }

  /// A topical line with no dates would be "live" forever, which isn't
  /// topical: such a line never shows.
  bool get _hasWindow =>
      startsOn != null ||
      endsOn != null ||
      (yearlyFrom != null && yearlyTo != null);

  /// [text] with its placeholders filled in.
  String render(StreakLineContext c) => text
      .replaceAll('{days}', '${c.streak}')
      .replaceAll('{next}', '${nextMilestone(c.streak)}')
      .replaceAll('{name}', c.name ?? '');
}

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// The next streak worth celebrating: the next milestone, and past 365 the
/// next multiple of 100.
int nextMilestone(int streak) {
  for (final m in kStreakMilestones) {
    if (m > streak) return m;
  }
  return (streak ~/ 100 + 1) * 100;
}

/// What is true about the student today.
class StreakLineContext {
  const StreakLineContext({
    required this.streak,
    required this.now,
    this.lostStreak,
    this.daysToExam,
    this.name,
  });

  final int streak;

  /// The local time now: decides the day and the time-of-day lines.
  final DateTime now;

  /// The longer streak the student had before this one restarted, if any.
  final int? lostStreak;

  /// Days until the student's next exam, if one is dated.
  final int? daysToExam;

  /// First name, if known.
  final String? name;

  /// A comeback lasts the first week of the new streak.
  bool get isComeback =>
      lostStreak != null && lostStreak! > streak && streak <= 7;

  bool get examSoon =>
      daysToExam != null && daysToExam! >= 0 && daysToExam! <= 7;

  Set<StreakMoment> get moments {
    final h = now.hour;
    return {
      if (h >= 23 || h < 4) StreakMoment.lateNight,
      if (h >= 4 && h < 8) StreakMoment.earlyMorning,
      if (now.weekday == DateTime.monday) StreakMoment.monday,
      if (now.weekday == DateTime.friday) StreakMoment.friday,
      if (now.weekday >= DateTime.saturday) StreakMoment.weekend,
    };
  }
}

/// Days since 1970-01-01 for the local date of [d]: how "last seen" is kept.
int dayNumber(DateTime d) =>
    DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/
    Duration.millisecondsPerDay;

/// The lines that fit [c], one list per matching situation, highest priority
/// first. Situations that don't apply today are left out.
List<List<StreakLine>> matchingPools(
  StreakLineContext c,
  List<StreakLine> lines,
) {
  final today = c.now;
  final usable = lines.where(
    (l) =>
        l.situation != null &&
        l.isLiveOn(today) &&
        (!l.needsName || (c.name != null && c.name!.isNotEmpty)),
  );
  final moments = c.moments;
  bool fits(StreakLine l) => switch (l.situation!) {
    StreakSituation.milestone => l.milestone == c.streak,
    StreakSituation.comeback => c.isComeback,
    StreakSituation.exam => c.examSoon,
    StreakSituation.topical => l._hasWindow,
    StreakSituation.time => moments.contains(l.moment),
    StreakSituation.general => true,
  };
  return [
    for (final s in StreakSituation.values)
      [
        for (final l in usable)
          if (l.situation == s && fits(l)) l,
      ],
  ].where((pool) => pool.isNotEmpty).toList();
}

/// Picks the line to show.
///
/// Takes a random unseen line from the highest-priority situation that has
/// one. When every matching line has been seen, takes the one seen longest
/// ago. [seen] maps a line id to the [dayNumber] it was last shown on. The
/// same inputs always give the same line. Null only if no line fits at all.
StreakLine? pickStreakLine({
  required StreakLineContext context,
  required List<StreakLine> lines,
  required Map<String, int> seen,
  required int seed,
}) {
  final pools = matchingPools(context, lines);
  if (pools.isEmpty) return null;
  final random = Random(seed);
  for (final pool in pools) {
    final unseen = pool.where((l) => !seen.containsKey(l.id)).toList();
    if (unseen.isNotEmpty) return unseen[random.nextInt(unseen.length)];
  }
  // Everything that fits has been seen: the one seen longest ago, preferring
  // the higher-priority situation when two were seen on the same day.
  StreakLine? best;
  var bestDay = 0;
  for (final pool in pools) {
    final shuffled = [...pool]..shuffle(random);
    for (final l in shuffled) {
      final day = seen[l.id]!;
      if (best == null || day < bestDay) {
        best = l;
        bestDay = day;
      }
    }
  }
  return best;
}

/// The same number for the same student on the same day, so a day's pick
/// doesn't depend on when the page is opened.
int dailySeed(String userId, DateTime day) {
  var h = dayNumber(day);
  for (final unit in userId.codeUnits) {
    h = (h * 31 + unit) & 0x7fffffff;
  }
  return h;
}
