import 'package:Skolar/core/rive/rive_file_cache.dart';
import 'package:Skolar/core/widgets/pause_when_hidden.dart';
import 'package:Skolar/features/profile/presentation/widgets/profile_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:rive/rive.dart' as rive;

import '../../data/holiday_repository.dart';
import '../../domain/holiday.dart';
import '../providers/holiday_providers.dart';
import 'holiday_sheet.dart';

const _asset = 'assets/animations/holiday_toggle_-_d5___challenge.riv';
const _stateMachineName = 'State Machine';

/// The file's switch for its middle row, the only one shown.
const holidayToggleInput = 'Toggle-2';

/// The file's other switches, kept off (their rows are cropped away).
const _hiddenToggleInputs = ['Toggle-1', 'Toggle-3'];

/// The Holiday mode switch. On opens the holiday sheet (closing it leaves the
/// switch off); off asks first. Each change is saved, then the week is
/// replanned. The switch shows what is saved, never what is being saved.
class HolidayModeCard extends ConsumerStatefulWidget {
  const HolidayModeCard({super.key});

  @override
  ConsumerState<HolidayModeCard> createState() => _HolidayModeCardState();
}

class _HolidayModeCardState extends ConsumerState<HolidayModeCard> {
  // The widget controller (not a bare painter) restarts the animation when
  // an input changes; a bare painter stays still once the switch settles.
  rive.RiveWidgetController? _controller;
  bool _riveFailed = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (riveEnabled) {
      _load();
    } else {
      _riveFailed = true;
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
      for (final name in [..._hiddenToggleInputs, holidayToggleInput]) {
        _setInput(controller, name, false);
      }
      setState(() => _controller = controller);
    } catch (e) {
      debugPrint('Holiday toggle failed to load: $e');
      if (mounted) setState(() => _riveFailed = true);
    }
  }

  static void _setInput(
    rive.RiveWidgetController controller,
    String name,
    bool value,
  ) {
    // The file drives its switches with state machine inputs, which the
    // runtime marks deprecated in favour of data binding.
    // ignore: deprecated_member_use
    final input = controller.stateMachine.boolean(name);
    if (input != null && input.value != value) input.value = value;
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _toggle(bool isOn) async {
    if (_busy) return;
    if (!isOn) {
      final choice = await showHolidaySheet(context);
      if (choice == null || !mounted) return;
      await _run(() => ref.read(holidayActionsProvider).start(choice));
    } else {
      if (!await _confirmTurnOff() || !mounted) return;
      await _run(() => ref.read(holidayActionsProvider).end());
    }
  }

  Future<bool> _confirmTurnOff() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Turn off holiday mode?'),
        content: const Text(
          'Nova plans your college work again from today, and today counts '
          'as a normal day for your streak.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: const Key('holiday-confirm-off'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Turn off'),
          ),
        ],
      ),
    );
    return yes ?? false;
  }

  Future<void> _run(Future<HolidayChangeResult> Function() change) async {
    setState(() => _busy = true);
    String message;
    try {
      message = (await change()).message;
    } on HolidayException catch (e) {
      // Nothing changed here; another device may have changed it.
      ref.invalidate(currentHolidayProvider);
      message = e.message;
    } catch (e) {
      debugPrint('Holiday change failed: $e');
      ref.invalidate(currentHolidayProvider);
      message = 'Something went wrong. Please try again.';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final holidayAsync = ref.watch(currentHolidayProvider);
    final holiday = holidayAsync.valueOrNull;
    final isOn = holiday?.isOn ?? false;
    final ready = holidayAsync.hasValue && !holidayAsync.isLoading && !_busy;
    final controller = _controller;
    if (controller != null) _setInput(controller, holidayToggleInput, isOn);

    final Widget toggle;
    if (holidayAsync.hasError && !holidayAsync.hasValue) {
      toggle = ProfileCard(
        child: Padding(
          key: const Key('holiday-load-error'),
          padding: const EdgeInsets.fromLTRB(18, 6, 8, 6),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  "Couldn't load holiday mode",
                  style: ProfileStyle.rowLabel,
                ),
              ),
              TextButton(
                onPressed: () => ref.invalidate(currentHolidayProvider),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    } else if (_riveFailed || controller == null) {
      toggle = _PlainSwitch(
        isOn: isOn,
        enabled: ready,
        onTap: () => _toggle(isOn),
      );
    } else {
      toggle = _RiveSwitch(
        controller: controller,
        isOn: isOn,
        enabled: ready,
        onTap: () => _toggle(isOn),
      );
    }

    return Column(
      key: const Key('holiday-mode-card'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        toggle,
        if (isOn && holiday != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 8, 6, 0),
            child: Text(
              _status(holiday),
              key: const Key('holiday-status'),
              style: const TextStyle(
                fontFamily: 'GoogleSans',
                color: ProfileStyle.secondary,
                fontSize: 13,
              ),
            ),
          ),
      ],
    );
  }

  static String _status(Holiday h) {
    final since = DateFormat('d MMM').format(h.startedOn);
    final minutes = h.prepMinutesPerWeek;
    final plan = h.keepPrep && minutes != null
        ? 'prepping ${minutes ~/ 60} h a week'
        : 'nothing planned';
    return 'On since $since · $plan';
  }
}

