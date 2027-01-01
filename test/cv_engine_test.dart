import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pure_scan/engine/document_filters.dart';
import 'package:pure_scan/engine/edge_detector.dart';
import 'package:pure_scan/engine/homography.dart';
import 'package:pure_scan/models/scan_filter.dart';
import 'package:pure_scan/models/scan_quad.dart';
import 'package:pure_scan/services/sample_generator.dart';

/// Projects [card] onto a synthetic desk canvas of size [w] x [h] at [targetQuad],
/// optionally adding rounded corners, uneven lighting gradients, desk clutter,
/// woven cloth micro-texture, and subtle contact shadows along the card perimeter.
img.Image _renderSyntheticScene({
  required img.Image card,
  required int w,
  required int h,
  required ScanQuad targetQuad,
  required ({int r, int g, int b}) deskColor,
  bool roundedCardCorners = false,
  bool unevenLightingGradient = false,
  bool addDeskClutter = false,
  bool wovenClothTexture = false,
  bool addTableclothStains = false,
  double contactShadowStrength = 0.0,
  int deskNoise = 4,
}) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final p = (y * w + x) * 4;
      final grain = wovenClothTexture
          ? ((math.sin(x * 1.15) * 9.0 +
                      math.cos(y * 1.15) * 9.0 +
                      math.sin((x + y) * 0.55) * 5.0)
                  .round())
          : ((math.sin(x * 0.05 + y * 0.03) + math.cos(y * 0.09)) * deskNoise)
              .round();
      var r = (deskColor.r + grain).toDouble();
      var g = (deskColor.g + grain).toDouble();
      var b = (deskColor.b + grain).toDouble();
      if (unevenLightingGradient) {
        final f = 0.56 + 0.52 * (1.0 - x / w);
        r *= f;
        g *= f;
        b *= f;
      }
      rgba[p] = r.round().clamp(0, 255);
      rgba[p + 1] = g.round().clamp(0, 255);
      rgba[p + 2] = b.round().clamp(0, 255);
      rgba[p + 3] = 255;
    }
  }

  final scene = img.Image.fromBytes(
    width: w,
    height: h,
    bytes: rgba.buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );

  if (addTableclothStains) {
    img.fillCircle(
      scene,
      x: (w * 0.10).round(),
      y: (h * 0.44).round(),
      radius: 9,
      color: img.ColorRgb8(64, 48, 28),
    );
    img.fillCircle(
      scene,
      x: (w * 0.42).round(),
      y: (h * 0.05).round(),
      radius: 8,
      color: img.ColorRgb8(72, 54, 32),
    );
    img.fillCircle(
      scene,
      x: (w * 0.94).round(),
      y: (h * 0.92).round(),
      radius: 7,
      color: img.ColorRgb8(68, 52, 30),
    );
  }

  if (addDeskClutter) {
    // Dark keyboard bar near top edge & coffee mug coaster in top-left corner.
    img.fillRect(
      scene,
      x1: (w * 0.08).round(),
      y1: 0,
      x2: (w * 0.92).round(),
      y2: (h * 0.07).round(),
      color: img.ColorRgb8(36, 38, 44),
    );
    img.fillCircle(
      scene,
      x: (w * 0.12).round(),
      y: (h * 0.88).round(),
      radius: (w * 0.08).round(),
      color: img.ColorRgb8(58, 42, 34),
    );
    // Thin USB cable across bottom-right corner.
    img.drawLine(
      scene,
      x1: (w * 0.72).round(),
      y1: h - 1,
      x2: w - 1,
      y2: (h * 0.78).round(),
      color: img.ColorRgb8(28, 30, 34),
      thickness: 4,
    );
  }

  final dstCorners = <Point2D>[
    Point2D(targetQuad.topLeft.x * (w - 1), targetQuad.topLeft.y * (h - 1)),
    Point2D(targetQuad.topRight.x * (w - 1), targetQuad.topRight.y * (h - 1)),
    Point2D(
      targetQuad.bottomRight.x * (w - 1),
      targetQuad.bottomRight.y * (h - 1),
    ),
    Point2D(
      targetQuad.bottomLeft.x * (w - 1),
      targetQuad.bottomLeft.y * (h - 1),
    ),
  ];
  final srcCorners = <Point2D>[
    const Point2D(0, 0),
    Point2D((card.width - 1).toDouble(), 0),
    Point2D((card.width - 1).toDouble(), (card.height - 1).toDouble()),
    Point2D(0, (card.height - 1).toDouble()),
  ];

  final invH = HomographyMatrix.solve(dstCorners, srcCorners)!;
  final sceneRgba = scene.getBytes(order: img.ChannelOrder.rgba);
  final cardRgba = card.getBytes(order: img.ChannelOrder.rgba);
  final cw = card.width;
  final ch = card.height;
  final cornerRadius = math.min(cw, ch) * 0.075;

  double signedDistToCard(double u, double v) {
    // Negative inside, positive outside (approximate Euclidean distance in card px).
    if (!roundedCardCorners) {
      final dx = math.max(-u, u - (cw - 1));
      final dy = math.max(-v, v - (ch - 1));
      if (dx > 0 && dy > 0) return math.sqrt(dx * dx + dy * dy);
      return math.max(dx, dy);
    }
    final qx = math.max(cornerRadius - u, math.max(0.0, u - (cw - 1 - cornerRadius)));
    final qy = math.max(cornerRadius - v, math.max(0.0, v - (ch - 1 - cornerRadius)));
    if (qx > 0 && qy > 0) {
      return math.sqrt(qx * qx + qy * qy) - cornerRadius;
    }
    final dx = math.max(-u, u - (cw - 1));
    final dy = math.max(-v, v - (ch - 1));
    return math.max(dx, dy);
  }

  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final pt = invH.transform(x.toDouble(), y.toDouble());
      final sd = signedDistToCard(pt.x, pt.y);
      final di = (y * w + x) * 4;
      if (sd <= 0.0) {
        final si =
            (pt.y.floor().clamp(0, ch - 1) * cw + pt.x.floor().clamp(0, cw - 1)) * 4;
        var r = cardRgba[si].toDouble();
        var g = cardRgba[si + 1].toDouble();
        var b = cardRgba[si + 2].toDouble();
        if (unevenLightingGradient) {
          final f = 0.56 + 0.52 * (1.0 - x / w);
          r *= f;
          g *= f;
          b *= f;
        }
        sceneRgba[di] = r.round().clamp(0, 255);
        sceneRgba[di + 1] = g.round().clamp(0, 255);
        sceneRgba[di + 2] = b.round().clamp(0, 255);
      } else if (contactShadowStrength > 0.0 && sd < 6.5) {
        // Soft natural contact shadow hugging the outer edge of the card/paper.
        final drop = contactShadowStrength * math.exp(-sd * sd / 7.5);
        sceneRgba[di] = (sceneRgba[di] - drop).round().clamp(0, 255);
        sceneRgba[di + 1] = (sceneRgba[di + 1] - drop).round().clamp(0, 255);
        sceneRgba[di + 2] = (sceneRgba[di + 2] - drop).round().clamp(0, 255);
      }
    }
  }

  return img.Image.fromBytes(
    width: w,
    height: h,
    bytes: sceneRgba.buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
}

