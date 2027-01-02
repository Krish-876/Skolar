import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/data/datasources/dsa_datasource.dart';
import 'package:Skolar/features/dashboard/domain/entities/dashboard_entity.dart';
import 'package:Skolar/features/dashboard/presentation/providers/problem_answer_provider.dart';

const problemQuestionNote =
    'Only "Needed help" brings this problem back for revision, '
    'after 1, 7 and 30 days.';

/// Asks "Solved alone" or "Needed help" for [task]. Closing the question
/// answers nothing: the dashboard asks again from the task's row.
Future<void> askProblemOutcome(
  BuildContext context,
  WidgetRef ref,
  DashboardTask task,
) async {
  final answers = ref.read(problemAnswersProvider.notifier);
  final outcome = await showDialog<ProblemOutcome>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Text(
        'How did ${task.title} go?',
        style: const TextStyle(
          fontFamily: 'GoogleSans',
          color: AppTheme.onBackground,
          fontWeight: FontWeight.w700,
        ),
      ),
      content: const Text(
        problemQuestionNote,
        style: TextStyle(
          fontFamily: 'GoogleSans',
          color: AppTheme.onBackground,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () =>
              Navigator.of(dialogContext).pop(ProblemOutcome.neededHelp),
          child: const Text('Needed help'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppTheme.primary),
          onPressed: () =>
              Navigator.of(dialogContext).pop(ProblemOutcome.solvedAlone),
          child: const Text('Solved alone'),
        ),
      ],
    ),
  );
  if (outcome == null) return;
  await answers.answer(task.id, outcome);
}

/// Shows the question when a timer completes a problem task
/// ([problemQuestionProvider]).
class ProblemQuestionListener extends ConsumerWidget {
  const ProblemQuestionListener({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<DashboardTask?>(problemQuestionProvider, (_, task) {
      if (task == null) return;
      ref.read(problemQuestionProvider.notifier).state = null;
      if (ref.read(problemAnswersProvider).contains(task.id)) return;
      askProblemOutcome(context, ref, task);
    });
    return child;
  }
}

/// A done problem task whose answer was never given, with both answers.
class ProblemAnswerTile extends ConsumerWidget {
  const ProblemAnswerTile({super.key, required this.task});

  final DashboardTask task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final answers = ref.read(problemAnswersProvider.notifier);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'How did ${task.title} go?',
            style: const TextStyle(
              fontFamily: 'GoogleSans',
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: AppTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                onPressed: () =>
                    answers.answer(task.id, ProblemOutcome.neededHelp),
                child: const Text('Needed help'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                ),
                onPressed: () =>
                    answers.answer(task.id, ProblemOutcome.solvedAlone),
                child: const Text('Solved alone'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
