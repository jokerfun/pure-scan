import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../engine/homography.dart';
import '../models/scan_quad.dart';

/// Generates realistic, tilted, shadowed synthetic document photos purely in code
/// so users and testers can immediately verify edge detection, perspective deskew,
/// shadow removal, ID card A4 composition, and custom Chinese watermarks without
/// needing a physical camera.
class SampleScanGenerator {
  const SampleScanGenerator._();

  /// Creates a synthetic crooked paper document with a realistic diagonal lamp
  /// shadow, crisp printed lines, table boxes, and a red company stamp resting
  /// on a warm dark wooden desk.
  static Future<Uint8List> generateCrookedDocumentSample() =>
      compute(_generateCrookedDocumentSync, 0);

  /// Creates a pair of synthetic tilted ID card photos (Front & Back) for instant
  /// testing of the 1:1 A4 ID Card Combo mode.
  static Future<({Uint8List front, Uint8List back})> generateIdCardSamples() =>
      compute(_generateIdCardPairSync, 0);
}

Uint8List _generateCrookedDocumentSync(int _) {
  // 1. Render a clean flat upright document sheet (720 x 1000).
  const docW = 720;
  const docH = 1000;
  final doc = img.Image(width: docW, height: docH);
  img.fill(doc, color: img.ColorRgb8(248, 246, 240));

  // Header accent bar & title block.
  img.fillRect(
    doc,
    x1: 60,
    y1: 58,
    x2: docW - 60,
    y2: 72,
    color: img.ColorRgb8(22, 68, 92),
  );
  img.drawString(
    doc,
    'OFFICIAL DOCUMENT / CONTRACT SAMPLE',
    font: img.arial24,
    x: 64,
    y: 94,
    color: img.ColorRgb8(18, 24, 34),
  );
  img.drawString(
    doc,
    'DOC NO: PS-2026-1229-A4   |   LOCAL OFFLINE SCAN TEST',
    font: img.arial14,
    x: 64,
    y: 132,
    color: img.ColorRgb8(82, 96, 112),
  );
  img.drawLine(
    doc,
    x1: 60,
    y1: 158,
    x2: docW - 60,
    y2: 158,
    color: img.ColorRgb8(180, 188, 198),
    thickness: 2,
  );

  // Body paragraphs (crisp simulated printed text rows).
  final paragraphs = [
    '1. Privacy First: All perspective deskewing, shadow removal, and',
    '   PDF export execute 100% locally on your mobile device.',
    '',
    '2. Zero Forced Watermark: Output files contain zero app logos,',
    '   zero hidden footers, and zero advertisements by default.',
    '',
    '3. Custom Watermark Ready: Add custom Chinese or English anti-',
    '   misuse watermarks anytime with full control over layout.',
  ];
  var curY = 186;
  for (final line in paragraphs) {
    if (line.isNotEmpty) {
      img.drawString(
        doc,
        line,
        font: img.arial14,
        x: 64,
        y: curY,
        color: img.ColorRgb8(30, 36, 46),
      );
    }
    curY += 26;
  }

  // Structured invoice / clause table.
  const tableTop = 420;
  const rowH = 54;
  for (var r = 0; r <= 5; r++) {
    final y = tableTop + r * rowH;
    img.drawLine(
      doc,
      x1: 60,
      y1: y,
      x2: docW - 60,
      y2: y,
      color: img.ColorRgb8(70, 82, 98),
      thickness: r == 0 || r == 1 || r == 5 ? 2 : 1,
    );
  }
  for (final x in [60, 180, 480, docW - 60]) {
    img.drawLine(
      doc,
      x1: x,
      y1: tableTop,
      x2: x,
      y2: tableTop + 5 * rowH,
      color: img.ColorRgb8(70, 82, 98),
      thickness: 2,
    );
  }
  img.fillRect(
    doc,
    x1: 62,
    y1: tableTop + 2,
    x2: docW - 62,
    y2: tableTop + rowH - 2,
    color: img.ColorRgb8(232, 238, 244),
  );
  img.drawString(doc, 'ITEM', font: img.arial14, x: 84, y: tableTop + 18, color: img.ColorRgb8(20, 32, 46));
  img.drawString(doc, 'DESCRIPTION', font: img.arial14, x: 204, y: tableTop + 18, color: img.ColorRgb8(20, 32, 46));
  img.drawString(doc, 'STATUS', font: img.arial14, x: 510, y: tableTop + 18, color: img.ColorRgb8(20, 32, 46));

  final rows = [
    ('01', 'Auto 4-Corner Edge Detection', 'PASS'),
    ('02', '8-DOF Perspective Homography', 'PASS'),
    ('03', 'Shadow Removal + Red Seal Keep', 'PASS'),
    ('04', 'Custom CJK Watermark Studio', 'READY'),
  ];
  for (var i = 0; i < rows.length; i++) {
    final ry = tableTop + (i + 1) * rowH + 18;
    img.drawString(doc, rows[i].$1, font: img.arial14, x: 90, y: ry, color: img.ColorRgb8(45, 55, 68));
    img.drawString(doc, rows[i].$2, font: img.arial14, x: 200, y: ry, color: img.ColorRgb8(30, 38, 48));
    img.drawString(doc, rows[i].$3, font: img.arial14, x: 515, y: ry, color: img.ColorRgb8(15, 118, 110));
  }

  // Signature line & authentic-looking RED official round seal (tests color preservation in Deshadow!).
  img.drawString(
    doc,
    'Authorized Signature: _____________________',
    font: img.arial14,
    x: 64,
    y: 820,
    color: img.ColorRgb8(45, 55, 68),
  );
  img.drawString(
    doc,
    'Date: 2026-12-29',
    font: img.arial14,
    x: 64,
    y: 862,
    color: img.ColorRgb8(45, 55, 68),
  );

  // Red circular seal stamp on bottom-right.
  const sealCx = 535;
  const sealCy = 825;
  final redSeal = img.ColorRgb8(208, 38, 38);
  img.drawCircle(doc, x: sealCx, y: sealCy, radius: 66, color: redSeal);
  img.drawCircle(doc, x: sealCx, y: sealCy, radius: 65, color: redSeal);
  img.drawCircle(doc, x: sealCx, y: sealCy, radius: 64, color: redSeal);
  img.drawCircle(doc, x: sealCx, y: sealCy, radius: 58, color: redSeal);
  img.drawString(doc, 'VERIFIED', font: img.arial14, x: sealCx - 34, y: sealCy - 18, color: redSeal);
  img.drawString(doc, 'LOCALSCAN', font: img.arial14, x: sealCx - 43, y: sealCy + 4, color: redSeal);

  // 2. Project the flat document onto a 960 x 1240 dark walnut desk with perspective tilt + hand shadow.
  return _projectOntoDesk(
    doc: doc,
    canvasW: 960,
    canvasH: 1240,
    targetQuad: const ScanQuad(
      topLeft: Point2D(0.14, 0.11),
      topRight: Point2D(0.89, 0.08),
      bottomRight: Point2D(0.84, 0.91),
      bottomLeft: Point2D(0.09, 0.87),
    ),
    addDiagonalShadow: true,
  );
}

