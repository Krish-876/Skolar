import 'package:Skolar/core/widgets/pause_when_hidden.dart';
import 'package:dotlottie_loader/dotlottie_loader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lottie/lottie.dart' as lottie;

/// The clock animation beside "This week" on Profile. Tests override it with
/// a missing asset so the looping animation never keeps a test busy.
final profileClockAssetProvider = Provider<String>(
  (_) => 'assets/animations/clock_icon.lottie',
);

/// A looping white clock in place of the stopwatch icon. Shows the still
/// first frame when the device turns animations off, and the plain [fallback]
/// icon while the file loads or if it can't be loaded.
class ProfileClockIcon extends ConsumerWidget {
  const ProfileClockIcon({
    super.key,
    required this.size,
    required this.fallback,
  });

  final double size;
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final animate = !MediaQuery.disableAnimationsOf(context);
    return SizedBox.square(
      dimension: size,
      child: PauseWhenHidden(
        child: DotLottieLoader.fromAsset(
          ref.watch(profileClockAssetProvider),
          frameBuilder: (context, dotlottie) {
            if (dotlottie == null) return fallback;
            return lottie.Lottie.memory(
              dotlottie.animations.values.single,
              width: size,
              height: size,
              fit: BoxFit.contain,
              animate: animate,
              repeat: true,
              errorBuilder: (_, _, _) => fallback,
            );
          },
          errorBuilder: (_, _, _) => fallback,
        ),
      ),
    );
  }
}
