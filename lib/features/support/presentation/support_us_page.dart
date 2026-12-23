import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:rive/rive.dart' as rive;
import 'package:url_launcher/url_launcher.dart';

import 'package:Skolar/core/rive/rive_file_cache.dart';

/// The repo the page asks people to star. The QR opens it.
const String kSupportRepoUrl = 'https://github.com/Krish-876/Skolar';

/// What is written under the QR: the link without its scheme.
const String kSupportRepoLabel = 'github.com/Krish-876/Skolar';

/// Built from design/review.riv by tool/patch_support_us_riv.py, which writes
/// the texts ("Support us", "Star us on GitHub" and the link) and the QR.
const String kSupportAnimationAsset = 'assets/animations/support_us.riv';

/// The repo's QR, as drawn inside the animation (made once by
/// tool/generate_support_qr_test.dart; nothing is drawn at runtime).
const String kSupportQrAsset = 'assets/images/github_qr.png';

const String _stateMachine = 'State Machine 1';

/// How long after a tap on the open card a second tap still counts as a
/// double tap (Flutter's own double-tap window).
const Duration _doubleTapWindow = Duration(milliseconds: 300);

/// Opens a link in the phone's browser. Tests replace it.
@visibleForTesting
Future<bool> Function(Uri url) openInBrowser = (url) =>
    launchUrl(url, mode: LaunchMode.externalApplication);

/// Opens the repo in the browser, or says so if no browser could.
Future<void> openSupportRepo(BuildContext context) async {
  final opened = await openInBrowser(
    Uri.parse(kSupportRepoUrl),
  ).catchError((Object _) => false);
  if (opened || !context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(
      content: Text("Couldn't open the browser. Use Copy link instead."),
    ),
  );
}

// States, named after their animations, that the page watches.
const String _sheetOpen = 'Sheet';
const String _buttonIdle = 'Deactivated Button';

/// "Support us": a button that, tapped, opens a card with a QR for the repo,
/// "Star us on GitHub" above it and the link under it. Double-tapping the
/// card opens the repo in the browser; a single tap closes it.
///
/// The animation was made for a mouse: hovering lights the button up, and a
/// press while lit opens the card. Phones can't hover, so the page keeps the
/// button lit and turns each tap into that press, instead of leaving it to
/// the file's mouse listeners.
///
/// If Rive can't run, the same content is shown without the animation.
class SupportUsPage extends StatefulWidget {
  const SupportUsPage({super.key});

  @override
  State<SupportUsPage> createState() => _SupportUsPageState();
}

class _SupportUsPageState extends State<SupportUsPage> {
  rive.File? _file;
  rive.Artboard? _artboard;
  rive.StateMachinePainter? _painter;
  rive.CallbackHandler? _stateHandler;
  rive.BooleanInput? _pointerIn;
  rive.TriggerInput? _close;
  bool _failed = false;

  /// The state the animation is in, as its animation's name.
  String? _state;
  DateTime? _pressedAt;

  /// A tap on the open card closes it once no second tap follows.
  Timer? _closeAfterTap;