img.Image _buildDetailedIdCard({
  required ({int r, int g, int b}) baseColor,
  required ({int r, int g, int b}) headerColor,
  required ({int r, int g, int b}) textColor,
}) {
  final card = img.Image(width: 520, height: 328);
  img.fill(card, color: img.ColorRgb8(baseColor.r, baseColor.g, baseColor.b));
  img.fillRect(
    card,
    x1: 0,
    y1: 0,
    x2: 520,
    y2: 64,
    color: img.ColorRgb8(headerColor.r, headerColor.g, headerColor.b),
  );
  // Dark portrait box & text stripes inside the card (this used to split naive Otsu!).
  img.fillRect(
    card,
    x1: 356,
    y1: 88,
    x2: 486,
    y2: 248,
    color: img.ColorRgb8(45, 58, 74),
  );
  for (final y in [96, 134, 172, 210, 272]) {
    img.fillRect(
      card,
      x1: 32,
      y1: y,
      x2: y == 272 ? 420 : 300,
      y2: y + 14,
      color: img.ColorRgb8(textColor.r, textColor.g, textColor.b),
    );
  }
  return card;
}

void _expectQuadClose(
  ScanQuad detected,
  ScanQuad expected, {
  double maxCornerError = 0.045,
  required String scenario,
}) {
  expect(detected.isConvex, isTrue, reason: '$scenario must be convex');
  for (var i = 0; i < 4; i++) {
    final err = detected.corners[i].distanceTo(expected.corners[i]);
    expect(
      err,
      lessThan(maxCornerError),
      reason:
          '[$scenario] Corner $i expected ${expected.corners[i]}, got ${detected.corners[i]} (err=${err.toStringAsFixed(4)})',
    );
  }
}

