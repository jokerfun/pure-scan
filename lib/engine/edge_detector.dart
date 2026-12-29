import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../models/scan_quad.dart';

/// Automatic 4-corner document edge detector running purely on-device.
///
/// Combines dual detection strategies for high reliability across backgrounds:
/// 1. Otsu adaptive paper-brightness segmentation + connected component convex hull
///    (excels on bright documents resting on dark/wood/desk backgrounds).
/// 2. Sobel gradient magnitude + adaptive edge-threshold convex hull
///    (handles colored paper or complex desks).
///
/// Both candidate hulls are reduced to optimal 4-vertex quadrilaterals via
/// iterative minimum-area-loss polygon simplification and scored by area,
/// corner-angle sanity, and gradient energy along the 4 edges.
class DocumentEdgeDetector {
  const DocumentEdgeDetector._();

  static const int _analysisMaxSide = 260;

  /// Detects document boundaries in [src] and returns a normalized [ScanQuad].
  /// Falls back cleanly to [ScanQuad.defaultInset] if no clear document is found.
  static ScanQuad detect(img.Image src) {
    final scale = _analysisMaxSide / math.max(src.width, src.height);
    final img.Image small = scale < 1.0
        ? img.copyResize(
            src,
            width: math.max(32, (src.width * scale).round()),
            height: math.max(32, (src.height * scale).round()),
            interpolation: img.Interpolation.linear,
          )
        : src;

    final w = small.width;
    final h = small.height;
    final rgba = small.getBytes(order: img.ChannelOrder.rgba);

    // Luminance buffer [0..255].
    final gray = Float32List(w * h);
    for (var i = 0, p = 0; i < gray.length; i++, p += 4) {
      gray[i] = 0.299 * rgba[p] + 0.587 * rgba[p + 1] + 0.114 * rgba[p + 2];
    }

    // 5x5 Gaussian smoothing suppresses internal text lines while keeping outer edges crisp.
    final blurred = _gaussianBlur5x5(gray, w, h);

    // Sobel gradient magnitude used both for candidate #2 and for scoring all candidates.
    final grad = _sobelMagnitude(blurred, w, h);

    final candidates = <_ScoredQuad>[];

    // Strategy 1: Otsu bright-document foreground component (white/light paper on darker desk).
    final otsuQuad = _detectViaOtsuForeground(blurred, grad, w, h, brightTarget: true);
    if (otsuQuad != null) candidates.add(otsuQuad);

    // Strategy 1b: Dark document on bright white surface.
    final darkQuad = _detectViaOtsuForeground(blurred, grad, w, h, brightTarget: false);
    if (darkQuad != null) candidates.add(darkQuad);

    // Strategy 2: Strong Sobel outer-edge hull.
    final edgeQuad = _detectViaSobelEdges(grad, w, h);
    if (edgeQuad != null) candidates.add(edgeQuad);

    if (candidates.isEmpty) {
      return ScanQuad.defaultInset;
    }

    candidates.sort((a, b) => b.score.compareTo(a.score));
    return candidates.first.quad.clamp();
  }

  static _ScoredQuad? _detectViaOtsuForeground(
    Float32List blurred,
    Float32List grad,
    int w,
    int h, {
    required bool brightTarget,
  }) {
    final threshold = _computeOtsuThreshold(blurred);
    final mask = Uint8List(w * h);
    for (var i = 0; i < mask.length; i++) {
      final isFg = brightTarget ? blurred[i] >= threshold : blurred[i] <= threshold;
      mask[i] = isFg ? 1 : 0;
    }

    // 3x3 morphological open then close to suppress stray speckles and bridge edge gaps.
    final cleaned = _morphClose(_morphOpen(mask, w, h), w, h);

    // Find largest connected component that does not swallow the entire border.
    final boundaryPts = _largestDocumentComponentBoundary(cleaned, w, h);
    if (boundaryPts == null || boundaryPts.length < 12) return null;

    return _fitAndScoreQuad(boundaryPts, grad, w, h);
  }

  static _ScoredQuad? _detectViaSobelEdges(Float32List grad, int w, int h) {
    // Determine 88th percentile gradient threshold.
    final sorted = Float32List.fromList(grad)..sort();
    final thresh = math.max(18.0, sorted[(sorted.length * 0.88).floor()]);

    final mask = Uint8List(w * h);
    // Skip outer 2px border noise.
    for (var y = 2; y < h - 2; y++) {
      final row = y * w;
      for (var x = 2; x < w - 2; x++) {
        if (grad[row + x] >= thresh) {
          mask[row + x] = 1;
        }
      }
    }

    final closed = _morphClose(mask, w, h);
    final pts = <Point2D>[];
    for (var y = 2; y < h - 2; y++) {
      final row = y * w;
      for (var x = 2; x < w - 2; x++) {
        if (closed[row + x] == 1) {
          pts.add(Point2D(x.toDouble(), y.toDouble()));
        }
      }
    }
    if (pts.length < 20) return null;

    return _fitAndScoreQuad(pts, grad, w, h);
  }

