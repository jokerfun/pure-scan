import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../models/scan_quad.dart';

/// 3x3 Projective Homography matrix mapping `(u, v)` -> `(x, y)`.
///
/// ```
/// x = (h[0]*u + h[1]*v + h[2]) / (h[6]*u + h[7]*v + 1)
/// y = (h[3]*u + h[4]*v + h[5]) / (h[6]*u + h[7]*v + 1)
/// ```
class HomographyMatrix {
  const HomographyMatrix(this.h);

  /// 8 parameters `[h0, h1, h2, h3, h4, h5, h6, h7]` with `h8 = 1.0`.
  final Float64List h;

  /// Transforms a point `(u, v)` using this projective matrix.
  Point2D transform(double u, double v) {
    final denom = h[6] * u + h[7] * v + 1.0;
    if (denom.abs() < 1e-12) {
      return const Point2D(0, 0);
    }
    final x = (h[0] * u + h[1] * v + h[2]) / denom;
    final y = (h[3] * u + h[4] * v + h[5]) / denom;
    return Point2D(x, y);
  }

  /// Solves the 8-DOF homography mapping [from] 4 points to [to] 4 points
  /// using Gaussian elimination with partial pivoting.
  static HomographyMatrix? solve(List<Point2D> from, List<Point2D> to) {
    if (from.length != 4 || to.length != 4) return null;

    // Augmented matrix [A | b] of size 8 x 9.
    final m = List<Float64List>.generate(8, (_) => Float64List(9));

    for (var i = 0; i < 4; i++) {
      final u = from[i].x;
      final v = from[i].y;
      final x = to[i].x;
      final y = to[i].y;

      final r1 = m[2 * i];
      r1[0] = u;
      r1[1] = v;
      r1[2] = 1.0;
      r1[3] = 0.0;
      r1[4] = 0.0;
      r1[5] = 0.0;
      r1[6] = -u * x;
      r1[7] = -v * x;
      r1[8] = x;

      final r2 = m[2 * i + 1];
      r2[0] = 0.0;
      r2[1] = 0.0;
      r2[2] = 0.0;
      r2[3] = u;
      r2[4] = v;
      r2[5] = 1.0;
      r2[6] = -u * y;
      r2[7] = -v * y;
      r2[8] = y;
    }

    // Forward elimination with partial pivoting.
    for (var col = 0; col < 8; col++) {
      var pivotRow = col;
      var maxAbs = m[col][col].abs();
      for (var row = col + 1; row < 8; row++) {
        final v = m[row][col].abs();
        if (v > maxAbs) {
          maxAbs = v;
          pivotRow = row;
        }
      }
      if (maxAbs < 1e-12) return null;

      if (pivotRow != col) {
        final tmp = m[col];
        m[col] = m[pivotRow];
        m[pivotRow] = tmp;
      }

      final pivotVal = m[col][col];
      for (var j = col; j < 9; j++) {
        m[col][j] /= pivotVal;
      }

      for (var row = 0; row < 8; row++) {
        if (row == col) continue;
        final factor = m[row][col];
        if (factor == 0.0) continue;
        for (var j = col; j < 9; j++) {
          m[row][j] -= factor * m[col][j];
        }
      }
    }

    final result = Float64List(8);
    for (var i = 0; i < 8; i++) {
      result[i] = m[i][8];
    }
    return HomographyMatrix(result);
  }
}

