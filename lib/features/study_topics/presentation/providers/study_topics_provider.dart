import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/shared/models/exam_type.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../data/datasources/study_topics_datasource.dart';
import '../../data/repository_impl/study_topics_repository_impl.dart';
import '../../domain/entities/study_topic.dart';
import '../../domain/entities/topic_input.dart';
import '../../domain/repositories/study_topics_repository.dart';

const topicsNotLoadedError = 'Your topics have not loaded yet.';

/// Why no more than [remaining] topics can be added.
String topicLimitMessage(int remaining) => remaining == 0
    ? topicLimitError
    : 'You can add $remaining more ${remaining == 1 ? 'topic' : 'topics'}: '
          '$maxOwnTopics in all, removed topics included.';

final studyTopicsDataSourceProvider = Provider<StudyTopicsDataSource>(
  (_) => StudyTopicsSupabaseDataSource(Supabase.instance.client),
);

final studyTopicsRepositoryProvider = Provider<StudyTopicsRepository>(
  (ref) => StudyTopicsRepositoryImpl(ref.watch(studyTopicsDataSourceProvider)),
);

class TopicsState {
  /// Active topics of the subject, in sort_order.
  final List<StudyTopic> topics;

  /// Every own topic of the student, removed ones included.
  final int ownTopicCount;

  const TopicsState({required this.topics, required this.ownTopicCount});

  int get remaining => math.max(0, maxOwnTopics - ownTopicCount);

  /// [topics] by exam, in [topicExams] order; empty exams are left out.
  Map<ExamType?, List<StudyTopic>> get byExam => {
    for (final exam in topicExams)
      if (topics.any((t) => t.exam == exam))
        exam: [
          for (final t in topics)
            if (t.exam == exam) t,
        ],
  };

  int get nextSortOrder =>
      topics.isEmpty ? 0 : topics.map((t) => t.sortOrder).reduce(math.max) + 1;

  TopicsState copyWith({List<StudyTopic>? topics, int? ownTopicCount}) =>
      TopicsState(
        topics: topics ?? this.topics,
        ownTopicCount: ownTopicCount ?? this.ownTopicCount,
      );
}

/// Stable sort by sort_order: topics that tie keep the order they had.
List<StudyTopic> _sorted(Iterable<StudyTopic> topics) {
  final indexed = topics.toList().asMap().entries.toList()
    ..sort((a, b) {
      final c = a.value.sortOrder.compareTo(b.value.sortOrder);
      return c != 0 ? c : a.key.compareTo(b.key);
    });
  return [for (final e in indexed) e.value];
}

final myTopicsProvider = AsyncNotifierProvider.autoDispose
    .family<MyTopicsNotifier, TopicsState, TopicSubject>(MyTopicsNotifier.new);

