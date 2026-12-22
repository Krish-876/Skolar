import 'package:flutter/material.dart';

import 'package:Skolar/core/widgets/error_view.dart';

/// Developer-only preview of the 404 error page. Debug builds only (see the
/// router).
class NotFoundAnimationPage extends StatelessWidget {
  const NotFoundAnimationPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const ErrorView(
      code: '404',
      title: 'Page not found',
      message: "This page has flown away or doesn't exist.",
    );
  }
}
