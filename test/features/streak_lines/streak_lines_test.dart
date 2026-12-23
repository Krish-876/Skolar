import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:Skolar/features/dev_tools/presentation/streak_animation_page.dart';
import 'package:Skolar/features/streak_lines/data/bundled_streak_lines.dart';
import 'package:Skolar/features/streak_lines/data/streak_lines_service.dart';
import 'package:Skolar/features/streak_lines/domain/streak_line.dart';
import 'package:Skolar/features/streak_lines/presentation/streak_line_provider.dart';

// A Wednesday in December with no topical line live, at 2 PM: only the
// general lines fit unless a test adds something.
final _plainDay = DateTime(2026, 12, 9, 14);

StreakLineContext _ctx({
  int streak = 5,
  DateTime? now,
  int? lostStreak,
  int? daysToExam,
  String? name,
}) => StreakLineContext(
  streak: streak,
  now: now ?? _plainDay,
  lostStreak: lostStreak,
  daysToExam: daysToExam,
  name: name,
);

StreakSituation? _pick(StreakLineContext c, {Map<String, int>? seen}) =>
    pickStreakLine(
      context: c,
      lines: bundledStreakLines,
      seen: seen ?? {},
      seed: 7,
    )?.situation;

Future<StreakLineService> _service({
  FetchStreakLines? fetch,
  Duration timeout = const Duration(milliseconds: 50),
}) async {
  return StreakLineService(
    prefs: await SharedPreferences.getInstance(),
    fetchRemote: fetch ?? () async => throw Exception('offline'),
    remoteTimeout: timeout,
  );
}

