import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/scan_quad.dart';

/// Interactive 4-corner & 4-edge-midpoint document cropper with a live circular
/// 2.4x zoom magnifier loupe for pixel-accurate mobile corner alignment.
class QuadCropOverlay extends StatefulWidget {
  const QuadCropOverlay({
    super.key,
    required this.imageBytes,
    required this.quad,
    required this.onChanged,
  });

  final Uint8List imageBytes;
  final ScanQuad quad;
  final ValueChanged<ScanQuad> onChanged;

  @override
  State<QuadCropOverlay> createState() => _QuadCropOverlayState();
}

class _QuadCropOverlayState extends State<QuadCropOverlay> {
  ui.Image? _decodedImage;
  Uint8List? _lastBytes;

  /// Active drag target: `0..3` for corners, `4..7` for edge midpoints (top/right/bottom/left).
  int? _activeHandle;
  Offset? _dragStartLocal;
  ScanQuad? _dragStartQuad;

  @override
  void initState() {
    super.initState();
    _decodeIfNeeded();
  }

  @override
  void didUpdateWidget(covariant QuadCropOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.imageBytes, _lastBytes)) {
      _decodeIfNeeded();
    }
  }

  @override
  void dispose() {
    _decodedImage?.dispose();
    super.dispose();
  }

  Future<void> _decodeIfNeeded() async {
    final bytes = widget.imageBytes;
    _lastBytes = bytes;
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() {
        _decodedImage?.dispose();
        _decodedImage = frame.image;
      });
    } catch (_) {}
  }

  Rect _computeImageRect(Size containerSize) {
    final img = _decodedImage;
    if (img == null || containerSize.isEmpty) {
      return Rect.fromLTWH(0, 0, containerSize.width, containerSize.height);
    }
    const pad = 20.0;
    final availW = math.max(1.0, containerSize.width - pad * 2);
    final availH = math.max(1.0, containerSize.height - pad * 2);
    final imgAspect = img.width / img.height;
    final boxAspect = availW / availH;

    late double drawW, drawH;
    if (imgAspect > boxAspect) {
      drawW = availW;
      drawH = availW / imgAspect;
    } else {
      drawH = availH;
      drawW = availH * imgAspect;
    }
    final left = (containerSize.width - drawW) * 0.5;
    final top = (containerSize.height - drawH) * 0.5;
    return Rect.fromLTWH(left, top, drawW, drawH);
  }

  Offset _normToScreen(Point2D p, Rect imgRect) => Offset(
        imgRect.left + p.x * imgRect.width,
        imgRect.top + p.y * imgRect.height,
      );

  Point2D _screenToNorm(Offset pos, Rect imgRect) => Point2D(
        ((pos.dx - imgRect.left) / imgRect.width).clamp(0.0, 1.0),
        ((pos.dy - imgRect.top) / imgRect.height).clamp(0.0, 1.0),
      );

  void _onPanStart(DragStartDetails details, Rect imgRect) {
    final pos = details.localPosition;
    const hitRadius = 38.0;

    var bestIdx = -1;
    var bestDist = hitRadius;

    // Prioritize corner handles first.
    final corners = widget.quad.corners;
    for (var i = 0; i < 4; i++) {
      final d = (_normToScreen(corners[i], imgRect) - pos).distance;
      if (d < bestDist) {
        bestDist = d;
        bestIdx = i;
      }
    }

    // Check edge midpoints if no corner was touched.
    if (bestIdx < 0) {
      final mids = widget.quad.edgeMidpoints;
      for (var i = 0; i < 4; i++) {
        final d = (_normToScreen(mids[i], imgRect) - pos).distance;
        if (d < bestDist) {
          bestDist = d;
          bestIdx = 4 + i;
        }
      }
    }

    if (bestIdx >= 0) {
      setState(() {
        _activeHandle = bestIdx;
        _dragStartLocal = pos;
        _dragStartQuad = widget.quad;
      });
    }
  }

  void _onPanUpdate(DragUpdateDetails details, Rect imgRect) {
    final handle = _activeHandle;
    final startQuad = _dragStartQuad;
    final startPos = _dragStartLocal;
    if (handle == null || startQuad == null || startPos == null) return;

    ScanQuad candidate;
    if (handle < 4) {
      final nextPt = _screenToNorm(details.localPosition, imgRect);
      candidate = widget.quad.withCorner(handle, nextPt);
    } else {
      // Edge midpoint drag translates both adjacent corners by the pointer delta.
      final dx = (details.localPosition.dx - startPos.dx) / imgRect.width;
      final dy = (details.localPosition.dy - startPos.dy) / imgRect.height;
      final edge = handle - 4;
      final idxA = edge;
      final idxB = (edge + 1) % 4;
      final cA = startQuad.corners[idxA];
      final cB = startQuad.corners[idxB];
      candidate = startQuad
          .withCorner(idxA, Point2D(cA.x + dx, cA.y + dy))
          .withCorner(idxB, Point2D(cB.x + dx, cB.y + dy));
    }

    if (candidate.isConvex && candidate.normalizedArea > 0.025) {
      widget.onChanged(candidate);
    }
  }

  void _onPanEnd(DragEndDetails _) {
    if (_activeHandle != null) {
      setState(() {
        _activeHandle = null;
        _dragStartLocal = null;
        _dragStartQuad = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final imgRect = _computeImageRect(size);

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (d) => _onPanStart(d, imgRect),
          onPanUpdate: (d) => _onPanUpdate(d, imgRect),
          onPanEnd: _onPanEnd,
          onPanCancel: () => setState(() => _activeHandle = null),
          child: CustomPaint(
            size: size,
            painter: _QuadCropPainter(
              image: _decodedImage,
              imageRect: imgRect,
              quad: widget.quad,
              activeHandle: _activeHandle,
              accentColor: accent,
            ),
          ),
        );
      },
    );
  }
}

