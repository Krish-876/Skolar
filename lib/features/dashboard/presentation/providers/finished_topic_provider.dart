import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../placement/presentation/providers/placement_provider.dart'
    show placementForecastProvider;
import '../../data/datasources/study_progress_datasource.dart';
import '../../domain/entities/dashboard_entity.dart';

/// Overridable in tests.
final studyProgressDataSourceProvider = Provider<StudyProgressDataSource>(
  (ref) => StudyProgressDataSource(Supabase.instance.client),
);

/// "Finished `<topic>`?" after a timer completes a Nova task linked to a study
/// topic: once per completed task, unless the topic is already done. Not
/// autoDispose: it remembers which tasks were asked about for the whole run.
final finishedTopicQuestionProvider =
    StateNotifierProvider<FinishedTopicQuestion, FinishedTopicPrompt?>(
      (ref) => FinishedTopicQuestion(
        markDone: (id) async {
          await ref.read(studyProgressDataSourceProvider).markTopicDone(id);
          // The Placement check names the next topic: load it again.
          ref.invalidate(placementForecastProvider);
        },
        isDone: (id) =>
            ref.read(studyProgressDataSourceProvider).isTopicDone(id),
      ),
    );

class FinishedTopicPrompt {
  final String studyTopicId;
  final String topicName;
  const FinishedTopicPrompt({
    required this.studyTopicId,
    required this.topicName,
  });
}

/// The state is the question waiting to be shown, if any.
class FinishedTopicQuestion extends StateNotifier<FinishedTopicPrompt?> {
  FinishedTopicQuestion({
    required Future<void> Function(String) markDone,
    required Future<bool> Function(String) isDone,
  }) : _markDone = markDone,
       _isDone = isDone,
       super(null);

  final Future<void> Function(String) _markDone;
  final Future<bool> Function(String) _isDone;

  /// Tasks already asked about (or being checked), so one completed task
  /// never asks twice.
  final _askedTasks = <String>{};

  /// Topics marked done from this question during this run.
  final _doneTopics = <String>{};

  /// Call after [task]'s timer completed it. Queues the question when the
  /// task is Nova's, has a named study topic that is not done yet, and was
  /// not asked about before. If whether the topic is done cannot be read, it
  /// asks anyway: saving "done" again is harmless. Never throws: the task is
  /// already complete either way.
  Future<void> offerFor(DashboardTask? task) async {
    if (task == null || !task.fromNova) return;
    final id = task.studyTopicId;
    final name = task.studyTopicName;
    if (id == null || name == null) return;
    if (_doneTopics.contains(id) || !_askedTasks.add(task.id)) return;
    try {
      if (await _isDone(id)) {
        _doneTopics.add(id);
        return;
      }
    } catch (_) {
      // Unknown: ask.
    }
    if (!mounted || _doneTopics.contains(id)) return;
    state = FinishedTopicPrompt(studyTopicId: id, topicName: name);
  }

  /// The UI took the question to show it.
  void taken() => state = null;

  /// "Yes": marks the topic done. Returns false when that could not be saved.
  Future<bool> confirm(FinishedTopicPrompt prompt) async {
    try {
      await _markDone(prompt.studyTopicId);
      _doneTopics.add(prompt.studyTopicId);
      return true;
    } catch (_) {
      return false;
    }
  }
}