void main() {
  group('ScanQuad & Homography', () {
    test('ScanQuad.fromUnordered orders arbitrary points clockwise from TL', () {
      final quad = ScanQuad.fromUnordered(const [
        Point2D(0.85, 0.90),
        Point2D(0.12, 0.10),
        Point2D(0.10, 0.88),
        Point2D(0.90, 0.08),
      ]);
      expect(quad.topLeft, const Point2D(0.12, 0.10));
      expect(quad.topRight, const Point2D(0.90, 0.08));
      expect(quad.bottomRight, const Point2D(0.85, 0.90));
      expect(quad.bottomLeft, const Point2D(0.10, 0.88));
      expect(quad.isConvex, isTrue);
      expect(quad.normalizedArea, greaterThan(0.55));
    });

    test('HomographyMatrix.solve maps all 4 corners with < 1e-6 error', () {
      const from = [
        Point2D(0, 0),
        Point2D(400, 0),
        Point2D(400, 600),
        Point2D(0, 600),
      ];
      const to = [
        Point2D(82, 54),
        Point2D(520, 38),
        Point2D(490, 642),
        Point2D(55, 610),
      ];

      final h = HomographyMatrix.solve(from, to);
      expect(h, isNotNull);

      for (var i = 0; i < 4; i++) {
        final mapped = h!.transform(from[i].x, from[i].y);
        expect((mapped.x - to[i].x).abs(), lessThan(1e-6));
        expect((mapped.y - to[i].y).abs(), lessThan(1e-6));
      }
    });

    test('warpPerspective respects forced A4 aspect ratio', () {
      final src = img.Image(width: 600, height: 800);
      img.fill(src, color: img.ColorRgb8(245, 245, 245));
      final warped = warpPerspective(
        src,
        const ScanQuad(
          topLeft: Point2D(0.1, 0.1),
          topRight: Point2D(0.9, 0.1),
          bottomRight: Point2D(0.9, 0.9),
          bottomLeft: Point2D(0.1, 0.9),
        ),
        maxDimension: 1000,
        forcedAspectRatio: AspectRatioLock.a4Portrait.targetRatio,
      );
      final ratio = warped.width / warped.height;
      expect(ratio, closeTo(210.0 / 297.0, 0.02));
    });

    test('estimateProjectiveAspectRatio compensates foreshortened tilted sheet', () {
      // Simulate an A4 portrait sheet tilted backward (top edge noticeably narrower than bottom).
      final ratio = estimateProjectiveAspectRatio(
        tl: const Point2D(230, 180),
        tr: const Point2D(770, 180),
        br: const Point2D(880, 920),
        bl: const Point2D(120, 920),
        cx: 500,
        cy: 600,
        focalLength: 1380,
      );
      // Naive width/height would be ~650/740 = 0.88 (squashed); projective estimate restores taller portrait ratio!
      expect(ratio, lessThan(0.84));
      expect(ratio, greaterThan(0.55));
    });
  });

  group('DocumentEdgeDetector v3 — Real-World, Card & Similar-Color Scenes', () {
    test('1. Crooked A4 document with diagonal shadow on dark wood desk', () async {
      final sampleBytes =
          await SampleScanGenerator.generateCrookedDocumentSample();
      final decoded = img.decodeImage(sampleBytes)!;

      final detected = DocumentEdgeDetector.detect(decoded);
      _expectQuadClose(
        detected,
        const ScanQuad(
          topLeft: Point2D(0.14, 0.11),
          topRight: Point2D(0.89, 0.08),
          bottomRight: Point2D(0.84, 0.91),
          bottomLeft: Point2D(0.09, 0.87),
        ),
        maxCornerError: 0.04,
        scenario: 'Crooked A4 Document',
      );
    });

    test('2. Small rounded-corner ID card (~13% area) in portrait phone photo (no card hint)', () {
      final card = _buildDetailedIdCard(
        baseColor: (r: 234, g: 244, b: 250),
        headerColor: (r: 18, g: 82, b: 130),
        textColor: (r: 28, g: 36, b: 48),
      );
      const gt = ScanQuad(
        topLeft: Point2D(0.24, 0.36),
        topRight: Point2D(0.75, 0.34),
        bottomRight: Point2D(0.77, 0.60),
        bottomLeft: Point2D(0.23, 0.62),
      );
      final scene = _renderSyntheticScene(
        card: card,
        w: 720,
        h: 960,
        targetQuad: gt,
        deskColor: (r: 120, g: 108, b: 96),
        roundedCardCorners: true,
      );

      final detected = DocumentEdgeDetector.detect(scene);
      _expectQuadClose(
        detected,
        gt,
        maxCornerError: 0.045,
        scenario: 'Small Rounded ID Card',
      );
    });

    test('3. Light-cyan rounded ID card on light beige desk (low luminance contrast)', () {
      final card = _buildDetailedIdCard(
        baseColor: (r: 214, g: 236, b: 246),
        headerColor: (r: 30, g: 110, b: 164),
        textColor: (r: 30, g: 40, b: 54),
      );
      const gt = ScanQuad(
        topLeft: Point2D(0.16, 0.28),
        topRight: Point2D(0.84, 0.25),
        bottomRight: Point2D(0.86, 0.72),
        bottomLeft: Point2D(0.14, 0.75),
      );
      final scene = _renderSyntheticScene(
        card: card,
        w: 840,
        h: 640,
        targetQuad: gt,
        // Similar luminance (~212) to the card (~231), differing in warm beige vs cool cyan!
        deskColor: (r: 222, g: 210, b: 192),
        roundedCardCorners: true,
      );

      final detected = DocumentEdgeDetector.detect(scene);
      _expectQuadClose(
        detected,
        gt,
        maxCornerError: 0.045,
        scenario: 'Light Card on Light Beige Desk',
      );
    });

    test('4. Dark navy bank card with gold chip on bright white desk', () {
      final card = img.Image(width: 520, height: 328);
      img.fill(card, color: img.ColorRgb8(24, 42, 78));
      // Gold EMV chip + light embossed numbers
      img.fillRect(card, x1: 64, y1: 112, x2: 144, y2: 174, color: img.ColorRgb8(226, 188, 72));
      img.fillRect(card, x1: 54, y1: 210, x2: 460, y2: 234, color: img.ColorRgb8(232, 238, 246));
      img.fillRect(card, x1: 54, y1: 256, x2: 260, y2: 274, color: img.ColorRgb8(186, 200, 220));

      const gt = ScanQuad(
        topLeft: Point2D(0.20, 0.30),
        topRight: Point2D(0.81, 0.27),
        bottomRight: Point2D(0.83, 0.70),
        bottomLeft: Point2D(0.18, 0.73),
      );
      final scene = _renderSyntheticScene(
        card: card,
        w: 840,
        h: 640,
        targetQuad: gt,
        deskColor: (r: 236, g: 234, b: 228),
        roundedCardCorners: true,
      );

      final detected = DocumentEdgeDetector.detect(scene);
      _expectQuadClose(
        detected,
        gt,
        maxCornerError: 0.045,
        scenario: 'Dark Bank Card on White Desk',
      );
    });

    test('5. Tilted ID card on cluttered desk (keyboard + mug + cable in frame)', () {
      final card = _buildDetailedIdCard(
        baseColor: (r: 238, g: 245, b: 252),
        headerColor: (r: 16, g: 88, b: 132),
        textColor: (r: 26, g: 34, b: 46),
      );
      const gt = ScanQuad(
        topLeft: Point2D(0.22, 0.32),
        topRight: Point2D(0.79, 0.28),
        bottomRight: Point2D(0.82, 0.67),
        bottomLeft: Point2D(0.20, 0.71),
      );
      final scene = _renderSyntheticScene(
        card: card,
        w: 800,
        h: 800,
        targetQuad: gt,
        deskColor: (r: 142, g: 122, b: 102),
        roundedCardCorners: true,
        addDeskClutter: true,
      );

      final detected = DocumentEdgeDetector.detect(scene);
      _expectQuadClose(
        detected,
        gt,
        maxCornerError: 0.05,
        scenario: 'ID Card on Cluttered Desk',
      );
    });

    test('6. White document under severe left-to-right lamp lighting gradient', () {
      final page = img.Image(width: 560, height: 780);
      img.fill(page, color: img.ColorRgb8(246, 245, 240));
      for (var y = 80; y < 700; y += 34) {
        img.fillRect(page, x1: 54, y1: y, x2: 500, y2: y + 8, color: img.ColorRgb8(40, 44, 52));
      }

      const gt = ScanQuad(
        topLeft: Point2D(0.17, 0.14),
        topRight: Point2D(0.84, 0.11),
        bottomRight: Point2D(0.87, 0.87),
        bottomLeft: Point2D(0.13, 0.89),
      );
      final scene = _renderSyntheticScene(
        card: page,
        w: 760,
        h: 980,
        targetQuad: gt,
        deskColor: (r: 118, g: 102, b: 86),
        unevenLightingGradient: true,
      );

      final detected = DocumentEdgeDetector.detect(scene);
      _expectQuadClose(
        detected,
        gt,
        maxCornerError: 0.045,
        scenario: 'Document Under Severe Lighting Gradient',
      );
    });

    test('7. SampleScanGenerator ID card front & back both detect accurately', () async {
      final pair = await SampleScanGenerator.generateIdCardSamples();
      final frontImg = img.decodeImage(pair.front)!;
      final backImg = img.decodeImage(pair.back)!;

      final frontQuad = DocumentEdgeDetector.detect(frontImg, preferCardRatio: true);
      final backQuad = DocumentEdgeDetector.detect(backImg, preferCardRatio: true);

      _expectQuadClose(
        frontQuad,
        const ScanQuad(
          topLeft: Point2D(0.11, 0.14),
          topRight: Point2D(0.87, 0.10),
          bottomRight: Point2D(0.90, 0.86),
          bottomLeft: Point2D(0.13, 0.89),
        ),
        maxCornerError: 0.04,
        scenario: 'Sample ID Front',
      );
      _expectQuadClose(
        backQuad,
        const ScanQuad(
          topLeft: Point2D(0.12, 0.12),
          topRight: Point2D(0.89, 0.15),
          bottomRight: Point2D(0.87, 0.88),
          bottomLeft: Point2D(0.10, 0.85),
        ),
        maxCornerError: 0.04,
        scenario: 'Sample ID Back',
      );
    });

    test('8. Same-color beige bank card (black magstripe + logo) on woven beige tablecloth', () {
      // Mirrors real-world beige bank card resting on woven beige cloth (ΔLum ≈ 7)
      // with high-contrast black magnetic stripe, small 95533 rim text, and dark blue logo.
      final card = img.Image(width: 440, height: 696);
      img.fill(card, color: img.ColorRgb8(184, 165, 100));
      // Pitch-black magnetic stripe near right side, leaving a narrow outer beige rim.
      img.fillRect(card, x1: 318, y1: 0, x2: 396, y2: 695, color: img.ColorRgb8(30, 26, 18));
      // Narrow right-margin phone/URL text line just outside the magnetic stripe.
      for (var y = 40; y < 650; y += 28) {
        img.fillRect(card, x1: 406, y1: y, x2: 416, y2: y + 14, color: img.ColorRgb8(78, 66, 42));
      }
      // Left-side dark blue corner logo + vertical printed legal text.
      img.fillRect(card, x1: 28, y1: 530, x2: 128, y2: 658, color: img.ColorRgb8(28, 52, 102));
      for (var y = 50; y < 480; y += 22) {
        img.fillRect(card, x1: 48, y1: y, x2: 120, y2: y + 6, color: img.ColorRgb8(64, 52, 34));
      }
      // Center signature strip.
      img.fillRect(card, x1: 204, y1: 72, x2: 274, y2: 560, color: img.ColorRgb8(202, 190, 142));

      const gt = ScanQuad(
        topLeft: Point2D(0.19, 0.13),
        topRight: Point2D(0.88, 0.15),
        bottomRight: Point2D(0.85, 0.94),
        bottomLeft: Point2D(0.17, 0.92),
      );
      final scene = _renderSyntheticScene(
        card: card,
        w: 660,
        h: 880,
        targetQuad: gt,
        deskColor: (r: 177, g: 158, b: 94),
        roundedCardCorners: true,
        wovenClothTexture: true,
        addTableclothStains: true,
        contactShadowStrength: 10.0,
      );

      for (final preferCard in [false, true]) {
        final detected = DocumentEdgeDetector.detect(
          scene,
          preferCardRatio: preferCard,
        );
        _expectQuadClose(
          detected,
          gt,
          maxCornerError: 0.045,
          scenario: 'Beige Card on Woven Beige Tablecloth (preferCard=$preferCard)',
        );
      }
    });

    test('9. Smooth off-white ID card with dark header on smooth same-color desk (shadow only)', () {
      final card = _buildDetailedIdCard(
        baseColor: (r: 232, g: 230, b: 224),
        headerColor: (r: 26, g: 78, b: 124),
        textColor: (r: 42, g: 48, b: 56),
      );
      const gt = ScanQuad(
        topLeft: Point2D(0.18, 0.28),
        topRight: Point2D(0.82, 0.26),
        bottomRight: Point2D(0.84, 0.72),
        bottomLeft: Point2D(0.16, 0.74),
      );
      final scene = _renderSyntheticScene(
        card: card,
        w: 840,
        h: 640,
        targetQuad: gt,
        deskColor: (r: 224, g: 222, b: 216),
        deskNoise: 1,
        roundedCardCorners: true,
        contactShadowStrength: 16.0,
      );

      final detected = DocumentEdgeDetector.detect(scene);
      _expectQuadClose(
        detected,
        gt,
        maxCornerError: 0.045,
        scenario: 'Smooth Off-White Card on Smooth Off-White Desk',
      );
    });

    test('10. Light gray document with dark center table on similar-color woven linen desk', () {
      final page = img.Image(width: 540, height: 760);
      img.fill(page, color: img.ColorRgb8(204, 205, 208));
      // Bold high-contrast dark table in center — must NOT collapse onto this box!
      img.drawRect(
        page,
        x1: 110,
        y1: 150,
        x2: 430,
        y2: 600,
        color: img.ColorRgb8(30, 34, 40),
        thickness: 6,
      );
      for (var y = 190; y < 580; y += 38) {
        img.fillRect(
          page,
          x1: 130,
          y1: y,
          x2: 410,
          y2: y + 10,
          color: img.ColorRgb8(42, 46, 54),
        );
      }

      const gt = ScanQuad(
        topLeft: Point2D(0.15, 0.12),
        topRight: Point2D(0.85, 0.10),
        bottomRight: Point2D(0.87, 0.89),
        bottomLeft: Point2D(0.13, 0.91),
      );
      final scene = _renderSyntheticScene(
        card: page,
        w: 720,
        h: 960,
        targetQuad: gt,
        deskColor: (r: 196, g: 198, b: 201),
        wovenClothTexture: true,
        contactShadowStrength: 11.0,
      );

      final detected = DocumentEdgeDetector.detect(scene);
      _expectQuadClose(
        detected,
        gt,
        maxCornerError: 0.045,
        scenario: 'Light Gray Sheet with Dark Inner Table on Gray Linen',
      );
    });

    test('11. Dark charcoal bank card with bright white text on matte dark desk', () {
      final card = img.Image(width: 520, height: 328);
      img.fill(card, color: img.ColorRgb8(58, 60, 66));
      img.fillRect(card, x1: 62, y1: 110, x2: 138, y2: 170, color: img.ColorRgb8(216, 182, 74));
      img.fillRect(card, x1: 54, y1: 206, x2: 458, y2: 230, color: img.ColorRgb8(236, 240, 246));
      img.fillRect(card, x1: 54, y1: 252, x2: 268, y2: 270, color: img.ColorRgb8(192, 200, 214));

      const gt = ScanQuad(
        topLeft: Point2D(0.19, 0.29),
        topRight: Point2D(0.82, 0.26),
        bottomRight: Point2D(0.84, 0.71),
        bottomLeft: Point2D(0.17, 0.74),
      );
      final scene = _renderSyntheticScene(
        card: card,
        w: 840,
        h: 640,
        targetQuad: gt,
        deskColor: (r: 42, g: 44, b: 48),
        deskNoise: 2,
        roundedCardCorners: true,
        contactShadowStrength: 14.0,
      );

      final detected = DocumentEdgeDetector.detect(scene);
      _expectQuadClose(
        detected,
        gt,
        maxCornerError: 0.045,
        scenario: 'Dark Charcoal Card on Dark Desk',
      );
    });

    test('12. Identical-color white card (ΔRGB = 0, Δtex = 0) on identical desk (contact shadow only)', () {
      // Extreme zero-contrast case: blank white card margins have exact same RGB as desk!
      final card = _buildDetailedIdCard(
        baseColor: (r: 228, g: 226, b: 220),
        headerColor: (r: 30, g: 72, b: 120),
        textColor: (r: 46, g: 50, b: 58),
      );
      // Leave clean white border around the header so outer rim is 100% same color as desk.
      img.fillRect(card, x1: 0, y1: 0, x2: 519, y2: 22, color: img.ColorRgb8(228, 226, 220));
      img.fillRect(card, x1: 0, y1: 0, x2: 22, y2: 327, color: img.ColorRgb8(228, 226, 220));
      img.fillRect(card, x1: 497, y1: 0, x2: 519, y2: 327, color: img.ColorRgb8(228, 226, 220));

      const gt = ScanQuad(
        topLeft: Point2D(0.18, 0.28),
        topRight: Point2D(0.82, 0.26),
        bottomRight: Point2D(0.84, 0.72),
        bottomLeft: Point2D(0.16, 0.74),
      );
      final scene = _renderSyntheticScene(
        card: card,
        w: 840,
        h: 640,
        targetQuad: gt,
        deskColor: (r: 228, g: 226, b: 220),
        deskNoise: 0,
        roundedCardCorners: true,
        contactShadowStrength: 18.0,
      );

      final detected = DocumentEdgeDetector.detect(scene);
      _expectQuadClose(
        detected,
        gt,
        maxCornerError: 0.045,
        scenario: 'Zero Color-Delta White Card on Identical White Desk',
      );
    });

    test('13. Open book spread: dark artwork left + same-color light text margin right on gray desk', () {
      // Mirrors real-world open illustrated book: left 65% is dark colorful artwork,
      // right 35% is light gray/off-white paper with printed text matching the desk tone!
      final spread = img.Image(width: 620, height: 820);
      img.fill(spread, color: img.ColorRgb8(186, 186, 180));
      // Left 65% colorful dark illustration (red/brown/dark gray blocks).
      img.fillRect(spread, x1: 0, y1: 0, x2: 400, y2: 819, color: img.ColorRgb8(118, 52, 34));
      img.fillRect(spread, x1: 70, y1: 110, x2: 330, y2: 340, color: img.ColorRgb8(42, 38, 34));
      img.fillRect(spread, x1: 90, y1: 470, x2: 370, y2: 740, color: img.ColorRgb8(58, 44, 36));
      // Center book spine crease shadow.
      img.fillRect(spread, x1: 0, y1: 398, x2: 619, y2: 422, color: img.ColorRgb8(72, 68, 64));
      // Right 35% light-gray paper with printed English story lines.
      for (var y = 80; y < 350; y += 32) {
        img.fillRect(spread, x1: 435, y1: y, x2: 565, y2: y + 7, color: img.ColorRgb8(38, 40, 44));
      }
      for (var y = 470; y < 740; y += 32) {
        img.fillRect(spread, x1: 435, y1: y, x2: 565, y2: y + 7, color: img.ColorRgb8(38, 40, 44));
      }

      const gt = ScanQuad(
        topLeft: Point2D(0.11, 0.09),
        topRight: Point2D(0.93, 0.14),
        bottomRight: Point2D(0.95, 0.93),
        bottomLeft: Point2D(0.08, 0.95),
      );
      final scene = _renderSyntheticScene(
        card: spread,
        w: 780,
        h: 1020,
        targetQuad: gt,
        deskColor: (r: 178, g: 178, b: 172),
        wovenClothTexture: true,
        contactShadowStrength: 12.0,
      );

      final detected = DocumentEdgeDetector.detect(scene);
      _expectQuadClose(
        detected,
        gt,
        maxCornerError: 0.045,
        scenario: 'Open Illustrated Book Spread with Same-Color Text Margin',
      );
    });

    test('14. Book front cover: bright red top banner & title divider over dark illustration', () {
      final cover = img.Image(width: 540, height: 760);
      // Dark brown/charcoal illustration body
      img.fill(cover, color: img.ColorRgb8(48, 38, 34));
      // Bright red top header banner + white separator line (used to trap detector on top 25%!)
      img.fillRect(cover, x1: 0, y1: 0, x2: 539, y2: 112, color: img.ColorRgb8(182, 46, 38));
      img.fillRect(cover, x1: 0, y1: 112, x2: 539, y2: 120, color: img.ColorRgb8(236, 232, 224));
      // Bold gray block title bar ("MINECRAFT") at y=140..210
      img.fillRect(cover, x1: 36, y1: 144, x2: 504, y2: 204, color: img.ColorRgb8(122, 118, 112));
      // Illustration details + bottom green title bar
      img.fillRect(cover, x1: 160, y1: 310, x2: 430, y2: 560, color: img.ColorRgb8(148, 62, 44));
      img.fillRect(cover, x1: 0, y1: 685, x2: 539, y2: 759, color: img.ColorRgb8(30, 82, 46));

      const gt = ScanQuad(
        topLeft: Point2D(0.09, 0.08),
        topRight: Point2D(0.86, 0.05),
        bottomRight: Point2D(0.91, 0.96),
        bottomLeft: Point2D(0.11, 0.95),
      );
      final scene = _renderSyntheticScene(
        card: cover,
        w: 660,
        h: 880,
        targetQuad: gt,
        deskColor: (r: 176, g: 168, b: 132),
        wovenClothTexture: true,
        contactShadowStrength: 16.0,
      );

      final detected = DocumentEdgeDetector.detect(scene);
      _expectQuadClose(
        detected,
        gt,
        maxCornerError: 0.045,
        scenario: 'Book Front Cover with Bright Top Title Banner',
      );
    });

    test('15. Book back cover split by desk-colored middle banner remains stable across jitters', () {
      // Mirrors real-world back cover: dark green cover with a wide cream/beige horizontal
      // banner right across the middle matching the beige desk color!
      final cover = img.Image(width: 520, height: 740);
      img.fill(cover, color: img.ColorRgb8(46, 94, 48));
      // Red top header
      img.fillRect(cover, x1: 0, y1: 0, x2: 519, y2: 88, color: img.ColorRgb8(178, 44, 34));
      img.fillRect(cover, x1: 0, y1: 88, x2: 519, y2: 95, color: img.ColorRgb8(232, 228, 218));
      // Center artwork box
      img.fillRect(cover, x1: 120, y1: 125, x2: 400, y2: 270, color: img.ColorRgb8(78, 52, 40));
      // Desk-colored beige horizontal banner slicing across the middle (y=340..405)!
      img.fillRect(cover, x1: 18, y1: 340, x2: 502, y2: 405, color: img.ColorRgb8(184, 174, 134));
      for (final y in [358, 382]) {
        img.fillRect(cover, x1: 60, y1: y, x2: 460, y2: y + 8, color: img.ColorRgb8(36, 36, 32));
      }
      // Level 1/2/3 horizontal colored stripes in lower half + ISBN barcode box
      img.fillRect(cover, x1: 28, y1: 422, x2: 488, y2: 472, color: img.ColorRgb8(72, 92, 108));
      img.fillRect(cover, x1: 28, y1: 484, x2: 488, y2: 534, color: img.ColorRgb8(186, 66, 42));
      img.fillRect(cover, x1: 28, y1: 546, x2: 488, y2: 596, color: img.ColorRgb8(58, 108, 52));
      img.fillRect(cover, x1: 230, y1: 625, x2: 455, y2: 705, color: img.ColorRgb8(212, 206, 186));

      const gt = ScanQuad(
        topLeft: Point2D(0.14, 0.12),
        topRight: Point2D(0.84, 0.13),
        bottomRight: Point2D(0.86, 0.92),
        bottomLeft: Point2D(0.12, 0.93),
      );
      final baseScene = _renderSyntheticScene(
        card: cover,
        w: 660,
        h: 880,
        targetQuad: gt,
        deskColor: (r: 178, g: 168, b: 128),
        wovenClothTexture: true,
        contactShadowStrength: 15.0,
      );

      // Verify full-book lock remains rock-solid across 5 slight framing & exposure jitters!
      for (final (cl, ct, cr, cb, gain) in [
        (0.0, 0.0, 0.0, 0.0, 1.0),
        (0.02, 0.0, 0.0, 0.02, 1.0),
        (0.0, 0.02, 0.02, 0.0, 1.0),
        (0.0, 0.0, 0.0, 0.0, 0.85),
        (0.0, 0.0, 0.0, 0.0, 1.15),
      ]) {
        final x0 = (baseScene.width * cl).round();
        final y0 = (baseScene.height * ct).round();
        final cw = (baseScene.width * (1.0 - cl - cr)).round();
        final ch = (baseScene.height * (1.0 - ct - cb)).round();
        var sub = img.copyCrop(baseScene, x: x0, y: y0, width: cw, height: ch);
        if (gain != 1.0) {
          sub = img.adjustColor(sub, brightness: gain);
        }
        final scaleX = baseScene.width / cw;
        final scaleY = baseScene.height / ch;
        final expected = ScanQuad(
          topLeft: Point2D((gt.topLeft.x - cl) * scaleX, (gt.topLeft.y - ct) * scaleY),
          topRight: Point2D((gt.topRight.x - cl) * scaleX, (gt.topRight.y - ct) * scaleY),
          bottomRight: Point2D((gt.bottomRight.x - cl) * scaleX, (gt.bottomRight.y - ct) * scaleY),
          bottomLeft: Point2D((gt.bottomLeft.x - cl) * scaleX, (gt.bottomLeft.y - ct) * scaleY),
        );
        final detected = DocumentEdgeDetector.detect(sub);
        _expectQuadClose(
          detected,
          expected,
          maxCornerError: 0.048,
          scenario: 'Desk-Colored Banner Back Cover (crop=$cl,$ct,$cr,$cb gain=$gain)',
        );
      }
    });

    test('16. Chinese ID card (cool gray + guilloché + emblem) on stained woven beige tablecloth', () {
      // Mirrors real-world Chinese Resident ID card back on a stained woven beige tablecloth:
      // nearly identical luminance (ΔL ≈ 4), subtle cool-vs-warm chroma step, fine guilloché
      // waves inside the card, red national emblem, black text, white privacy strip, and nearby
      // stains + cast hand shadow on the cloth that previously caused outward tablecloth bloat!
      final card = img.Image(width: 360, height: 568);
      for (var y = 0; y < card.height; y++) {
        for (var x = 0; x < card.width; x++) {
          final wave = (math.sin(x * 0.28 + y * 0.14) * 4.0 +
                  math.cos(x * 0.18 - y * 0.26) * 4.0)
              .round();
          card.setPixelRgba(
            x,
            y,
            (174 + wave).clamp(0, 255),
            (175 + wave).clamp(0, 255),
            (173 + wave).clamp(0, 255),
            255,
          );
        }
      }
      // Red national emblem in upper-right corner
      img.fillCircle(
        card,
        x: 266,
        y: 82,
        radius: 46,
        color: img.ColorRgb8(204, 72, 52),
      );
      // Bold vertical black title lines ("居民身份证" / "中华人民共和国")
      for (var y = 165; y < 485; y += 44) {
        img.fillRect(
          card,
          x1: 215,
          y1: y,
          x2: 248,
          y2: y + 26,
          color: img.ColorRgb8(36, 36, 34),
        );
        img.fillRect(
          card,
          x1: 274,
          y1: y + 12,
          x2: 304,
          y2: y + 34,
          color: img.ColorRgb8(42, 42, 40),
        );
      }
      // White paper privacy strip over lower-left issuer/validity region
      img.fillRect(
        card,
        x1: 24,
        y1: 230,
        x2: 112,
        y2: 470,
        color: img.ColorRgb8(212, 210, 206),
      );

      const gt = ScanQuad(
        topLeft: Point2D(0.14, 0.13),
        topRight: Point2D(0.75, 0.11),
        bottomRight: Point2D(0.78, 0.86),
        bottomLeft: Point2D(0.13, 0.87),
      );
      final scene = _renderSyntheticScene(
        card: card,
        w: 660,
        h: 900,
        targetQuad: gt,
        deskColor: (r: 170, g: 162, b: 138),
        roundedCardCorners: true,
        wovenClothTexture: true,
        addTableclothStains: true,
        contactShadowStrength: 10.0,
      );
      // Add extra stains close to right & bottom card edges + subtle cast hand shadow below
      img.fillCircle(
        scene,
        x: (660 * 0.83).round(),
        y: (900 * 0.50).round(),
        radius: 8,
        color: img.ColorRgb8(66, 52, 34),
      );
      img.fillCircle(
        scene,
        x: (660 * 0.53).round(),
        y: (900 * 0.90).round(),
        radius: 7,
        color: img.ColorRgb8(70, 56, 36),
      );

      for (final prefCard in [false, true]) {
        final detected =
            DocumentEdgeDetector.detect(scene, preferCardRatio: prefCard);
        _expectQuadClose(
          detected,
          gt,
          maxCornerError: 0.045,
          scenario:
              'Chinese ID Card on Stained Woven Tablecloth (preferCardRatio=$prefCard)',
        );
      }
    });
  });

  group('DocumentFilters', () {
    late img.Image deskewedSample;

    setUpAll(() async {
      final raw = await SampleScanGenerator.generateCrookedDocumentSample();
      final decoded = img.decodeImage(raw)!;
      final quad = DocumentEdgeDetector.detect(decoded);
      deskewedSample = warpPerspective(decoded, quad, maxDimension: 720);
    });

    test('Deshadow brightens shadowed paper while preserving red seal color', () {
      final result = DocumentFilters.apply(
        deskewedSample,
        const ScanAdjustments(filter: ScanFilterType.deshadow),
      );

      var brightWhiteCount = 0;
      var redSealPixels = 0;
      final rgba = result.getBytes(order: img.ChannelOrder.rgba);
      final w = result.width;
      final h = result.height;

      for (var y = (h * 0.65).round(); y < (h * 0.95).round(); y++) {
        for (var x = (w * 0.55).round(); x < (w * 0.95).round(); x++) {
          final p = (y * w + x) * 4;
          final r = rgba[p];
          final g = rgba[p + 1];
          final b = rgba[p + 2];
          if (r > 230 && g > 230 && b > 230) brightWhiteCount++;
          if (r > 150 && (r - g) > 55 && (r - b) > 55) redSealPixels++;
        }
      }

      final regionPixels = ((h * 0.30) * (w * 0.40)).round();
      expect(brightWhiteCount / regionPixels, greaterThan(0.55));
      expect(redSealPixels, greaterThan(120));
    });

    test('Sauvola B&W produces crisp near-binary high-contrast output', () {
      final result = DocumentFilters.apply(
        deskewedSample,
        const ScanAdjustments(filter: ScanFilterType.blackAndWhite),
      );
      final rgba = result.getBytes(order: img.ChannelOrder.rgba);
      var nearBlackOrWhite = 0;
      final total = result.width * result.height;
      for (var i = 0; i < rgba.length; i += 4) {
        expect(rgba[i], equals(rgba[i + 1]));
        expect(rgba[i + 1], equals(rgba[i + 2]));
        if (rgba[i] < 40 || rgba[i] > 215) nearBlackOrWhite++;
      }
      expect(nearBlackOrWhite / total, greaterThan(0.92));
    });

    test('Grayscale produces exact neutral gray channels', () {
      final result = DocumentFilters.apply(
        deskewedSample,
        const ScanAdjustments(filter: ScanFilterType.grayscale),
      );
      final rgba = result.getBytes(order: img.ChannelOrder.rgba);
      for (var i = 0; i < rgba.length; i += 4) {
        expect(rgba[i], equals(rgba[i + 1]));
        expect(rgba[i + 1], equals(rgba[i + 2]));
      }
    });

    test('InkSave increases overall paper brightness for toner savings', () {
      double avgLum(img.Image im) {
        final b = im.getBytes(order: img.ChannelOrder.rgba);
        var sum = 0.0;
        for (var i = 0; i < b.length; i += 4) {
          sum += 0.299 * b[i] + 0.587 * b[i + 1] + 0.114 * b[i + 2];
        }
        return sum / math.max(1, im.width * im.height);
      }

      final eco = DocumentFilters.apply(
        deskewedSample,
        const ScanAdjustments(filter: ScanFilterType.inkSave),
      );
      expect(avgLum(eco), greaterThan(avgLum(deskewedSample)));
    });
  });
}