({Uint8List front, Uint8List back}) _generateIdCardPairSync(int _) {
  // Front card (680 x 430, exact ID-1 1.586 ratio)
  final front = img.Image(width: 680, height: 430);
  img.fill(front, color: img.ColorRgb8(236, 245, 250));
  img.fillRect(front, x1: 0, y1: 0, x2: 680, y2: 72, color: img.ColorRgb8(16, 86, 128));
  img.drawString(front, 'SAMPLE RESIDENT ID CARD (FRONT)', font: img.arial24, x: 28, y: 22, color: img.ColorRgb8(255, 255, 255));
  img.drawString(front, 'NAME:    ZHANG SAN (SAMPLE)', font: img.arial14, x: 36, y: 112, color: img.ColorRgb8(20, 30, 42));
  img.drawString(front, 'GENDER:  M    NATION: HAN', font: img.arial14, x: 36, y: 150, color: img.ColorRgb8(20, 30, 42));
  img.drawString(front, 'BIRTH:   1995-06-18', font: img.arial14, x: 36, y: 188, color: img.ColorRgb8(20, 30, 42));
  img.drawString(front, 'ADDRESS: NO.88 KEJI ROAD, SAMPLE CITY', font: img.arial14, x: 36, y: 226, color: img.ColorRgb8(20, 30, 42));
  img.drawString(front, 'ID NO:   110101 19950618 001X (DEMO)', font: img.arial24, x: 36, y: 344, color: img.ColorRgb8(15, 23, 42));
  // Portrait placeholder box
  img.fillRect(front, x1: 486, y1: 108, x2: 636, y2: 292, color: img.ColorRgb8(206, 224, 238));
  img.drawRect(front, x1: 486, y1: 108, x2: 636, y2: 292, color: img.ColorRgb8(120, 152, 178), thickness: 2);
  img.fillCircle(front, x: 561, y: 175, radius: 34, color: img.ColorRgb8(126, 154, 178));
  img.fillRect(front, x1: 514, y1: 222, x2: 608, y2: 290, color: img.ColorRgb8(126, 154, 178));

  // Back card
  final back = img.Image(width: 680, height: 430);
  img.fill(back, color: img.ColorRgb8(238, 244, 248));
  img.fillRect(back, x1: 0, y1: 0, x2: 680, y2: 72, color: img.ColorRgb8(16, 86, 128));
  img.drawString(back, 'SAMPLE RESIDENT ID CARD (BACK)', font: img.arial24, x: 28, y: 22, color: img.ColorRgb8(255, 255, 255));
  img.drawCircle(back, x: 112, y: 186, radius: 52, color: img.ColorRgb8(190, 48, 48));
  img.drawCircle(back, x: 112, y: 186, radius: 44, color: img.ColorRgb8(190, 48, 48));
  img.drawString(back, 'EMBLEM', font: img.arial14, x: 82, y: 178, color: img.ColorRgb8(190, 48, 48));
  img.drawString(back, 'SAMPLE IDENTITY CERTIFICATE', font: img.arial24, x: 204, y: 168, color: img.ColorRgb8(22, 34, 48));
  img.drawString(back, 'ISSUING AUTHORITY: DEMO PUBLIC BUREAU', font: img.arial14, x: 76, y: 298, color: img.ColorRgb8(30, 41, 59));
  img.drawString(back, 'VALID PERIOD:      2022.01.01 - 2042.01.01', font: img.arial14, x: 76, y: 344, color: img.ColorRgb8(30, 41, 59));

  final frontDesk = _projectOntoDesk(
    doc: front,
    canvasW: 960,
    canvasH: 680,
    targetQuad: const ScanQuad(
      topLeft: Point2D(0.11, 0.14),
      topRight: Point2D(0.87, 0.10),
      bottomRight: Point2D(0.90, 0.86),
      bottomLeft: Point2D(0.13, 0.89),
    ),
    addDiagonalShadow: false,
  );

  final backDesk = _projectOntoDesk(
    doc: back,
    canvasW: 960,
    canvasH: 680,
    targetQuad: const ScanQuad(
      topLeft: Point2D(0.12, 0.12),
      topRight: Point2D(0.89, 0.15),
      bottomRight: Point2D(0.87, 0.88),
      bottomLeft: Point2D(0.10, 0.85),
    ),
    addDiagonalShadow: false,
  );

  return (front: frontDesk, back: backDesk);
}

