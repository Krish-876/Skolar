import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/widgets/error_view.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// A stored sign-in, so the router's redirect lets the route through.
class _SignedIn extends LocalStorage {
  const _SignedIn();

  @override
  Future<void> initialize() async {}
  @override
  Future<bool> hasAccessToken() async => true;
  @override
  Future<String?> accessToken() async {
    final payload = base64Url.encode(
      utf8.encode(jsonEncode({'exp': 4102444800, 'sub': 'user-1'})),
    );
    return jsonEncode({
      'access_token': 'h.$payload.s',
      'refresh_token': 'r',
      'token_type': 'bearer',
      'user': {
        'id': 'user-1',
        'aud': 'authenticated',
        'app_metadata': <String, dynamic>{},
        'user_metadata': <String, dynamic>{},
        'created_at': '2026-01-01T00:00:00Z',
      },
    });
  }

  @override
  Future<void> removePersistedSession() async {}
  @override
  Future<void> persistSession(String persistSessionString) async {}
}

void main() {
  testWidgets('an unknown route shows the 404 page', (tester) async {
    // Supabase keeps its PKCE state in SharedPreferences, which tests lack:
    // the failing read used to land after the test had ended, at random,
    // failing it (flutter_tester exit -1).
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(
      () => Supabase.initialize(
        url: 'http://localhost',
        publishableKey: 'anon-key',
        httpClient: MockClient(
          (r) async => http.Response('[]', 200, request: r),
        ),
        authOptions: const FlutterAuthClientOptions(
          localStorage: _SignedIn(),
          autoRefreshToken: false,
          detectSessionInUri: false,
        ),
      ),
    );

    // Tests have no Rive native library, so leave the bird out.
    tester.binding.defaultBinaryMessenger.setMockMessageHandler(
      'flutter/assets',
      (_) async => null,
    );

    // The app's own router, sent there before its first page is built.
    goRouterProvider.go('/no-such-page');
    await tester.pumpWidget(MaterialApp.router(routerConfig: goRouterProvider));
    await tester.pumpAndSettle();

    expect(find.byType(ErrorView), findsOneWidget);
    expect(find.text('404'), findsOneWidget);
    expect(find.text('Page not found'), findsOneWidget);
  });
}
