import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

class _IdComposeReq {
  const _IdComposeReq({
    required this.frontBytes,
    required this.backBytes,
    required this.showCutGuides,
    required this.jpegQuality,
  });

  final Uint8List frontBytes;
  final Uint8List backBytes;
  final bool showCutGuides;
  final int jpegQuality;
}

/// Composes front & back ID card scans onto a standard 1:1 physical-scale A4 sheet.
///
/// Physical reference:
/// - Standard A4 paper: 210mm x 297mm -> 1654 x 2339 px at 200 DPI
/// - Standard ID card (ISO/IEC 7810 ID-1 / China Resident ID): 85.6mm x 54.0mm
///   -> 674 x 425 px at 200 DPI (exact 1:1 print scale when printed at 100% A4).
class IdCardComposer {
  const IdCardComposer._();

  static const int a4Width = 1654;
  static const int a4Height = 2339;
  static const int cardWidth = 674;
  static const int cardHeight = 425;

  static Future<Uint8List> composeA4Sheet({
    required Uint8List frontBytes,
    required Uint8List backBytes,
    bool showCutGuides = true,
    int jpegQuality = 93,
  }) =>
      compute(
        _composeA4SheetSync,
        _IdComposeReq(
          frontBytes: frontBytes,
          backBytes: backBytes,
          showCutGuides: showCutGuides,
          jpegQuality: jpegQuality,
        ),
      );
}

Uint8List _composeA4SheetSync(_IdComposeReq req) {
  final front = img.decodeImage(req.frontBytes);
  final back = img.decodeImage(req.backBytes);

  final canvas = img.Image(
    width: IdCardComposer.a4Width,
    height: IdCardComposer.a4Height,
  );
  img.fill(canvas, color: img.ColorRgb8(255, 255, 255));

  final cardX = (IdCardComposer.a4Width - IdCardComposer.cardWidth) ~/ 2;
  const frontY = 470;
  const backY = 1230;

  if (front != null) {
    final normalizedFront = _ensureLandscape(front);
    final resized = img.copyResize(
      normalizedFront,
      width: IdCardComposer.cardWidth,
      height: IdCardComposer.cardHeight,
      interpolation: img.Interpolation.cubic,
    );
    img.compositeImage(canvas, resized, dstX: cardX, dstY: frontY);
    if (req.showCutGuides) {
      _drawCardFrame(
        canvas,
        cardX,
        frontY,
        IdCardComposer.cardWidth,
        IdCardComposer.cardHeight,
      );
    }
  }

  if (back != null) {
    final normalizedBack = _ensureLandscape(back);
    final resized = img.copyResize(
      normalizedBack,
      width: IdCardComposer.cardWidth,
      height: IdCardComposer.cardHeight,
      interpolation: img.Interpolation.cubic,
    );
    img.compositeImage(canvas, resized, dstX: cardX, dstY: backY);
    if (req.showCutGuides) {
      _drawCardFrame(
        canvas,
        cardX,
        backY,
        IdCardComposer.cardWidth,
        IdCardComposer.cardHeight,
      );
    }
  }

  return Uint8List.fromList(img.encodeJpg(canvas, quality: req.jpegQuality));
}

img.Image _ensureLandscape(img.Image src) {
  if (src.height > src.width) {
    return img.copyRotate(src, angle: 90);
  }
  return src;
}

void _drawCardFrame(img.Image canvas, int x, int y, int w, int h) {
  final border = img.ColorRgb8(210, 216, 224);
  img.drawRect(
    canvas,
    x1: x - 1,
    y1: y - 1,
    x2: x + w,
    y2: y + h,
    color: border,
    thickness: 2,
  );

  // Subtle corner crop marks outside the card.
  final tick = img.ColorRgb8(148, 163, 184);
  const gap = 14;
  const len = 26;

  // Top-left
  img.drawLine(canvas, x1: x - gap - len, y1: y, x2: x - gap, y2: y, color: tick, thickness: 2);
  img.drawLine(canvas, x1: x, y1: y - gap - len, x2: x, y2: y - gap, color: tick, thickness: 2);
  // Top-right
  img.drawLine(canvas, x1: x + w + gap, y1: y, x2: x + w + gap + len, y2: y, color: tick, thickness: 2);
  img.drawLine(canvas, x1: x + w, y1: y - gap - len, x2: x + w, y2: y - gap, color: tick, thickness: 2);
  // Bottom-left
  img.drawLine(canvas, x1: x - gap - len, y1: y + h, x2: x - gap, y2: y + h, color: tick, thickness: 2);
  img.drawLine(canvas, x1: x, y1: y + h + gap, x2: x, y2: y + h + gap + len, color: tick, thickness: 2);
  // Bottom-right
  img.drawLine(canvas, x1: x + w + gap, y1: y + h, x2: x + w + gap + len, y2: y + h, color: tick, thickness: 2);
  img.drawLine(canvas, x1: x + w, y1: y + h + gap, x2: x + w, y2: y + h + gap + len, color: tick, thickness: 2);
}
