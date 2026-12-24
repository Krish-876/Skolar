import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:Skolar/features/study_setup/data/datasources/study_setup_datasource.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// A fake PostgREST that records requests and can be offline or failing.
class FakeServer {
  /// Null means signed out.
  final String? userId;
  FakeServer({this.userId = 'user-1'});

  final requests = <http.Request>[];
  bool offline = false;
  bool failing = false;

  /// The Postgres error code sent while [failing].
  String failCode = 'XX000';
  List<Map<String, dynamic>> configRows = [];
  List<Map<String, dynamic>> examRows = [];

  /// Rows of `student_gates`. Filters are not applied: put only the rows the
  /// query should return.
  List<Map<String, dynamic>> gateRows = [];

  /// Overrides the canned GET rows when set, except for `student_gates`,
  /// which always answers with [gateRows].
  List<Object> Function(http.Request)? respond;

  /// Told of every write (not a GET) that succeeds.
  void Function(http.Request)? onWrite;

  /// Holds every response back until it completes.
  Future<void>? gate;

  Future<http.Response> _handle(http.Request r) async {
    requests.add(r);
    await gate;
    if (offline) throw http.ClientException('offline');
    Object? body = <Object>[];
    if (!failing && r.method == 'GET') {
      if (r.url.path.endsWith('/nova_config')) body = configRows;
      if (r.url.path.endsWith('/user_subject_exams')) body = examRows;
      if (r.url.path.endsWith('/student_gates')) {
        body = gateRows;
      } else {
        body = respond?.call(r) ?? body;
      }
    }
    if (!failing && r.method != 'GET') onWrite?.call(r);
    return http.Response(
      jsonEncode(
        failing ? {'code': failCode, 'message': 'boom', 'details': null} : body,
      ),
      failing ? 500 : 200,
      request: r, // postgrest reads response.request
      headers: {'content-type': 'application/json'},
    );
  }

  late final client = SupabaseClient(
    'http://localhost',
    'anon-key',
    httpClient: MockClient(_handle),
    // No refresh timer: widget tests fail on pending timers.
    authOptions: const AuthClientOptions(autoRefreshToken: false),
  );

  late final dataSource = StudySetupSupabaseDataSource(
    client,
    currentUserId: () => userId,
  );
}
