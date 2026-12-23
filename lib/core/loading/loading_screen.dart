import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/app_loader.dart';

/// A whole screen with nothing but the app's loading animation: no app bar,
/// no buttons. For a page whose content hasn't arrived yet, so its buttons
/// don't show up before the page they belong to.
class LoadingScreen extends StatelessWidget {
  const LoadingScreen({super.key, this.message});

  /// An optional line under the animation.
  final String? message;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.background,
      body: FullPageLoader(message: message),
    );
  }
}

extension FirstLoad on AsyncValue<Object?> {
  /// Still waiting for the first result: no data and no error yet. A refresh
  /// of data already on screen is not a first load, so the page stays up.
  bool get isFirstLoad => !hasValue && !hasError;
}
