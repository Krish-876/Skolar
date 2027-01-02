import 'package:Skolar/features/holiday/data/holiday_repository.dart';
import 'package:Skolar/features/holiday/domain/holiday.dart';
import 'package:Skolar/features/holiday/presentation/providers/holiday_providers.dart';
import 'package:Skolar/features/holiday/presentation/widgets/holiday_mode_card.dart';
import 'package:Skolar/features/semesters/domain/student_semester.dart';
import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_holiday_repository.dart';

final _exams = [
  ExamAhead('OS', 'midsem', DateTime(2027, 1, 3), id: 'e1'),
  ExamAhead('CN', 'compre', DateTime(2027, 1, 9), id: 'e2'),
];

class _Harness {
  _Harness({Holiday? open, this.replan = HolidayReplan.done})
    : repo = InMemoryHolidayRepository(open: open);

  final InMemoryHolidayRepository repo;
  final HolidayReplan replan;
  int replans = 0;
  Future<List<ExamAhead>> Function() loadExams = () async => _exams;

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          holidayRepositoryProvider.overrideWithValue(repo),
          holidayReplanProvider.overrideWithValue(() async {
            replans++;
            return replan;
          }),
          openSemesterExamsAheadProvider.overrideWith((ref) => loadExams()),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: EdgeInsets.all(16),
              child: HolidayModeCard(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }
}

bool _switchOn(WidgetTester tester) => tester
    .widget<SwitchListTile>(find.byKey(const Key('holiday-switch')))
    .value;

