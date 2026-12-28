import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/features/dashboard/presentation/widgets/dashboard_quick_actions.dart';
import 'package:Skolar/features/support/presentation/support_us_page.dart';

// Rive can't run in widget tests, so the page shows its plain version: the
// same button and card without the animation. The animation file itself is
// checked byte by byte below.
void main() {
  testWidgets('Support us opens the QR, the heading and the link, and closes '
      'again', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SupportUsPage()));
    await tester.pumpAndSettle();

    expect(find.text('Star us on GitHub'), findsNothing);
    expect(find.textContaining('Animation by'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Support us'));
    await tester.pumpAndSettle();

    expect(find.text('Star us on GitHub'), findsOneWidget);
    expect(find.text(kSupportRepoLabel), findsOneWidget);
    final qr = tester.widget<Image>(find.byKey(const Key('support_qr')));
    expect((qr.image as AssetImage).assetName, kSupportQrAsset);
    // The link sits under the QR.
    expect(
      tester.getTopLeft(find.text(kSupportRepoLabel)).dy,
      greaterThan(tester.getBottomLeft(find.byKey(const Key('support_qr'))).dy),
    );

    await tester.tap(find.text('Star us on GitHub'));
    // A single tap waits out the double-tap window before closing.
    await tester.pump(kDoubleTapTimeout);
    await tester.pumpAndSettle();
    expect(find.text('Star us on GitHub'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Support us'), findsOneWidget);
  });

  group('double-tapping the card', () {
    late List<Uri> opened;
    late bool browserWorks;
    setUp(() {
      opened = [];
      browserWorks = true;
      openInBrowser = (url) async {
        opened.add(url);
        return browserWorks;
      };
    });

    Future<void> openCard(WidgetTester tester) async {
      await tester.pumpWidget(const MaterialApp(home: SupportUsPage()));
      await tester.tap(find.widgetWithText(FilledButton, 'Support us'));
      await tester.pumpAndSettle();
    }

    testWidgets('opens the repo in the browser and keeps the card', (
      tester,
    ) async {
      await openCard(tester);
      expect(find.byKey(const Key('double_tap_hint')), findsOneWidget);

      final card = find.text('Star us on GitHub');
      await tester.tap(card);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(card);
      await tester.pumpAndSettle();

      expect(opened, [Uri.parse(kSupportRepoUrl)]);
      expect(find.text('Star us on GitHub'), findsOneWidget);
    });

    testWidgets('says so when no browser opens it', (tester) async {
      browserWorks = false;
      await openCard(tester);
      final card = find.text('Star us on GitHub');
      await tester.tap(card);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(card);
      await tester.pump();
      expect(find.textContaining("Couldn't open the browser"), findsOneWidget);
      await tester.pump(const Duration(seconds: 5)); // the message goes away
    });

    testWidgets('a single tap still closes the card, without opening', (
      tester,
    ) async {
      await openCard(tester);
      await tester.tap(find.text('Star us on GitHub'));
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      expect(find.text('Star us on GitHub'), findsNothing);
      expect(opened, isEmpty);
    });
  });

  testWidgets('Copy link copies the repo URL', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(const MaterialApp(home: SupportUsPage()));
    await tester.tap(find.widgetWithText(FilledButton, 'Support us'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('copy_repo_link')));
    await tester.pump();
    expect(copied, [kSupportRepoUrl]);
    expect(find.text('Link copied'), findsOneWidget);
  });

  testWidgets('the dashboard shortcut opens the page', (tester) async {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(
            body: Center(child: DashboardQuickActions(showDevTools: false)),
          ),
        ),
        GoRoute(
          path: AppRoutes.supportUs,
          builder: (_, _) => const SupportUsPage(),
        ),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    final card = find.text('Support us');
    await tester.scrollUntilVisible(
      card,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    // scrollUntilVisible stops once the card is built, which the list does
    // just past the screen's edge: bring it fully on screen before tapping.
    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(find.byType(SupportUsPage), findsOneWidget);
  });

  group('the animation file', () {
    final riv = File(kSupportAnimationAsset).readAsBytesSync();
    bool contains(List<int> needle) {
      outer:
      for (var i = 0; i + needle.length <= riv.length; i++) {
        for (var j = 0; j < needle.length; j++) {
          if (riv[i + j] != needle[j]) continue outer;
        }
        return true;
      }
      return false;
    }

    List<int> utf8(String s) => s.codeUnits;

    test('has the new texts and none of the old ones', () {
      for (final text in [
        'Support us',
        'Star us on GitHub',
        kSupportRepoLabel,
      ]) {
        expect(contains(utf8(text)), isTrue, reason: text);
      }
      for (final text in [
        'Scan to explore',
        'Explore design',
        '@artworkbyamrit',
      ]) {
        expect(contains(utf8(text)), isFalse, reason: text);
      }
    });

    test('carries the repo QR, exactly the PNG in the assets', () {
      final png = File(kSupportQrAsset).readAsBytesSync();
      final size = ByteData.sublistView(png, 16, 24);
      expect([size.getUint32(0), size.getUint32(4)], [227, 227]);
      expect(contains(png), isTrue);
    });

    test('the original is kept out of the app bundle', () {
      expect(File('assets/animations/review.riv').existsSync(), isFalse);
      expect(File('design/review.riv').existsSync(), isTrue);
    });
  });

  test('nothing in the app draws a QR at runtime', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final deps = pubspec.substring(
      pubspec.indexOf('\ndependencies:'),
      pubspec.indexOf('\ndev_dependencies:'),
    );
    expect(deps, isNot(contains('qr:')));
    final usesQr = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where((f) => f.readAsStringSync().contains('package:qr/'));
    expect(usesQr, isEmpty);
  });
}
