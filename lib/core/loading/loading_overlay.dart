import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:Skolar/core/widgets/app_loader.dart';
import 'loading_provider.dart';

/// Covers the whole app with the loading animation while [loadingProvider] is
/// on, and blocks going back meanwhile.
class LoadingOverlay extends ConsumerWidget {
  final Widget child;
  const LoadingOverlay({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isLoading = ref.watch(loadingProvider);

    return PopScope(
      canPop: !isLoading,
      child: Stack(
        clipBehavior: Clip.hardEdge,
        children: [
          child,
          if (isLoading)
            const Positioned.fill(
              child: ColoredBox(
                color: Color(0xAA000000),
                child: Center(child: AppLoader(size: 160)),
              ),
            ),
        ],
      ),
    );
  }
}