/// Estimates the true aspect ratio (width / height) of a photographed rectangle
/// using Zhang's closed-form projective formula (compensating for camera tilt
/// foreshortening), falling back cleanly to edge-length ratios when fronto-parallel.
double estimateProjectiveAspectRatio({
  required Point2D tl,
  required Point2D tr,
  required Point2D br,
  required Point2D bl,
  required double cx,
  required double cy,
  required double focalLength,
}) {
  final naiveW = (tl.distanceTo(tr) + bl.distanceTo(br)) * 0.5;
  final naiveH = (tl.distanceTo(bl) + tr.distanceTo(br)) * 0.5;
  final naiveRatio = naiveW / math.max(1.0, naiveH);

  // Express 4 corners in camera-centered coordinates (m1=TL, m2=TR, m3=BL, m4=BR).
  final m1x = tl.x - cx, m1y = tl.y - cy;
  final m2x = tr.x - cx, m2y = tr.y - cy;
  final m3x = bl.x - cx, m3y = bl.y - cy;
  final m4x = br.x - cx, m4y = br.y - cy;

  // Solve k2, k3 from the projective parallelogram identity:
  // m1 + k4*m4 = k2*m2 + k3*m3 (normalized with k1 = 1).
  double det2(double a, double b, double c, double d) => a * d - b * c;

  final denom = det2(m2x - m4x, m3x - m4x, m2y - m4y, m3y - m4y);
  if (denom.abs() < 1e-4) return naiveRatio;

  final k2 = det2(m1x - m4x, m3x - m4x, m1y - m4y, m3y - m4y) / denom;
  final k3 = det2(m2x - m4x, m1x - m4x, m2y - m4y, m1y - m4y) / denom;

  // Near fronto-parallel (k2 ≈ 1 and k3 ≈ 1): naive ratio is already exact.
  if ((k2 - 1.0).abs() < 0.03 && (k3 - 1.0).abs() < 0.03) {
    return naiveRatio;
  }
  if (k2 <= 0.1 || k3 <= 0.1 || k2 > 5.0 || k3 > 5.0) {
    return naiveRatio;
  }

  // Edge 3D direction vectors u = k2*M2 - M1 and v = k3*M3 - M1 with M_i = (m_ix, m_iy, f).
  final ux = k2 * m2x - m1x;
  final uy = k2 * m2y - m1y;
  final uz = (k2 - 1.0) * focalLength;

  final vx = k3 * m3x - m1x;
  final vy = k3 * m3y - m1y;
  final vz = (k3 - 1.0) * focalLength;

  final uNormSq = ux * ux + uy * uy + uz * uz;
  final vNormSq = vx * vx + vy * vy + vz * vz;
  if (uNormSq < 1.0 || vNormSq < 1.0) return naiveRatio;

  final est = math.sqrt(uNormSq / vNormSq);
  if (!est.isFinite || est <= 0.15 || est > 5.0) return naiveRatio;

  // Guard against focal-length uncertainty by bounding within plausible perspective range.
  return est.clamp(naiveRatio * 0.58, naiveRatio * 1.72);
}

/// Computes destination `(width, height)` for perspective warping a [quad].
({int width, int height}) computeWarpOutputSize({
  required int srcWidth,
  required int srcHeight,
  required ScanQuad quad,
  int maxDimension = 1800,
  double? forcedAspectRatio,
}) {
  Point2D px(Point2D p) => Point2D(p.x * srcWidth, p.y * srcHeight);
  final tl = px(quad.topLeft);
  final tr = px(quad.topRight);
  final br = px(quad.bottomRight);
  final bl = px(quad.bottomLeft);

  var estW = math.max(tl.distanceTo(tr), bl.distanceTo(br));
  var estH = math.max(tl.distanceTo(bl), tr.distanceTo(br));

  estW = estW.clamp(64.0, maxDimension.toDouble());
  estH = estH.clamp(64.0, maxDimension.toDouble());

  final double targetRatio = (forcedAspectRatio != null && forcedAspectRatio > 0)
      ? forcedAspectRatio
      : estimateProjectiveAspectRatio(
          tl: tl,
          tr: tr,
          br: br,
          bl: bl,
          cx: srcWidth * 0.5,
          cy: srcHeight * 0.5,
          focalLength: math.max(srcWidth, srcHeight) * 1.15,
        );

  // Preserve visual pixel area while applying the perspective-corrected or locked ratio.
  final area = estW * estH;
  estW = math.sqrt(area * targetRatio);
  estH = estW / targetRatio;

  final largest = math.max(estW, estH);
  if (largest > maxDimension) {
    final scale = maxDimension / largest;
    estW *= scale;
    estH *= scale;
  }

  return (
    width: math.max(32, estW.round()),
    height: math.max(32, estH.round()),
  );
}

