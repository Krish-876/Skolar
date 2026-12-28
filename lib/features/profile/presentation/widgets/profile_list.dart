import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/app_loader.dart';
import 'package:Skolar/core/widgets/glass_background.dart';
import 'package:flutter/material.dart';

/// Colours and sizes of the Profile tab's cards, matching the Dashboard's.
abstract final class ProfileStyle {
  /// Card corner radius, as on the Dashboard's progress and CG cards.
  static const double radius = 20;

  /// Main text and icons.
  static const Color text = AppTheme.white;

  /// Secondary text, values, chevrons and headings.
  static const Color secondary = AppTheme.textMuted;

  static const TextStyle heading = TextStyle(
    fontFamily: 'GoogleSans',
    fontSize: 14,
    fontWeight: FontWeight.w500,
    color: secondary,
  );

  /// A row's label, as in "About you" and "Your path".
  static const TextStyle rowLabel = TextStyle(
    fontFamily: 'GoogleSans',
    color: text,
    fontSize: 15,
    fontWeight: FontWeight.w500,
  );
}

/// The Dashboard's card surface ([GlassCard] without blur: the page behind
/// is plain black), with ink for taps inside.
class ProfileCard extends StatelessWidget {
  final Widget child;

  const ProfileCard({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      borderRadius: ProfileStyle.radius,
      enableBlur: false,
      child: Material(type: MaterialType.transparency, child: child),
    );
  }
}

/// A card of [ProfileRow]s, without dividers.
class ProfileGroupCard extends StatelessWidget {
  final List<Widget> children;

  const ProfileGroupCard({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    return ProfileCard(
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

/// One row: icon, label (and subtitle), value, and a chevron when tappable.
class ProfileRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? subtitle;
  final String? value;
  final VoidCallback? onTap;

  const ProfileRow({
    super.key,
    required this.icon,
    required this.label,
    this.subtitle,
    this.value,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    const labelStyle = ProfileStyle.rowLabel;
    const valueStyle = TextStyle(
      fontFamily: 'GoogleSans',
      color: ProfileStyle.secondary,
      fontSize: 14,
      fontWeight: FontWeight.w500,
    );

    final labelText = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: labelStyle,
    );
    final labelWidget = subtitle == null
        ? labelText
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              labelText,
              const SizedBox(height: 2),
              Text(
                subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'GoogleSans',
                  color: ProfileStyle.secondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w400,
                ),
              ),
            ],
          );

    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
        child: LayoutBuilder(
          builder: (_, constraints) => Row(
            children: [
              Icon(icon, color: ProfileStyle.text, size: 22),
              const SizedBox(width: 14),
              if (value != null) ...[
                // The label takes at most half the row, so on a narrow screen
                // both ellipsize; the value fills what is left.
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * 0.5,
                  ),
                  child: labelWidget,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    value!,
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: valueStyle,
                  ),
                ),
              ] else
                Expanded(child: labelWidget),
              if (onTap != null) ...[
                const SizedBox(width: 6),
                const Icon(
                  Icons.chevron_right_rounded,
                  color: ProfileStyle.secondary,
                  size: 20,
                ),
              ],
            ],
          ),
        ),
      ),
    );

    if (onTap == null) return content;
    return InkWell(onTap: onTap, child: content);
  }
}

/// A heading above a [ProfileGroupCard].
class ProfileSectionHeading extends StatelessWidget {
  final String text;

  const ProfileSectionHeading(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 18, 6, 8),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: ProfileStyle.heading,
      ),
    );
  }
}

/// A card-sized placeholder with a loader while a section loads.
class ProfileLoadingCard extends StatelessWidget {
  final double height;

  const ProfileLoadingCard({super.key, required this.height});

  @override
  Widget build(BuildContext context) {
    return ProfileCard(
      child: SizedBox(
        width: double.infinity,
        height: height,
        child: const Center(child: AppLoader(size: 24)),
      ),
    );
  }
}
