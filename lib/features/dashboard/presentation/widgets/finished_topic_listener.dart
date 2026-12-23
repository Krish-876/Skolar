import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/presentation/providers/finished_topic_provider.dart';

/// Shows "Finished `<topic>`?" when [finishedTopicQuestionProvider] queues it.
/// The task is already complete by then: the question only updates the
/// topic's progress, and "Not yet" or closing it changes nothing.
class FinishedTopicListener extends ConsumerWidget {
  const FinishedTopicListener({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<FinishedTopicPrompt?>(finishedTopicQuestionProvider, (_, p) {
      if (p == null) return;
      ref.read(finishedTopicQuestionProvider.notifier).taken();
      _ask(context, ref, p);
    });
    return child;
  }

  Future<void> _ask(
    BuildContext context,
    WidgetRef ref,
    FinishedTopicPrompt prompt,
  ) async {
    final question = ref.read(finishedTopicQuestionProvider.notifier);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(
          'Finished ${prompt.topicName}?',
          style: const TextStyle(
            fontFamily: 'GoogleSans',
            color: AppTheme.onBackground,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: const Text(
          'Your task is done either way. This just tells your plan whether '
          'the topic is finished.',
          style: TextStyle(
            fontFamily: 'GoogleSans',
            color: AppTheme.onBackground,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Not yet'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.primary),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Yes'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    final ok = await question.confirm(prompt);
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Nice work. ${prompt.topicName} is marked as finished.'
              : "We couldn't save that just now. Your task is still completed.",
        ),
      ),
    );
  }
}