/// Applies exact projective perspective unwarping with bilinear interpolation.
img.Image warpPerspective(
  img.Image src,
  ScanQuad quad, {
  int maxDimension = 1800,
  double? forcedAspectRatio,
}) {
  final ordered = quad.isConvex ? quad.clamp() : ScanQuad.fromUnordered(quad.corners).clamp();
  final srcW = src.width;
  final srcH = src.height;

  final outSize = computeWarpOutputSize(
    srcWidth: srcW,
    srcHeight: srcH,
    quad: ordered,
    maxDimension: maxDimension,
    forcedAspectRatio: forcedAspectRatio,
  );
  final dstW = outSize.width;
  final dstH = outSize.height;

  final dstCorners = <Point2D>[
    const Point2D(0, 0),
    Point2D((dstW - 1).toDouble(), 0),
    Point2D((dstW - 1).toDouble(), (dstH - 1).toDouble()),
    Point2D(0, (dstH - 1).toDouble()),
  ];

  final srcCorners = <Point2D>[
    Point2D(ordered.topLeft.x * (srcW - 1), ordered.topLeft.y * (srcH - 1)),
    Point2D(ordered.topRight.x * (srcW - 1), ordered.topRight.y * (srcH - 1)),
    Point2D(ordered.bottomRight.x * (srcW - 1), ordered.bottomRight.y * (srcH - 1)),
    Point2D(ordered.bottomLeft.x * (srcW - 1), ordered.bottomLeft.y * (srcH - 1)),
  ];

  final homography = HomographyMatrix.solve(dstCorners, srcCorners);
  if (homography == null) {
    return img.copyResize(src, width: dstW, height: dstH);
  }

  final h = homography.h;
  final h0 = h[0], h1 = h[1], h2 = h[2];
  final h3 = h[3], h4 = h[4], h5 = h[5];
  final h6 = h[6], h7 = h[7];

  final srcRgba = src.getBytes(order: img.ChannelOrder.rgba);
  final dstRgba = Uint8List(dstW * dstH * 4);
  final maxX = srcW - 1;
  final maxY = srcH - 1;

  var dstOffset = 0;
  for (var v = 0; v < dstH; v++) {
    final rowNumX = h1 * v + h2;
    final rowNumY = h4 * v + h5;
    final rowDen = h7 * v + 1.0;

    for (var u = 0; u < dstW; u++) {
      final invDen = 1.0 / (h6 * u + rowDen);
      var sx = (h0 * u + rowNumX) * invDen;
      var sy = (h3 * u + rowNumY) * invDen;

      if (sx < 0) sx = 0;
      if (sy < 0) sy = 0;
      if (sx > maxX) sx = maxX.toDouble();
      if (sy > maxY) sy = maxY.toDouble();

      final x0 = sx.floor();
      final y0 = sy.floor();
      final x1 = x0 < maxX ? x0 + 1 : maxX;
      final y1 = y0 < maxY ? y0 + 1 : maxY;
      final fx = sx - x0;
      final fy = sy - y0;
      final ifx = 1.0 - fx;
      final ify = 1.0 - fy;

      final w00 = ifx * ify;
      final w10 = fx * ify;
      final w01 = ifx * fy;
      final w11 = fx * fy;

      final i00 = (y0 * srcW + x0) * 4;
      final i10 = (y0 * srcW + x1) * 4;
      final i01 = (y1 * srcW + x0) * 4;
      final i11 = (y1 * srcW + x1) * 4;

      dstRgba[dstOffset] = (srcRgba[i00] * w00 +
              srcRgba[i10] * w10 +
              srcRgba[i01] * w01 +
              srcRgba[i11] * w11)
          .round()
          .clamp(0, 255);
      dstRgba[dstOffset + 1] = (srcRgba[i00 + 1] * w00 +
              srcRgba[i10 + 1] * w10 +
              srcRgba[i01 + 1] * w01 +
              srcRgba[i11 + 1] * w11)
          .round()
          .clamp(0, 255);
      dstRgba[dstOffset + 2] = (srcRgba[i00 + 2] * w00 +
              srcRgba[i10 + 2] * w10 +
              srcRgba[i01 + 2] * w01 +
              srcRgba[i11 + 2] * w11)
          .round()
          .clamp(0, 255);
      dstRgba[dstOffset + 3] = 255;
      dstOffset += 4;
    }
  }

  return img.Image.fromBytes(
    width: dstW,
    height: dstH,
    bytes: dstRgba.buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
}