/// When Rive is off (tests) or the file failed to load.
class _PlainSwitch extends StatelessWidget {
  final bool isOn;
  final bool enabled;
  final VoidCallback onTap;

  const _PlainSwitch({
    required this.isOn,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ProfileCard(
      child: SwitchListTile.adaptive(
        key: const Key('holiday-switch'),
        value: isOn,
        onChanged: enabled ? (_) => onTap() : null,
        secondary: const Icon(
          Icons.beach_access_outlined,
          color: ProfileStyle.text,
        ),
        title: const Text('Holiday mode', style: ProfileStyle.rowLabel),
      ),
    );
  }
}

/// The middle row of the Rive card (the Holiday mode switch), cropped out of
/// the artboard. Taps are handled here, not by the file's own tap areas, so
/// the switch only moves once a change is saved.
class _RiveSwitch extends StatelessWidget {
  final rive.RiveWidgetController controller;
  final bool isOn;
  final bool enabled;
  final VoidCallback onTap;

  const _RiveSwitch({
    required this.controller,
    required this.isOn,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final artboard = controller.artboard;
    final width = artboard.width > 0 ? artboard.width : _artboardWidth;
    final height = artboard.height > 0 ? artboard.height : _artboardHeight;
    return Semantics(
      button: true,
      toggled: isOn,
      enabled: enabled,
      label: 'Holiday mode',
      excludeSemantics: true,
      child: GestureDetector(
        key: const Key('holiday-switch'),
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        child: AspectRatio(
          aspectRatio: width / _bandHeight,
          child: LayoutBuilder(
            builder: (context, box) {
              // Artboard units to logical pixels: the artboard's width fills
              // the box.
              final scale = box.maxWidth / width;
              return AnimatedOpacity(
                // Dimmed while loading or saving.
                opacity: enabled ? 1 : 0.6,
                duration: const Duration(milliseconds: 150),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(ProfileStyle.radius),
                  child: Stack(
                    clipBehavior: Clip.hardEdge,
                    children: [
                      Positioned(
                        left: 0,
                        top: -_bandTop * scale,
                        width: box.maxWidth,
                        height: height * scale,
                        child: IgnorePointer(
                          child: PauseWhenHidden(
                            child: rive.RiveWidget(controller: controller),
                          ),
                        ),
                      ),
                      Positioned(
                        left: _labelLeft * scale,
                        width: (_labelRight - _labelLeft) * scale,
                        top: 0,
                        bottom: 0,
                        child: const IgnorePointer(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              'Holiday mode',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ProfileStyle.rowLabel,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// The artboard is 728 x 324 with three rows centred at 62, 160 and 261; the
/// middle one is shown, 100 units tall. The label is written over the file's
/// hidden text, between the icon and the switch.
const _artboardWidth = 728.0;
const _artboardHeight = 324.0;
const _bandTop = 110.0;
const _bandHeight = 100.0;
const _labelLeft = 96.0;
const _labelRight = 590.0;
