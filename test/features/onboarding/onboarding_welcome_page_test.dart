import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/auth/presentation/widgets/preview/rocket_carryover.dart';
import 'package:Skolar/features/onboarding/presentation/pages/onboarding_welcome_page.dart';

// Rive can't run in widget tests, so these check what surrounds the
// animation: the first frame under it and the buttons over it.
void main() {
  testWidgets('shows the first frame and the buttons', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [routeObserver],
        home: const OnboardingWelcomePage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(RocketCarryover), findsOneWidget);
    expect(find.text('Get started'), findsOneWidget);
    expect(find.text('I already have an account'), findsOneWidget);
    final buttons = find.ancestor(
      of: find.text('Get started'),
      matching: find.byType(AnimatedOpacity),
    );
    expect(tester.widget<AnimatedOpacity>(buttons.first).opacity, 1);
  });

  test('the animation ships, and the old video is gone', () {
    expect(File(kWelcomeAnimationAsset).existsSync(), isTrue);
    expect(File('assets/animations/animation.mp4').existsSync(), isFalse);
    expect(
      File('pubspec.yaml').readAsStringSync(),
      isNot(contains('video_player')),
    );
  });
}
