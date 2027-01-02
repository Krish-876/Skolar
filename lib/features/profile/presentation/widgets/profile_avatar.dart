import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/shared/components/framed_avatar.dart';
import 'package:Skolar/shared/models/user_model.dart';
import 'package:flutter/material.dart';

/// The student's round avatar: their saved avatar, or their initial on the
/// brand gradient when they have none.
class ProfileAvatar extends StatelessWidget {
  final UserModel user;
  final double size;

  const ProfileAvatar({super.key, required this.user, this.size = 56});

  @override
  Widget build(BuildContext context) {
    final avatar = user.avatarData;
    final hasAvatar = avatar != null && avatar.trim().isNotEmpty;
    final initial = user.name.isNotEmpty ? user.name[0].toUpperCase() : 'S';

    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppTheme.primary, AppTheme.accentPurpleDark],
        ),
      ),
      alignment: Alignment.center,
      child: hasAvatar
          ? FramedAvatar(
              size: size,
              backgroundColor: Colors.transparent,
              svgString: avatar,
            )
          : Text(
              initial,
              style: TextStyle(
                fontFamily: 'GoogleSans',
                color: AppTheme.white,
                fontSize: size * 0.38,
                fontWeight: FontWeight.bold,
              ),
            ),
    );
  }
}

/// "Hyderabad Campus", "Goa Campus" or "Pilani Campus" for [college].
String formatCampus(String college) {
  final lc = college.toLowerCase();
  if (lc.contains('hyderabad') || lc == 'bphc') return 'Hyderabad Campus';
  if (lc.contains('goa') || lc == 'bpgc') return 'Goa Campus';
  return 'Pilani Campus';
}
