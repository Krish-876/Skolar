import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/features/study_topics/domain/entities/topic_input.dart';

({String name, int minutes, String? error}) _one(String line) {
  final l = parseQuickAdd(line).single;
  return (name: l.name, minutes: l.minutes, error: l.error);
}

/// Name, minutes and whether the time was given, for one line.
(String, int, bool) _read(String line) {
  final l = parseQuickAdd(line).single;
  expect(l.error, isNull, reason: line);
  return (l.name, l.minutes, l.timeGiven);
}

void main() {
  group('quick add lines', () {
    test('a bare number is minutes', () {
      expect(_one('DFA 60'), (name: 'DFA', minutes: 60, error: null));
    });

    test('hours and minutes', () {
      expect(_one('NFA 1h 30m'), (name: 'NFA', minutes: 90, error: null));
      expect(_one('NFA 1h30m').minutes, 90);
      expect(_one('NFA 1 hr 30 min').minutes, 90);
      expect(_one('NFA 1h 30').minutes, 90);
      expect(_one('NFA 2 hours').minutes, 120);
      expect(_one('NFA 1.5h').minutes, 90);
      expect(_one('NFA 45m').minutes, 45);
      expect(_one('NFA 45 MIN').minutes, 45);
    });

    test('no time means 60 minutes', () {
      expect(_one('Regular expressions'), (
        name: 'Regular expressions',
        minutes: 60,
        error: null,
      ));
    });

    test('only the last number is the time', () {
      expect(_one('Chapter 3 45'), (
        name: 'Chapter 3',
        minutes: 45,
        error: null,
      ));
      expect(_one('Chapter 3 1h'), (
        name: 'Chapter 3',
        minutes: 60,
        error: null,
      ));
      // A number stuck to a word is part of the name.
      expect(_one('CS101'), (name: 'CS101', minutes: 60, error: null));
    });

    test('bullets and separators are dropped', () {
      expect(_one('- DFA - 60').name, 'DFA');
      expect(_one('• DFA: 1h').name, 'DFA');
      expect(_one('2. DFA, 30').name, 'DFA');
    });

    test('blank lines are skipped, line numbers count them', () {
      final lines = parseQuickAdd('DFA 60\n\n  \r\nNFA 1h 30m\n');
      expect([for (final l in lines) l.lineNumber], [1, 4]);
      expect([for (final l in lines) l.name], ['DFA', 'NFA']);
    });

    test('a time without a name is an error', () {
      expect(_one('60').error, 'Add a name before the time.');
    });

    test('names over 120 characters are an error, 120 is fine', () {
      expect(_one('${'a' * 120} 30').error, isNull);
      expect(_one('${'a' * 121} 30').error, contains('120 characters'));
      expect(_one('${'a' * 121} 30').error, contains('121'));
      // Counted as Postgres counts: one emoji is one character.
      expect(_one('${'😀' * 120} 30').error, isNull);
    });

    test('times must be 1 to 6000 minutes', () {
      expect(_one('DFA 0m').error, 'Time must be at least 1 minute.');
      expect(_one('DFA 1m').error, isNull);
      expect(_one('DFA 6000').error, isNull);
      expect(_one('DFA 100h').error, isNull);
      expect(_one('DFA 6001').error, contains('6000 minutes'));
      expect(_one('DFA 100h 1m').error, contains('6000 minutes'));
      expect(_one('DFA 99999999999999999999').error, contains('6000 minutes'));
    });
  });

  group('bare numbers', () {
    test('the cases from the spec', () {
      expect(_read('Chapter 3'), ('Chapter 3', 60, false));
      expect(_read('Unit 12'), ('Unit 12', 60, false));
      expect(_read('Chapter 20'), ('Chapter 20', 60, false));
      expect(_read('Chapter 3 60'), ('Chapter 3', 60, true));
      expect(_read('Chapter 3 45m'), ('Chapter 3', 45, true));
      expect(_read('DFA 60'), ('DFA', 60, true));
      expect(_read('DFA 10m'), ('DFA', 10, true));
      expect(_read('DFA 5'), ('DFA 5', 60, false));
    });

    test('15 is the smallest bare time', () {
      expect(_read('DFA 14'), ('DFA 14', 60, false));
      expect(_read('DFA 15'), ('DFA', 15, true));
      expect(_read('DFA 005'), ('DFA 005', 60, false));
    });

    test('every numbering word, in any case, keeps the number', () {
      for (final word in [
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
      ]) {
        for (final w in [
          word,
          word.toUpperCase(),
          word[0].toUpperCase() + word.substring(1),
        ]) {
          expect(_read('$w 25'), ('$w 25', 60, false), reason: w);
        }
      }
      expect(_read('Ch. 20'), ('Ch. 20', 60, false));
      expect(_read('Chapter: 20'), ('Chapter: 20', 60, false));
      expect(_read('Revision - Week 16'), ('Revision - Week 16', 60, false));
    });

    test('a word that only starts like one does not count', () {
      expect(_read('Chapters 20'), ('Chapters', 20, true));
      expect(_read('Weekly quiz 30'), ('Weekly quiz', 30, true));
    });

    test('a number with a unit is always a time', () {
      expect(_read('Unit 12 5m'), ('Unit 12', 5, true));
      expect(_read('Chapter 20m'), ('Chapter', 20, true));
      expect(_read('Chapter 1h'), ('Chapter', 60, true));
      expect(_read('Week 2 45 min'), ('Week 2', 45, true));
      expect(_read('Lecture 1h 30m'), ('Lecture', 90, true));
    });

    test('a small bare number alone is a name, a large one needs a name', () {
      expect(_read('10'), ('10', 60, false));
      expect(_one('60').error, 'Add a name before the time.');
    });
  });

  group('a time on its own', () {
    test('reads the same forms', () {
      expect(parseMinutes('45'), 45);
      expect(parseMinutes(' 1h 30m '), 90);
      expect(parseMinutes('2h'), 120);
    });

    test('anything else is null', () {
      expect(parseMinutes(''), isNull);
      expect(parseMinutes('soon'), isNull);
      expect(parseMinutes('DFA 60'), isNull);
    });
  });
}
