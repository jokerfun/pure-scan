import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pure_scan/engine/export_engine.dart';
import 'package:pure_scan/engine/id_card_composer.dart';
import 'package:pure_scan/engine/watermark_painter.dart';
import 'package:pure_scan/models/watermark_config.dart';

Uint8List _makeSolidPageJpg(int w, int h, int r, int g, int b) {
  final image = img.Image(width: w, height: h);
  img.fill(image, color: img.ColorRgb8(r, g, b));
  return Uint8List.fromList(img.encodeJpg(image, quality: 92));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WatermarkConfig invariants', () {
    test('Default watermark is strictly OFF (zero forced watermark)', () {
      const cfg = WatermarkConfig.none();
      expect(cfg.enabled, isFalse);
      expect(cfg.isActive, isFalse);
      expect(cfg.effectiveText(), isEmpty);
    });

    test('JSON serialization preserves CJK text and all settings', () {
      const original = WatermarkConfig(
        enabled: true,
        text: '仅限办理银行业务使用 · 他用无效',
        includeDate: true,
        mode: WatermarkMode.tiled,
        corner: WatermarkCorner.bottomLeft,
        opacity: 0.31,
        fontSize: 28,
        angleDegrees: -35,
        spacing: 1.25,
        colorValue: 0xFFDC2626,
        antiTamperJitter: true,
        bold: true,
      );

      final restored = WatermarkConfig.fromJson(original.toJson());
      expect(restored, equals(original));
      expect(
        restored.effectiveText(now: DateTime(2026, 12, 29)),
        equals('仅限办理银行业务使用 · 他用无效 · 2026-12-29'),
      );
    });
  });

  group('WatermarkCanvasRenderer', () {
    test('Returns exact original bytes untouched when watermark is disabled',
        () async {
      final base = _makeSolidPageJpg(400, 560, 250, 250, 250);
      final out = await WatermarkCanvasRenderer.renderWatermarkedImageBytes(
        base,
        const WatermarkConfig.none(),
      );
      expect(identical(out, base), isTrue);
    });

    test('Renders custom Chinese tiled watermark cleanly onto image', () async {
      final base = _makeSolidPageJpg(500, 700, 255, 255, 255);
      const cfg = WatermarkConfig(
        enabled: true,
        text: '仅供租房备案使用 · 复印无效',
        mode: WatermarkMode.tiled,
        opacity: 0.35,
        colorValue: 0xFFDC2626,
        antiTamperJitter: true,
      );
      final out = await WatermarkCanvasRenderer.renderWatermarkedImageBytes(
        base,
        cfg,
      );
      expect(out, isNotEmpty);
      final decoded = img.decodeImage(out);
      expect(decoded, isNotNull);
      expect(decoded!.width, equals(500));
      expect(decoded.height, equals(700));
    });

    test('MarginStamp mode appends a dedicated white declaration strip',
        () async {
      final base = _makeSolidPageJpg(500, 700, 240, 240, 240);
      const cfg = WatermarkConfig(
        enabled: true,
        text: '声明：本件仅限指定业务办理使用',
        mode: WatermarkMode.marginStamp,
        opacity: 0.85,
      );
      final out = await WatermarkCanvasRenderer.renderWatermarkedImageBytes(
        base,
        cfg,
      );
      final decoded = img.decodeImage(out)!;
      expect(decoded.width, equals(500));
      expect(decoded.height, greaterThan(720));
    });
  });

  group('IdCardComposer & ExportEngine', () {
    test('IdCardComposer produces exact 1:1 A4 200-DPI sheet (1654x2339)',
        () async {
      final front = _makeSolidPageJpg(680, 430, 200, 225, 245);
      final back = _makeSolidPageJpg(680, 430, 220, 235, 245);

      final sheet = await IdCardComposer.composeA4Sheet(
        frontBytes: front,
        backBytes: back,
      );
      final decoded = img.decodeImage(sheet)!;
      expect(decoded.width, equals(IdCardComposer.a4Width));
      expect(decoded.height, equals(IdCardComposer.a4Height));
    });

    test('ExportEngine.buildPdf outputs valid multi-page PDF without forced branding',
        () async {
      final p1 = _makeSolidPageJpg(600, 840, 250, 250, 250);
      final p2 = _makeSolidPageJpg(600, 840, 245, 245, 250);

      final pdfBytes = await ExportEngine.buildPdf(
        pageImages: [p1, p2],
        options: const ExportOptions(
          format: ExportFormat.pdf,
          pdfPageSize: PdfPageSizeOption.a4,
          marginPt: 16,
          includePageNumbers: true,
        ),
        documentTitle: 'Test Clean Scan',
      );

      expect(pdfBytes.length, greaterThan(1000));
      final header = ascii.decode(pdfBytes.sublist(0, 5));
      expect(header, equals('%PDF-'));

      // Verify no forced CamScanner / app watermark strings injected in PDF stream.
      final rawLatin = latin1.decode(pdfBytes, allowInvalid: true);
      expect(rawLatin.contains('Scanned by'), isFalse);
      expect(rawLatin.contains('CamScanner'), isFalse);
    });

    test('ExportEngine.stitchLongImage vertically concatenates pages', () async {
      final p1 = _makeSolidPageJpg(600, 800, 250, 240, 240);
      final p2 = _makeSolidPageJpg(600, 800, 240, 250, 240);

      final longImg = await ExportEngine.stitchLongImage(
        [p1, p2],
        targetWidth: 600,
        gapPx: 20,
      );
      final decoded = img.decodeImage(longImg)!;
      expect(decoded.width, equals(600));
      expect(decoded.height, equals(1620));
    });
  });
}
