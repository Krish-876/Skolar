import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/road_ahead/presentation/pages/road_ahead_page.dart';
import 'package:Skolar/features/road_ahead/presentation/providers/road_ahead_providers.dart';
import 'package:Skolar/features/road_ahead/presentation/widgets/road_ahead_home_card.dart';
import 'package:Skolar/features/semesters/domain/student_semester.dart';
import 'package:Skolar/features/semesters/presentation/providers/semester_providers.dart';

import '../semesters/fake_semester_repository.dart' show semester;

/// Serves assets straight from the project folder.
class _FileBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      ByteData.sublistView(Uint8List.fromList(File(key).readAsBytesSync()));
}

Future<void> _pump(
  WidgetTester tester, {
  Widget home = const RoadAheadPage(),
  String college = 'BPHC',
  StudentSemester? open,
  bool noSemester = false,
  DateTime? today,
}) async {
  tester.view.physicalSize = const Size(900, 3000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => Scaffold(body: home),
      ),
      GoRoute(
        path: AppRoutes.roadAhead,
        builder: (_, _) => const RoadAheadPage(),
      ),
      GoRoute(
        path: AppRoutes.settings,
        builder: (_, _) => const Text('settings page'),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        roadAheadBundleProvider.overrideWithValue(_FileBundle()),
        roadAheadCollegeProvider.overrideWithValue(college),
        roadAheadClockProvider.overrideWithValue(
          () => today ?? DateTime(2026, 12, 25),
        ),
        openSemesterProvider.overrideWith(
          (ref) async =>
              noSemester ? null : open ?? semester(year: 2, semester: 2),
        ),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _entry(String id) => find.byKey(Key('road-entry-$id'));

Finder _inEntry(String id, Finder f) =>
    find.descendant(of: _entry(id), matching: f);

void main() {
  group('RoadAheadPage', () {
    testWidgets('2-2: Now, Next, Later; Earlier is collapsed', (tester) async {
      await _pump(tester);

      expect(
        find.text('What usually comes next at your college, for 2-2.'),
        findsOneWidget,
      );
      expect(find.text('NOW'), findsOneWidget);
      expect(find.text('NEXT'), findsOneWidget);
      expect(find.text('LATER'), findsOneWidget);
      double y(Finder f) => tester.getTopLeft(f).dy;
      expect(y(find.text('NOW')) < y(_entry('ps1-form')), isTrue);
      expect(y(_entry('ps1-form')) < y(find.text('NEXT')), isTrue);
      expect(y(find.text('NEXT')) < y(_entry('internship-drives')), isTrue);
      expect(y(find.text('LATER')) < y(_entry('ps2')), isTrue);

      // Past entries are hidden until asked for, with no animation.
      expect(_entry('ps1-cgpa'), findsNothing);
      expect(find.text('Earlier (1)'), findsOneWidget);
      await tester.tap(find.byKey(const Key('road-ahead-earlier')));
      await tester.pump();
      expect(_entry('ps1-cgpa'), findsOneWidget);
      expect(find.text('Hide earlier'), findsOneWidget);
      await tester.tap(find.byKey(const Key('road-ahead-earlier')));
      await tester.pump();
      expect(_entry('ps1-cgpa'), findsNothing);
    });

    testWidgets('each entry shows its status, checked date and source', (
      tester,
    ) async {
      final opened = <Uri>[];
      final original = openRoadAheadLink;
      openRoadAheadLink = (url) async {
        opened.add(url);
        return true;
      };
      addTearDown(() => openRoadAheadLink = original);
      await _pump(tester);

      expect(
        _inEntry('ps1-form', find.text('Students say · Checked 25 Dec 2026')),
        findsOneWidget,
      );
      expect(
        _inEntry('ps1', find.text('Usually · Checked 25 Dec 2026')),
        findsOneWidget,
      );
      expect(
        _inEntry('gsoc-2027', find.text('Confirmed · Checked 25 Dec 2026')),
        findsOneWidget,
      );
      // No source: no link.
      expect(_inEntry('ps1-form', find.text('Source')), findsNothing);

      await tester.tap(find.byKey(const Key('road-source-ps1')));
      await tester.pump();
      expect(opened, [Uri.parse('https://ps1.pilani.online/faq-2024-25.pdf')]);
    });

    testWidgets('Add deadline opens the deadline form, filled in, unsaved', (
      tester,
    ) async {
      await _pump(tester);
      // Only entries that close on a date offer it.
      expect(find.text('Add deadline'), findsOneWidget);
      expect(_inEntry('ps1', find.text('Add deadline')), findsNothing);

      await tester.tap(find.byKey(const Key('road-add-deadline-gsoc-2027')));
      await tester.pumpAndSettle();

      expect(find.text('Add a deadline'), findsOneWidget);
      expect(find.text('Mark done'), findsNothing);
      TextField field(String key) =>
          tester.widget<TextField>(find.byKey(Key(key)));
      expect(field('gate_title').controller!.text, 'GSoC 2027 applications');
      expect(
        field('gate_source_url').controller!.text,
        'https://developers.google.com/open-source/gsoc/resources/downloads/'
        'GSoC2027Flyer.pdf',
      );
      expect(find.text('Tue, 30 Mar 2027'), findsOneWidget);
    });

    testWidgets('a closed window offers no Add deadline', (tester) async {
      await _pump(tester, today: DateTime(2027, 4, 1));
      await tester.tap(find.byKey(const Key('road-ahead-earlier')));
      await tester.pump();
      expect(_entry('gsoc-2027'), findsOneWidget);
      expect(find.text('Add deadline'), findsNothing);
    });

    testWidgets('on break before 3-2: 3-2 is now', (tester) async {
      await _pump(
        tester,
        open: semester(
          year: 3,
          semester: 2,
          label: '2027-S2',
          startsOn: DateTime(2027, 1, 6),
          endsOn: DateTime(2027, 5, 15),
        ),
      );
      expect(
        find.text(
          'On break before 3-2. What usually comes next at your college, '
          'with 3-2 as now.',
        ),
        findsOneWidget,
      );
      double y(Finder f) => tester.getTopLeft(f).dy;
      expect(y(_entry('minimum-cgpa')) < y(find.text('NEXT')), isTrue);
      expect(_entry('internship-drives'), findsNothing); // in Earlier
    });

    testWidgets('other campus', (tester) async {
      await _pump(tester, college: 'BPGC');
      expect(find.text('Not available for your campus yet.'), findsOneWidget);
      expect(find.text('NOW'), findsNothing);
    });

    testWidgets('no open semester: set it up in Settings', (tester) async {
      await _pump(tester, noSemester: true);
      expect(
        find.text(
          'Set up your current semester in Settings to see what comes next.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('road-ahead-open-settings')));
      await tester.pumpAndSettle();
      expect(find.text('settings page'), findsOneWidget);
    });
  });

  group('RoadAheadHomeCard', () {
    testWidgets('shows the most relevant entry and opens the screen', (
      tester,
    ) async {
      await _pump(tester, home: const RoadAheadHomeCard());
      expect(find.text('Road ahead · Now'), findsOneWidget);
      expect(find.text('PS-I form'), findsOneWidget);
      expect(find.text('End of 2-2'), findsOneWidget);

      await tester.tap(find.byKey(const Key('road-ahead-home-card')));
      await tester.pumpAndSettle();
      expect(find.text('NOW'), findsOneWidget);
    });

    testWidgets('an open window comes first', (tester) async {
      await _pump(
        tester,
        home: const RoadAheadHomeCard(),
        today: DateTime(2027, 3, 20),
      );
      expect(find.text('GSoC 2027 applications'), findsOneWidget);
    });

    testWidgets('on break before 3-1: PS-I', (tester) async {
      await _pump(
        tester,
        home: const RoadAheadHomeCard(),
        open: semester(
          year: 3,
          semester: 1,
          startsOn: DateTime(2027, 8, 1),
          endsOn: DateTime(2027, 12, 18),
          label: '2027-S1',
        ),
        today: DateTime(2027, 6, 1),
      );
      expect(find.text('Road ahead · Now'), findsOneWidget);
      expect(find.text('PS-I'), findsOneWidget);
    });

    testWidgets('no card when only every-semester entries are left', (
      tester,
    ) async {
      // 1-1 after GSoC closes: only the minimum CGPA is now or next.
      await _pump(
        tester,
        home: const RoadAheadHomeCard(),
        open: semester(year: 1, semester: 1),
        today: DateTime(2027, 4, 1),
      );
      expect(find.byKey(const Key('road-ahead-home-card')), findsNothing);
    });

    testWidgets('takes no space for another campus or without a semester', (
      tester,
    ) async {
      await _pump(tester, home: const RoadAheadHomeCard(), college: 'BPGC');
      expect(find.byKey(const Key('road-ahead-home-card')), findsNothing);
      await _pump(tester, home: const RoadAheadHomeCard(), noSemester: true);
      expect(find.byKey(const Key('road-ahead-home-card')), findsNothing);
    });
  });
}
