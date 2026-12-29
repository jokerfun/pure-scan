import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../engine/watermark_painter.dart';
import '../models/watermark_config.dart';

/// Displays a scanned page image with a pixel-accurate WYSIWYG overlay of
/// [WatermarkConfig], matching exported JPG/PNG/PDF output 1:1.
class WatermarkedPageView extends StatelessWidget {
  const WatermarkedPageView({
    super.key,
    required this.imageBytes,
    required this.watermark,
    this.borderRadius = 10.0,
    this.showShadow = true,
  });

  final Uint8List imageBytes;
  final WatermarkConfig watermark;
  final double borderRadius;
  final bool showShadow;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: showShadow
          ? BoxDecoration(
              borderRadius: BorderRadius.circular(borderRadius),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.10),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ],
            )
          : null,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: Container(
          color: Colors.white,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              Image.memory(
                imageBytes,
                fit: BoxFit.contain,
                gaplessPlayback: true,
              ),
              if (watermark.isActive)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _WatermarkOverlayPainter(watermark),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WatermarkOverlayPainter extends CustomPainter {
  const _WatermarkOverlayPainter(this.config);

  final WatermarkConfig config;

  @override
  void paint(Canvas canvas, Size size) {
    WatermarkCanvasRenderer.paint(
      canvas: canvas,
      size: size,
      config: config,
      drawMarginBackground: true,
    );
  }

  @override
  bool shouldRepaint(covariant _WatermarkOverlayPainter oldDelegate) =>
      oldDelegate.config != config;
}
