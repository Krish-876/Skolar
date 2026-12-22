import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/study_setup/domain/entities/study_setup.dart'
    show examLabel, formatMinutes;
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart'
    show ChunkyButton, SheetField;
import 'package:Skolar/shared/models/exam_type.dart';

import '../../domain/entities/study_topic.dart';
import '../../domain/entities/topic_input.dart';
import '../providers/study_topics_provider.dart';

String topicExamLabel(ExamType? exam) =>
    exam == null ? 'No exam' : examLabel(exam);

TextStyle _text({
  double size = 14,
  Color color = Colors.white,
  FontWeight weight = FontWeight.w400,
}) => GoogleFonts.googleSans(fontSize: size, color: color, fontWeight: weight);

// ── Exam choice ───────────────────────────────────────────────────────────

/// One chip per exam, plus "No exam". [chosen] false means none is selected.
class ExamChoice extends StatelessWidget {
  final bool chosen;
  final ExamType? exam;
  final ValueChanged<ExamType?>? onChanged;

  const ExamChoice({
    super.key,
    required this.chosen,
    required this.exam,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppTheme.sm,
      runSpacing: AppTheme.sm,
      children: [
        for (final option in topicExams)
          ChoiceChip(
            label: Text(topicExamLabel(option)),
            selected: chosen && exam == option,
            onSelected: onChanged == null ? null : (_) => onChanged!(option),
          ),
      ],
    );
  }
}

// ── List pieces ───────────────────────────────────────────────────────────

class TopicGroupHeader extends StatelessWidget {
  final ExamType? exam;
  final List<StudyTopic> topics;

  const TopicGroupHeader({super.key, required this.exam, required this.topics});

