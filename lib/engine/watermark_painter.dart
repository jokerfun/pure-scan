import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import '../models/watermark_config.dart';

/// Shared WYSIWYG watermark canvas renderer used by BOTH the live UI overlay
/// and the full-resolution offscreen image/PDF export pipeline.
class WatermarkCanvasRenderer {
  const WatermarkCanvasRenderer._();

  static const List<String> cjkFontFallbacks = [
    'PingFang SC',
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'Hiragino Sans GB',
    'Microsoft YaHei',
    'WenQuanYi Zen Hei',
    'sans-serif',
  ];

  /// Height fraction appended to the bottom of the page in [WatermarkMode.marginStamp].
  static double marginStripHeight(Size baseSize, WatermarkConfig config) {
    if (!config.isActive || config.mode != WatermarkMode.marginStamp) {
      return 0.0;
    }
    final shortEdge = math.min(baseSize.width, baseSize.height);
    final scaledFont = (config.fontSize * (shortEdge / 1000.0)).clamp(10.0, 96.0);
    return math.max(shortEdge * 0.068, scaledFont * 2.3);
  }

  /// Paints the configured watermark onto [canvas] for a document of [size].
  ///
  /// When [config.isActive] is false, this is a strict no-op (zero watermark).
  static void paint({
    required Canvas canvas,
    required Size size,
    required WatermarkConfig config,
    DateTime? now,
    bool drawMarginBackground = true,
  }) {
    if (!config.isActive) return;

    final label = config.effectiveText(now: now);
    if (label.isEmpty) return;

    final shortEdge = math.min(size.width, size.height);
    if (shortEdge <= 1.0) return;

    final scale = shortEdge / 1000.0;
    final fontPx = (config.fontSize * scale).clamp(9.0, 140.0);
    final baseColor = Color(config.colorValue);
    final alphaColor = baseColor.withValues(
      alpha: config.opacity.clamp(0.05, 0.95),
    );

    final textStyle = TextStyle(
      color: alphaColor,
      fontSize: fontPx,
      fontWeight: config.bold ? FontWeight.w600 : FontWeight.w400,
      fontFamilyFallback: cjkFontFallbacks,
      letterSpacing: 0.4 * scale,
      height: 1.2,
    );

    canvas.save();
    canvas.clipRect(Offset.zero & size);

    switch (config.mode) {
      case WatermarkMode.tiled:
        _paintTiled(canvas, size, label, textStyle, config, scale);
        break;
      case WatermarkMode.diagonalCenter:
        _paintDiagonalCenter(canvas, size, label, textStyle, config);
        break;
      case WatermarkMode.corner:
        _paintCorner(canvas, size, label, textStyle, config, scale);
        break;
      case WatermarkMode.marginStamp:
        _paintMarginStamp(
          canvas,
          size,
          label,
          textStyle,
          config,
          scale,
          drawBackground: drawMarginBackground,
        );
        break;
    }

    canvas.restore();
  }

