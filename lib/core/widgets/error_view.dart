import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:rive/rive.dart' as rive;

import 'package:Skolar/core/routing/app_routes.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart';

const String kErrorBirdAsset = 'assets/animations/404bird.riv';

/// The app's full-page error template: the bird animation, a large error
/// number, a title, a message and a "Go back" button, centred as one stack.
class ErrorView extends StatefulWidget {
  const ErrorView({
    super.key,
    required this.code,
    required this.title,
    required this.message,
    this.onGoBack,
    this.onRetry,
    this.bottomInset = 0,
    this.assetPath = kErrorBirdAsset,
    this.bundle,
  });

  /// The large number, such as "404" or "503".
  final String code;
  final String title;
  final String message;

  /// Defaults to the previous page, or the dashboard if there is none.
  final VoidCallback? onGoBack;

  /// Shows a "Retry" link under the button when given.
  final VoidCallback? onRetry;

  /// Room to leave for anything drawn over the bottom, such as the nav dock.
  final double bottomInset;

  final String assetPath;
  final AssetBundle? bundle;

  @override
  State<ErrorView> createState() => _ErrorViewState();
}

class _ErrorViewState extends State<ErrorView> {
  rive.File? _file;
  rive.Artboard? _artboard;
  rive.StateMachinePainter? _painter;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await (widget.bundle ?? rootBundle).load(widget.assetPath);
      final file = await rive.File.decode(
        bytes.buffer.asUint8List(),
        riveFactory: rive.Factory.rive,
      );
      if (file == null) {
        throw StateError('Could not decode "${widget.assetPath}".');
      }
      if (!mounted) {
        file.dispose();
        return;
      }
      final artboard = file.defaultArtboard();
      if (artboard == null) {
        file.dispose();
        throw StateError('"${widget.assetPath}" has no default artboard.');
      }
      setState(() {
        _file = file;
        _artboard = artboard;
        _painter = rive.StateMachinePainter(fit: rive.Fit.contain);
      });
    } catch (e) {
      debugPrint('Error animation failed to load: $e');
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _painter?.dispose();
    _artboard?.dispose();
    _file?.dispose();
    super.dispose();
  }

  void _goBack() {
    if (widget.onGoBack != null) return widget.onGoBack!();
    context.canPop() ? context.pop() : context.go(AppRoutes.dashboard);
  }

  /// The error text must stay readable, so a failed bird just leaves a gap.
  Widget _bird() {
    if (_failed || _artboard == null) return const SizedBox.shrink();
    return rive.RiveArtboardWidget(artboard: _artboard!, painter: _painter!);
  }

  @override
  Widget build(BuildContext context) {
    // Padded equally top and bottom, so covering the bottom never moves the
    // centre.
    final vertical = math.max(32.0, widget.bottomInset);
    return Scaffold(
      backgroundColor: AppTheme.background,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            // The bird gives up height first on a short screen.
            final room = constraints.maxHeight - 2 * vertical - 354;
            final birdWidth = (room * 366 / 308).clamp(120.0, 240.0);
            // Scrolls only if large text leaves too little room.
            return Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: 32,
                  vertical: vertical,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: birdWidth,
                      height: birdWidth * 308 / 366,
                      // Lowered towards the number, and moved right because the
                      // bird is drawn left of centre in the file.
                      child: FractionalTranslation(
                        translation: const Offset(20 / 366, 0.1),
                        child: _bird(),
                      ),
                    ),
                    Text(
                      widget.code,
                      style: const TextStyle(
                        fontFamily: 'GoogleSans',
                        fontSize: 96,
                        fontWeight: FontWeight.w800,
                        height: 1.1,
                        color: AppTheme.onBackground,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      widget.title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'GoogleSans',
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.onBackground,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      widget.message,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'GoogleSans',
                        fontSize: 13,
                        color: AppTheme.onBackground2,
                      ),
                    ),
                    const SizedBox(height: 32),
                    ChunkyButton(label: 'Go back', height: 56, onTap: _goBack),
                    if (widget.onRetry != null) ...[
                      const SizedBox(height: 16),
                      TextButton(
                        onPressed: widget.onRetry,
                        child: const Text(
                          'Retry',
                          style: TextStyle(
                            fontFamily: 'GoogleSans',
                            color: AppTheme.onBackground2,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