class _QuadCropPainter extends CustomPainter {
  _QuadCropPainter({
    required this.image,
    required this.imageRect,
    required this.quad,
    required this.activeHandle,
    required this.accentColor,
  });

  final ui.Image? image;
  final Rect imageRect;
  final ScanQuad quad;
  final int? activeHandle;
  final Color accentColor;

  Offset _toScreen(Point2D p) => Offset(
        imageRect.left + p.x * imageRect.width,
        imageRect.top + p.y * imageRect.height,
      );

  @override
  void paint(Canvas canvas, Size size) {
    final img = image;
    if (img != null) {
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        imageRect,
        Paint()..filterQuality = FilterQuality.medium,
      );
    }

    final pts = quad.corners.map(_toScreen).toList();
    final quadPath = Path()
      ..moveTo(pts[0].dx, pts[0].dy)
      ..lineTo(pts[1].dx, pts[1].dy)
      ..lineTo(pts[2].dx, pts[2].dy)
      ..lineTo(pts[3].dx, pts[3].dy)
      ..close();

    // Dim area outside the crop polygon.
    final outsidePath = Path.combine(
      PathOperation.difference,
      Path()..addRect(imageRect),
      quadPath,
    );
    canvas.drawPath(
      outsidePath,
      Paint()..color = Colors.black.withValues(alpha: 0.48),
    );