  static void _paintTiled(
    Canvas canvas,
    Size size,
    String label,
    TextStyle style,
    WatermarkConfig config,
    double scale,
  ) {
    final tp = _layoutText(label, style);
    final rad = config.angleDegrees * math.pi / 180.0;
    final density = config.spacing.clamp(0.6, 2.4);

    final stepX = math.max(tp.width + 64.0 * scale, 120.0 * scale) * density;
    final stepY = math.max(tp.height + 92.0 * scale, 105.0 * scale) * density;

    final diag = math.sqrt(size.width * size.width + size.height * size.height);
    final cols = (diag / stepX).ceil() + 3;
    final rows = (diag / stepY).ceil() + 3;

    canvas.save();
    canvas.translate(size.width * 0.5, size.height * 0.5);
    canvas.rotate(rad);

    for (var r = -rows; r <= rows; r++) {
      // Stagger alternating rows like brickwork for stronger document coverage.
      final rowOffset = (r.abs() % 2 == 1) ? stepX * 0.5 : 0.0;
      for (var c = -cols; c <= cols; c++) {
        var x = c * stepX + rowOffset - tp.width * 0.5;
        var y = r * stepY - tp.height * 0.5;

        if (config.antiTamperJitter) {
          // Deterministic per-cell micro-perturbation (no flickering on repaint).
          final seed = ((r * 73856093) ^ (c * 19349663)) & 0x7fffffff;
          final jx = (((seed % 100) / 100.0) - 0.5) * 26.0 * scale;
          final jy = ((((seed ~/ 100) % 100) / 100.0) - 0.5) * 18.0 * scale;
          final jAngle = ((((seed ~/ 10000) % 100) / 100.0) - 0.5) * 0.09;

          canvas.save();
          canvas.translate(x + tp.width * 0.5 + jx, y + tp.height * 0.5 + jy);
          canvas.rotate(jAngle);
          tp.paint(canvas, Offset(-tp.width * 0.5, -tp.height * 0.5));
          canvas.restore();
        } else {
          tp.paint(canvas, Offset(x, y));
        }
      }
    }

    canvas.restore();
  }