Future<void> _tapSwitch(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('holiday-switch')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('only the Holiday mode switch is shown', (tester) async {
    await _Harness().pump(tester);
    expect(find.text('Holiday mode'), findsOneWidget);
    expect(find.text('I want to receive newsletters'), findsNothing);
    expect(find.text('Show me on leaderboards'), findsNothing);
    expect(_switchOn(tester), isFalse);
  });

  testWidgets('closing the sheet leaves the switch off and saves nothing', (
    tester,
  ) async {
    final h = _Harness();
    await h.pump(tester);
    await _tapSwitch(tester);
    expect(find.text('Turn on holiday mode'), findsOneWidget);
    // Turning on needs a choice first.
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('holiday-turn-on')))
          .onPressed,
      isNull,
    );
    await tester.tapAt(const Offset(10, 10)); // outside the sheet
    await tester.pumpAndSettle();
    expect(find.text('Turn on holiday mode'), findsNothing);
    expect(h.repo.started, isEmpty);
    expect(h.replans, 0);
    expect(_switchOn(tester), isFalse);
  });

  testWidgets('keep prepping: hours a week and exam choices are saved', (
    tester,
  ) async {
    final h = _Harness();
    await h.pump(tester);
    await _tapSwitch(tester);
    await tester.tap(find.byKey(const Key('holiday-keep-prep')));
    await tester.pumpAndSettle();
    expect(find.text('6 hours a week'), findsOneWidget);
    await tester.tap(find.byKey(const Key('holiday-hours-more')));
    await tester.tap(find.byKey(const Key('holiday-hours-more')));
    await tester.pump();
    expect(find.text('8 hours a week'), findsOneWidget);
    // Both exams start ticked; untick CN.
    expect(find.text('OS Midsem'), findsOneWidget);
    final cn = find.byKey(const Key('holiday-exam-e2'));
    await tester.ensureVisible(cn);
    await tester.pumpAndSettle();
    await tester.tap(cn);
    await tester.pump();
    await tester.tap(find.byKey(const Key('holiday-turn-on')));
    await tester.pumpAndSettle();

    final choice = h.repo.started.single;
    expect(choice.keepPrep, isTrue);
    expect(choice.prepMinutesPerWeek, 480);
    expect(choice.exams, {'e1': true, 'e2': false});
    expect(h.replans, 1);
    expect(_switchOn(tester), isTrue);
    expect(find.byKey(const Key('holiday-status')), findsOneWidget);
    expect(find.textContaining('prepping 8 h a week'), findsOneWidget);
    expect(
      find.text('Holiday mode is on. Your week has been replanned.'),
      findsOneWidget,
    );
  });

  testWidgets('hours stay within 1 to 70', (tester) async {
    await _Harness().pump(tester);
    await _tapSwitch(tester);
    await tester.tap(find.byKey(const Key('holiday-keep-prep')));
    await tester.pumpAndSettle();
    final less = find.byKey(const Key('holiday-hours-less'));
    for (var i = 0; i < 10; i++) {
      await tester.tap(less);
    }
    await tester.pump();
    expect(find.text('1 hour a week'), findsOneWidget);
    expect(tester.widget<IconButton>(less).onPressed, isNull);
    final more = find.byKey(const Key('holiday-hours-more'));
    for (var i = 0; i < 75; i++) {
      await tester.tap(more);
    }
    await tester.pump();
    expect(find.text('70 hours a week'), findsOneWidget);
    expect(tester.widget<IconButton>(more).onPressed, isNull);
  });

  testWidgets('nothing at all sends no hours', (tester) async {
    final h = _Harness();
    await h.pump(tester);
    await _tapSwitch(tester);
    await tester.tap(find.byKey(const Key('holiday-nothing')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('holiday-hours')), findsNothing);
    await tester.tap(find.byKey(const Key('holiday-turn-on')));
    await tester.pumpAndSettle();
    final choice = h.repo.started.single;
    expect(choice.keepPrep, isFalse);
    expect(choice.prepMinutesPerWeek, isNull);
    expect(choice.exams, {'e1': true, 'e2': true}); // ticked by default
    expect(find.textContaining('nothing planned'), findsOneWidget);
  });

  testWidgets('Nova unreachable: still on, and the plan updates later', (
    tester,
  ) async {
    final h = _Harness(replan: HolidayReplan.later);
    await h.pump(tester);
    await _tapSwitch(tester);
    await tester.tap(find.byKey(const Key('holiday-nothing')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('holiday-turn-on')));
    await tester.pumpAndSettle();
    expect(_switchOn(tester), isTrue);
    expect(find.textContaining('it will update later'), findsOneWidget);
  });

  testWidgets('turning off asks first; Cancel keeps it on', (tester) async {
    final h = _Harness(
      open: Holiday(
        id: 'h1',
        startedOn: DateTime(2026, 12, 20),
        keepPrep: false,
      ),
    );
    await h.pump(tester);
    expect(_switchOn(tester), isTrue);
    await _tapSwitch(tester);
    expect(find.text('Turn off holiday mode?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(h.repo.ended, 0);
    expect(_switchOn(tester), isTrue);

    await _tapSwitch(tester);
    await tester.tap(find.byKey(const Key('holiday-confirm-off')));
    await tester.pumpAndSettle();
    expect(h.repo.ended, 1);
    expect(h.replans, 1);
    expect(_switchOn(tester), isFalse);
    expect(
      find.text('Holiday mode is off. Your week has been replanned.'),
      findsOneWidget,
    );
  });

  testWidgets('a refused start shows why and leaves the switch off', (
    tester,
  ) async {
    final h = _Harness();
    h.repo.failNext = const HolidayException(
      'One of those exams is not yours to change.',
      code: '42501',
    );
    await h.pump(tester);
    await _tapSwitch(tester);
    await tester.tap(find.byKey(const Key('holiday-nothing')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('holiday-turn-on')));
    await tester.pumpAndSettle();
    expect(_switchOn(tester), isFalse);
    expect(h.replans, 0);
    expect(
      find.text('One of those exams is not yours to change.'),
      findsOneWidget,
    );
  });

  testWidgets('exams that fail to load can be retried', (tester) async {
    final h = _Harness();
    var calls = 0;
    h.loadExams = () async {
      calls++;
      if (calls == 1) throw Exception('offline');
      return _exams;
    };
    await h.pump(tester);
    await _tapSwitch(tester);
    await tester.tap(find.byKey(const Key('holiday-nothing')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('holiday-exams-error')), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('holiday-turn-on')))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('CN Compre'), findsOneWidget);
  });
}