  @override
  Widget build(BuildContext context) {
    final minutes = topics.fold<int>(0, (sum, t) => sum + t.estMinutes);
    final count = topics.length;
    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.only(top: AppTheme.md, bottom: AppTheme.sm),
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: topicExamLabel(exam),
                style: _text(size: 16, weight: FontWeight.bold),
              ),
              TextSpan(
                text:
                    '  ·  $count ${count == 1 ? 'topic' : 'topics'} · '
                    '${formatMinutes(minutes)}',
                style: _text(size: 13, color: Colors.white54),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

IconData _statusIcon(TopicStatus status) => switch (status) {
  TopicStatus.todo => Icons.radio_button_unchecked_rounded,
  TopicStatus.inProgress => Icons.timelapse_rounded,
  TopicStatus.done => Icons.check_circle_rounded,
  TopicStatus.skipped => Icons.do_not_disturb_on_outlined,
};

Color _statusColor(TopicStatus status) => switch (status) {
  TopicStatus.todo => Colors.white60,
  TopicStatus.inProgress => AppTheme.star,
  TopicStatus.done => Colors.greenAccent,
  TopicStatus.skipped => Colors.white38,
};

enum TopicAction { edit, moveUp, moveDown, remove }

class TopicTile extends StatelessWidget {
  final StudyTopic topic;
  final bool canMoveUp;
  final bool canMoveDown;
  final ValueChanged<TopicStatus> onStatus;
  final ValueChanged<TopicAction> onAction;

  const TopicTile({
    super.key,
    required this.topic,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.onStatus,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final status = topic.status;
    final finished =
        status == TopicStatus.done || status == TopicStatus.skipped;
    return Container(
      padding: const EdgeInsets.fromLTRB(AppTheme.md, AppTheme.smd, 0, 8),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  topic.name,
                  style: _text(
                    size: 15,
                    weight: FontWeight.w600,
                    color: finished ? Colors.white60 : Colors.white,
                  ),
                ),
                const SizedBox(height: AppTheme.xs),
                Wrap(
                  spacing: AppTheme.sm,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      formatMinutes(topic.estMinutes),
                      style: _text(size: 13, color: Colors.white70),
                    ),
                    PopupMenuButton<TopicStatus>(
                      tooltip: 'Status: ${status.label}. Change status',
                      initialValue: status,
                      onSelected: onStatus,
                      itemBuilder: (_) => [
                        for (final s in TopicStatus.values)
                          CheckedPopupMenuItem(
                            value: s,
                            checked: s == status,
                            child: Text(s.label),
                          ),
                      ],
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _statusIcon(status),
                              size: 18,
                              color: _statusColor(status),
                            ),
                            const SizedBox(width: AppTheme.xs),
                            Flexible(
                              child: Text(
                                status.label,
                                style: _text(
                                  size: 13,
                                  color: _statusColor(status),
                                  weight: FontWeight.w600,
                                ),
                              ),
                            ),
                            Icon(
                              Icons.arrow_drop_down_rounded,
                              size: 18,
                              color: _statusColor(status),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          PopupMenuButton<TopicAction>(
            tooltip: 'More for ${topic.name}',
            icon: const Icon(Icons.more_vert_rounded, color: Colors.white54),
            onSelected: onAction,
            itemBuilder: (_) => [
              const PopupMenuItem(value: TopicAction.edit, child: Text('Edit')),
              PopupMenuItem(
                value: TopicAction.moveUp,
                enabled: canMoveUp,
                child: const Text('Move up'),
              ),
              PopupMenuItem(
                value: TopicAction.moveDown,
                enabled: canMoveDown,
                child: const Text('Move down'),
              ),
              const PopupMenuItem(
                value: TopicAction.remove,
                child: Text('Remove'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Shown instead of the list when it could not load: never an empty list.
class TopicsLoadError extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  final String retryLabel;

  const TopicsLoadError({
    super.key,
    required this.message,
    required this.onRetry,
    this.retryLabel = 'Retry',
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppTheme.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.cloud_off_rounded,
              size: 40,
              color: Colors.white54,
            ),
            const SizedBox(height: AppTheme.md),
            Text(
              'Could not load your topics',
              textAlign: TextAlign.center,
              style: _text(size: 17, weight: FontWeight.bold),
            ),
            const SizedBox(height: AppTheme.sm),
            Text(
              message,
              textAlign: TextAlign.center,
              style: _text(color: Colors.white60),
            ),
            const SizedBox(height: AppTheme.md),
            TextButton(onPressed: onRetry, child: Text(retryLabel)),
          ],
        ),
      ),
    );
  }
}

// ── Sheets ────────────────────────────────────────────────────────────────

/// The look of the subjects sheets, scrollable for large text.
class _SheetFrame extends StatelessWidget {
  final String title;
  final List<Widget> children;

  const _SheetFrame({required this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        decoration: const BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              AppTheme.lg,
              AppTheme.lg,
              AppTheme.lg,
              AppTheme.xl,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: AppTheme.lg),
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Text(title, style: _text(size: 20, weight: FontWeight.bold)),
                ...children,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ErrorText extends StatelessWidget {
  final String message;
  const _ErrorText(this.message);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: AppTheme.sm),
    child: Semantics(
      liveRegion: true,
      child: Text(
        message,
        style: _text(
          size: 13,
          color: const Color(0xFFFF6B6B),
          weight: FontWeight.w500,
        ),
      ),
    ),
  );
}

/// Several topics at once, one per line, previewed before saving.
class QuickAddSheet extends StatefulWidget {
  final QuickAddDraft draft;

  /// How many more topics the student may have.
  final int remaining;
  final int firstSortOrder;

  /// Saves the topics; null on success, else the message to show.
  final Future<String?> Function(List<StudyTopic> topics) onSave;

  const QuickAddSheet({
    super.key,
    required this.draft,
    required this.remaining,
    required this.firstSortOrder,
    required this.onSave,
  });

  @override
  State<QuickAddSheet> createState() => _QuickAddSheetState();
}

class _QuickAddSheetState extends State<QuickAddSheet> {
  late final _controller = TextEditingController(text: widget.draft.text);
  List<QuickAddLine>? _preview;
  String? _error;
  bool _saving = false;

  QuickAddDraft get _draft => widget.draft;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _showPreview() {
    setState(() {
      _error = null;
      _preview = parseQuickAdd(_controller.text);
    });
  }

  Future<void> _save(List<StudyTopic> topics) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await widget.onSave(topics);
    if (!mounted) return;
    if (error == null) {
      Navigator.pop(context, topics.length);
      return;
    }
    setState(() {
      _saving = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    return _SheetFrame(
      title: 'Add topics',
      children: [
        const SizedBox(height: AppTheme.xs),
        Text(
          'One topic per line, with its time: "DFA 60" or "NFA 1h 30m". '
          'No time means $defaultTopicMinutes minutes. A number under '
          '$minBareMinutes, or after a word like Chapter or Unit, stays in '
          'the name; write "Chapter 3 45m" to give it a time.',
          style: _text(size: 13, color: Colors.white60),
        ),
        const SizedBox(height: AppTheme.md),
        Text('Exam', style: _text(size: 13, color: Colors.white60)),
        const SizedBox(height: AppTheme.sm),
        ExamChoice(
          chosen: _draft.examChosen,
          exam: _draft.exam,
          onChanged: _saving
              ? null
              : (exam) => setState(() {
                  _draft
                    ..examChosen = true
                    ..exam = exam;
                }),
        ),
        const SizedBox(height: AppTheme.md),
        if (preview == null) ..._editing() else ..._previewing(preview),
      ],
    );
  }

  List<Widget> _editing() {
    final hasText = _controller.text.trim().isNotEmpty;
    return [
      SheetField(
        controller: _controller,
        label: 'Topics',
        hint: 'DFA 60\nNFA 1h 30m\nRegular expressions',
        keyboardType: TextInputType.multiline,
        textCapitalization: TextCapitalization.sentences,
        minLines: 4,
        maxLines: 10,
        onChanged: (text) => setState(() => _draft.text = text),
      ),
      if (!_draft.examChosen)
        _ErrorText('Choose the exam these topics are for.')
      else if (!hasText)
        Padding(
          padding: const EdgeInsets.only(top: AppTheme.sm),
          child: Text(
            'Type at least one topic.',
            style: _text(size: 13, color: Colors.white54),
          ),
        ),
      const SizedBox(height: AppTheme.lg),
      ChunkyButton(
        label: 'Preview',
        enabled: _draft.examChosen && hasText,
        onTap: _draft.examChosen && hasText ? _showPreview : null,
      ),
    ];
  }

  List<Widget> _previewing(List<QuickAddLine> lines) {
    final valid = lines.where((l) => l.error == null).toList();
    final invalid = lines.length - valid.length;
    final total = valid.fold<int>(0, (sum, l) => sum + l.minutes);
    final defaulted = valid.where((l) => !l.timeGiven).length;
    final overLimit = valid.length > widget.remaining;
    final canSave = !_saving && invalid == 0 && !overLimit && valid.isNotEmpty;

    final String summary;
    if (invalid > 0) {
      summary =
          '$invalid ${invalid == 1 ? 'line needs' : 'lines need'} fixing '
          'before you can save.';
    } else {
      summary =
          '${valid.length} ${valid.length == 1 ? 'topic' : 'topics'} · '
          '${formatMinutes(total)} for ${topicExamLabel(_draft.exam)}';
    }

    return [
      Text(
        summary,
        style: _text(
          weight: FontWeight.w600,
          color: invalid > 0 ? const Color(0xFFFF6B6B) : Colors.white,
        ),
      ),
      if (defaulted > 0)
        Padding(
          padding: const EdgeInsets.only(top: AppTheme.xs),
          child: Text(
            '$defaulted ${defaulted == 1 ? 'line has' : 'lines have'} no time '
            'and ${defaulted == 1 ? 'gets' : 'get'} the default '
            '${formatMinutes(defaultTopicMinutes)}.',
            style: _text(size: 13, color: AppTheme.star),
          ),
        ),
      const SizedBox(height: AppTheme.sm),
      for (final line in lines)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppTheme.xs),
          child: line.error == null
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 2, child: Text(line.name, style: _text())),
                    const SizedBox(width: AppTheme.sm),
                    Flexible(
                      child: Text(
                        line.timeGiven
                            ? formatMinutes(line.minutes)
                            : '${formatMinutes(line.minutes)} · default',
                        textAlign: TextAlign.end,
                        style: _text(
                          color: line.timeGiven
                              ? Colors.white70
                              : AppTheme.star,
                        ),
                      ),
                    ),
                  ],
                )
              : Text(
                  'Line ${line.lineNumber}: ${line.error}',
                  style: _text(color: const Color(0xFFFF6B6B)),
                ),
        ),
      if (overLimit) _ErrorText(topicLimitMessage(widget.remaining)),
      if (_error != null) _ErrorText(_error!),
      const SizedBox(height: AppTheme.lg),
      ChunkyButton(
        label: _saving
            ? 'Saving...'
            : _error != null
            ? 'Try again'
            : 'Save ${valid.length} ${valid.length == 1 ? 'topic' : 'topics'}',
        enabled: canSave,
        onTap: canSave
            ? () => _save(_draft.topicsFor(lines, widget.firstSortOrder))
            : null,
      ),
      const SizedBox(height: AppTheme.sm),
      TextButton(
        onPressed: _saving
            ? null
            : () => setState(() {
                _preview = null;
                _error = null;
              }),
        child: const Text('Edit'),
      ),
    ];
  }
}

/// Name, time and exam of one topic.
class EditTopicSheet extends StatefulWidget {
  final StudyTopic topic;