  static void _paintDiagonalCenter(
    Canvas canvas,
    Size size,
    String label,
    TextStyle style,
    WatermarkConfig config,
  ) {
    final maxWidth = size.width * 0.88;
    final tp = _layoutText(label, style, maxWidth: maxWidth);
    final rad = config.angleDegrees * math.pi / 180.0;

    canvas.save();
    canvas.translate(size.width * 0.5, size.height * 0.5);
    canvas.rotate(rad);

    // Subtle framed seal look if opacity is moderate/high.
    final padX = tp.height * 0.45;
    final padY = tp.height * 0.22;
    final rect = Rect.fromCenter(
      center: Offset.zero,
      width: tp.width + padX * 2,
      height: tp.height + padY * 2,
    );
    final borderPaint = Paint()
      ..color = style.color!.withValues(alpha: (config.opacity * 0.75).clamp(0.05, 0.85))
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.5, tp.height * 0.055);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(tp.height * 0.16)),
      borderPaint,
    );

    tp.paint(canvas, Offset(-tp.width * 0.5, -tp.height * 0.5));
    canvas.restore();
  }

  static void _paintCorner(
    Canvas canvas,
    Size size,
    String label,
    TextStyle style,
    WatermarkConfig config,
    double scale,
  ) {
    final pad = 34.0 * scale;
    final tp = _layoutText(label, style, maxWidth: size.width - pad * 2);

    late Offset pos;
    switch (config.corner) {
      case WatermarkCorner.topLeft:
        pos = Offset(pad, pad);
        break;
      case WatermarkCorner.topRight:
        pos = Offset(size.width - tp.width - pad, pad);
        break;
      case WatermarkCorner.bottomLeft:
        pos = Offset(pad, size.height - tp.height - pad);
        break;
      case WatermarkCorner.bottomRight:
        pos = Offset(size.width - tp.width - pad, size.height - tp.height - pad);
        break;
      case WatermarkCorner.bottomCenter:
        pos = Offset((size.width - tp.width) * 0.5, size.height - tp.height - pad);
        break;
    }

    // Soft translucent backing pill so text remains legible on busy documents.
    final bgRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        pos.dx - 10 * scale,
        pos.dy - 5 * scale,
        tp.width + 20 * scale,
        tp.height + 10 * scale,
      ),
      Radius.circular(6 * scale),
    );
    canvas.drawRRect(
      bgRect,
      Paint()..color = Colors.white.withValues(alpha: 0.42),
    );
    tp.paint(canvas, pos);
  }

  static void _paintMarginStamp(
    Canvas canvas,
    Size size,
    String label,
    TextStyle style,
    WatermarkConfig config,
    double scale, {
    required bool drawBackground,
  }) {
    final stripH = marginStripHeight(size, config);
    final stripTop = size.height - stripH;

    if (drawBackground) {
      canvas.drawRect(
        Rect.fromLTWH(0, stripTop, size.width, stripH),
        Paint()..color = Colors.white,
      );
      canvas.drawLine(
        Offset(24 * scale, stripTop),
        Offset(size.width - 24 * scale, stripTop),
        Paint()
          ..color = const Color(0xFFCBD5E1)
          ..strokeWidth = math.max(1.0, 1.5 * scale),
      );
    }

    final tp = _layoutText(
      label,
      style.copyWith(
        color: Color(config.colorValue).withValues(
          alpha: math.max(0.65, config.opacity.clamp(0.05, 0.95)),
        ),
      ),
      maxWidth: size.width - 48 * scale,
      textAlign: TextAlign.center,
    );

    tp.paint(
      canvas,
      Offset(
        (size.width - tp.width) * 0.5,
        stripTop + (stripH - tp.height) * 0.5,
      ),
    );
  }

  static TextPainter _layoutText(
    String text,
    TextStyle style, {
    double? maxWidth,
    TextAlign textAlign = TextAlign.left,
  }) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textAlign: textAlign,
    );
    tp.layout(maxWidth: maxWidth ?? double.infinity);
    return tp;
  }

  /// Burns [config] into [baseImageBytes] at full resolution via Flutter's Canvas.
  ///
  /// When `!config.isActive`, returns [baseImageBytes] verbatim (zero watermark).
  static Future<Uint8List> renderWatermarkedImageBytes(
    Uint8List baseImageBytes,
    WatermarkConfig config, {
    int jpegQuality = 92,
    bool asPng = false,
    DateTime? now,
  }) async {
    if (!config.isActive) return baseImageBytes;

    final codec = await ui.instantiateImageCodec(baseImageBytes);
    final frame = await codec.getNextFrame();
    final uiImage = frame.image;

    final baseW = uiImage.width;
    final baseH = uiImage.height;
    final extraBottom = config.mode == WatermarkMode.marginStamp
        ? marginStripHeight(
            Size(baseW.toDouble(), baseH.toDouble()),
            config,
          ).round()
        : 0;

    final totalW = baseW;
    final totalH = baseH + extraBottom;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, totalW.toDouble(), totalH.toDouble()),
    );

    if (extraBottom > 0) {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, totalW.toDouble(), totalH.toDouble()),
        Paint()..color = Colors.white,
      );
    }

    canvas.drawImage(uiImage, Offset.zero, Paint());

    paint(
      canvas: canvas,
      size: Size(totalW.toDouble(), totalH.toDouble()),
      config: config,
      now: now,
      drawMarginBackground: true,
    );

    final picture = recorder.endRecording();
    final rendered = await picture.toImage(totalW, totalH);
    uiImage.dispose();

    if (asPng) {
      final pngData = await rendered.toByteData(format: ui.ImageByteFormat.png);
      rendered.dispose();
      if (pngData != null) {
        return pngData.buffer.asUint8List();
      }
      return baseImageBytes;
    }

    final rawRgba = await rendered.toByteData(format: ui.ImageByteFormat.rawRgba);
    rendered.dispose();
    if (rawRgba == null) return baseImageBytes;

    return compute(
      _encodeRgbaToJpg,
      _EncodeRgbaReq(
        rgba: rawRgba.buffer.asUint8List(),
        width: totalW,
        height: totalH,
        quality: jpegQuality,
      ),
    );
  }
}

class _EncodeRgbaReq {
  const _EncodeRgbaReq({
    required this.rgba,
    required this.width,
    required this.height,
    required this.quality,
  });

  final Uint8List rgba;
  final int width;
  final int height;
  final int quality;
}

Uint8List _encodeRgbaToJpg(_EncodeRgbaReq req) {
  final image = img.Image.fromBytes(
    width: req.width,
    height: req.height,
    bytes: req.rgba.buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  return Uint8List.fromList(img.encodeJpg(image, quality: req.quality));
}