    // Subtle internal perspective rule-of-thirds grid lines.
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.35)
      ..strokeWidth = 1.0;
    for (final t in [1 / 3, 2 / 3]) {
      final top = Offset.lerp(pts[0], pts[1], t)!;
      final bottom = Offset.lerp(pts[3], pts[2], t)!;
      canvas.drawLine(top, bottom, gridPaint);

      final left = Offset.lerp(pts[0], pts[3], t)!;
      final right = Offset.lerp(pts[1], pts[2], t)!;
      canvas.drawLine(left, right, gridPaint);
    }

    // Crisp quad outline.
    canvas.drawPath(
      quadPath,
      Paint()
        ..color = accentColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeJoin = StrokeJoin.round,
    );

    // Edge midpoint pill handles.
    final mids = quad.edgeMidpoints.map(_toScreen).toList();
    for (var i = 0; i < 4; i++) {
      final isSelected = activeHandle == 4 + i;
      final pA = pts[i];
      final pB = pts[(i + 1) % 4];
      final angle = math.atan2(pB.dy - pA.dy, pB.dx - pA.dx);

      canvas.save();
      canvas.translate(mids[i].dx, mids[i].dy);
      canvas.rotate(angle);
      final pillRect = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: 22, height: 8),
        const Radius.circular(4),
      );
      canvas.drawRRect(
        pillRect,
        Paint()..color = isSelected ? accentColor : Colors.white,
      );
      canvas.drawRRect(
        pillRect,
        Paint()
          ..color = accentColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
      canvas.restore();
    }

    // 4 Corner precision rings.
    for (var i = 0; i < 4; i++) {
      final isSelected = activeHandle == i;
      final r = isSelected ? 15.0 : 12.0;
      canvas.drawCircle(
        pts[i],
        r,
        Paint()..color = isSelected ? accentColor : Colors.white.withValues(alpha: 0.92),
      );
      canvas.drawCircle(
        pts[i],
        r,
        Paint()
          ..color = isSelected ? Colors.white : accentColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.8,
      );
      canvas.drawCircle(
        pts[i],
        2.5,
        Paint()..color = isSelected ? Colors.white : accentColor,
      );
    }

    // Live circular zoom loupe when dragging a corner handle!
    if (img != null && activeHandle != null && activeHandle! < 4) {
      _drawLoupe(canvas, size, img, quad.corners[activeHandle!], pts[activeHandle!]);
    }
  }

  void _drawLoupe(
    Canvas canvas,
    Size size,
    ui.Image img,
    Point2D normPt,
    Offset screenPt,
  ) {
    const loupeRadius = 56.0;
    // Place loupe at top-left or top-right opposite the active finger so thumb never obscures it.
    final placeRight = screenPt.dx < size.width * 0.5;
    final center = Offset(
      placeRight ? size.width - loupeRadius - 18 : loupeRadius + 18,
      loupeRadius + 16,
    );

    final srcCenter = Offset(normPt.x * img.width, normPt.y * img.height);
    final sampleHalf = math.min(img.width, img.height) * 0.085;
    final srcRect = Rect.fromCenter(
      center: srcCenter,
      width: sampleHalf * 2,
      height: sampleHalf * 2,
    );
    final dstRect = Rect.fromCircle(center: center, radius: loupeRadius);

    canvas.save();
    // Soft drop shadow behind loupe.
    canvas.drawCircle(
      center + const Offset(0, 4),
      loupeRadius + 2,
      Paint()..color = Colors.black.withValues(alpha: 0.35),
    );

    canvas.clipPath(Path()..addOval(dstRect));
    canvas.drawRect(dstRect, Paint()..color = const Color(0xFF0F172A));
    canvas.drawImageRect(
      img,
      srcRect,
      dstRect,
      Paint()..filterQuality = FilterQuality.medium,
    );

    // Crosshair inside loupe.
    final crossPaint = Paint()
      ..color = accentColor
      ..strokeWidth = 1.6;
    canvas.drawLine(
      Offset(center.dx - 16, center.dy),
      Offset(center.dx + 16, center.dy),
      crossPaint,
    );
    canvas.drawLine(
      Offset(center.dx, center.dy - 16),
      Offset(center.dx, center.dy + 16),
      crossPaint,
    );
    canvas.restore();

    canvas.drawCircle(
      center,
      loupeRadius,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0,
    );
    canvas.drawCircle(
      center,
      loupeRadius + 1.5,
      Paint()
        ..color = accentColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(covariant _QuadCropPainter oldDelegate) =>
      oldDelegate.image != image ||
      oldDelegate.imageRect != imageRect ||
      oldDelegate.quad != quad ||
      oldDelegate.activeHandle != activeHandle ||
      oldDelegate.accentColor != accentColor;
}