  /// Null on success, else the message to show.
  final Future<String?> Function(String name, int minutes, ExamType? exam)
  onSave;

  const EditTopicSheet({super.key, required this.topic, required this.onSave});

  @override
  State<EditTopicSheet> createState() => _EditTopicSheetState();
}

class _EditTopicSheetState extends State<EditTopicSheet> {
  late final _name = TextEditingController(text: widget.topic.name);
  late final _time = TextEditingController(
    text: formatMinutes(widget.topic.estMinutes),
  );
  late ExamType? _exam = widget.topic.exam;
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _time.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final minutes = parseMinutes(_time.text);
    final error = minutes == null
        ? 'Enter a time such as 45, 90m or 1h 30m.'
        : topicError(name, minutes);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final failed = await widget.onSave(name, minutes!, _exam);
    if (!mounted) return;
    if (failed == null) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _saving = false;
      _error = failed;
    });
  }

  @override
  Widget build(BuildContext context) {
    return _SheetFrame(
      title: 'Edit topic',
      children: [
        const SizedBox(height: AppTheme.lg),
        SheetField(
          controller: _name,
          label: 'Name',
          hint: 'e.g. Pumping lemma',
          textCapitalization: TextCapitalization.sentences,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: AppTheme.md),
        SheetField(
          controller: _time,
          label: 'Time',
          hint: 'e.g. 90 or 1h 30m',
          textCapitalization: TextCapitalization.none,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: AppTheme.md),
        Text('Exam', style: _text(size: 13, color: Colors.white60)),
        const SizedBox(height: AppTheme.sm),
        ExamChoice(
          chosen: true,
          exam: _exam,
          onChanged: _saving ? null : (exam) => setState(() => _exam = exam),
        ),
        if (_error != null) _ErrorText(_error!),
        const SizedBox(height: AppTheme.lg),
        ChunkyButton(
          label: _saving ? 'Saving...' : 'Save',
          enabled: !_saving,
          onTap: _saving ? null : _save,
        ),
      ],
    );
  }
}