  static _ScoredQuad? _fitAndScoreQuad(
    List<Point2D> pixelPoints,
    Float32List grad,
    int w,
    int h,
  ) {
    final hull = _convexHull(pixelPoints);
    if (hull.length < 4) return null;

    final quadPts = _reducePolygonToQuad(hull);
    if (quadPts == null || quadPts.length != 4) return null;

    final normPts = quadPts
        .map((p) => Point2D(p.x / (w - 1), p.y / (h - 1)))
        .toList();
    final quad = ScanQuad.fromUnordered(normPts);

    if (!quad.isConvex) return null;

    final area = quad.normalizedArea;
    if (area < 0.08 || area > 0.96) return null;

    // Validate interior angles are reasonable for a photographed rectangular document (38°..145°).
    final cornersPx = quad.corners
        .map((p) => Point2D(p.x * (w - 1), p.y * (h - 1)))
        .toList();
    var anglePenalty = 1.0;
    for (var i = 0; i < 4; i++) {
      final prev = cornersPx[(i + 3) % 4];
      final curr = cornersPx[i];
      final next = cornersPx[(i + 1) % 4];
      final ang = _interiorAngleDegrees(prev, curr, next);
      if (ang < 38.0 || ang > 145.0) return null;
      // Gently reward near-90° corners.
      final dev = (ang - 90.0).abs();
      anglePenalty *= (1.0 - dev / 180.0);
    }

    // Measure average gradient energy along the 4 edges of the candidate quad.
    final edgeEnergy = _sampleQuadEdgeGradient(cornersPx, grad, w, h);
    if (edgeEnergy < 6.0) return null;

    // Penalize quads hugging the literal image frame border (often background bleed).
    var borderTouchCount = 0;
    for (final c in quad.corners) {
      if (c.x < 0.015 || c.x > 0.985 || c.y < 0.015 || c.y > 0.985) {
        borderTouchCount++;
      }
    }
    final borderPenalty = borderTouchCount >= 3 ? 0.55 : 1.0;

    final score = edgeEnergy * math.sqrt(area) * (0.4 + 0.6 * anglePenalty) * borderPenalty;
    return _ScoredQuad(quad, score);
  }

  /// Reduces a convex polygon (with >= 4 vertices) down to its 4 dominant corners
  /// by iteratively removing the vertex that causes the smallest triangle area loss.
  static List<Point2D>? _reducePolygonToQuad(List<Point2D> hull) {
    if (hull.length < 4) return null;
    final poly = List<Point2D>.from(hull);

    while (poly.length > 4) {
      var minArea = double.infinity;
      var removeIdx = -1;
      final n = poly.length;

      for (var i = 0; i < n; i++) {
        final prev = poly[(i + n - 1) % n];
        final curr = poly[i];
        final next = poly[(i + 1) % n];
        final triArea = ((curr.x - prev.x) * (next.y - prev.y) -
                (curr.y - prev.y) * (next.x - prev.x))
            .abs() *
            0.5;
        if (triArea < minArea) {
          minArea = triArea;
          removeIdx = i;
        }
      }
      if (removeIdx < 0) break;
      poly.removeAt(removeIdx);
    }

    return poly.length == 4 ? poly : null;
  }

  /// Andrew's monotone-chain 2D convex hull in O(n log n).
  static List<Point2D> _convexHull(List<Point2D> points) {
    if (points.length <= 3) return List<Point2D>.from(points);
    final pts = List<Point2D>.from(points)
      ..sort((a, b) {
        final cmpX = a.x.compareTo(b.x);
        return cmpX != 0 ? cmpX : a.y.compareTo(b.y);
      });

    double cross(Point2D o, Point2D a, Point2D b) =>
        (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x);

    final lower = <Point2D>[];
    for (final p in pts) {
      while (lower.length >= 2 &&
          cross(lower[lower.length - 2], lower[lower.length - 1], p) <= 0) {
        lower.removeLast();
      }
      lower.add(p);
    }

    final upper = <Point2D>[];
    for (var i = pts.length - 1; i >= 0; i--) {
      final p = pts[i];
      while (upper.length >= 2 &&
          cross(upper[upper.length - 2], upper[upper.length - 1], p) <= 0) {
        upper.removeLast();
      }
      upper.add(p);
    }

    lower.removeLast();
    upper.removeLast();
    return [...lower, ...upper];
  }

