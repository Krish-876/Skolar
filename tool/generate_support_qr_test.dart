// Writes assets/images/github_qr.png: the QR for the repo on the "Support us"
// page, in the animation's style. Run it again only if the link changes:
//
//   flutter test tool/generate_support_qr_test.dart
//   python tool/patch_support_us_riv.py   (puts it into support_us.riv)
//
// It is a "test" only so that it can use Flutter's canvas to draw the PNG.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr/qr.dart';

const String repoUrl = 'https://github.com/Krish-876/Skolar';
const String output = 'assets/images/github_qr.png';

/// The size the animation draws its QR picture at.
const int size = 227;

const _orange = Color(0xFFFFA73D);
const _pink = Color(0xFFF7B7C6);
const _finderRing = Color(0xFFFFC48E);
const _finderCore = Color(0xFFFFA94D);

/// Rounded dots fading from orange to pink, rounded finder squares, on a
/// transparent background: light on dark, like the QR the design came with.
/// Rounder finders or smaller dots stop it scanning (checked by decoding it).
void paintQr(Canvas canvas, double side, QrImage qr) {
  final n = qr.moduleCount;
  final m = side / n;
  final dots = Paint()
    ..shader = ui.Gradient.linear(Offset.zero, Offset(side, 0), [
      _orange,
      _pink,
    ]);
  bool inFinder(int r, int c) =>
      (r < 7 && c < 7) || (r < 7 && c >= n - 7) || (r >= n - 7 && c < 7);
  for (var r = 0; r < n; r++) {
    for (var c = 0; c < n; c++) {
      if (inFinder(r, c) || !qr.isDark(r, c)) continue;
      canvas.drawCircle(Offset((c + 0.5) * m, (r + 0.5) * m), m * 0.46, dots);
    }
  }
  final ring = Paint()
    ..color = _finderRing
    ..style = PaintingStyle.stroke
    ..strokeWidth = m;
  final core = Paint()..color = _finderCore;
  for (final (r, c) in [(0, 0), (0, n - 7), (n - 7, 0)]) {
    final x = c * m, y = r * m;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(x + m / 2, y + m / 2, m * 6, m * 6),
        Radius.circular(m * 1.2),
      ),
      ring,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(x + m * 2, y + m * 2, m * 3, m * 3),
        Radius.circular(m * 0.6),
      ),
      core,
    );
  }
}

void main() {
  test('write the Support us QR', () async {
    final qr = QrImage(
      QrCode(
        payload: QrPayload.fromString(repoUrl),
        errorCorrectLevel: QrErrorCorrectLevel.medium,
      ),
    );
    final recorder = ui.PictureRecorder();
    paintQr(Canvas(recorder), size.toDouble(), qr);
    final image = await recorder.endRecording().toImage(size, size);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    File(output).writeAsBytesSync(png!.buffer.asUint8List());
    // ignore: avoid_print
    print('wrote $output: ${qr.moduleCount}x${qr.moduleCount} modules');
  });
}
