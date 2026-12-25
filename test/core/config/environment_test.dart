import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:Skolar/core/config/config_error_app.dart';
import 'package:Skolar/core/config/environment.dart';

void main() {
  group('development', () {
    test('defaults to the local servers', () {
      final env = Environment.resolve(environment: 'development');
      expect(env.apiBaseUrl, 'http://localhost:8080');
      expect(env.pyqApiBaseUrl, 'http://localhost:8090');
      expect(env.isDevelopment, isTrue);
    });

    test('an empty name is development outside release builds', () {
      expect(Environment.resolve(environment: '').isDevelopment, isTrue);
      expect(
        Environment.resolve(environment: 'development').isDevelopment,
        isTrue,
      );
    });

    test('may point at another local address, over http', () {
      final env = Environment.resolve(
        environment: 'development',
        apiBaseUrl: 'http://192.168.1.20:8080/',
      );
      expect(env.apiBaseUrl, 'http://192.168.1.20:8080');
      expect(env.pyqApiBaseUrl, 'http://localhost:8090');
    });

    test('this test build has no configuration error', () {
      expect(Environment.configurationError(), isNull);
      expect(Environment.currentEnvironment().isDevelopment, isTrue);
    });
  });

  for (final name in ['production', 'staging']) {
    group(name, () {
      test('uses the https URLs it was built with', () {
        final env = Environment.resolve(
          environment: name,
          apiBaseUrl: 'https://nova.example.com/',
          pyqApiBaseUrl: 'https://pyq.example.com',
        );
        expect(env.apiBaseUrl, 'https://nova.example.com');
        expect(env.pyqApiBaseUrl, 'https://pyq.example.com');
        expect(env.environment, name);
      });

      test('fails clearly without API_BASE_URL', () {
        expect(
          () => Environment.resolve(
            environment: name,
            pyqApiBaseUrl: 'https://pyq.example.com',
          ),
          throwsA(
            isA<EnvironmentConfigError>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('API_BASE_URL'),
                contains('--dart-define=API_BASE_URL=https://'),
              ),
            ),
          ),
        );
      });

      test('PYQ_API_BASE_URL is optional: without it there is no PYQ', () {
        final env = Environment.resolve(
          environment: name,
          apiBaseUrl: 'https://nova.example.com',
        );
        expect(env.pyqApiBaseUrl, isNull);
        expect(env.hasPyq, isFalse);
        expect(
          Environment.resolve(
            environment: name,
            apiBaseUrl: 'https://nova.example.com',
            pyqApiBaseUrl: '  ',
          ).hasPyq,
          isFalse,
        );
      });

      test('a PYQ_API_BASE_URL that is given must be valid https', () {
        for (final bad in [
          'http://pyq.example.com',
          'pyq.example.com',
          'https://pyq.example.com/?x=1',
        ]) {
          expect(
            () => Environment.resolve(
              environment: name,
              apiBaseUrl: 'https://nova.example.com',
              pyqApiBaseUrl: bad,
            ),
            throwsA(
              isA<EnvironmentConfigError>().having(
                (e) => e.message,
                'message',
                contains('PYQ_API_BASE_URL'),
              ),
            ),
            reason: bad,
          );
        }
      });

      test('is accepted in a release build', () {
        final env = Environment.resolve(
          environment: name,
          apiBaseUrl: 'https://nova.example.com',
          releaseMode: true,
        );
        expect(env.environment, name);
      });

      test('refuses http, localhost-style and malformed URLs', () {
        for (final bad in [
          'http://nova.example.com',
          'nova.example.com',
          'https://',
          'https://nova.example.com/?debug=1',
          'ftp://nova.example.com',
        ]) {
          expect(
            () => Environment.resolve(
              environment: name,
              apiBaseUrl: bad,
              pyqApiBaseUrl: 'https://pyq.example.com',
            ),
            throwsA(isA<EnvironmentConfigError>()),
            reason: bad,
          );
        }
      });
    });
  }

  group('ENVIRONMENT', () {
    Matcher namesEnvironment([String? also]) => throwsA(
      isA<EnvironmentConfigError>().having(
        (e) => e.message,
        'message',
        allOf(contains('ENVIRONMENT'), contains(also ?? 'ENVIRONMENT')),
      ),
    );

    test('a release build without it is refused, not development', () {
      expect(
        () => Environment.resolve(environment: '', releaseMode: true),
        namesEnvironment('--dart-define=ENVIRONMENT=production'),
      );
      expect(
        () => Environment.resolve(environment: '  ', releaseMode: true),
        namesEnvironment(),
      );
    });

    test('a release build cannot be development', () {
      expect(
        () =>
            Environment.resolve(environment: 'development', releaseMode: true),
        namesEnvironment('development'),
      );
    });

    test('an unknown value is refused in any build', () {
      for (final release in [false, true]) {
        for (final bad in ['prod', 'Production', 'dev', 'release', 'stage']) {
          expect(
            () => Environment.resolve(
              environment: bad,
              apiBaseUrl: 'https://nova.example.com',
              releaseMode: release,
            ),
            namesEnvironment('"$bad"'),
            reason: '$bad, release: $release',
          );
        }
      }
    });

    test('debug and profile builds without it stay development', () {
      // Both run with kReleaseMode false.
      final env = Environment.resolve(environment: '');
      expect(env.isDevelopment, isTrue);
      expect(env.apiBaseUrl, Environment.localApiBaseUrl);
      expect(env.hasPyq, isTrue);
    });

    test('the build reads it with no default', () {
      final source = File(
        'lib/core/config/environment.dart',
      ).readAsStringSync();
      expect(source, contains("String.fromEnvironment('ENVIRONMENT')"));
      expect(source, contains('releaseMode: kReleaseMode'));
    });
  });

  test('no placeholder production hosts are left in the app', () {
    final source = File('lib/core/config/environment.dart').readAsStringSync();
    expect(source, isNot(contains('nova.local')));
    expect(File('lib/core/config/app_config.dart').existsSync(), isFalse);
  });

  testWidgets('a wrongly built app shows why instead of starting', (
    tester,
  ) async {
    await tester.pumpWidget(
      const ConfigErrorApp(message: 'This production build has no valid X.'),
    );
    expect(
      find.text('This build of Skolar is not set up correctly'),
      findsOneWidget,
    );
    expect(find.text('This production build has no valid X.'), findsOneWidget);
    expect(find.byType(Scaffold), findsOneWidget);
  });
}