  /// Finds the largest foreground connected component and extracts its boundary pixels.
  static List<Point2D>? _largestDocumentComponentBoundary(
    Uint8List mask,
    int w,
    int h,
  ) {
    final labels = Int32List(w * h);
    var currentLabel = 0;
    final sizes = <int, int>{};
    final borderTouches = <int, int>{};
    final queue = Int32List(w * h);

    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final idx = y * w + x;
        if (mask[idx] == 0 || labels[idx] != 0) continue;

        currentLabel++;
        var head = 0;
        var tail = 0;
        queue[tail++] = idx;
        labels[idx] = currentLabel;
        var count = 0;
        var borderHits = 0;

        while (head < tail) {
          final cur = queue[head++];
          count++;
          final cx = cur % w;
          final cy = cur ~/ w;
          if (cx == 0 || cx == w - 1 || cy == 0 || cy == h - 1) {
            borderHits++;
          }

          if (cx > 0) {
            final n = cur - 1;
            if (mask[n] == 1 && labels[n] == 0) {
              labels[n] = currentLabel;
              queue[tail++] = n;
            }
          }
          if (cx + 1 < w) {
            final n = cur + 1;
            if (mask[n] == 1 && labels[n] == 0) {
              labels[n] = currentLabel;
              queue[tail++] = n;
            }
          }
          if (cy > 0) {
            final n = cur - w;
            if (mask[n] == 1 && labels[n] == 0) {
              labels[n] = currentLabel;
              queue[tail++] = n;
            }
          }
          if (cy + 1 < h) {
            final n = cur + w;
            if (mask[n] == 1 && labels[n] == 0) {
              labels[n] = currentLabel;
              queue[tail++] = n;
            }
          }
        }

        sizes[currentLabel] = count;
        borderTouches[currentLabel] = borderHits;
      }
    }

    if (sizes.isEmpty) return null;

    final totalPixels = w * h;
    final perimeterLimit = (w + h) * 1.1; // reject full-frame background components
    var bestLabel = -1;
    var bestSize = 0;

    for (final entry in sizes.entries) {
      final areaRatio = entry.value / totalPixels;
      if (areaRatio < 0.08 || areaRatio > 0.94) continue;
      if ((borderTouches[entry.key] ?? 0) > perimeterLimit) continue;
      if (entry.value > bestSize) {
        bestSize = entry.value;
        bestLabel = entry.key;
      }
    }

    if (bestLabel < 0) return null;

    final boundary = <Point2D>[];
    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        final idx = row + x;
        if (labels[idx] != bestLabel) continue;
        final isEdge = x == 0 ||
            x == w - 1 ||
            y == 0 ||
            y == h - 1 ||
            labels[idx - 1] != bestLabel ||
            labels[idx + 1] != bestLabel ||
            labels[idx - w] != bestLabel ||
            labels[idx + w] != bestLabel;
        if (isEdge) {
          boundary.add(Point2D(x.toDouble(), y.toDouble()));
        }
      }
    }
    return boundary;
  }

  static double _sampleQuadEdgeGradient(
    List<Point2D> cornersPx,
    Float32List grad,
    int w,
    int h,
  ) {
    var total = 0.0;
    var count = 0;
    for (var i = 0; i < 4; i++) {
      final a = cornersPx[i];
      final b = cornersPx[(i + 1) % 4];
      const steps = 32;
      for (var s = 1; s < steps; s++) {
        final t = s / steps;
        final cx = (a.x + (b.x - a.x) * t).round().clamp(1, w - 2);
        final cy = (a.y + (b.y - a.y) * t).round().clamp(1, h - 2);
        // Take max gradient in a 3x3 neighborhood around the sampled line point.
        var localMax = 0.0;
        for (var dy = -1; dy <= 1; dy++) {
          final r = (cy + dy) * w;
          for (var dx = -1; dx <= 1; dx++) {
            final g = grad[r + cx + dx];
            if (g > localMax) localMax = g;
          }
        }
        total += localMax;
        count++;
      }
    }
    return count == 0 ? 0.0 : total / count;
  }

  static double _interiorAngleDegrees(Point2D a, Point2D b, Point2D c) {
    final v1x = a.x - b.x;
    final v1y = a.y - b.y;
    final v2x = c.x - b.x;
    final v2y = c.y - b.y;
    final mag1 = math.sqrt(v1x * v1x + v1y * v1y);
    final mag2 = math.sqrt(v2x * v2x + v2y * v2y);
    if (mag1 < 1e-6 || mag2 < 1e-6) return 0.0;
    final cosA = ((v1x * v2x + v1y * v2y) / (mag1 * mag2)).clamp(-1.0, 1.0);
    return math.acos(cosA) * 180.0 / math.pi;
  }

  static double _computeOtsuThreshold(Float32List gray) {
    final hist = Int32List(256);
    for (var i = 0; i < gray.length; i++) {
      hist[gray[i].round().clamp(0, 255)]++;
    }
    final total = gray.length;
    var sumAll = 0.0;
    for (var i = 0; i < 256; i++) {
      sumAll += i * hist[i];
    }

    var sumB = 0.0;
    var wB = 0;
    var maxVar = -1.0;
    var bestT = 128;

    for (var t = 0; t < 256; t++) {
      wB += hist[t];
      if (wB == 0) continue;
      final wF = total - wB;
      if (wF == 0) break;

      sumB += t * hist[t];
      final mB = sumB / wB;
      final mF = (sumAll - sumB) / wF;
      final between = wB * wF * (mB - mF) * (mB - mF);
      if (between > maxVar) {
        maxVar = between;
        bestT = t;
      }
    }
    return bestT.toDouble();
  }

  static Float32List _gaussianBlur5x5(Float32List src, int w, int h) {
    const k = [1.0, 4.0, 6.0, 4.0, 1.0];
    final tmp = Float32List(w * h);
    final dst = Float32List(w * h);

    // Horizontal pass.
    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        var sum = 0.0;
        for (var i = -2; i <= 2; i++) {
          final sx = (x + i).clamp(0, w - 1);
          sum += src[row + sx] * k[i + 2];
        }
        tmp[row + x] = sum / 16.0;
      }
    }
    // Vertical pass.
    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        var sum = 0.0;
        for (var i = -2; i <= 2; i++) {
          final sy = (y + i).clamp(0, h - 1);
          sum += tmp[sy * w + x] * k[i + 2];
        }
        dst[row + x] = sum / 16.0;
      }
    }
    return dst;
  }

  static Float32List _sobelMagnitude(Float32List gray, int w, int h) {
    final grad = Float32List(w * h);
    for (var y = 1; y < h - 1; y++) {
      final r0 = (y - 1) * w;
      final r1 = y * w;
      final r2 = (y + 1) * w;
      for (var x = 1; x < w - 1; x++) {
        final gx = -gray[r0 + x - 1] +
            gray[r0 + x + 1] -
            2.0 * gray[r1 + x - 1] +
            2.0 * gray[r1 + x + 1] -
            gray[r2 + x - 1] +
            gray[r2 + x + 1];
        final gy = -gray[r0 + x - 1] -
            2.0 * gray[r0 + x] -
            gray[r0 + x + 1] +
            gray[r2 + x - 1] +
            2.0 * gray[r2 + x] +
            gray[r2 + x + 1];
        grad[r1 + x] = math.sqrt(gx * gx + gy * gy) * 0.25;
      }
    }
    return grad;
  }

  static Uint8List _morphOpen(Uint8List src, int w, int h) =>
      _dilate3x3(_erode3x3(src, w, h), w, h);

  static Uint8List _morphClose(Uint8List src, int w, int h) =>
      _erode3x3(_dilate3x3(src, w, h), w, h);

  static Uint8List _erode3x3(Uint8List src, int w, int h) {
    final dst = Uint8List(w * h);
    for (var y = 1; y < h - 1; y++) {
      final r0 = (y - 1) * w;
      final r1 = y * w;
      final r2 = (y + 1) * w;
      for (var x = 1; x < w - 1; x++) {
        if (src[r0 + x - 1] == 1 &&
            src[r0 + x] == 1 &&
            src[r0 + x + 1] == 1 &&
            src[r1 + x - 1] == 1 &&
            src[r1 + x] == 1 &&
            src[r1 + x + 1] == 1 &&
            src[r2 + x - 1] == 1 &&
            src[r2 + x] == 1 &&
            src[r2 + x + 1] == 1) {
          dst[r1 + x] = 1;
        }
      }
    }
    return dst;
  }

  static Uint8List _dilate3x3(Uint8List src, int w, int h) {
    final dst = Uint8List(w * h);
    for (var y = 1; y < h - 1; y++) {
      final r0 = (y - 1) * w;
      final r1 = y * w;
      final r2 = (y + 1) * w;
      for (var x = 1; x < w - 1; x++) {
        if (src[r0 + x - 1] == 1 ||
            src[r0 + x] == 1 ||
            src[r0 + x + 1] == 1 ||
            src[r1 + x - 1] == 1 ||
            src[r1 + x] == 1 ||
            src[r1 + x + 1] == 1 ||
            src[r2 + x - 1] == 1 ||
            src[r2 + x] == 1 ||
            src[r2 + x + 1] == 1) {
          dst[r1 + x] = 1;
        }
      }
    }
    return dst;
  }
}

class _ScoredQuad {
  const _ScoredQuad(this.quad, this.score);
  final ScanQuad quad;
  final double score;
}
