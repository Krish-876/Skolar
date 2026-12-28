import 'package:Skolar/core/rive/rive_file_cache.dart';
import 'package:Skolar/core/widgets/pause_when_hidden.dart';
import 'package:Skolar/features/profile/presentation/widgets/profile_list.dart';
import 'package:flutter/material.dart';
import 'package:rive/rive.dart' as rive;

const _asset = 'assets/animations/holiday_toggle_-_d5___challenge.riv';
const _stateMachineName = 'State Machine';

/// The file's three on/off inputs, one per switch. `Toggle-2` starts on in
/// the file, so every one is set off when the card loads.
const holidayToggleInputs = ['Toggle-1', 'Toggle-2', 'Toggle-3'];

/// Debug-only preview of the Holiday mode card: the three switches from
/// holiday_toggle_-_d5___challenge.riv side by side, to choose one. Tapping a switch only plays
/// its animation (the file's own tap areas flip its input); nothing is saved
/// and nothing else happens.
class HolidayModePreviewCard extends StatefulWidget {
  const HolidayModePreviewCard({super.key});

  @override
  State<HolidayModePreviewCard> createState() => _HolidayModePreviewCardState();
}

class _HolidayModePreviewCardState extends State<HolidayModePreviewCard> {
  // The widget controller (not a bare painter) restarts the animation after a
  // tap; a bare painter stays still once the switches have settled.
  rive.RiveWidgetController? _controller;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    if (riveEnabled) {
      _load();
    } else {
      _failed = true;
    }
  }

  Future<void> _load() async {
    try {
      final file = await decodedRiveFile(_asset);
      if (!mounted) return;
      final controller = rive.RiveWidgetController(
        file,
        artboardSelector: const rive.ArtboardDefault(),
        stateMachineSelector: const rive.StateMachineNamed(_stateMachineName),
      );
      for (final name in holidayToggleInputs) {
        // The file drives its switches with state machine inputs, which the
        // runtime marks deprecated in favour of data binding.
        // ignore: deprecated_member_use
        controller.stateMachine.boolean(name)?.value = false;
      }
      setState(() => _controller = controller);
    } catch (e) {
      debugPrint('Holiday toggle failed to load: $e');
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final artboard = _controller?.artboard;
    final ratio = artboard == null || artboard.height <= 0
        ? 2.0
        : artboard.width / artboard.height;

    // The settings card drawn in the Rive file is the card itself: no card
    // around it here.
    return Column(
      key: const Key('holiday-mode-preview-card'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_failed)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 6, vertical: 12),
            child: Text(
              'Switch animation unavailable',
              style: TextStyle(
                fontFamily: 'GoogleSans',
                color: ProfileStyle.secondary,
                fontSize: 13,
              ),
            ),
          )
        else if (artboard != null)
          AspectRatio(
            aspectRatio: ratio,
            child: LayoutBuilder(
              builder: (context, box) {
                // Artboard units to logical pixels: the artboard fills the box.
                final scale = box.maxWidth / artboard.width;
                return Stack(
                  children: [
                    Positioned.fill(
                      child: PauseWhenHidden(
                        child: rive.RiveWidget(
                          controller: _controller!,
                          hitTestBehavior: rive.RiveHitTestBehavior.opaque,
                        ),
                      ),
                    ),
                    for (final row in _rows)
                      Positioned(
                        left: _labelLeft * scale,
                        width: (_labelRight - _labelLeft) * scale,
                        top: (row.centerY - _rowHalfHeight) * scale,
                        height: _rowHalfHeight * 2 * scale,
                        // Taps go through to the switches underneath.
                        child: IgnorePointer(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              row.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ProfileStyle.rowLabel,
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
      ],
    );
  }
}

/// The labels written over the Rive card, whose own text is hidden. Positions
/// are in artboard units (the artboard is 728 x 324): each row's vertical
/// centre, and the space between the icons and the switches.
const _labelLeft = 96.0;
const _labelRight = 590.0;
const _rowHalfHeight = 40.0;
const _rows = [
  (label: 'I want to receive newsletters', centerY: 62.0),
  (label: 'Holiday mode', centerY: 160.0),
  (label: 'Show me on leaderboards', centerY: 261.0),
];
