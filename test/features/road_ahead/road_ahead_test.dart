import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/features/road_ahead/domain/road_ahead.dart';

/// The bundled BPHC entries, read from the asset itself.
final _entries = parseRoadEntries(
  jsonDecode(File('assets/data/road_ahead_bphc.json').readAsStringSync())
      as Map<String, dynamic>,
);

final _today = DateTime(2026, 12, 25);

RoadAheadPlaced _place(
  int year,
  int semester, {
  DateTime? today,
  bool onBreak = false,
}) =>
    planRoadAhead(
          college: 'BPHC',
          open: SemesterPoint(year, semester),
          today: today ?? _today,
          onBreak: onBreak,
          entries: _entries,
        )
        as RoadAheadPlaced;

List<String> _ids(List<RoadEntry> entries) => [for (final e in entries) e.id];

RoadEntry _gsoc() => _entries.singleWhere((e) => e.id == 'gsoc-2027');

RoadEntry _byId(String id) => _entries.singleWhere((e) => e.id == id);

RoadSection _section(
  RoadEntry e,
  SemesterPoint open,
  DateTime today, {
  bool onBreak = false,
}) => sectionOf(e, open, today, onBreak: onBreak);

void main() {
  group('asset', () {
    test('has the eight BPHC entries, all checked on 25 Dec 2026', () {
      expect(_ids(_entries), [
        'ps1-cgpa',
        'internship-prep',
        'ps1-form',
        'ps1',
        'internship-drives',
        'minimum-cgpa',
        'ps2',
        'gsoc-2027',
      ]);
      for (final e in _entries) {
        expect(e.checkedOn, DateTime(2026, 12, 25), reason: e.id);
        if (e.breakBefore == null) {
          expect(e.from!.compareTo(e.to!) <= 0, isTrue, reason: e.id);
        }
      }
      // PS-I happens in the break after 2-2.
      expect(_byId('ps1').breakBefore, const SemesterPoint(3, 1));
      expect(_byId('ps1').from, isNull);
      expect(_byId('ps1').to, isNull);
      expect(_byId('minimum-cgpa').isEverySemester, isTrue);
      expect(_gsoc().isEverySemester, isFalse); // dated
      expect(_byId('ps1').isEverySemester, isFalse);
      expect(_gsoc().opensOn, DateTime(2027, 3, 15));
      expect(_gsoc().closesOn, DateTime(2027, 3, 30));
      expect(_gsoc().status, RoadStatus.confirmed);
    });

    test('status in plain words', () {
      expect(roadStatusLabel(RoadStatus.confirmed), 'Confirmed');
      expect(roadStatusLabel(RoadStatus.usual), 'Usually');
      expect(roadStatusLabel(RoadStatus.studentsSay), 'Students say');
    });

    test('an unknown status is refused', () {
      expect(
        () => RoadEntry.fromJson({
          'id': 'x',
          'title': 'x',
          'when': 'x',
          'body': 'x',
          'from': {'year': 1, 'semester': 1},
          'to': {'year': 1, 'semester': 1},
          'status': 'rumour',
          'checked_on': '2026-12-25',
        }),
        throwsFormatException,
      );
    });
  });

  group('planRoadAhead', () {
    test('2-1', () {
      final p = _place(2, 1);
      expect(_ids(p.now), ['ps1-cgpa', 'internship-prep', 'minimum-cgpa']);
      expect(_ids(p.next), ['ps1-form', 'gsoc-2027']);
      expect(_ids(p.later), ['ps1', 'internship-drives', 'ps2']);
      expect(p.earlier, isEmpty);
      expect(p.highlight!.id, 'ps1-cgpa');
      expect(p.highlightSection, RoadSection.now);
    });

    test('2-2', () {
      final p = _place(2, 2);
      expect(_ids(p.now), ['internship-prep', 'ps1-form', 'minimum-cgpa']);
      expect(_ids(p.next), ['ps1', 'internship-drives', 'gsoc-2027']);
      expect(_ids(p.later), ['ps2']);
      expect(_ids(p.earlier), ['ps1-cgpa']);
      expect(p.highlight!.id, 'ps1-form');
    });

    test('on break before 3-1: PS-I and the drives are now', () {
      final p = _place(3, 1, onBreak: true);
      expect(_ids(p.now), ['ps1', 'internship-drives', 'minimum-cgpa']);
      expect(_ids(p.next), ['gsoc-2027']);
      expect(_ids(p.later), ['ps2']);
      expect(_ids(p.earlier), ['ps1-cgpa', 'internship-prep', 'ps1-form']);
      // PS-I and the drives both apply to one; PS-I comes first in the file.
      expect(p.highlight!.id, 'ps1');
      expect(p.highlightSection, RoadSection.now);
    });

    test('3-1 after it starts: PS-I is earlier', () {
      final p = _place(3, 1);
      expect(_ids(p.now), ['internship-drives', 'minimum-cgpa']);
      expect(_ids(p.earlier), [
        'ps1-cgpa',
        'internship-prep',
        'ps1-form',
        'ps1',
      ]);
      expect(p.highlight!.id, 'internship-drives');
    });

    test('on break before 3-2: 3-2 is now, not 3-1', () {
      // On break the open semester is the upcoming one; the dates of the
      // semester are not looked at.
      final p = _place(3, 2, onBreak: true);
      expect(_ids(p.now), ['minimum-cgpa']);
      expect(_ids(p.next), ['ps2', 'gsoc-2027']);
      expect(p.later, isEmpty);
      expect(_ids(p.earlier), [
        'ps1-cgpa',
        'internship-prep',
        'ps1-form',
        'ps1',
        'internship-drives',
      ]);
      // Never the minimum CGPA: the Next entry for the fewest semesters.
      expect(p.highlight!.id, 'ps2');
      expect(p.highlightSection, RoadSection.next);
      expect(_place(3, 2).highlight!.id, 'ps2');
    });

    test('1-1: GSoC, never the minimum CGPA; no card once it closes', () {
      final p = _place(1, 1);
      expect(_ids(p.now), ['minimum-cgpa']);
      expect(_ids(p.next), ['gsoc-2027']);
      expect(p.highlight!.id, 'gsoc-2027');

      final after = _place(1, 1, today: DateTime(2027, 4, 1));
      expect(_ids(after.now), ['minimum-cgpa']); // still on the screen
      expect(after.next, isEmpty);
      expect(after.highlight, isNull);
      expect(after.highlightSection, isNull);
    });

    test('4-1', () {
      final p = _place(4, 1);
      expect(_ids(p.now), ['minimum-cgpa', 'ps2']);
      expect(_ids(p.next), ['gsoc-2027']);
      expect(p.later, isEmpty);
      expect(p.earlier, hasLength(5));
      // PS-II applies to two semesters, the minimum CGPA to all of them.
      expect(p.highlight!.id, 'ps2');
    });

    test('the date never moves an undated entry', () {
      final early = _place(2, 1, today: DateTime(2020, 1, 1));
      final late = _place(2, 1, today: DateTime(2035, 1, 1));
      List<String> undated(List<RoadEntry> l) => [
        for (final e in l)
          if (!e.isDated) e.id,
      ];
      expect(undated(early.now), undated(late.now));
      expect(undated(early.next), undated(late.next));
      expect(undated(early.later), undated(late.later));
      expect(undated(early.earlier), undated(late.earlier));
    });

    test('no semester', () {
      expect(
        planRoadAhead(
          college: 'BPHC',
          open: null,
          today: _today,
          onBreak: false,
          entries: _entries,
        ),
        isA<RoadAheadNoSemester>(),
      );
    });

    test('other campus, with or without a semester', () {
      for (final college in ['BPGC', 'Pilani', '']) {
        expect(
          planRoadAhead(
            college: college,
            open: const SemesterPoint(2, 1),
            today: _today,
            onBreak: false,
            entries: _entries,
          ),
          isA<RoadAheadOtherCampus>(),
          reason: college,
        );
        expect(
          planRoadAhead(
            college: college,
            open: null,
            today: _today,
            onBreak: false,
            entries: _entries,
          ),
          isA<RoadAheadOtherCampus>(),
        );
      }
      expect(roadAheadAssetFor('bphc'), isNotNull);
      expect(roadAheadAssetFor('Hyderabad'), isNotNull);
    });
  });

  group('dated entry', () {
    const open = SemesterPoint(2, 1);

    test('before its window: Next', () {
      expect(_section(_gsoc(), open, DateTime(2027, 3, 14)), RoadSection.next);
    });

    test('during its window, both ends included: Now', () {
      for (final d in [
        DateTime(2027, 3, 15),
        DateTime(2027, 3, 20),
        DateTime(2027, 3, 30, 23, 59),
      ]) {
        expect(_section(_gsoc(), open, d), RoadSection.now, reason: '$d');
      }
      final p = _place(2, 1, today: DateTime(2027, 3, 20));
      // An open window is the most relevant entry.
      expect(p.highlight!.id, 'gsoc-2027');
      expect(_gsoc().canAddDeadline(DateTime(2027, 3, 30)), isTrue);
    });

    test('after its window: Earlier', () {
      expect(
        _section(_gsoc(), open, DateTime(2027, 3, 31)),
        RoadSection.earlier,
      );
      expect(_gsoc().canAddDeadline(DateTime(2027, 3, 31)), isFalse);
      expect(
        _ids(_place(2, 1, today: DateTime(2027, 3, 31)).earlier),
        contains('gsoc-2027'),
      );
    });

    test('for a later semester stays Later until it closes', () {
      final entry = RoadEntry(
        id: 'd',
        title: 'd',
        when: 'd',
        body: 'd',
        from: const SemesterPoint(4, 1),
        to: const SemesterPoint(4, 1),
        status: RoadStatus.confirmed,
        checkedOn: _today,
        opensOn: DateTime(2027, 1, 1),
        closesOn: DateTime(2027, 1, 10),
      );
      expect(_section(entry, open, DateTime(2027, 1, 5)), RoadSection.later);
      expect(_section(entry, open, DateTime(2027, 1, 11)), RoadSection.earlier);
    });

    test('past its semesters stays Earlier even inside its window', () {
      final entry = RoadEntry(
        id: 'd',
        title: 'd',
        when: 'd',
        body: 'd',
        from: const SemesterPoint(1, 1),
        to: const SemesterPoint(1, 2),
        status: RoadStatus.confirmed,
        checkedOn: _today,
        opensOn: DateTime(2026, 12, 1),
        closesOn: DateTime(2027, 1, 10),
      );
      expect(_section(entry, open, _today), RoadSection.earlier);
    });
  });

  group('break entry (PS-I, break before 3-1)', () {
    final ps1 = _byId('ps1');

    test('2-1: Later', () {
      expect(
        _section(ps1, const SemesterPoint(2, 1), _today),
        RoadSection.later,
      );
      // Even on break before 2-1.
      expect(
        _section(ps1, const SemesterPoint(2, 1), _today, onBreak: true),
        RoadSection.later,
      );
    });

    test('2-2: Next, on break before it or not', () {
      for (final onBreak in [false, true]) {
        expect(
          _section(ps1, const SemesterPoint(2, 2), _today, onBreak: onBreak),
          RoadSection.next,
        );
      }
    });

    test('on break before 3-1: Now', () {
      expect(
        _section(ps1, const SemesterPoint(3, 1), _today, onBreak: true),
        RoadSection.now,
      );
    });

    test('3-1 after it starts, or any later semester: Earlier', () {
      expect(
        _section(ps1, const SemesterPoint(3, 1), _today),
        RoadSection.earlier,
      );
      for (final open in const [SemesterPoint(3, 2), SemesterPoint(4, 1)]) {
        for (final onBreak in [false, true]) {
          expect(
            _section(ps1, open, _today, onBreak: onBreak),
            RoadSection.earlier,
            reason: '$open',
          );
        }
      }
    });
  });

  test('highlight: Next by fewest semesters; every-semester entries never', () {
    final p = RoadAheadPlaced(
      open: const SemesterPoint(1, 1),
      now: [_byId('minimum-cgpa')],
      next: [_byId('internship-prep'), _byId('ps1-form'), _gsoc()],
    );
    expect(p.highlight!.id, 'ps1-form');
    expect(p.highlightSection, RoadSection.next);
    expect(
      RoadAheadPlaced(
        open: const SemesterPoint(1, 1),
        now: [_byId('minimum-cgpa')],
      ).highlight,
      isNull,
    );
    expect(const RoadAheadPlaced(open: SemesterPoint(1, 1)).highlight, isNull);
  });
}
