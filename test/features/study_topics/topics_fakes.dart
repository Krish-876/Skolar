import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:Skolar/features/study_topics/data/datasources/study_topics_datasource.dart';
import 'package:Skolar/features/study_topics/domain/entities/study_topic.dart';

import '../study_setup/fake_server.dart';

export '../study_setup/fake_server.dart';

const catalogSubject = (subjectId: 'sub-1', customSubjectId: null);
const customSubject = (subjectId: null, customSubjectId: 'custom-1');

StudyTopicsSupabaseDataSource topicsDataSource(FakeServer s) =>
    StudyTopicsSupabaseDataSource(s.client, currentUserId: () => s.userId);

Map<String, dynamic> topicRow(
  String id,
  String name, {
  int minutes = 60,
  String? exam,
  int order = 0,
  String? status,
}) => {
  'id': id,
  'name': name,
  'est_minutes': minutes,
  'exam_type': exam,
  'sort_order': order,
  'study_progress': [
    if (status != null) {'status': status},
  ],
};

/// Serves [rows] as the subject's topics, and [ownCount] own topics in all
/// (defaults to the number of rows).
void serveTopics(
  FakeServer s,
  List<Map<String, dynamic>> rows, {
  int? ownCount,
}) {
  s.respond = (r) => r.url.queryParameters['select'] == 'id'
      ? [
          for (var i = 0; i < (ownCount ?? rows.length); i++) {'id': 'own-$i'},
        ]
      : rows;
}

/// Requests other than the two GETs of a load.
List<http.Request> writes(FakeServer s) =>
    s.requests.where((r) => r.method != 'GET').toList();

/// Ids "id-1", "id-2", ... in order.
String Function() countingIds() {
  var n = 0;
  return () => 'id-${++n}';
}

StudyTopic topic(
  String id, {
  String name = 'T',
  int minutes = 60,
  int order = 0,
  TopicStatus status = TopicStatus.todo,
}) => StudyTopic(
  id: id,
  name: name,
  estMinutes: minutes,
  exam: null,
  sortOrder: order,
  status: status,
);

/// The study_topics and study_progress tables behind [FakeServer]: writes
/// that succeed change them and loads read them, like the real server.
class TopicsTable {
  /// Every row, removed ones included, in insert order.
  final rows = <Map<String, dynamic>>[];
  final status = <String, String>{};

  /// Own topics of other subjects: they count towards the limit.
  final int otherOwnTopics;

  TopicsTable(
    FakeServer s,
    List<Map<String, dynamic>> initial, {
    this.otherOwnTopics = 0,
  }) {
    for (final row in initial) {
      final progress = row['study_progress'] as List;
      if (progress.isNotEmpty) status[row['id']] = progress.single['status'];
      rows.add({...row, 'is_active': true}..remove('study_progress'));
    }
    s.respond = _read;
    s.onWrite = apply;
  }

  List<Map<String, dynamic>> get active => [
    for (final row in rows)
      if (row['is_active'] == true) row,
  ];

  List<Object> _read(http.Request r) {
    if (r.url.queryParameters['select'] == 'id') {
      return [
        for (final row in rows) {'id': row['id']},
        for (var i = 0; i < otherOwnTopics; i++) {'id': 'other-$i'},
      ];
    }
    final sorted = active.asMap().entries.toList()
      ..sort((a, b) {
        final c = (a.value['sort_order'] as int).compareTo(
          b.value['sort_order'],
        );
        return c != 0 ? c : a.key.compareTo(b.key);
      });
    return [
      for (final MapEntry(value: row) in sorted)
        {
          for (final key in [
            'id',
            'name',
            'est_minutes',
            'exam_type',
            'sort_order',
          ])
            key: row[key],
          'study_progress': [
            if (status[row['id']] != null) {'status': status[row['id']]},
          ],
        },
    ];
  }

  Map<String, dynamic>? _find(Object? id) =>
      rows.where((row) => row['id'] == id).firstOrNull;

  /// Applies a write that reached the server.
  void apply(http.Request r) {
    final body = jsonDecode(r.body);
    if (r.url.path.endsWith('/study_progress')) {
      status[body['study_topic_id']] = body['status'];
      return;
    }
    expect(r.method, isNot('DELETE'), reason: 'topics are never deleted');
    if (r.method == 'PATCH') {
      final id = r.url.queryParameters['id']!.replaceFirst('eq.', '');
      _find(id)!.addAll(Map<String, dynamic>.from(body));
      return;
    }
    final merge = r.headers['Prefer']!.contains('merge-duplicates');
    for (final row in body as List) {
      final existing = _find(row['id']);
      if (existing == null) {
        rows.add({...row, 'is_active': true});
      } else if (merge) {
        existing.addAll(Map<String, dynamic>.from(row));
      }
    }
  }
}
