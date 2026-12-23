import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:Skolar/features/streak_lines/data/bundled_streak_lines.dart';
import 'package:Skolar/features/streak_lines/domain/streak_line.dart';

/// Asks the server for its extra lines (the streak_lines table).
typedef FetchStreakLines = Future<List<StreakLine>> Function();

/// A row of the streak_lines table as a line, or null if this version of the
/// app can't show it (unknown situation, too long, missing fields).
StreakLine? streakLineFromRow(Map<String, dynamic> row) {
  final id = row['id'], text = row['text'], tag = row['situation'];
  if (id is! String || text is! String || tag is! String) return null;
  if (id.isEmpty || text.isEmpty || text.length > 80) return null;
  final line = StreakLine(
    id,
    tag,
    text,
    startsOn: _date(row['starts_on']),
    endsOn: _date(row['ends_on']),
  );
  return line.situation == null ? null : line;
}

DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v) : null;

String _day(DateTime? d) => d == null
    ? ''
    : '${d.year.toString().padLeft(4, '0')}-'
          '${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}';

Map<String, dynamic> _row(StreakLine l) => {
  'id': l.id,
  'text': l.text,
  'situation': l.tag,
  'starts_on': l.startsOn == null ? null : _day(l.startsOn),
  'ends_on': l.endsOn == null ? null : _day(l.endsOn),
};

/// What the service needs to know about today, besides the date.
class StreakLineInputs {
  const StreakLineInputs({
    required this.userId,
    required this.streak,
    required this.now,
    this.daysToExam,
    this.name,
  });

  final String userId;
  final int streak;
  final DateTime now;
  final int? daysToExam;
  final String? name;
}

/// Chooses today's line and remembers what each student has seen, on the
/// device (shared_preferences).
///
/// - A line is never shown twice while unseen ones fit (see [pickStreakLine]).
/// - The whole day shows one line; the next day picks a new one.
/// - Lines ship with the app. The server can add more, but the server is
///   asked for at most [remoteTimeout]: after that, or if it fails, the
///   bundled lines and whatever the server sent last time are used.
class StreakLineService {
  StreakLineService({
    required this.prefs,
    required this.fetchRemote,
    this.bundled,
    this.remoteTimeout = const Duration(milliseconds: 1500),
  });

  final SharedPreferences prefs;
  final FetchStreakLines fetchRemote;
  final List<StreakLine>? bundled;
  final Duration remoteTimeout;

  static const _remoteCacheKey = 'streak_lines.remote';
  static String _seenKey(String uid) => 'streak_lines.seen.$uid';
  static String _todayKey(String uid) => 'streak_lines.today.$uid';
  static String _lastStreakKey(String uid) => 'streak_lines.last_streak.$uid';
  static String _lostStreakKey(String uid) => 'streak_lines.lost_streak.$uid';

  /// Today's line with its placeholders filled in, or null if none fits.
  Future<String?> lineFor(StreakLineInputs input) async {
    final lostStreak = await _rememberStreak(input.userId, input.streak);
    final lines = await _allLines();
    final c = StreakLineContext(
      streak: input.streak,
      now: input.now,
      lostStreak: lostStreak,
      daysToExam: input.daysToExam,
      name: input.name,
    );
    final today = dayNumber(input.now);
    final byId = {for (final l in lines) l.id: l};

    // Already picked today: the same line all day.
    final saved = prefs.getString(_todayKey(input.userId))?.split(':');
    if (saved != null && saved.length == 2 && saved[0] == '$today') {
      final line = byId[saved[1]];
      if (line != null && (!line.needsName || c.name != null)) {
        return line.render(c);
      }
    }

    final seen = _seen(input.userId);
    final line = pickStreakLine(
      context: c,
      lines: lines,
      seen: seen,
      seed: dailySeed(input.userId, input.now),
    );
    if (line == null) return null;
    seen[line.id] = today;
    await prefs.setString(_seenKey(input.userId), jsonEncode(seen));
    await prefs.setString(_todayKey(input.userId), '$today:${line.id}');
    return line.render(c);
  }

  Map<String, int> _seen(String uid) {
    final raw = prefs.getString(_seenKey(uid));
    if (raw == null) return {};
    try {
      return {
        for (final e in (jsonDecode(raw) as Map<String, dynamic>).entries)
          if (e.value is int) e.key: e.value as int,
      };
    } catch (_) {
      return {};
    }
  }

  /// Remembers the streak seen on this device. Returns the longer streak the
  /// student had before this one, if it dropped and hasn't been beaten yet.
  Future<int?> _rememberStreak(String uid, int streak) async {
    final last = prefs.getInt(_lastStreakKey(uid));
    var lost = prefs.getInt(_lostStreakKey(uid));
    if (last != null && streak < last && last > 1) lost = last;
    if (lost != null && streak > lost) lost = null;
    await prefs.setInt(_lastStreakKey(uid), streak);
    if (lost == null) {
      await prefs.remove(_lostStreakKey(uid));
    } else {
      await prefs.setInt(_lostStreakKey(uid), lost);
    }
    return lost;
  }

  /// Bundled lines plus the server's: fresh if they arrive in time, else the
  /// ones it sent last time. A server line never replaces a bundled one.
  Future<List<StreakLine>> _allLines() async {
    List<StreakLine>? remote;
    try {
      remote = await fetchRemote().timeout(remoteTimeout);
      await prefs.setString(
        _remoteCacheKey,
        jsonEncode([for (final l in remote) _row(l)]),
      );
    } catch (e) {
      debugPrint('Streak lines: using lines on the device ($e)');
      remote = _cachedRemote();
    }
    final base = bundled ?? bundledStreakLines;
    final ids = {for (final l in base) l.id};
    return [
      ...base,
      for (final l in remote)
        if (!ids.contains(l.id)) l,
    ];
  }

  List<StreakLine> _cachedRemote() {
    final raw = prefs.getString(_remoteCacheKey);
    if (raw == null) return const [];
    try {
      return (jsonDecode(raw) as List)
          .whereType<Map<String, dynamic>>()
          .map(streakLineFromRow)
          .whereType<StreakLine>()
          .toList();
    } catch (_) {
      return const [];
    }
  }
}
