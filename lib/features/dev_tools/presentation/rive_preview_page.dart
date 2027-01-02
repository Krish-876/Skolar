import 'package:flutter/material.dart';
import 'package:rive/rive.dart' as rive;
import 'package:Skolar/core/rive/rive_file_cache.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/app_loader.dart';

/// Developer-only preview page for trying out uploaded `.riv` files.
/// Registered only in debug builds (see `app_routes.dart`).
class RivePreviewPage extends StatelessWidget {
  const RivePreviewPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.pureBlack,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: const Text(
          'Rive Preview',
          style: TextStyle(
            fontFamily: 'GoogleSans',
            color: AppTheme.textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        physics: const BouncingScrollPhysics(),
        children: const [
          _RiveCard(
            title: '26128-48817-blur-preview.riv',
            assetPath: 'assets/animations/blur_preview.riv',
            height: 260,
          ),
          SizedBox(height: 16),
          _RiveCard(
            title: 'holiday_toggle_-_d5___challenge.riv',
            subtitle: 'Tap to interact if it has a state machine',
            assetPath: 'assets/animations/holiday_toggle_-_d5___challenge.riv',
            height: 300,
          ),
        ],
      ),
    );
  }
}

class _RiveCard extends StatefulWidget {
  final String title;
  final String? subtitle;
  final String assetPath;
  final double height;

  const _RiveCard({
    required this.title,
    this.subtitle,
    required this.assetPath,
    required this.height,
  });

  @override
  State<_RiveCard> createState() => _RiveCardState();
}

class _RiveCardState extends State<_RiveCard> {
  rive.Artboard? _artboard;
  rive.StateMachinePainter? _painter;
  String? _info;
  String? _contents;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final file = await decodedRiveFile(widget.assetPath);
      if (!mounted) return;
      final contents = _describe(file);
      debugPrint('Rive contents of ${widget.assetPath}:\n$contents');
      setState(() => _contents = contents);
      final artboard = file.defaultArtboard();
      if (artboard == null) {
        throw StateError('No default artboard in ${widget.assetPath}');
      }
      final painter = rive.StateMachinePainter(
        fit: rive.Fit.contain,
        hitTestBehavior: rive.RiveHitTestBehavior.opaque,
        withStateMachine: (sm) {
          final info =
              'State machine: ${sm.name} · '
              'Artboard: ${artboard.width.round()}×${artboard.height.round()}';
          // Called synchronously during build; defer updating state.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() => _info = info);
          });
        },
      );
      setState(() {
        _artboard = artboard;
        _painter = painter;
        _info ??=
            'Artboard: ${artboard.width.round()}×${artboard.height.round()}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  @override
  void dispose() {
    _painter?.dispose();
    _artboard?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.title,
              style: const TextStyle(
                fontFamily: 'GoogleSans',
                color: AppTheme.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (widget.subtitle != null) ...[
              const SizedBox(height: 2),
              Text(
                widget.subtitle!,
                style: const TextStyle(
                  fontFamily: 'GoogleSans',
                  color: AppTheme.textMuted,
                  fontSize: 12,
                ),
              ),
            ],
            if (_contents != null) ...[
              const SizedBox(height: 4),
              SelectableText(
                _contents!,
                style: const TextStyle(
                  fontFamily: 'GoogleSans',
                  color: AppTheme.textMuted,
                  fontSize: 11,
                ),
              ),
            ],
            if (_info != null) ...[
              const SizedBox(height: 4),
              Text(
                _info!,
                style: const TextStyle(
                  fontFamily: 'GoogleSans',
                  color: AppTheme.accent,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              height: widget.height,
              decoration: BoxDecoration(
                color: AppTheme.pureBlack,
                borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              ),
              clipBehavior: Clip.antiAlias,
              child: _error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          'Failed to load:\n$_error',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontFamily: 'GoogleSans',
                            color: AppTheme.alertRed,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    )
                  : _artboard == null
                  ? const Center(child: AppLoader(size: 36))
                  : rive.RiveArtboardWidget(
                      artboard: _artboard!,
                      painter: _painter!,
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Every artboard of [file] with its state machines and their inputs, and the
/// file's view models with their properties, one per line.
String _describe(rive.File file) {
  final lines = <String>[];
  for (var i = 0; i < 50; i++) {
    final artboard = file.artboardAt(i);
    if (artboard == null) break;
    lines.add('Artboard "${artboard.name}"');
    for (var j = 0; j < artboard.stateMachineCount(); j++) {
      final sm = artboard.stateMachineAt(j);
      if (sm == null) continue;
      // Inputs are deprecated in favour of data binding, but older files still use them.
      // ignore: deprecated_member_use
      final inputs = sm.inputs
          .map(
            (input) =>
                '${input.name} (${switch (input) {
                  rive.BooleanInput() => 'boolean',
                  rive.NumberInput() => 'number',
                  rive.TriggerInput() => 'trigger',
                  _ => 'other',
                }})',
          )
          .join(', ');
      lines.add(
        '  State machine "${sm.name}": ${inputs.isEmpty ? 'no inputs' : inputs}',
      );
      sm.dispose();
    }
    artboard.dispose();
  }
  for (var i = 0; i < file.viewModelCount; i++) {
    final vm = file.viewModelByIndex(i);
    if (vm == null) continue;
    final props = vm.properties
        .map((p) => '${p.name} (${p.type.name})')
        .join(', ');
    lines.add(
      'View model "${vm.name}": ${props.isEmpty ? 'no properties' : props}',
    );
  }
  return lines.isEmpty ? 'No artboards' : lines.join('\n');
}