StreakLineInputs _input(DateTime now, {int streak = 5, String? name}) =>
    StreakLineInputs(userId: 'u1', streak: streak, now: now, name: name);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('the bundled lines', () {
    final lines = bundledStreakLines;
    int count(bool Function(StreakLine) test) => lines.where(test).length;

    test('are 300 or more, with stable unique ids and known tags', () {
      expect(lines.length, greaterThanOrEqualTo(300));
      expect(lines.map((l) => l.id).toSet().length, lines.length);
      for (final l in lines) {
        expect(StreakLine.knownTags, contains(l.tag), reason: l.id);
        expect(l.situation, isNotNull, reason: l.id);
      }
    });

    test('fill every situation', () {
      expect(count((l) => l.tag == 'general'), greaterThanOrEqualTo(120));
      for (final tag in [
        'comeback',
        'exam',
        'topical',
        'late_night',
        'early_morning',
        'monday',
        'friday',
        'weekend',
      ]) {
        expect(
          count((l) => l.tag == tag),
          greaterThanOrEqualTo(15),
          reason: tag,
        );
      }
      for (final m in kStreakMilestones) {
        expect(
          count((l) => l.milestone == m),
          greaterThanOrEqualTo(3),
          reason: '$m',
        );
      }
    });

    test('fit in 80 characters with their placeholders filled', () {
      for (final l in lines) {
        final longest = l.text
            .replaceAll('{days}', '1000')
            .replaceAll('{next}', '1100')
            .replaceAll('{name}', 'Abcdefghijkl'); // 12, the longest used
        expect(longest.length, lessThanOrEqualTo(80), reason: l.id);
        final placeholders = RegExp(r'\{(\w+)\}').allMatches(l.text);
        for (final p in placeholders) {
          expect(['days', 'next', 'name'], contains(p.group(1)), reason: l.id);
        }
      }
    });

    test(
      'never repeat "day streak" or touch the topics that are off limits',
      () {
        final banned = RegExp(
          r'\b(marks?|grades?|cgpa|gpa|scores?|results?|smart|stupid|dumb|'
          r'genius|iq|brain|fat|weight|body|depress\w*|anxi\w*|stress\w*|'
          r'mental|therapy|god|gods|pray\w*|temple|church|mosque|puja|diwali|'
          r'eid|holi|christmas|caste|religio\w*|election|politic\w*|vote|'
          r'damn|hell|shit|fuck\w*|crap|dead|die|dying|kill\w*|crazy|insane)\b',
          caseSensitive: false,
        );
        for (final l in lines) {
          expect(
            l.text.toLowerCase(),
            isNot(contains('day streak')),
            reason: l.id,
          );
          expect(
            banned.hasMatch(l.text),
            isFalse,
            reason: '${l.id}: ${l.text}',
          );
        }
      },
    );

    test('topical ones are each live on some day of the year', () {
      for (final l in lines.where((l) => l.tag == 'topical')) {
        final live = List.generate(
          366,
          (i) => DateTime(2028, 1, 1 + i),
        ).any(l.isLiveOn);
        expect(live, isTrue, reason: l.id);
      }
    });
  });

  group('picking a line', () {
    test('goes by priority: milestone, comeback, exam, topical, time, '
        'general', () {
      // 1 April 2026, a Wednesday, 11:30 PM: April Fools and late night.
      final aprilFoolsNight = DateTime(2026, 4, 1, 23, 30);
      final everything = _ctx(
        streak: 7,
        now: aprilFoolsNight,
        lostStreak: 20,
        daysToExam: 3,
      );
      expect(_pick(everything), StreakSituation.milestone);
      expect(
        _pick(
          _ctx(streak: 5, now: aprilFoolsNight, lostStreak: 20, daysToExam: 3),
        ),
        StreakSituation.comeback,
      );
      expect(
        _pick(_ctx(streak: 9, now: aprilFoolsNight, daysToExam: 3)),
        StreakSituation.exam,
      );
      expect(
        _pick(_ctx(streak: 9, now: aprilFoolsNight)),
        StreakSituation.topical,
      );
      expect(
        _pick(_ctx(streak: 9, now: DateTime(2026, 12, 9, 23, 30))),
        StreakSituation.time,
      );
      expect(_pick(_ctx(streak: 9)), StreakSituation.general);
    });

    test('a milestone line is for that exact streak', () {
      final line = pickStreakLine(
        context: _ctx(streak: 30),
        lines: bundledStreakLines,
        seen: {},
        seed: 1,
      )!;
      expect(line.milestone, 30);
    });

    test('a comeback lasts the first week of the new streak', () {
      expect(
        _pick(_ctx(streak: 7 + 1, lostStreak: 40)),
        StreakSituation.general,
      );
      expect(_pick(_ctx(streak: 2, lostStreak: 40)), StreakSituation.comeback);
      expect(_pick(_ctx(streak: 2, lostStreak: 2)), StreakSituation.general);
    });

    test('an exam counts for the week before it, not after', () {
      expect(_pick(_ctx(streak: 9, daysToExam: 0)), StreakSituation.exam);
      expect(_pick(_ctx(streak: 9, daysToExam: 7)), StreakSituation.exam);
      expect(_pick(_ctx(streak: 9, daysToExam: 8)), StreakSituation.general);
    });

    test('times of day and days of the week', () {
      StreakMoment? momentAt(DateTime t) => pickStreakLine(
        context: _ctx(streak: 9, now: t),
        lines: bundledStreakLines,
        seen: {},
        seed: 3,
      )!.moment;
      expect(momentAt(DateTime(2026, 12, 9, 2)), StreakMoment.lateNight);
      expect(momentAt(DateTime(2026, 12, 9, 6)), StreakMoment.earlyMorning);
      expect(momentAt(DateTime(2026, 12, 7, 14)), StreakMoment.monday);
      expect(momentAt(DateTime(2026, 12, 11, 14)), StreakMoment.friday);
      expect(momentAt(DateTime(2026, 12, 13, 14)), StreakMoment.weekend);
    });

    test('falls through to the next situation once one is used up', () {
      final c = _ctx(streak: 30);
      final seen = {
        for (final l in bundledStreakLines)
          if (l.milestone == 30) l.id: 100,
      };
      expect(_pick(c, seen: seen), StreakSituation.general);
    });

    test('with every line seen, shows the one seen longest ago', () {
      final general = bundledStreakLines
          .where((l) => l.tag == 'general' && !l.needsName)
          .toList();
      final seen = {
        for (var i = 0; i < general.length; i++) general[i].id: 1000 + i,
      };
      seen[general[40].id] = 5;
      final line = pickStreakLine(
        context: _ctx(streak: 9),
        lines: bundledStreakLines,
        seen: seen,
        seed: 11,
      );
      expect(line!.id, general[40].id);
    });

    test('the same inputs give the same line', () {
      StreakLine? pick(int seed) => pickStreakLine(
        context: _ctx(),
        lines: bundledStreakLines,
        seen: {},
        seed: seed,
      );
      expect(pick(42)!.id, pick(42)!.id);
    });
  });

  group('placeholders', () {
    test('are filled with the streak, the next milestone and the name', () {
      const line = StreakLine(
        'x',
        'general',
        '{name}: {days} now, {next} next',
      );
      expect(
        line.render(_ctx(streak: 8, name: 'Asha')),
        'Asha: 8 now, 14 next',
      );
      expect(nextMilestone(0), 1);
      expect(nextMilestone(365), 400);
      expect(nextMilestone(420), 500);
    });

    test('a line with {name} only shows when there is a name', () {
      final named = bundledStreakLines.where((l) => l.needsName).toSet();
      expect(named, isNotEmpty);
      final noName = matchingPools(_ctx(), bundledStreakLines).expand((p) => p);
      expect(noName.toSet().intersection(named), isEmpty);
      final withName = matchingPools(
        _ctx(name: 'Asha'),
        bundledStreakLines,
      ).expand((p) => p);
      expect(withName.toSet().containsAll(named), isTrue);
    });
  });

  group('the service', () {
    test('shows no line twice in 120 days', () async {
      final service = await _service();
      final shown = <String>[];
      final ids = <String>{};
      for (var day = 0; day < 120; day++) {
        // A different time each day, so time-of-day lines join in too.
        final now = DateTime(2026, 1, 5 + day, (day * 5) % 24);
        shown.add((await service.lineFor(_input(now, streak: day + 1)))!);
        final prefs = await SharedPreferences.getInstance();
        ids.add(prefs.getString('streak_lines.today.u1')!.split(':')[1]);
      }
      expect(ids.length, 120);
    });

    test('keeps the same line all day and changes it the next day', () async {
      final service = await _service();
      final morning = await service.lineFor(_input(DateTime(2026, 12, 9, 6)));
      final night = await service.lineFor(
        _input(DateTime(2026, 12, 9, 23, 50)),
      );
      final tomorrow = await service.lineFor(_input(DateTime(2026, 12, 10, 9)));
      expect(night, morning);
      expect(tomorrow, isNot(morning));
    });

    test(
      'remembers a lost streak and treats the restart as a comeback',
      () async {
        final service = await _service();
        await service.lineFor(_input(DateTime(2026, 12, 1, 14), streak: 20));
        final restart = await service.lineFor(
          _input(DateTime(2026, 12, 3, 14), streak: 1),
        );
        // Streak 1 is also a milestone, which comes first; the day after shows
        // the comeback.
        expect(
          bundledStreakLines.firstWhere((l) => l.text == restart).milestone,
          1,
        );
        final dayTwo = await service.lineFor(
          _input(DateTime(2026, 12, 4, 14), streak: 2),
        );
        expect(
          bundledStreakLines
              .firstWhere((l) => l.render(_ctx(streak: 2)) == dayTwo)
              .tag,
          'comeback',
        );
      },
    );

    test('works offline with the bundled lines', () async {
      final service = await _service();
      final line = await service.lineFor(_input(_plainDay));
      expect(bundledStreakLines.map((l) => l.render(_ctx())), contains(line));
    });

    test('does not wait for a slow server', () async {
      final never = Completer<List<StreakLine>>();
      final service = await _service(
        fetch: () => never.future,
        timeout: const Duration(milliseconds: 20),
      );
      final watch = Stopwatch()..start();
      final line = await service.lineFor(_input(_plainDay));
      expect(line, isNotNull);
      expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    });

    test("shows the server's topical line, and keeps it for when the server "
        'is unreachable', () async {
      final remote = StreakLine(
        'db_finals_week',
        'topical',
        'Server says hi on {days} days',
        startsOn: DateTime(2026, 12, 9),
        endsOn: DateTime(2026, 12, 9),
      );
      final online = await _service(fetch: () async => [remote]);
      expect(
        await online.lineFor(_input(_plainDay)),
        'Server says hi on 5 days',
      );

      // Next time the server is down, but its line is still known: a new
      // student on the same device still gets it on its day.
      final offline = await _service();
      final line = await offline.lineFor(
        StreakLineInputs(userId: 'u2', streak: 5, now: _plainDay),
      );
      expect(line, 'Server says hi on 5 days');
    });

    test('ignores server rows it cannot show', () {
      expect(
        streakLineFromRow({'id': 'a', 'text': 'Hi', 'situation': 'general'}),
        isNotNull,
      );
      expect(
        streakLineFromRow({'id': 'a', 'text': 'Hi', 'situation': 'birthday'}),
        isNull,
      );
      expect(
        streakLineFromRow({
          'id': 'a',
          'text': 'x' * 81,
          'situation': 'general',
        }),
        isNull,
      );
      expect(streakLineFromRow({'id': 'a', 'situation': 'general'}), isNull);
    });
  });

  group('on screen', () {
    Future<void> pumpSlot(
      WidgetTester tester, {
      required bool labelShown,
      required Future<String?> Function() line,
      VoidCallback? onDone,
    }) => tester.pumpWidget(
      ProviderScope(
        overrides: [streakLineProvider.overrideWith((ref) => line())],
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: StreakLineSlot(
                labelShown: labelShown,
                onDone: onDone ?? () {},
              ),
            ),
          ),
        ),
      ),
    );

    testWidgets('fades in only after the label, keeping its space all along, '
        'then lets Continue show', (tester) async {
      var done = 0;
      await pumpSlot(
        tester,
        labelShown: false,
        line: () async => 'Your streak is out for delivery.',
        onDone: () => done++,
      );
      await tester.pump();
      final before = tester.getSize(find.byType(StreakLineSlot));
      expect(before.height, greaterThan(16 * 3));
      final opacity = find.ancestor(
        of: find.byKey(const Key('streak_line')),
        matching: find.byType(AnimatedOpacity),
      );
      expect(tester.widget<AnimatedOpacity>(opacity).opacity, 0);

      await pumpSlot(
        tester,
        labelShown: true,
        line: () async => 'Your streak is out for delivery.',
        onDone: () => done++,
      );
      await tester.pumpAndSettle();
      expect(tester.widget<AnimatedOpacity>(opacity).opacity, 1);
      expect(find.text('Your streak is out for delivery.'), findsOneWidget);
      expect(tester.getSize(find.byType(StreakLineSlot)), before);
      expect(done, 1);

      final text = tester.widget<Text>(find.byKey(const Key('streak_line')));
      expect(text.maxLines, 3);
      expect(text.textAlign, TextAlign.center);
      expect(text.style!.fontFamily, 'GoogleSans');
      expect(text.style!.fontSize, 16);
      expect(text.style!.fontWeight, FontWeight.w500);
      expect(text.style!.color, Colors.white.withValues(alpha: 0.6));
    });

    testWidgets('with no line, Continue is not held up', (tester) async {
      var done = 0;
      await pumpSlot(
        tester,
        labelShown: true,
        line: () async => null,
        onDone: () => done++,
      );
      await tester.pumpAndSettle();
      expect(done, 1);
    });
  });
}