Uint8List _projectOntoDesk({
  required img.Image doc,
  required int canvasW,
  required int canvasH,
  required ScanQuad targetQuad,
  required bool addDiagonalShadow,
}) {
  final deskRgba = Uint8List(canvasW * canvasH * 4);
  // Warm dark walnut desk grain background.
  for (var y = 0; y < canvasH; y++) {
    final grain = (math.sin(y * 0.08) * 6 + math.sin(y * 0.023) * 9).round();
    for (var x = 0; x < canvasW; x++) {
      final p = (y * canvasW + x) * 4;
      final wave = (math.sin(x * 0.015 + y * 0.005) * 5).round();
      deskRgba[p] = (72 + grain + wave).clamp(40, 110);
      deskRgba[p + 1] = (56 + grain + wave).clamp(30, 90);
      deskRgba[p + 2] = (46 + grain + wave).clamp(24, 78);
      deskRgba[p + 3] = 255;
    }
  }

  final dstCorners = <Point2D>[
    Point2D(targetQuad.topLeft.x * (canvasW - 1), targetQuad.topLeft.y * (canvasH - 1)),
    Point2D(targetQuad.topRight.x * (canvasW - 1), targetQuad.topRight.y * (canvasH - 1)),
    Point2D(targetQuad.bottomRight.x * (canvasW - 1), targetQuad.bottomRight.y * (canvasH - 1)),
    Point2D(targetQuad.bottomLeft.x * (canvasW - 1), targetQuad.bottomLeft.y * (canvasH - 1)),
  ];
  final srcCorners = <Point2D>[
    const Point2D(0, 0),
    Point2D((doc.width - 1).toDouble(), 0),
    Point2D((doc.width - 1).toDouble(), (doc.height - 1).toDouble()),
    Point2D(0, (doc.height - 1).toDouble()),
  ];

  // Map desk pixel (x, y) -> document pixel (u, v).
  final invH = HomographyMatrix.solve(dstCorners, srcCorners)!;
  final docRgba = doc.getBytes(order: img.ChannelOrder.rgba);
  final dw = doc.width;
  final dh = doc.height;

  for (var y = 0; y < canvasH; y++) {
    for (var x = 0; x < canvasW; x++) {
      final srcPt = invH.transform(x.toDouble(), y.toDouble());
      if (srcPt.x >= 0 && srcPt.x <= dw - 1 && srcPt.y >= 0 && srcPt.y <= dh - 1) {
        final sx = srcPt.x.floor();
        final sy = srcPt.y.floor();
        final si = (sy * dw + sx) * 4;
        var r = docRgba[si].toDouble();
        var g = docRgba[si + 1].toDouble();
        var b = docRgba[si + 2].toDouble();

        if (addDiagonalShadow) {
          // Realistic warm uneven lamp shadow across the bottom-right corner.
          final nx = x / canvasW;
          final ny = y / canvasH;
          final shadowDiag = (nx * 0.72 + ny * 0.65) - 0.78;
          final shadowFactor = shadowDiag > 0
              ? (1.0 - (shadowDiag * 0.85).clamp(0.0, 0.36))
              : 1.0;
          r *= shadowFactor;
          g *= shadowFactor * 0.985;
          b *= shadowFactor * 0.94;
        }

        final di = (y * canvasW + x) * 4;
        deskRgba[di] = r.round().clamp(0, 255);
        deskRgba[di + 1] = g.round().clamp(0, 255);
        deskRgba[di + 2] = b.round().clamp(0, 255);
      }
    }
  }

  final out = img.Image.fromBytes(
    width: canvasW,
    height: canvasH,
    bytes: deskRgba.buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  return Uint8List.fromList(img.encodeJpg(out, quality: 90));
}
