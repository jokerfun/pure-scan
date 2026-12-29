import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../models/scan_filter.dart';

/// High-speed O(W*H) document enhancement filters using integral images.
class DocumentFilters {
  const DocumentFilters._();

  /// Applies the selected filter and manual brightness/contrast adjustments.
  static img.Image apply(img.Image src, ScanAdjustments adjustments) {
    final w = src.width;
    final h = src.height;
    final rgba = Uint8List.fromList(src.getBytes(order: img.ChannelOrder.rgba));

    switch (adjustments.filter) {
      case ScanFilterType.original:
        break;
      case ScanFilterType.smartEnhance:
        _applySmartEnhance(rgba, w, h);
        break;
      case ScanFilterType.deshadow:
        _applyDeshadow(rgba, w, h);
        break;
      case ScanFilterType.blackAndWhite:
        _applySauvolaBlackAndWhite(rgba, w, h);
        break;
      case ScanFilterType.grayscale:
        _applyGrayscaleAutoLevel(rgba, w, h);
        break;
      case ScanFilterType.inkSave:
        _applyInkSave(rgba, w, h);
        break;
    }

    if (adjustments.brightness.abs() > 1e-3 ||
        (adjustments.contrast - 1.0).abs() > 1e-3) {
      _applyBrightnessContrast(
        rgba,
        brightness: adjustments.brightness,
        contrast: adjustments.contrast,
      );
    }

    return img.Image.fromBytes(
      width: w,
      height: h,
      bytes: rgba.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
  }

  /// Smart document enhancement: removes gentle uneven shadows, boosts text
  /// contrast, preserves official red seals/colors, and sharpens fine strokes.
  static void _applySmartEnhance(Uint8List rgba, int w, int h) {
    final radius = math.max(18, math.min(w, h) ~/ 18);
    final bg = _channelBoxBlur(rgba, w, h, radius);

    for (var i = 0; i < rgba.length; i += 4) {
      final r = rgba[i].toDouble();
      final g = rgba[i + 1].toDouble();
      final b = rgba[i + 2].toDouble();

      final bgR = math.max(36.0, bg[i].toDouble());
      final bgG = math.max(36.0, bg[i + 1].toDouble());
      final bgB = math.max(36.0, bg[i + 2].toDouble());

      // Normalize local illumination gently (70% illumination-corrected + 30% natural color).
      var nr = (r / bgR) * 246.0 * 0.70 + r * 0.30;
      var ng = (g / bgG) * 246.0 * 0.70 + g * 0.30;
      var nb = (b / bgB) * 246.0 * 0.70 + b * 0.30;

      // Crisp contrast curve around midtone 138.
      nr = (nr - 138.0) * 1.28 + 142.0;
      ng = (ng - 138.0) * 1.28 + 142.0;
      nb = (nb - 138.0) * 1.28 + 142.0;

      rgba[i] = nr.round().clamp(0, 255);
      rgba[i + 1] = ng.round().clamp(0, 255);
      rgba[i + 2] = nb.round().clamp(0, 255);
    }

    _applyUnsharpMask(rgba, w, h, amount: 0.45);
  }

  /// Aggressive shadow removal & paper whitening while preserving vivid colors
  /// (such as red company seals, blue ballpoint signatures, or highlighter ink).
  static void _applyDeshadow(Uint8List rgba, int w, int h) {
    final radius = math.max(20, math.min(w, h) ~/ 14);
    final bg = _channelBoxBlur(rgba, w, h, radius);

    for (var i = 0; i < rgba.length; i += 4) {
      final r = rgba[i].toDouble();
      final g = rgba[i + 1].toDouble();
      final b = rgba[i + 2].toDouble();

      final bgLum = math.max(
        32.0,
        0.299 * bg[i] + 0.587 * bg[i + 1] + 0.114 * bg[i + 2],
      );

      // Divide by local illumination luminance so color hues (like red seals) stay intact!
      var nr = (r / bgLum) * 250.0;
      var ng = (g / bgLum) * 250.0;
      var nb = (b / bgLum) * 250.0;

      // Soft paper-white clamp for bright, low-saturation pixels.
      final maxC = math.max(nr, math.max(ng, nb));
      final minC = math.min(nr, math.min(ng, nb));
      final saturation = maxC > 1.0 ? (maxC - minC) / maxC : 0.0;
      final lum = 0.299 * nr + 0.587 * ng + 0.114 * nb;

      if (lum > 212.0 && saturation < 0.16) {
        final t = ((lum - 212.0) / 30.0).clamp(0.0, 1.0);
        nr = nr + (255.0 - nr) * t;
        ng = ng + (255.0 - ng) * t;
        nb = nb + (255.0 - nb) * t;
      } else {
        // Slightly deepen text strokes for print-like crispness.
        nr = (nr - 128.0) * 1.18 + 128.0;
        ng = (ng - 128.0) * 1.18 + 128.0;
        nb = (nb - 128.0) * 1.18 + 128.0;
      }

      rgba[i] = nr.round().clamp(0, 255);
      rgba[i + 1] = ng.round().clamp(0, 255);
      rgba[i + 2] = nb.round().clamp(0, 255);
    }
  }

  /// Sauvola/Bradley adaptive local thresholding computed in O(W*H) using
  /// luminance & squared-luminance integral images.
  static void _applySauvolaBlackAndWhite(Uint8List rgba, int w, int h) {
    final n = w * h;
    final lum = Float64List(n);
    for (var i = 0, p = 0; i < n; i++, p += 4) {
      lum[i] = 0.299 * rgba[p] + 0.587 * rgba[p + 1] + 0.114 * rgba[p + 2];
    }

    final intLum = _buildIntegral(lum, w, h);
    final lumSq = Float64List(n);
    for (var i = 0; i < n; i++) {
      lumSq[i] = lum[i] * lum[i];
    }
    final intSq = _buildIntegral(lumSq, w, h);

    final radius = math.max(12, math.min(w, h) ~/ 28);
    const k = 0.24;
    const rDynamic = 128.0;

    for (var y = 0; y < h; y++) {
      final y0 = math.max(0, y - radius);
      final y1 = math.min(h - 1, y + radius);
      for (var x = 0; x < w; x++) {
        final x0 = math.max(0, x - radius);
        final x1 = math.min(w - 1, x + radius);
        final area = ((x1 - x0 + 1) * (y1 - y0 + 1)).toDouble();

        final sum = _queryIntegral(intLum, w, x0, y0, x1, y1);
        final sumSq = _queryIntegral(intSq, w, x0, y0, x1, y1);
        final mean = sum / area;
        final variance = math.max(0.0, (sumSq / area) - mean * mean);
        final std = math.sqrt(variance);

        // Sauvola threshold with a smooth anti-aliased transition band for readable glyph edges.
        final thresh = mean * (1.0 + k * (std / rDynamic - 1.0)) - 6.0;
        final val = lum[y * w + x];

        int out;
        if (val <= thresh - 10.0) {
          out = 12;
        } else if (val >= thresh + 10.0) {
          out = 255;
        } else {
          final t = (val - (thresh - 10.0)) / 20.0;
          out = (12 + t * 243.0).round().clamp(0, 255);
        }

        final p = (y * w + x) * 4;
        rgba[p] = out;
        rgba[p + 1] = out;
        rgba[p + 2] = out;
      }
    }
  }

  /// High-contrast grayscale with 2%–98% histogram auto-level stretching.
  static void _applyGrayscaleAutoLevel(Uint8List rgba, int w, int h) {
    final hist = Int32List(256);
    final n = w * h;
    final gray = Uint8List(n);

    for (var i = 0, p = 0; i < n; i++, p += 4) {
      final y = (0.2126 * rgba[p] + 0.7152 * rgba[p + 1] + 0.0722 * rgba[p + 2])
          .round()
          .clamp(0, 255);
      gray[i] = y;
      hist[y]++;
    }

    final lowTarget = (n * 0.02).round();
    final highTarget = (n * 0.98).round();
    var cum = 0;
    var low = 0;
    var high = 255;
    var foundLow = false;
    for (var i = 0; i < 256; i++) {
      cum += hist[i];
      if (!foundLow && cum >= lowTarget) {
        low = i;
        foundLow = true;
      }
      if (cum >= highTarget) {
        high = i;
        break;
      }
    }
    final span = math.max(1, high - low);

    for (var i = 0, p = 0; i < n; i++, p += 4) {
      final stretched = (((gray[i] - low) * 255.0) / span).round().clamp(0, 255);
      rgba[p] = stretched;
      rgba[p + 1] = stretched;
      rgba[p + 2] = stretched;
    }
  }

  /// Eco / Ink-saving print filter: pure white background + high-clarity lightened toner ink.
  static void _applyInkSave(Uint8List rgba, int w, int h) {
    _applyDeshadow(rgba, w, h);
    for (var i = 0; i < rgba.length; i += 4) {
      final lum = 0.299 * rgba[i] + 0.587 * rgba[i + 1] + 0.114 * rgba[i + 2];
      // Lift paper to 255 and soften heavy solid fills to save printer ink while keeping text crisp.
      final out = lum > 195.0
          ? 255
          : (52.0 + (lum / 195.0) * 190.0).round().clamp(0, 255);
      rgba[i] = out;
      rgba[i + 1] = out;
      rgba[i + 2] = out;
    }
  }

  static void _applyBrightnessContrast(
    Uint8List rgba, {
    required double brightness,
    required double contrast,
  }) {
    final shift = brightness * 255.0;
    for (var i = 0; i < rgba.length; i += 4) {
      for (var c = 0; c < 3; c++) {
        final v = ((rgba[i + c] - 128.0) * contrast + 128.0 + shift)
            .round()
            .clamp(0, 255);
        rgba[i + c] = v;
      }
    }
  }

  static void _applyUnsharpMask(
    Uint8List rgba,
    int w,
    int h, {
    required double amount,
  }) {
    final copy = Uint8List.fromList(rgba);
    for (var y = 1; y < h - 1; y++) {
      final r0 = (y - 1) * w;
      final r1 = y * w;
      final r2 = (y + 1) * w;
      for (var x = 1; x < w - 1; x++) {
        final cIdx = (r1 + x) * 4;
        for (var ch = 0; ch < 3; ch++) {
          final center = copy[cIdx + ch].toDouble();
          final blur = (copy[(r0 + x - 1) * 4 + ch] +
                  copy[(r0 + x) * 4 + ch] * 2 +
                  copy[(r0 + x + 1) * 4 + ch] +
                  copy[(r1 + x - 1) * 4 + ch] * 2 +
                  center * 4 +
                  copy[(r1 + x + 1) * 4 + ch] * 2 +
                  copy[(r2 + x - 1) * 4 + ch] +
                  copy[(r2 + x) * 4 + ch] * 2 +
                  copy[(r2 + x + 1) * 4 + ch]) /
              16.0;
          final sharp = center + amount * (center - blur);
          rgba[cIdx + ch] = sharp.round().clamp(0, 255);
        }
      }
    }
  }

  /// O(W*H) per-channel box blur via integral images for illumination estimation.
  static Uint8List _channelBoxBlur(Uint8List rgba, int w, int h, int radius) {
    final n = w * h;
    final rArr = Float64List(n);
    final gArr = Float64List(n);
    final bArr = Float64List(n);

    for (var i = 0, p = 0; i < n; i++, p += 4) {
      rArr[i] = rgba[p].toDouble();
      gArr[i] = rgba[p + 1].toDouble();
      bArr[i] = rgba[p + 2].toDouble();
    }

    final intR = _buildIntegral(rArr, w, h);
    final intG = _buildIntegral(gArr, w, h);
    final intB = _buildIntegral(bArr, w, h);

    final out = Uint8List(rgba.length);
    for (var y = 0; y < h; y++) {
      final y0 = math.max(0, y - radius);
      final y1 = math.min(h - 1, y + radius);
      for (var x = 0; x < w; x++) {
        final x0 = math.max(0, x - radius);
        final x1 = math.min(w - 1, x + radius);
        final invArea = 1.0 / ((x1 - x0 + 1) * (y1 - y0 + 1));
        final p = (y * w + x) * 4;
        out[p] = (_queryIntegral(intR, w, x0, y0, x1, y1) * invArea)
            .round()
            .clamp(0, 255);
        out[p + 1] = (_queryIntegral(intG, w, x0, y0, x1, y1) * invArea)
            .round()
            .clamp(0, 255);
        out[p + 2] = (_queryIntegral(intB, w, x0, y0, x1, y1) * invArea)
            .round()
            .clamp(0, 255);
        out[p + 3] = 255;
      }
    }
    return out;
  }

  /// Builds a `(w+1) * (h+1)` summed-area table (integral image).
  static Float64List _buildIntegral(Float64List data, int w, int h) {
    final stride = w + 1;
    final table = Float64List(stride * (h + 1));
    for (var y = 0; y < h; y++) {
      var rowSum = 0.0;
      final srcRow = y * w;
      final dstRow = (y + 1) * stride;
      final prevRow = y * stride;
      for (var x = 0; x < w; x++) {
        rowSum += data[srcRow + x];
        table[dstRow + x + 1] = table[prevRow + x + 1] + rowSum;
      }
    }
    return table;
  }

  static double _queryIntegral(
    Float64List table,
    int w,
    int x0,
    int y0,
    int x1,
    int y1,
  ) {
    final stride = w + 1;
    return table[(y1 + 1) * stride + (x1 + 1)] -
        table[y0 * stride + (x1 + 1)] -
        table[(y1 + 1) * stride + x0] +
        table[y0 * stride + x0];
  }
}
