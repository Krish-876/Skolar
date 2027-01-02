import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/profile/presentation/widgets/profile_list.dart';
import 'package:Skolar/shared/models/user_model.dart';
import 'package:flutter/material.dart';

String _hoursForPace(String? pace) => switch (pace) {
  'Light' => '5–10 h/wk',
  'Packed' => '30+ h/wk',
  _ => '15–25 h/wk',
};

String _orNotSet(String? value) =>
    value == null || value.trim().isEmpty ? 'Not set' : value;

/// The student's branch, study pace, goals and career interests. Read-only;
/// career interests opens the full list.
///
/// With [onRetry] the details (goal, prep style, interests) failed to load:
/// one row says so, with Retry, in place of their rows. Branch and study pace
/// come from the user record and are still shown.
class AboutYouCard extends StatelessWidget {
  final UserModel user;
  final String? endgame;
  final String? prepStyle;
  final List<String> interests;
  final VoidCallback? onRetry;

  const AboutYouCard({
    super.key,
    required this.user,
    this.endgame,
    this.prepStyle,
    this.interests = const [],
    this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final capacity = user.studyCapacity ?? 'Normal';
    final dual = user.dualBranch;

    return ProfileGroupCard(
      children: [
        ProfileRow(
          icon: Icons.account_balance_outlined,
          label: 'Branch',
          value: user.branch ?? 'Not specified',
        ),
        if (dual != null && dual.isNotEmpty)
          ProfileRow(
            icon: Icons.menu_book_outlined,
            label: 'MSc dual branch',
            value: dual,
          ),
        ProfileRow(
          icon: Icons.speed_rounded,
          label: 'Study pace',
          value: '$capacity · ${_hoursForPace(capacity)}',
        ),
        if (onRetry case final retry?)
          _DetailsErrorRow(onRetry: retry)
        else ...[
          ProfileRow(
            icon: Icons.track_changes_rounded,
            label: 'Endgame goal',
            value: _orNotSet(endgame),
          ),
          ProfileRow(
            icon: Icons.psychology_outlined,
            label: 'Exam prep style',
            value: _orNotSet(prepStyle),
          ),
          ProfileRow(
            key: const Key('profile-career-interests'),
            icon: Icons.work_outline_rounded,
            label: 'Career interests',
            value: interests.isEmpty
                ? 'Not set'
                : '${interests.length} selected',
            onTap: interests.isEmpty
                ? null
                : () => showCareerInterestsSheet(context, interests),
          ),
        ],
      ],
    );
  }
}

/// In place of the detail rows when they failed to load, laid out like a
/// [ProfileRow].
class _DetailsErrorRow extends StatelessWidget {
  final VoidCallback onRetry;

  const _DetailsErrorRow({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: const Key('profile-details-error'),
      padding: const EdgeInsets.fromLTRB(18, 6, 8, 6),
      child: Row(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            color: ProfileStyle.text,
            size: 22,
          ),
          const SizedBox(width: 14),
          const Expanded(
            child: Text(
              "Couldn't load your details",
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ProfileStyle.rowLabel,
            ),
          ),
          TextButton(
            onPressed: onRetry,
            style: TextButton.styleFrom(foregroundColor: ProfileStyle.text),
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}

/// A bottom sheet with every career interest as a chip.
Future<void> showCareerInterestsSheet(
  BuildContext context,
  List<String> interests,
) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.75,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(
            top: BorderSide(color: AppTheme.white.withValues(alpha: 0.08)),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppTheme.white.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              const Text(
                'Career interests',
                style: TextStyle(
                  fontFamily: 'GoogleSans',
                  color: ProfileStyle.text,
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 16),
              Flexible(
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final interest in interests)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.white.withValues(alpha: 0.06),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Text(
                            interest,
                            style: const TextStyle(
                              fontFamily: 'GoogleSans',
                              color: ProfileStyle.text,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