/// Every change returns null on success or a message to show. Status, order
/// and removal show at once and go back if saving fails.
class MyTopicsNotifier
    extends AutoDisposeFamilyAsyncNotifier<TopicsState, TopicSubject> {
  StudyTopicsRepository get _repository =>
      ref.read(studyTopicsRepositoryProvider);

  /// Bumped per topic on every status change, so that a late failure only
  /// rolls back if nothing newer was chosen.
  final _statusVersion = <String, int>{};

  @override
  Future<TopicsState> build(TopicSubject arg) async {
    final result = await ref
        .watch(studyTopicsRepositoryProvider)
        .getTopics(arg);
    return result.fold(
      (failure) => throw Exception(failure.message),
      (data) =>
          TopicsState(topics: data.topics, ownTopicCount: data.ownTopicCount),
    );
  }

  TopicsState? get _loaded => state.valueOrNull;

  void _setTopics(List<StudyTopic> topics, {int countChange = 0}) {
    final current = _loaded;
    if (current == null) return;
    state = AsyncData(
      current.copyWith(
        topics: _sorted(topics),
        ownTopicCount: current.ownTopicCount + countChange,
      ),
    );
  }

  StudyTopic? _find(String id) =>
      _loaded?.topics.where((t) => t.id == id).firstOrNull;

  void _replace(StudyTopic topic) => _setTopics([
    for (final t in _loaded!.topics) t.id == topic.id ? topic : t,
  ]);

  /// [topics] carry their ids already, so a retry sends the same rows.
  /// [reload] asks the server afterwards, when an earlier attempt may have
  /// saved some of them.
  Future<String?> addTopics(
    List<StudyTopic> topics, {
    bool reload = false,
  }) async {
    final current = _loaded;
    if (current == null) return topicsNotLoadedError;
    if (topics.length > current.remaining) {
      return topicLimitMessage(current.remaining);
    }
    for (final t in topics) {
      final error = topicError(t.name, t.estMinutes);
      if (error != null) return error;
    }
    final result = await _repository.addTopics(arg, topics);
    return result.fold((failure) => failure.message, (_) {
      final known = {for (final t in _loaded!.topics) t.id};
      _setTopics([
        ..._loaded!.topics,
        ...topics.where((t) => !known.contains(t.id)),
      ], countChange: topics.length);
      if (reload) ref.invalidateSelf();
      return null;
    });
  }

  Future<String?> updateTopic(
    String id, {
    required String name,
    required int minutes,
    required ExamType? exam,
  }) async {
    final current = _loaded;
    final old = _find(id);
    if (current == null || old == null) return topicsNotLoadedError;
    final error = topicError(name, minutes);
    if (error != null) return error;
    // A topic moved to another exam goes to the end of it.
    final updated = old.copyWith(
      name: name,
      estMinutes: minutes,
      exam: () => exam,
      sortOrder: exam == old.exam ? old.sortOrder : current.nextSortOrder,
    );
    final result = await _repository.updateTopic(updated);
    return result.fold((failure) => failure.message, (_) {
      if (_find(id) != null) _replace(updated);
      return null;
    });
  }

  /// Moves a topic one place up (-1) or down (1) within its exam.
  Future<String?> move(String id, int by) async {
    final current = _loaded;
    final topic = _find(id);
    if (current == null || topic == null) return topicsNotLoadedError;
    final group = current.byExam[topic.exam]!;
    final from = group.indexWhere((t) => t.id == id);
    final to = from + by;
    if (to < 0 || to >= group.length) return null;
    final reordered = [...group]
      ..removeAt(from)
      ..insert(to, topic);

    // Reuse the group's own sort_order values when they are distinct, so a
    // move rewrites only the topics that changed place.
    final slots = [for (final t in group) t.sortOrder];
    final distinct = slots.toSet().length == slots.length;
    final changed = <StudyTopic>[];
    for (var i = 0; i < reordered.length; i++) {
      final order = distinct ? slots[i] : slots.first + i;
      if (reordered[i].sortOrder != order) {
        changed.add(reordered[i].copyWith(sortOrder: order));
      }
    }
    final before = current.topics;
    final byId = {for (final t in changed) t.id: t};
    _setTopics([for (final t in before) byId[t.id] ?? t]);

    final result = await _repository.saveOrder(arg, changed);
    return result.fold((failure) {
      // Put back only the order: other changes since then stay.
      final old = {for (final t in before) t.id: t.sortOrder};
      _setTopics([
        for (final t in _loaded!.topics)
          byId.containsKey(t.id) ? t.copyWith(sortOrder: old[t.id]) : t,
      ]);
      return failure.message;
    }, (_) => null);
  }

  /// Hides the topic at once; it comes back if saving fails.
  Future<String?> remove(String id) async {
    final topic = _find(id);
    if (topic == null) return topicsNotLoadedError;
    _setTopics([
      for (final t in _loaded!.topics)
        if (t.id != id) t,
    ]);
    final result = await _repository.setActive(id, false);
    return result.fold((failure) {
      if (_find(id) == null) _setTopics([..._loaded!.topics, topic]);
      return failure.message;
    }, (_) => null);
  }

  /// Undoes [remove].
  Future<String?> restore(StudyTopic topic) async {
    if (_loaded == null) return topicsNotLoadedError;
    final result = await _repository.setActive(topic.id, true);
    return result.fold((failure) => failure.message, (_) {
      if (_find(topic.id) == null) _setTopics([..._loaded!.topics, topic]);
      return null;
    });
  }

  Future<String?> setStatus(String id, TopicStatus status) async {
    final topic = _find(id);
    if (topic == null) return topicsNotLoadedError;
    if (topic.status == status) return null;
    final version = (_statusVersion[id] ?? 0) + 1;
    _statusVersion[id] = version;
    _replace(topic.copyWith(status: status));

    final result = await _repository.setStatus(id, status);
    return result.fold((failure) {
      final now = _find(id);
      if (_statusVersion[id] == version && now != null) {
        _replace(now.copyWith(status: topic.status));
      }
      return failure.message;
    }, (_) => null);
  }
}

/// What the student has typed into quick add, kept while the screen is open
/// so closing the sheet or a failed save loses nothing. Ids are made once per
/// topic and reused for the same line, so saving again never duplicates.
class QuickAddDraft {
  String text = '';
  bool examChosen = false;
  ExamType? exam;

  /// True after a save whose outcome is unknown: it may have reached the
  /// server.
  bool failedBefore = false;

  final _ids = <String, List<String>>{};
  final String Function() _newId;

  QuickAddDraft({required String Function() newId}) : _newId = newId;

  /// Topics for the valid [lines], numbered from [firstSortOrder].
  List<StudyTopic> topicsFor(List<QuickAddLine> lines, int firstSortOrder) {
    final seen = <String, int>{};
    final topics = <StudyTopic>[];
    for (final line in lines) {
      if (line.error != null) continue;
      final key = '${exam?.apiValue}|${line.name}|${line.minutes}';
      final n = seen[key] = (seen[key] ?? -1) + 1;
      final pool = _ids[key] ??= [];
      if (pool.length <= n) pool.add(_newId());
      topics.add(
        StudyTopic(
          id: pool[n],
          name: line.name,
          estMinutes: line.minutes,
          exam: exam,
          sortOrder: firstSortOrder + topics.length,
        ),
      );
    }
    return topics;
  }

  void clear() {
    text = '';
    failedBefore = false;
    _ids.clear();
  }
}
