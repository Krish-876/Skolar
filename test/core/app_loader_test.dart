import 'package:Skolar/core/loading/loading_overlay.dart';
import 'package:Skolar/core/loading/loading_provider.dart';
import 'package:Skolar/core/loading/loading_screen.dart';
import 'package:Skolar/core/rive/rive_file_cache.dart';
import 'package:Skolar/core/widgets/app_loader.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

// Rive can't run in widget tests (test/flutter_test_config.dart turns it
// off), so these check where the loader appears, not the Rive animation
// itself.
void main() {
  test('no screen uses a plain spinner instead of the loader', () {
    final offenders = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where(
          (f) => f.readAsStringSync().contains('CircularProgressIndicator'),
        )
        .map((f) => f.path)
        .toList();
    expect(offenders, isEmpty);
  });

  test('widget tests run with Rive off', () {
    expect(riveEnabled, isFalse);
  });

  testWidgets('without Rive the loader shows no stock spinner, and keeps its '
      'size and label', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: AppLoader())),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.getSize(find.byType(AppLoader)), const Size(120, 120));
    expect(find.bySemanticsLabel('Loading'), findsOneWidget);
  });

  testWidgets('the full-page loader shows its message under the animation', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: FullPageLoader(message: 'Loading questions...')),
      ),
    );
    expect(find.byType(AppLoader), findsOneWidget);
    expect(find.text('Loading questions...'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Loading questions...')).dy,
      greaterThan(tester.getBottomLeft(find.byType(AppLoader)).dy),
    );
  });

  testWidgets('the loading page is a black screen with the loader', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: LoadingScreen()));
    expect(find.byType(AppLoader), findsOneWidget);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      Colors.black,
    );
  });

  testWidgets('the app-wide overlay shows the loader only while loading', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          builder: (context, child) => LoadingOverlay(child: child!),
          home: const Scaffold(body: Text('page')),
        ),
      ),
    );
    expect(find.byType(AppLoader), findsNothing);

    final container = ProviderScope.containerOf(
      tester.element(find.text('page')),
    );
    container.read(loadingProvider.notifier).show();
    await tester.pump();
    expect(find.byType(AppLoader), findsOneWidget);
    expect(tester.getSize(find.byType(AppLoader)), const Size(160, 160));

    container.read(loadingProvider.notifier).hide();
    await tester.pump();
    expect(find.byType(AppLoader), findsNothing);
  });
}
