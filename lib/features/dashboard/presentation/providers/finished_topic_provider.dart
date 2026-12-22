import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../data/datasources/study_progress_datasource.dart';
import '../../domain/entities/dashboard_entity.dart';

/// Overridable in tests.
final studyProgressDataSourceProvider = Provider<StudyProgressDataSource>(
  (ref) => StudyProgressDataSource(Supabase.instance.client),
);

/// "Finished `<topic>`?" after a timer completes a Nova task linked to a study
/// topic. Not autoDispose: it lives as long as the app, so the question is
/// asked at most once per session.
final finishedTopicQuestionProvider =
    StateNotifierProvider<FinishedTopicQuestion, FinishedTopicPrompt?>(
      (ref) => FinishedTopicQuestion(
        markDone: (id) =>
            ref.read(studyProgressDataSourceProvider).markTopicDone(id),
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
  FinishedTopicQuestion({required Future<void> Function(String) markDone})
    : _markDone = markDone,
      super(null);

  final Future<void> Function(String) _markDone;
  bool _asked = false;

  bool get askedThisSession => _asked;

  /// Call after [task]'s timer completed it. Queues the question when the
  /// task is Nova's, has a named study topic, and nothing was asked yet this
  /// session. Never throws: the task is already complete either way.
  void offerFor(DashboardTask? task) {
    if (_asked || task == null || !task.fromNova) return;
    final id = task.studyTopicId;
    final name = task.studyTopicName;
    if (id == null || name == null) return;
    _asked = true;
    state = FinishedTopicPrompt(studyTopicId: id, topicName: name);
  }

  /// The UI took the question to show it.
  void taken() => state = null;

  /// "Yes": marks the topic done. Returns false when that could not be saved.
  Future<bool> confirm(FinishedTopicPrompt prompt) async {
    try {
      await _markDone(prompt.studyTopicId);
      return true;
    } catch (_) {
      return false;
    }
  }
}