  /// The card is open: shows the copy-link button under the animation.
  final _cardOpen = ValueNotifier<bool>(false);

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
      final bytes = await rootBundle.load(kSupportAnimationAsset);
      final file = await rive.File.decode(
        bytes.buffer.asUint8List(),
        riveFactory: rive.Factory.rive,
      );
      if (file == null) throw StateError('Could not decode the animation.');
      if (!mounted) {
        file.dispose();
        return;
      }
      final artboard = file.defaultArtboard();
      if (artboard == null) {
        file.dispose();
        throw StateError('The animation has no artboard.');
      }
      setState(() {
        _file = file;
        _artboard = artboard;
        _painter = rive.StateMachinePainter(
          stateMachineName: _stateMachine,
          fit: rive.Fit.contain,
          // Taps are handled below, not by the file's mouse listeners.
          hitTestBehavior: rive.RiveHitTestBehavior.none,
          withStateMachine: _attach,
        );
      });
    } catch (e) {
      debugPrint('Support animation failed to load: $e');
      if (mounted) setState(() => _failed = true);
    }
  }

  void _attach(rive.StateMachine machine) {
    // Inputs and the state callback are deprecated in rive 0.14 in favour of
    // data binding, but this file is driven by inputs and has no view model.
    // ignore: deprecated_member_use
    final hover = machine.boolean('Hover');
    // ignore: deprecated_member_use
    _pointerIn = machine.boolean('PointerIn');
    // ignore: deprecated_member_use
    _close = machine.trigger('Trigger 1');
    // ignore: deprecated_member_use, invalid_use_of_internal_member
    _stateHandler = machine.onStateChanged(_onState);
    hover?.value = true; // lit, ready for a tap
  }

  void _onState(String name) {
    // Called from inside the Rive advance, so hop out of it first.
    scheduleMicrotask(() {
      if (!mounted) return;
      _state = name;
      if (kDebugMode) debugPrint('Support animation: $name');
      if (name == _sheetOpen) _cardOpen.value = true;
      if (name == _buttonIdle) _cardOpen.value = false;
    });
  }

  void _onPointerDown(PointerDownEvent _) {
    if (_cardOpen.value || _state == _sheetOpen) {
      if (_closeAfterTap?.isActive ?? false) {
        // Second tap: a double tap opens the repo and leaves the card open.
        _closeAfterTap!.cancel();
        _closeAfterTap = null;
        openSupportRepo(context);
      } else {
        _closeAfterTap = Timer(_doubleTapWindow, _closeCard);
      }
      return;
    }
    // Pressed even if the button is still lighting up: the machine opens the
    // card as soon as it is lit while the press is held.
    _pointerIn?.value = true;
    _pressedAt = DateTime.now();
  }

  void _closeCard() {
    if (!mounted) return;
    _close?.fire();
    _cardOpen.value = false;
  }

  void _onPointerUp(PointerEvent _) {
    final pressedAt = _pressedAt;
    if (pressedAt == null) return;
    _pressedAt = null;
    // A quick tap still holds the press long enough for the machine to see.
    const minPress = Duration(milliseconds: 120);
    final held = DateTime.now().difference(pressedAt);
    Future.delayed(held >= minPress ? Duration.zero : minPress - held, () {
      if (mounted) _pointerIn?.value = false;
    });
  }

  @override
  void dispose() {
    _closeAfterTap?.cancel();
    _stateHandler?.dispose();
    _painter?.dispose();
    _artboard?.dispose();
    _file?.dispose();
    _cardOpen.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Widget body;
    if (_artboard != null) {
      body = Column(
        children: [
          Expanded(
            child: Listener(
              // The animation itself takes no taps (hit testing "none"), so
              // this area must catch them; otherwise no tap ever arrives.
              behavior: HitTestBehavior.opaque,
              onPointerDown: _onPointerDown,
              onPointerUp: _onPointerUp,
              onPointerCancel: _onPointerUp,
              child: RepaintBoundary(
                child: rive.RiveArtboardWidget(
                  key: const Key('support_animation'),
                  artboard: _artboard!,
                  painter: _painter!,
                ),
              ),
            ),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: _cardOpen,
            builder: (context, open, _) => AnimatedOpacity(
              opacity: open ? 1 : 0,
              duration: const Duration(milliseconds: 300),
              child: IgnorePointer(
                ignoring: !open,
                child: const Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [_DoubleTapHint(), _CopyLinkButton()],
                ),
              ),
            ),
          ),
        ],
      );
    } else if (_failed) {
      body = const _PlainSupportCard();
    } else {
      body = const SizedBox.expand(); // decoding, a moment
    }
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text(
          'Support us',
          style: TextStyle(fontFamily: 'GoogleSans', fontSize: 18),
        ),
      ),
      body: SafeArea(child: body),
    );
  }
}

/// Tells people the card opens the repo when double-tapped.
class _DoubleTapHint extends StatelessWidget {
  const _DoubleTapHint();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.only(top: 4),
      child: Text(
        'Double-tap the card to open it on GitHub',
        key: Key('double_tap_hint'),
        textAlign: TextAlign.center,
        style: TextStyle(
          fontFamily: 'GoogleSans',
          fontSize: 13,
          color: Colors.white54,
        ),
      ),
    );
  }
}

/// Copies the repo link: on the phone itself the QR can't be scanned.
class _CopyLinkButton extends StatelessWidget {
  const _CopyLinkButton();

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      key: const Key('copy_repo_link'),
      onPressed: () async {
        await Clipboard.setData(const ClipboardData(text: kSupportRepoUrl));
        if (!context.mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Link copied')));
      },
      icon: const Icon(Icons.copy_rounded, size: 18),
      label: const Text(
        'Copy link',
        style: TextStyle(fontFamily: 'GoogleSans', fontSize: 14),
      ),
      style: TextButton.styleFrom(foregroundColor: const Color(0xFFFFB46B)),
    );
  }
}

/// The page without the animation: the button, then the card's content.
class _PlainSupportCard extends StatefulWidget {
  const _PlainSupportCard();

  @override
  State<_PlainSupportCard> createState() => _PlainSupportCardState();
}

class _PlainSupportCardState extends State<_PlainSupportCard> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    const text = TextStyle(fontFamily: 'GoogleSans', color: Colors.white);
    return Center(
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        child: _open
            ? Column(
                key: const ValueKey('card'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Only the card itself takes double taps, so the copy
                  // button under it answers at once.
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _open = false),
                    onDoubleTap: () => openSupportRepo(context),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Star us on GitHub',
                          style: text.copyWith(
                            fontSize: 18,
                            color: const Color(0xFFE08A5B),
                          ),
                        ),
                        const SizedBox(height: 24),
                        Image.asset(
                          kSupportQrAsset,
                          key: const Key('support_qr'),
                          width: 200,
                          height: 200,
                          filterQuality: FilterQuality.medium,
                        ),
                        const SizedBox(height: 24),
                        Text(
                          kSupportRepoLabel,
                          style: text.copyWith(
                            fontSize: 14,
                            color: Colors.white70,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  const _DoubleTapHint(),
                  const _CopyLinkButton(),
                ],
              )
            : FilledButton(
                key: const ValueKey('button'),
                onPressed: () => setState(() => _open = true),
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF565656),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 32,
                    vertical: 16,
                  ),
                ),
                child: Text('Support us', style: text.copyWith(fontSize: 16)),
              ),
      ),
    );
  }
}
