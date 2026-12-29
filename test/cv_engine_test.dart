import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pure_scan/engine/document_filters.dart';
import 'package:pure_scan/engine/edge_detector.dart';
import 'package:pure_scan/engine/homography.dart';
import 'package:pure_scan/models/scan_filter.dart';
import 'package:pure_scan/models/scan_quad.dart';
import 'package:pure_scan/services/sample_generator.dart';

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
  });

  group('DocumentEdgeDetector', () {
    test('detects crooked synthetic document corners accurately', () async {
      final sampleBytes =
          await SampleScanGenerator.generateCrookedDocumentSample();
      final decoded = img.decodeImage(sampleBytes)!;

      final detected = DocumentEdgeDetector.detect(decoded);
      expect(detected.isConvex, isTrue);

      // Expected ground truth corners used in SampleScanGenerator.
      const gt = ScanQuad(
        topLeft: Point2D(0.14, 0.11),
        topRight: Point2D(0.89, 0.08),
        bottomRight: Point2D(0.84, 0.91),
        bottomLeft: Point2D(0.09, 0.87),
      );

      for (var i = 0; i < 4; i++) {
        final err = detected.corners[i].distanceTo(gt.corners[i]);
        expect(
          err,
          lessThan(0.06),
          reason:
              'Corner $i expected near ${gt.corners[i]}, got ${detected.corners[i]} (err=$err)',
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

      // Check bottom-right shadow region becomes bright paper while still containing red seal pixels.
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
