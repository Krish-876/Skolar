import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:Skolar/core/loading/loading_screen.dart';
import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/subjects/domain/entities/subject_entity.dart';
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart'
    show ChunkyButton;
import 'package:uuid/uuid.dart';

import '../../domain/entities/study_topic.dart';
import '../providers/study_topics_provider.dart';
import '../widgets/study_topics_widgets.dart';

/// The ids topics of [subject] are written with, or null when it has none.
TopicSubject? topicSubjectOf(SubjectEntity subject) {
  if (subject.subjectId != null) {
    return (subjectId: subject.subjectId, customSubjectId: null);
  }
  if (subject.customSubjectId != null) {
    return (subjectId: null, customSubjectId: subject.customSubjectId);
  }
  return null;
}

/// A line on a subject card that opens [MyTopicsPage].
class MyTopicsLine extends StatelessWidget {
  final SubjectEntity subject;
  const MyTopicsLine({super.key, required this.subject});

  @override
  Widget build(BuildContext context) {
    if (topicSubjectOf(subject) == null) return const SizedBox.shrink();
    return InkWell(
      onTap: () => context.push(AppRoutes.myTopics, extra: subject),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            const Icon(
              Icons.checklist_rounded,
              size: 16,
              color: Colors.white54,
            ),
            const SizedBox(width: AppTheme.sm),
            Expanded(
              child: Text(
                'My topics',
                style: GoogleFonts.googleSans(
                  color: Colors.white70,
                  fontSize: 13,
                ),
              ),
            ),
            const Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: Colors.white38,
            ),
          ],
        ),
      ),
    );
  }
}

class MyTopicsPage extends ConsumerStatefulWidget {
  final SubjectEntity subject;
  const MyTopicsPage({super.key, required this.subject});

  @override
  ConsumerState<MyTopicsPage> createState() => _MyTopicsPageState();
}

class _MyTopicsPageState extends ConsumerState<MyTopicsPage> {
  late final TopicSubject? _key = topicSubjectOf(widget.subject);
  final _draft = QuickAddDraft(newId: const Uuid().v4);

  MyTopicsNotifier get _notifier => ref.read(myTopicsProvider(_key!).notifier);

  void _snack(String message, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), action: action));
  }

  Future<void> _run(Future<String?> change) async {
    final error = await change;
    if (error != null) _snack(error);
  }

  Future<void> _quickAdd(TopicsState state) async {
    final added = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => QuickAddSheet(
        draft: _draft,
        remaining: state.remaining,
        firstSortOrder: state.nextSortOrder,
        onSave: (topics) async {
          final error = await _notifier.addTopics(
            topics,
            reload: _draft.failedBefore,
          );
          if (error == null) {
            _draft.clear();
          } else {
            _draft.failedBefore = true;
          }
          return error;
        },
      ),
    );
    if (added != null) {
      _snack('Added $added ${added == 1 ? 'topic' : 'topics'}');
    }
  }

  Future<void> _edit(StudyTopic topic) => showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => EditTopicSheet(
      topic: topic,
      onSave: (name, minutes, exam) => _notifier.updateTopic(
        topic.id,
        name: name,
        minutes: minutes,
        exam: exam,
      ),
    ),
  );

  Future<void> _remove(StudyTopic topic) async {
    final error = await _notifier.remove(topic.id);
    if (error != null) return _snack(error);
    _snack(
      'Removed "${topic.name}"',
      action: SnackBarAction(label: 'Undo', onPressed: () => _undo(topic)),
    );
  }

  Future<void> _undo(StudyTopic topic) async {
    final error = await _notifier.restore(topic);
    if (error == null) return;
    _snack(
      'Could not bring back "${topic.name}". $error',
      action: SnackBarAction(label: 'Try again', onPressed: () => _undo(topic)),
    );
  }

  void _act(StudyTopic topic, TopicAction action) => switch (action) {
    TopicAction.edit => _edit(topic),
    TopicAction.moveUp => _run(_notifier.move(topic.id, -1)),
    TopicAction.moveDown => _run(_notifier.move(topic.id, 1)),
    TopicAction.remove => _remove(topic),
  };

  @override
  Widget build(BuildContext context) {
    final key = _key;
    final async = key == null ? null : ref.watch(myTopicsProvider(key));
    final state = async?.valueOrNull;

    final Widget body;
    if (key == null) {
      body = TopicsLoadError(
        message: 'This subject cannot have topics yet.',
        onRetry: () => context.pop(),
        retryLabel: 'Go back',
      );
    } else if (state != null) {
      body = _list(state);
    } else if (async!.hasError) {
      body = TopicsLoadError(
        message: _message(async.error),
        onRetry: () => ref.invalidate(myTopicsProvider(key)),
      );
    } else {
      // Still loading: only the loading animation, no title bar.
      return const LoadingScreen();
    }

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: const BackButton(color: Colors.white),
        title: Text(
          'My topics',
          style: GoogleFonts.googleSans(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
      ),
      body: SafeArea(child: body),
      bottomNavigationBar: state == null
          ? null
          : Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppTheme.lg,
                vertical: AppTheme.md,
              ),
              decoration: BoxDecoration(
                color: AppTheme.background,
                border: Border(
                  top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
                ),
              ),
              child: SafeArea(
                child: ChunkyButton(
                  label: 'Add topics',
                  icon: Icons.add_rounded,
                  enabled: state.remaining > 0,
                  onTap: state.remaining > 0 ? () => _quickAdd(state) : null,
                ),
              ),
            ),
    );
  }

  static String _message(Object? error) =>
      '$error'.replaceFirst(RegExp(r'^Exception: '), '');

  Widget _list(TopicsState state) {
    final style = GoogleFonts.googleSans(color: Colors.white60, fontSize: 14);
    final groups = state.byExam;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppTheme.lg,
        0,
        AppTheme.lg,
        AppTheme.lg,
      ),
      children: [
        Text(
          widget.subject.name,
          style: GoogleFonts.googleSans(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (state.remaining < 50)
          Padding(
            padding: const EdgeInsets.only(top: AppTheme.xs),
            child: Text(topicLimitMessage(state.remaining), style: style),
          ),
        if (groups.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: AppTheme.xl),
            child: Text(
              'No topics yet. Tap Add topics to list what you need to study.',
              textAlign: TextAlign.center,
              style: style,
            ),
          ),
        for (final MapEntry(key: exam, value: topics) in groups.entries) ...[
          TopicGroupHeader(exam: exam, topics: topics),
          for (var i = 0; i < topics.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: AppTheme.sm),
              child: TopicTile(
                key: ValueKey(topics[i].id),
                topic: topics[i],
                canMoveUp: i > 0,
                canMoveDown: i < topics.length - 1,
                onStatus: (status) =>
                    _run(_notifier.setStatus(topics[i].id, status)),
                onAction: (action) => _act(topics[i], action),
              ),
            ),
        ],
      ],
    );
  }
}
