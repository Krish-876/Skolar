import 'package:Skolar/core/widgets/error_view.dart';
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pump(
    WidgetTester tester, {
    VoidCallback? onGoBack,
    VoidCallback? onRetry,
    double bottomInset = 0,
  }) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: ErrorView(
          code: '503',
          title: 'Could not generate test',
          message: "The server isn't available right now.",
          assetPath: 'assets/animations/does_not_exist.riv',
          onGoBack: onGoBack,
          onRetry: onRetry,
          bottomInset: bottomInset,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('text and button show, even if the bird cannot load', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('503'), findsOneWidget);
    expect(find.text('Could not generate test'), findsOneWidget);
    expect(find.byType(BackButton), findsNothing);
    expect(find.text('Retry'), findsNothing);
    expect(tester.getCenter(find.text('503')).dx, 180);
    expect(tester.takeException(), isNull);
  });

  testWidgets('button sits 32 below the message', (tester) async {
    await pump(tester);
    final message = tester.getRect(
      find.text("The server isn't available right now."),
    );
    final button = tester.getRect(find.byType(ChunkyButton));
    expect(button.top - message.bottom, closeTo(32, 0.01));
  });

  testWidgets('Go back and Retry call their handlers', (tester) async {
    var back = 0;
    var retry = 0;
    // 88 is the room the mock test tab leaves for the nav dock.
    await pump(
      tester,
      onGoBack: () => back++,
      onRetry: () => retry++,
      bottomInset: 88,
    );
    await tester.tap(find.text('Go back'));
    // This small screen with the dock needs a short scroll to reach Retry.
    await tester.ensureVisible(find.text('Retry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry'));
    expect((back, retry), (1, 1));
    expect(tester.takeException(), isNull);
  });
}
