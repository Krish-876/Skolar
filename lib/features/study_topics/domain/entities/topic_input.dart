import 'study_topic.dart';

// A time is "90", "90m", "90 min", "1h", "1.5h", "1h 30m", "1 hr 30" and so
// on: hours, then optional minutes, or minutes alone. Group 4 is the unit of
// minutes alone, so a bare number has group 3 without group 4.
const _hourUnit = r'(?:h|hr|hrs|hour|hours)';
const _minuteUnit = r'(?:m|min|mins|minute|minutes)';
const _time =
    '(?:(\\d+(?:\\.\\d+)?)\\s*$_hourUnit(?:\\s*(\\d+)\\s*$_minuteUnit?)?'
    '|(\\d+)\\s*($_minuteUnit)?)';

/// In quick add, a bare number below this stays in the name: "DFA 5".
const minBareMinutes = 15;

/// After these words a bare number is a number in the name, not a time:
/// "Chapter 20", "Unit 12".
const numberingWords = {
  'chapter',
  'ch',
  'unit',
  'module',
  'lecture',
  'lec',
  'part',
  'section',
  'week',
  'topic',
  'tutorial',
  'experiment',
};

/// A time at the end of a line, after a space.
final _trailingTime = RegExp('(?:^|\\s)$_time\\s*\$', caseSensitive: false);
final _wholeTime = RegExp('^\\s*$_time\\s*\$', caseSensitive: false);

/// "- ", "* ", "• " or "1. " at the start of a pasted list item.
final _bullet = RegExp(r'^(?:[-*•·]|\d+[.)])\s+');

/// Separators left between a name and its time, as in "DFA - 60".
final _trailingSeparator = RegExp(r'[\s\-–—:,|]+$');

/// Minutes from a match of [_time]; above [maxTopicMinutes] when too large to
/// read, so that it fails the same check.
int _minutesOf(RegExpMatch m) {
  int read(String digits) =>
      digits.length > 6 ? maxTopicMinutes + 1 : int.parse(digits);
  if (m.group(3) != null) return read(m.group(3)!);
  final hours = m.group(1)!;
  final hourMinutes = hours.length > 6
      ? maxTopicMinutes + 1
      : (double.parse(hours) * 60).round();
  return hourMinutes + (m.group(2) == null ? 0 : read(m.group(2)!));
}

/// Minutes from a time typed on its own, such as "45" or "1h 30m"; null when
/// it is not a time.
int? parseMinutes(String text) {
  final m = _wholeTime.firstMatch(text);
  return m == null ? null : _minutesOf(m);
}

/// Characters as Postgres counts them (code points), not UTF-16 units.
int nameLength(String name) => name.runes.length;

/// Why a topic cannot be saved, or null when it can.
String? topicError(String name, int minutes) {
  if (name.isEmpty) return 'Add a name for this topic.';
  final length = nameLength(name);
  if (length > maxTopicNameLength) {
    return 'Names can be at most $maxTopicNameLength characters '
        '(this one has $length).';
  }
  if (minutes < minTopicMinutes) return 'Time must be at least 1 minute.';
  if (minutes > maxTopicMinutes) {
    return 'Time can be at most $maxTopicMinutes minutes (100h).';
  }
  return null;
}

/// One non-blank line of quick add.
class QuickAddLine {
  /// Counted from 1, blank lines included, so it matches what was typed.
  final int lineNumber;
  final String name;
  final int minutes;

  /// Why the line cannot be saved, or null.
  final String? error;

  /// False when the line gave no time and got [defaultTopicMinutes].
  final bool timeGiven;

  const QuickAddLine({
    required this.lineNumber,
    required this.name,
    required this.minutes,
    this.error,
    this.timeGiven = true,
  });
}

/// One topic per line, such as "DFA 60" or "NFA 1h 30m". A line without a
/// time gets [defaultTopicMinutes]. A number with a unit is always a time; a
/// bare one only from [minBareMinutes] up and not after one of
/// [numberingWords], else it stays in the name. Blank lines are skipped.
List<QuickAddLine> parseQuickAdd(String input) {
  final lines = input.split(RegExp(r'\r?\n'));
  return [
    for (var i = 0; i < lines.length; i++)
      if (lines[i].trim().isNotEmpty) _parseLine(i + 1, lines[i].trim()),
  ];
}

QuickAddLine _parseLine(int lineNumber, String line) {
  var text = line.replaceFirst(_bullet, '');
  var minutes = defaultTopicMinutes;
  var time = _trailingTime.firstMatch(text);
  if (time != null && !_isTime(time, text.substring(0, time.start))) {
    time = null;
  }
  if (time != null) {
    minutes = _minutesOf(time);
    text = text.substring(0, time.start);
  }
  final name = text.replaceFirst(_trailingSeparator, '').trim();
  return QuickAddLine(
    lineNumber: lineNumber,
    name: name,
    minutes: minutes,
    error: name.isEmpty && time != null
        ? 'Add a name before the time.'
        : topicError(name, minutes),
    timeGiven: time != null,
  );
}

/// Whether [time], found after [before], is a time rather than part of the
/// name.
bool _isTime(RegExpMatch time, String before) {
  final bare = time.group(3) != null && time.group(4) == null;
  if (!bare) return true;
  final digits = time.group(3)!;
  if (digits.length <= 6 && int.parse(digits) < minBareMinutes) return false;
  // The word just before, without separators or a trailing full stop: "Ch."
  final words = before
      .replaceFirst(_trailingSeparator, '')
      .trim()
      .split(RegExp(r'\s+'));
  final word = words.last.toLowerCase().replaceFirst(RegExp(r'[.:]+$'), '');
  return !numberingWords.contains(word);
}
