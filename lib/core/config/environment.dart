import 'package:flutter/foundation.dart' show kReleaseMode;

/// Where the app finds its servers, chosen at build time.
///
/// Debug and profile builds without ENVIRONMENT are development builds that
/// talk to the local servers. A release build must say staging or
/// production, and an unknown ENVIRONMENT is refused in any build. Staging
/// and production read the server URLs from --dart-define and need https:
///
/// ```sh
/// flutter build apk --release \
///   --dart-define=ENVIRONMENT=production \
///   --dart-define=API_BASE_URL=https://nova.example.com \
///   --dart-define=PYQ_API_BASE_URL=https://pyq.example.com  # optional
/// ```
///
/// Without PYQ_API_BASE_URL, the past-paper screens say "Not available yet".
/// A development build may also pass the URLs, for example to reach the
/// local server from a phone on the same network.
class Environment {
  final String apiBaseUrl;

  /// Null when this build has no PYQ server (see [hasPyq]).
  final String? pyqApiBaseUrl;
  final String environment;
  final bool enableLogging;
  final bool enableCrashReporting;

  const Environment({
    required this.apiBaseUrl,
    this.pyqApiBaseUrl,
    required this.environment,
    this.enableLogging = true,
    this.enableCrashReporting = false,
  });

  static const String localApiBaseUrl = 'http://localhost:8080';
  static const String localPyqApiBaseUrl = 'http://localhost:8090';

  /// Development environment: the local servers.
  static const Environment development = Environment(
    apiBaseUrl: localApiBaseUrl,
    pyqApiBaseUrl: localPyqApiBaseUrl,
    environment: 'development',
    enableLogging: true,
    enableCrashReporting: false,
  );

  /// The environment this build was made for (see the class comment).
  /// Throws [EnvironmentConfigError] for a missing or unknown ENVIRONMENT
  /// in a release build, an unknown one in any build, or a staging or
  /// production build without an https API_BASE_URL.
  factory Environment.currentEnvironment() => Environment.resolve(
    environment: const String.fromEnvironment('ENVIRONMENT'),
    apiBaseUrl: const String.fromEnvironment('API_BASE_URL'),
    pyqApiBaseUrl: const String.fromEnvironment('PYQ_API_BASE_URL'),
    releaseMode: kReleaseMode,
  );

  /// [currentEnvironment] from explicit values, so it can be tested.
  factory Environment.resolve({
    required String environment,
    String apiBaseUrl = '',
    String pyqApiBaseUrl = '',
    bool releaseMode = false,
  }) {
    final name = environment.trim();
    switch (name) {
      case 'staging':
      case 'production':
        return Environment(
          apiBaseUrl: _httpsUrl('API_BASE_URL', apiBaseUrl, name),
          pyqApiBaseUrl: pyqApiBaseUrl.trim().isEmpty
              ? null
              : _httpsUrl('PYQ_API_BASE_URL', pyqApiBaseUrl, name),
          environment: name,
          enableLogging: name == 'staging',
          enableCrashReporting: true,
        );
      case '':
      case 'development':
        if (releaseMode) {
          throw EnvironmentConfigError(
            name.isEmpty
                ? 'This release build has no ENVIRONMENT. $_releaseHint'
                : 'A release build cannot use ENVIRONMENT=development. '
                      '$_releaseHint',
          );
        }
        return Environment(
          apiBaseUrl: _orDefault(apiBaseUrl, localApiBaseUrl),
          pyqApiBaseUrl: _orDefault(pyqApiBaseUrl, localPyqApiBaseUrl),
          environment: 'development',
        );
      default:
        throw EnvironmentConfigError(
          'ENVIRONMENT="$name" is not known. Use production or staging '
          '(or development, for debug builds only). See DEPLOY.md.',
        );
    }
  }

  static const _releaseHint =
      'Build it again with --dart-define=ENVIRONMENT=production '
      '(or staging). See DEPLOY.md.';

  /// Whether this build has a PYQ server. Without one, Exam Prediction,
  /// Mock Tests and PYQ upload say "Not available yet".
  bool get hasPyq => pyqApiBaseUrl != null;

  /// The problem with this build's server URLs, or null when there is none.
  /// Checked at startup so a wrongly built app says so straight away.
  static String? configurationError() {
    try {
      Environment.currentEnvironment();
      return null;
    } on EnvironmentConfigError catch (e) {
      return e.message;
    }
  }

  bool get isDevelopment => environment == 'development';
  bool get isStaging => environment == 'staging';
  bool get isProduction => environment == 'production';

  static String _orDefault(String value, String fallback) {
    final v = _trimSlash(value);
    return v.isEmpty ? fallback : v;
  }

  static String _trimSlash(String value) {
    var v = value.trim();
    while (v.endsWith('/')) {
      v = v.substring(0, v.length - 1);
    }
    return v;
  }

  static String _httpsUrl(String name, String value, String environment) {
    final v = _trimSlash(value);
    final uri = Uri.tryParse(v);
    if (v.isEmpty ||
        uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw EnvironmentConfigError(
        'This $environment build has no valid $name. Build it again with '
        '--dart-define=$name=https://<server address> '
        '(an https URL with no query). See DEPLOY.md.',
      );
    }
    return v;
  }
}

/// A staging or production build was made without https server URLs.
class EnvironmentConfigError extends Error {
  EnvironmentConfigError(this.message);

  final String message;

  @override
  String toString() => 'EnvironmentConfigError: $message';
}
