import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../models/scan_quad.dart';

/// Multi-strategy on-device automatic 4-corner detector engineered for both
/// full-page documents AND small / rounded-corner cards (ID cards, bank cards,
/// business cards) under real mobile lighting and cluttered desks.
///
/// Pipeline:
/// 1. Multi-channel RGB + Luminance Sobel gradients + Canny NMS/hysteresis edges.
/// 2. 4-border interpolated background color model with flood-fill interior hole
///    filling (prevents portraits, dark headers, chips, or text inside cards from
///    fragmenting the foreground rectangle).
/// 3. Four complementary candidate generators:
///    - (A) Background color-distance segmentation + hole-fill + top components
///    - (B) Local-illumination-normalized luminance segmentation + hole-fill
///    - (C) Closed Canny edge-barrier region capture + per-contour fitting
///    - (D) Gradient-guided Hough transform 4-line rectangle intersection finder
///    Using BOTH rotating-calipers minimum-area bounding rectangles (ideal for
///    rounded-corner cards) AND 4-corner convex-hull simplification.
/// 4. Unified directional edge-alignment & inside/outside color-step scoring.
/// 5. Sub-pixel IRLS straight-line fitting + exact 4-line corner intersection
///    (snaps tightly onto the true sharp corners even on rounded cards).
class DocumentEdgeDetector {
  const DocumentEdgeDetector._();

  static const int _analysisMaxSide = 320;

  /// Detects document or card boundaries in [src] and returns a normalized [ScanQuad].
  ///
  /// Set [preferCardRatio] when capturing ID/bank/business cards to softly favor
  /// standard ISO ID-1 (~1.586:1) proportions on ambiguous desks.
  static ScanQuad detect(
    img.Image src, {
    bool preferCardRatio = false,
  }) {
    final scale = _analysisMaxSide / math.max(src.width, src.height);
    final img.Image small = scale < 1.0
        ? img.copyResize(
            src,
            width: math.max(48, (src.width * scale).round()),
            height: math.max(48, (src.height * scale).round()),
            interpolation: img.Interpolation.linear,
          )
        : src;

    final feat = _extractFeatures(small);
    final candidates = <ScanQuad>[];

    // Generator A: 4-border interpolated color-distance segmentation + hole-fill.
    candidates.addAll(_generateFromColorDistance(feat));

    // Generator B: Raw & locally-normalized luminance segmentation + hole-fill.
    candidates.addAll(_generateFromLuminance(feat));

    // Generator C: Closed Canny edge-loop interior regions + individual contours.
    candidates.addAll(_generateFromCannyRegions(feat));

    // Generator D: Gradient-guided Hough transform 4-line orthogonal rectangles.
    candidates.addAll(_generateFromHoughLines(feat));

    // Deduplicate near-identical candidates and evaluate with directional physics scorer.
    final scored = <_ScoredQuad>[];
    for (final rawQuad in candidates) {
      final q = _normalizeAndValidate(rawQuad);
      if (q == null) continue;
      final score = _scoreQuad(q, feat, preferCardRatio: preferCardRatio);
      if (score > 0.0) {
        scored.add(_ScoredQuad(q, score));
      }
    }

    if (scored.isEmpty) {
      return ScanQuad.defaultInset;
    }

    scored.sort((a, b) => b.score.compareTo(a.score));

    // Refine top 3 distinct candidates with sub-pixel straight-line fitting + intersection,
    // and pick the overall best refined quad.
    final finalists = <_ScoredQuad>[];
    for (final cand in scored) {
      final isDup = finalists.any((f) => _quadDistance(f.quad, cand.quad) < 0.035);
      if (isDup) continue;
      finalists.add(cand);
      if (finalists.length >= 3) break;
    }

    _ScoredQuad best = finalists.first;
    for (final f in finalists) {
      final refined = _refineQuadByLineFitting(f.quad, feat);
      if (refined != null) {
        final refScore =
            _scoreQuad(refined, feat, preferCardRatio: preferCardRatio);
        // Prefer refined quad whenever it preserves strong physical alignment
        // (line fitting eliminates rounded-corner shrinkage).
        if (refScore >= f.score * 0.94 && refScore > best.score * 0.96) {
          if (refScore > best.score) {
            best = _ScoredQuad(refined, refScore);
          } else if (identical(f, finalists.first)) {
            best = _ScoredQuad(refined, refScore);
          }
        }
      }
    }

    return best.quad.clamp();
  }

  // ---------------------------------------------------------------------------
  // Stage 1: Multi-channel Feature Extraction
  // ---------------------------------------------------------------------------

  static _ImageFeatures _extractFeatures(img.Image small) {
    final w = small.width;
    final h = small.height;
    final n = w * h;
    final rgba = small.getBytes(order: img.ChannelOrder.rgba);

    final rRaw = Float32List(n);
    final gRaw = Float32List(n);
    final bRaw = Float32List(n);
    final grayRaw = Float32List(n);

    for (var i = 0, p = 0; i < n; i++, p += 4) {
      final r = rgba[p].toDouble();
      final g = rgba[p + 1].toDouble();
      final b = rgba[p + 2].toDouble();
      rRaw[i] = r;
      gRaw[i] = g;
      bRaw[i] = b;
      grayRaw[i] = 0.299 * r + 0.587 * g + 0.114 * b;
    }

    // 3x3 Gaussian preserves crisp card edges while reducing camera ISO noise.
    final rBlur = _gaussianBlur3x3(rRaw, w, h);
    final gBlur = _gaussianBlur3x3(gRaw, w, h);
    final bBlur = _gaussianBlur3x3(bRaw, w, h);
    final grayBlur = _gaussianBlur3x3(grayRaw, w, h);

    // Multi-channel color Sobel gradient: picks strongest directional vector across L, R, G, B.
    final gx = Float32List(n);
    final gy = Float32List(n);
    final gradMag = Float32List(n);

    for (var y = 1; y < h - 1; y++) {
      final r0 = (y - 1) * w;
      final r1 = y * w;
      final r2 = (y + 1) * w;
      for (var x = 1; x < w - 1; x++) {
        final idx = r1 + x;
        final gxL = _sobelX(grayBlur, r0, r1, r2, x);
        final gyL = _sobelY(grayBlur, r0, r1, r2, x);
        var bestSq = gxL * gxL + gyL * gyL;
        var bestX = gxL;
        var bestY = gyL;

        final gxR = _sobelX(rBlur, r0, r1, r2, x);
        final gyR = _sobelY(rBlur, r0, r1, r2, x);
        final sqR = (gxR * gxR + gyR * gyR) * 0.92;
        if (sqR > bestSq) {
          bestSq = sqR;
          bestX = gxR;
          bestY = gyR;
        }

        final gxG = _sobelX(gBlur, r0, r1, r2, x);
        final gyG = _sobelY(gBlur, r0, r1, r2, x);
        final sqG = (gxG * gxG + gyG * gyG) * 0.92;
        if (sqG > bestSq) {
          bestSq = sqG;
          bestX = gxG;
          bestY = gyG;
        }

        final gxB = _sobelX(bBlur, r0, r1, r2, x);
        final gyB = _sobelY(bBlur, r0, r1, r2, x);
        final sqB = (gxB * gxB + gyB * gyB) * 0.92;
        if (sqB > bestSq) {
          bestSq = sqB;
          bestX = gxB;
          bestY = gyB;
        }

        // Normalize Sobel factor (/4) so magnitude is in [0..~255].
        gx[idx] = bestX * 0.25;
        gy[idx] = bestY * 0.25;
        gradMag[idx] = math.sqrt(bestSq) * 0.25;
      }
    }

    // Adaptive gradient percentiles for Canny & scoring.
    final sortedGrad = Float32List.fromList(gradMag)..sort();
    final p75 = sortedGrad[(n * 0.75).floor()];
    final p88 = sortedGrad[(n * 0.88).floor()];
    final p95 = sortedGrad[(n * 0.95).floor()];
    final edgeHigh = math.max(12.0, math.min(52.0, p88 * 1.05));
    final edgeLow = math.max(5.5, edgeHigh * 0.44);

    final canny = _cannyEdges(gx, gy, gradMag, w, h, edgeLow, edgeHigh);

    // 4-border interpolated background color distance map + direct border desk noise floor.
    final bgDist = _computeBorderBackgroundDistance(rBlur, gBlur, bBlur, w, h);
    final bgOtsu = _computeOtsuThreshold(bgDist);
    final borderBgNoise = _computeBorderBgNoise(bgDist, w, h);

    // Illumination-normalized luminance (removes strong lamp gradients across desks).
    final normGray = _computeLocallyNormalizedGray(grayBlur, w, h);

    return _ImageFeatures(
      w: w,
      h: h,
      r: rBlur,
      g: gBlur,
      b: bBlur,
      gray: grayBlur,
      normGray: normGray,
      gx: gx,
      gy: gy,
      gradMag: gradMag,
      canny: canny,
      bgDist: bgDist,
      bgOtsu: bgOtsu,
      borderBgNoise: borderBgNoise,
      edgeThresh: math.max(8.5, math.min(28.0, (p75 + p88) * 0.55)),
      strongEdgeScale: math.max(18.0, p95),
    );
  }

  static double _sobelX(Float32List c, int r0, int r1, int r2, int x) =>
      -c[r0 + x - 1] +
      c[r0 + x + 1] -
      2.0 * c[r1 + x - 1] +
      2.0 * c[r1 + x + 1] -
      c[r2 + x - 1] +
      c[r2 + x + 1];

  static double _sobelY(Float32List c, int r0, int r1, int r2, int x) =>
      -c[r0 + x - 1] -
      2.0 * c[r0 + x] -
      c[r0 + x + 1] +
      c[r2 + x - 1] +
      2.0 * c[r2 + x] +
      c[r2 + x + 1];

  /// Computes distance of each pixel from a bilinearly interpolated desk color
  /// estimated from the 4 outer borders of the photo.
  static Float32List _computeBorderBackgroundDistance(
    Float32List r,
    Float32List g,
    Float32List b,
    int w,
    int h,
  ) {
    final marginX = math.max(4, (w * 0.045).round());
    final marginY = math.max(4, (h * 0.045).round());

    ({double r, double g, double b}) medianBox(
      int x0,
      int y0,
      int x1,
      int y1,
    ) {
      final rs = <double>[];
      final gs = <double>[];
      final bs = <double>[];
      for (var y = y0; y < y1; y++) {
        final row = y * w;
        for (var x = x0; x < x1; x++) {
          final i = row + x;
          rs.add(r[i]);
          gs.add(g[i]);
          bs.add(b[i]);
        }
      }
      if (rs.isEmpty) return (r: 128, g: 128, b: 128);
      rs.sort();
      gs.sort();
      bs.sort();
      final mid = rs.length ~/ 2;
      return (r: rs[mid], g: gs[mid], b: bs[mid]);
    }

    // 4 corner-strip border medians cleanly model directional lighting gradients on a desk!
    final tl = medianBox(0, 0, marginX * 3, marginY * 3);
    final tr = medianBox(w - marginX * 3, 0, w, marginY * 3);
    final bl = medianBox(0, h - marginY * 3, marginX * 3, h);
    final br = medianBox(w - marginX * 3, h - marginY * 3, w, h);

    // Also compute global border median as a fallback when one corner has clutter.
    final allBorderR = <double>[];
    final allBorderG = <double>[];
    final allBorderB = <double>[];
    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        if (x < marginX || x >= w - marginX || y < marginY || y >= h - marginY) {
          final i = row + x;
          allBorderR.add(r[i]);
          allBorderG.add(g[i]);
          allBorderB.add(b[i]);
        }
      }
    }
    allBorderR.sort();
    allBorderG.sort();
    allBorderB.sort();
    final mid = allBorderR.length ~/ 2;
    final medR = allBorderR[mid];
    final medG = allBorderG[mid];
    final medB = allBorderB[mid];

    // If any corner deviates sharply from the overall border median (e.g., cluttered corner),
    // pull it back toward the global border median.
    ({double r, double g, double b}) sanitize(({double r, double g, double b}) c) {
      final diff = (c.r - medR).abs() + (c.g - medG).abs() + (c.b - medB).abs();
      if (diff > 95.0) return (r: medR, g: medG, b: medB);
      return c;
    }

    final cTL = sanitize(tl);
    final cTR = sanitize(tr);
    final cBL = sanitize(bl);
    final cBR = sanitize(br);

    final dist = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      final ty = y / math.max(1, h - 1);
      final ity = 1.0 - ty;
      final row = y * w;
      for (var x = 0; x < w; x++) {
        final tx = x / math.max(1, w - 1);
        final itx = 1.0 - tx;

        final bgR = cTL.r * itx * ity +
            cTR.r * tx * ity +
            cBL.r * itx * ty +
            cBR.r * tx * ty;
        final bgG = cTL.g * itx * ity +
            cTR.g * tx * ity +
            cBL.g * itx * ty +
            cBR.g * tx * ty;
        final bgB = cTL.b * itx * ity +
            cTR.b * tx * ity +
            cBL.b * itx * ty +
            cBR.b * tx * ty;

        final i = row + x;
        final dr = r[i] - bgR;
        final dg = g[i] - bgG;
        final db = b[i] - bgB;
        // Include chromatic opponent differences (R-G, B-Y) so colored cards stand out!
        final dRG = (r[i] - g[i]) - (bgR - bgG);
        final dBY = (b[i] - 0.5 * (r[i] + g[i])) - (bgB - 0.5 * (bgR + bgG));

        dist[i] = math
            .sqrt(
              0.30 * dr * dr +
                  0.50 * dg * dg +
                  0.20 * db * db +
                  0.45 * dRG * dRG +
                  0.45 * dBY * dBY,
            )
            .clamp(0.0, 255.0);
      }
    }
    return dist;
  }

  /// Removes smooth lighting gradients via a large-radius integral-image box filter.
  static Float32List _computeLocallyNormalizedGray(
    Float32List gray,
    int w,
    int h,
  ) {
    final stride = w + 1;
    final integral = Float64List(stride * (h + 1));
    for (var y = 0; y < h; y++) {
      var rowSum = 0.0;
      final srcRow = y * w;
      final dstRow = (y + 1) * stride;
      final prevRow = y * stride;
      for (var x = 0; x < w; x++) {
        rowSum += gray[srcRow + x];
        integral[dstRow + x + 1] = integral[prevRow + x + 1] + rowSum;
      }
    }

    final radius = math.max(24, math.min(w, h) ~/ 3);
    final out = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      final y0 = math.max(0, y - radius);
      final y1 = math.min(h - 1, y + radius);
      final row = y * w;
      for (var x = 0; x < w; x++) {
        final x0 = math.max(0, x - radius);
        final x1 = math.min(w - 1, x + radius);
        final area = ((x1 - x0 + 1) * (y1 - y0 + 1)).toDouble();
        final sum = integral[(y1 + 1) * stride + (x1 + 1)] -
            integral[y0 * stride + (x1 + 1)] -
            integral[(y1 + 1) * stride + x0] +
            integral[y0 * stride + x0];
        final localMean = sum / area;
        out[row + x] = (gray[row + x] - localMean + 128.0).clamp(0.0, 255.0);
      }
    }
    return out;
  }

  /// Estimates the 80th-percentile background color distance on the outer frame
  /// border so multi-modal cards (light body + dark portrait/header) are never
  /// split by global Otsu.
  static double _computeBorderBgNoise(Float32List bgDist, int w, int h) {
    final mx = math.max(3, (w * 0.04).round());
    final my = math.max(3, (h * 0.04).round());
    final vals = <double>[];
    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        if (x < mx || x >= w - mx || y < my || y >= h - my) {
          vals.add(bgDist[row + x]);
        }
      }
    }
    if (vals.isEmpty) return 8.0;
    vals.sort();
    return vals[(vals.length * 0.80).floor()];
  }

  // ---------------------------------------------------------------------------
  // Stage 2: Four Complementary Candidate Generators
  // ---------------------------------------------------------------------------

  static List<ScanQuad> _generateFromColorDistance(_ImageFeatures feat) {
    final w = feat.w;
    final h = feat.h;
    final otsu = feat.bgOtsu;
    final noiseFloor = math.max(14.0, feat.borderBgNoise * 2.2);
    final thresholds = <double>{
      noiseFloor,
      math.max(22.0, feat.borderBgNoise * 3.1),
      math.max(18.0, otsu * 0.55),
      math.max(20.0, otsu),
    };

    final quads = <ScanQuad>[];
    for (final thresh in thresholds) {
      final mask = Uint8List(w * h);
      for (var i = 0; i < mask.length; i++) {
        mask[i] = feat.bgDist[i] >= thresh ? 1 : 0;
      }
      // Close small edge breaks -> flood-fill holes from border -> open speckles.
      final solid = _morphOpen(_fillHolesFromBorder(_morphClose(mask, w, h), w, h), w, h);
      quads.addAll(_extractQuadsFromComponents(solid, w, h, maxComponents: 5));
    }
    return quads;
  }

  static List<ScanQuad> _generateFromLuminance(_ImageFeatures feat) {
    final w = feat.w;
    final h = feat.h;
    final quads = <ScanQuad>[];

    for (final field in [feat.gray, feat.normGray]) {
      final otsu = _computeOtsuThreshold(field);
      for (final brightTarget in [true, false]) {
        final mask = Uint8List(w * h);
        for (var i = 0; i < mask.length; i++) {
          final isFg = brightTarget ? field[i] >= otsu : field[i] <= otsu;
          mask[i] = isFg ? 1 : 0;
        }
        final solid =
            _morphOpen(_fillHolesFromBorder(_morphClose(mask, w, h), w, h), w, h);
        quads.addAll(_extractQuadsFromComponents(solid, w, h, maxComponents: 4));
      }
    }
    return quads;
  }

  static List<ScanQuad> _generateFromCannyRegions(_ImageFeatures feat) {
    final w = feat.w;
    final h = feat.h;
    final quads = <ScanQuad>[];

    // 1. Dilate Canny edges by 1px to seal micro-gaps around cards, then flood-fill
    // from the image border: every closed card/paper boundary pops out as a solid region!
    final closedEdges = _dilate3x3(feat.canny, w, h);
    final trappedRegions = _fillHolesFromBorder(closedEdges, w, h);
    // Remove thin edge strands (keep solid filled interiors).
    final interiors = _morphOpen(trappedRegions, w, h);
    quads.addAll(_extractQuadsFromComponents(interiors, w, h, maxComponents: 6));

    // 2. Also examine top individual connected Canny edge contours (never merged globally!).
    quads.addAll(
      _extractQuadsFromComponents(
        closedEdges,
        w,
        h,
        maxComponents: 6,
        minPixelCountRatio: 0.006,
      ),
    );

    return quads;
  }

  /// Gradient-guided Hough Transform 4-line orthogonal rectangle finder.
  /// Excels on rounded-corner cards, low-contrast desks, and cluttered backgrounds!
  static List<ScanQuad> _generateFromHoughLines(_ImageFeatures feat) {
    final w = feat.w;
    final h = feat.h;
    const thetaBins = 180; // 1° resolution
    const rhoStep = 2.0;
    final diag = math.sqrt(w * w + h * h);
    final rhoCount = ((2.0 * diag) / rhoStep).ceil() + 2;
    final rhoOffset = diag;

    final cosTable = Float64List(thetaBins);
    final sinTable = Float64List(thetaBins);
    for (var t = 0; t < thetaBins; t++) {
      final rad = t * math.pi / 180.0;
      cosTable[t] = math.cos(rad);
      sinTable[t] = math.sin(rad);
    }

    final acc = Float32List(thetaBins * rhoCount);

    // Vote only around each Canny edge pixel's true normal direction (±6°),
    // which suppresses random clutter/text while making true card edges spike!
    for (var y = 2; y < h - 2; y++) {
      final row = y * w;
      for (var x = 2; x < w - 2; x++) {
        final idx = row + x;
        if (feat.canny[idx] == 0) continue;
        final mag = feat.gradMag[idx];
        if (mag < 5.0) continue;

        var deg = (math.atan2(feat.gy[idx], feat.gx[idx]) * 180.0 / math.pi).round();
        deg = ((deg % 180) + 180) % 180;
        final weight = math.min(mag, 60.0);

        for (var dt = -5; dt <= 5; dt++) {
          final t = (deg + dt + thetaBins) % thetaBins;
          final rho = x * cosTable[t] + y * sinTable[t];
          final rBin = ((rho + rhoOffset) / rhoStep).round();
          if (rBin >= 0 && rBin < rhoCount) {
            final falloff = dt == 0 ? 1.0 : (1.0 - dt.abs() / 7.0);
            acc[t * rhoCount + rBin] += weight * falloff;
          }
        }
      }
    }

    // Extract top non-maximum-suppressed Hough peak lines.
    final peaks = <_HoughLine>[];
    const nmsTheta = 6;
    const nmsRho = 7;

    for (var t = 0; t < thetaBins; t++) {
      for (var r = 1; r < rhoCount - 1; r++) {
        final v = acc[t * rhoCount + r];
        if (v < 90.0) continue;

        var isMax = true;
        for (var dt = -nmsTheta; dt <= nmsTheta && isMax; dt++) {
          final nt = (t + dt + thetaBins) % thetaBins;
          final flip = (t + dt) < 0 || (t + dt) >= thetaBins;
          for (var dr = -nmsRho; dr <= nmsRho; dr++) {
            if (dt == 0 && dr == 0) continue;
            final nr = flip ? (rhoCount - 1 - r) + dr : r + dr;
            if (nr >= 0 && nr < rhoCount && acc[nt * rhoCount + nr] > v) {
              isMax = false;
              break;
            }
          }
        }
        if (isMax) {
          peaks.add(
            _HoughLine(
              thetaDeg: t.toDouble(),
              cosT: cosTable[t],
              sinT: sinTable[t],
              rho: r * rhoStep - rhoOffset,
              votes: v,
            ),
          );
        }
      }
    }

    if (peaks.length < 4) return const [];
    peaks.sort((a, b) => b.votes.compareTo(a.votes));
    final topLines = peaks.take(20).toList();

    // Build near-parallel line pairs separated by at least 10% of the short image side.
    final minSep = math.min(w, h) * 0.10;
    final pairs = <(_HoughLine, _HoughLine, double)>[];
    for (var i = 0; i < topLines.length; i++) {
      for (var j = i + 1; j < topLines.length; j++) {
        final a = topLines[i];
        final b = topLines[j];
        final dTheta = _angleDiff180(a.thetaDeg, b.thetaDeg);
        if (dTheta > 18.0) continue;

        // Compute distance between lines evaluated at image center.
        final cx = w * 0.5;
        final cy = h * 0.5;
        final dA = a.cosT * cx + a.sinT * cy - a.rho;
        final sign = (a.cosT * b.cosT + a.sinT * b.sinT) >= 0 ? 1.0 : -1.0;
        final dB = (b.cosT * cx + b.sinT * cy - b.rho) * sign;
        final sep = (dA - dB).abs();
        if (sep < minSep) continue;

        pairs.add((a, b, a.votes + b.votes));
      }
    }

    if (pairs.length < 2) return const [];
    pairs.sort((a, b) => b.$3.compareTo(a.$3));
    final topPairs = pairs.take(24).toList();

    final quads = <ScanQuad>[];
    for (var i = 0; i < topPairs.length; i++) {
      final p1 = topPairs[i];
      final meanAngle1 = p1.$1.thetaDeg;
      for (var j = i + 1; j < topPairs.length; j++) {
        final p2 = topPairs[j];
        final orthoDiff = _angleDiff180(meanAngle1, p2.$1.thetaDeg);
        if (orthoDiff < 55.0 || orthoDiff > 125.0) continue;

        final c1 = _intersectLines(p1.$1, p2.$1);
        final c2 = _intersectLines(p1.$1, p2.$2);
        final c3 = _intersectLines(p1.$2, p2.$2);
        final c4 = _intersectLines(p1.$2, p2.$1);
        if (c1 == null || c2 == null || c3 == null || c4 == null) continue;

        // Allow slight margin outside [0..w, 0..h] before clamping check.
        final margin = math.max(w, h) * 0.04;
        bool inFrame(Point2D p) =>
            p.x >= -margin &&
            p.x <= w - 1 + margin &&
            p.y >= -margin &&
            p.y <= h - 1 + margin;

        if (!inFrame(c1) || !inFrame(c2) || !inFrame(c3) || !inFrame(c4)) {
          continue;
        }

        final norm = [c1, c2, c3, c4]
            .map(
              (p) => Point2D(
                (p.x / (w - 1)).clamp(0.0, 1.0),
                (p.y / (h - 1)).clamp(0.0, 1.0),
              ),
            )
            .toList();
        quads.add(ScanQuad.fromUnordered(norm));
        if (quads.length >= 90) return quads;
      }
    }
    return quads;
  }

  // ---------------------------------------------------------------------------
  // Component Extraction & Dual Quad Fitting (Min-Area Rect + Hull Reduction)
  // ---------------------------------------------------------------------------

  static List<ScanQuad> _extractQuadsFromComponents(
    Uint8List mask,
    int w,
    int h, {
    int maxComponents = 5,
    double minPixelCountRatio = 0.025,
  }) {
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
          if (cx <= 1 || cx >= w - 2 || cy <= 1 || cy >= h - 2) {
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

    if (sizes.isEmpty) return const [];

    final totalPixels = w * h;
    final perimeterLimit = (w + h) * 1.25;
    final validLabels = <MapEntry<int, int>>[];

    for (final entry in sizes.entries) {
      final ratio = entry.value / totalPixels;
      if (ratio < minPixelCountRatio || ratio > 0.94) continue;
      if ((borderTouches[entry.key] ?? 0) > perimeterLimit) continue;
      validLabels.add(entry);
    }

    validLabels.sort((a, b) => b.value.compareTo(a.value));
    final selected = validLabels.take(maxComponents).map((e) => e.key).toSet();
    if (selected.isEmpty) return const [];

    final boundaries = <int, List<Point2D>>{
      for (final id in selected) id: <Point2D>[],
    };

    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        final idx = row + x;
        final lbl = labels[idx];
        if (!selected.contains(lbl)) continue;
        final isEdge = x == 0 ||
            x == w - 1 ||
            y == 0 ||
            y == h - 1 ||
            labels[idx - 1] != lbl ||
            labels[idx + 1] != lbl ||
            labels[idx - w] != lbl ||
            labels[idx + w] != lbl;
        if (isEdge) {
          boundaries[lbl]!.add(Point2D(x.toDouble(), y.toDouble()));
        }
      }
    }

    final quads = <ScanQuad>[];
    for (final pts in boundaries.values) {
      if (pts.length < 12) continue;
      final hull = _convexHull(pts);
      if (hull.length < 4) continue;

      // Fit 1: Iterative minimum-area-loss 4-corner polygon (handles skewed perspective).
      final poly4 = _reducePolygonToQuad(hull);
      if (poly4 != null && poly4.length == 4) {
        quads.add(
          ScanQuad.fromUnordered(
            poly4.map((p) => Point2D(p.x / (w - 1), p.y / (h - 1))).toList(),
          ),
        );
      }

      // Fit 2: Rotating-calipers Minimum-Area Bounding Rectangle (ideal for rounded cards!).
      final obb = _minAreaBoundingRect(hull);
      if (obb != null && obb.length == 4) {
        quads.add(
          ScanQuad.fromUnordered(
            obb
                .map(
                  (p) => Point2D(
                    (p.x / (w - 1)).clamp(0.0, 1.0),
                    (p.y / (h - 1)).clamp(0.0, 1.0),
                  ),
                )
                .toList(),
          ),
        );
      }
    }
    return quads;
  }

  /// Rotating-calipers minimum-area bounding rectangle of a convex hull.
  /// Crucially recovers sharp virtual corner intersections for rounded-corner cards!
  static List<Point2D>? _minAreaBoundingRect(List<Point2D> hull) {
    final n = hull.length;
    if (n < 3) return null;

    var bestArea = double.infinity;
    List<Point2D>? bestRect;

    for (var i = 0; i < n; i++) {
      final p1 = hull[i];
      final p2 = hull[(i + 1) % n];
      final ex = p2.x - p1.x;
      final ey = p2.y - p1.y;
      final len = math.sqrt(ex * ex + ey * ey);
      if (len < 1e-6) continue;

      final ux = ex / len;
      final uy = ey / len;
      final vx = -uy;
      final vy = ux;

      var minU = double.infinity, maxU = -double.infinity;
      var minV = double.infinity, maxV = -double.infinity;

      for (final p in hull) {
        final pu = p.x * ux + p.y * uy;
        final pv = p.x * vx + p.y * vy;
        if (pu < minU) minU = pu;
        if (pu > maxU) maxU = pu;
        if (pv < minV) minV = pv;
        if (pv > maxV) maxV = pv;
      }

      final area = (maxU - minU) * (maxV - minV);
      if (area < bestArea) {
        bestArea = area;
        Point2D toWorld(double u, double v) =>
            Point2D(u * ux + v * vx, u * uy + v * vy);
        bestRect = [
          toWorld(minU, minV),
          toWorld(maxU, minV),
          toWorld(maxU, maxV),
          toWorld(minU, maxV),
        ];
      }
    }
    return bestRect;
  }

  // ---------------------------------------------------------------------------
  // Stage 3: Unified Directional Physics-Based Quad Scorer
  // ---------------------------------------------------------------------------

  static ScanQuad? _normalizeAndValidate(ScanQuad raw) {
    final clamped = raw.clamp();
    final ordered = ScanQuad.fromUnordered(clamped.corners);
    if (!ordered.isConvex) return null;

    // Allow down to 3.5% frame area so small cards photographed from normal distance work!
    final area = ordered.normalizedArea;
    if (area < 0.035 || area > 0.96) return null;
    return ordered;
  }

  static double _scoreQuad(
    ScanQuad quad,
    _ImageFeatures feat, {
    required bool preferCardRatio,
  }) {
    final w = feat.w;
    final h = feat.h;
    final cornersPx = quad.corners
        .map((p) => Point2D(p.x * (w - 1), p.y * (h - 1)))
        .toList();

    // 1. Validate interior angles & side length ratios.
    final sideLens = Float64List(4);
    var angleQuality = 1.0;
    for (var i = 0; i < 4; i++) {
      final prev = cornersPx[(i + 3) % 4];
      final curr = cornersPx[i];
      final next = cornersPx[(i + 1) % 4];
      final len = curr.distanceTo(next);
      if (len < math.min(w, h) * 0.11) return 0.0;
      sideLens[i] = len;

      final ang = _interiorAngleDegrees(prev, curr, next);
      if (ang < 46.0 || ang > 134.0) return 0.0;
      final dev = (ang - 90.0).abs();
      angleQuality *= (1.0 - dev / 130.0).clamp(0.35, 1.0);
    }

    // Opposite edge perspective ratio sanity (prevents wedges / triangles).
    final topBotRatio =
        math.max(sideLens[0], sideLens[2]) / math.max(1.0, math.min(sideLens[0], sideLens[2]));
    final leftRightRatio =
        math.max(sideLens[1], sideLens[3]) / math.max(1.0, math.min(sideLens[1], sideLens[3]));
    if (topBotRatio > 2.35 || leftRightRatio > 2.35) return 0.0;

    final avgW = (sideLens[0] + sideLens[2]) * 0.5;
    final avgH = (sideLens[1] + sideLens[3]) * 0.5;
    final aspect = avgW / math.max(1.0, avgH);
    if (aspect < 0.28 || aspect > 3.4) return 0.0;

    // 2. Measure directional normal-aligned gradient support, inside/outside contrast,
    // AND exterior desk cleanliness on ALL 4 sides (prevents locking onto internal
    // card headers or tables inside a document!).
    final sideCoverages = Float64List(4);
    final sideStrengths = Float64List(4);
    final sideContrasts = Float64List(4);
    final sideOutFg = Float64List(4);
    final sideInFg = Float64List(4);
    final fgThresh = math
        .max(18.0, math.min(feat.bgOtsu * 0.58, feat.borderBgNoise * 2.6))
        .clamp(18.0, 42.0);

    // Quad centroid in pixels to orient outward normal consistently.
    final qCx = cornersPx.fold<double>(0, (s, p) => s + p.x) * 0.25;
    final qCy = cornersPx.fold<double>(0, (s, p) => s + p.y) * 0.25;

    for (var i = 0; i < 4; i++) {
      final a = cornersPx[i];
      final b = cornersPx[(i + 1) % 4];
      final dx = b.x - a.x;
      final dy = b.y - a.y;
      final len = math.max(1.0, math.sqrt(dx * dx + dy * dy));
      // Outward unit normal perpendicular to edge (a -> b).
      var nx = dy / len;
      var ny = -dx / len;
      final midX = (a.x + b.x) * 0.5;
      final midY = (a.y + b.y) * 0.5;
      if ((midX - qCx) * nx + (midY - qCy) * ny < 0) {
        nx = -nx;
        ny = -ny;
      }

      const samples = 32;
      var hits = 0;
      var strengthSum = 0.0;
      var contrastSum = 0.0;
      var outFgHits = 0;
      var inFgHits = 0;
      var validSamples = 0;

      // Skip outer 10% near corners so rounded card corners don't penalize true edges!
      for (var s = 0; s < samples; s++) {
        final t = 0.10 + 0.80 * (s / (samples - 1));
        final px = a.x + dx * t;
        final py = a.y + dy * t;

        // Search ±2px along normal for maximum directional gradient |grad · n|.
        var bestNormalGrad = 0.0;
        for (var off = -2; off <= 2; off++) {
          final sx = (px + nx * off).round().clamp(1, w - 2);
          final sy = (py + ny * off).round().clamp(1, h - 2);
          final idx = sy * w + sx;
          final aligned = (feat.gx[idx] * nx + feat.gy[idx] * ny).abs();
          if (aligned > bestNormalGrad) bestNormalGrad = aligned;
        }

        if (bestNormalGrad >= feat.edgeThresh) hits++;
        strengthSum += math.min(bestNormalGrad / feat.strongEdgeScale, 1.35);

        // Measure color jump & foreground/background status across boundary (6px inside vs 6px outside).
        final inX = (px - nx * 6.0).round().clamp(0, w - 1);
        final inY = (py - ny * 6.0).round().clamp(0, h - 1);
        final outX = (px + nx * 6.0).round().clamp(0, w - 1);
        final outY = (py + ny * 6.0).round().clamp(0, h - 1);
        final inIdx = inY * w + inX;
        final outIdx = outY * w + outX;

        if (feat.bgDist[outIdx] >= fgThresh) outFgHits++;
        if (feat.bgDist[inIdx] >= fgThresh) inFgHits++;

        final dr = feat.r[inIdx] - feat.r[outIdx];
        final dg = feat.g[inIdx] - feat.g[outIdx];
        final db = feat.b[inIdx] - feat.b[outIdx];
        final cJump = math.sqrt((dr * dr + dg * dg + db * db) / 3.0);
        contrastSum += math.min(cJump / 48.0, 1.3);
        validSamples++;
      }

      sideCoverages[i] = hits / math.max(1, validSamples);
      sideStrengths[i] = strengthSum / math.max(1, validSamples);
      sideContrasts[i] = contrastSum / math.max(1, validSamples);
      sideOutFg[i] = outFgHits / math.max(1, validSamples);
      sideInFg[i] = inFgHits / math.max(1, validSamples);
    }

    final sortedCov = Float64List.fromList(sideCoverages)..sort();
    final minCov = sortedCov[0];
    final secondMinCov = sortedCov[1];
    final meanCov =
        (sideCoverages[0] + sideCoverages[1] + sideCoverages[2] + sideCoverages[3]) * 0.25;
    final meanStr =
        (sideStrengths[0] + sideStrengths[1] + sideStrengths[2] + sideStrengths[3]) * 0.25;
    final meanContrast =
        (sideContrasts[0] + sideContrasts[1] + sideContrasts[2] + sideContrasts[3]) * 0.25;

    // Require genuine edge support on at least 3 strong sides and reasonable 4th side.
    if (meanCov < 0.36 || secondMinCov < 0.30 || minCov < 0.16) return 0.0;

    // Exterior desk cleanliness: true outer card/document boundaries have clean desk
    // outside ALL 4 edges and foreground inside ALL 4 edges. An inner box (e.g. below
    // a card's colored header banner) has foreground immediately outside its top edge!
    var exteriorCleanliness = 1.0;
    if (feat.bgOtsu >= 14.0) {
      final maxOutFg = sideOutFg.reduce(math.max);
      final meanOutFg =
          (sideOutFg[0] + sideOutFg[1] + sideOutFg[2] + sideOutFg[3]) * 0.25;
      final meanInFg =
          (sideInFg[0] + sideInFg[1] + sideInFg[2] + sideInFg[3]) * 0.25;
      final outClean =
          (1.0 - 0.62 * maxOutFg) * (1.0 - 0.38 * meanOutFg);
      final inPresence = (0.45 + 0.55 * meanInFg);
      exteriorCleanliness = (outClean * inPresence).clamp(0.18, 1.05);
    }

    // 3. Reject quads hugging the literal photo frame borders (usually background bleed).
    var borderEdges = 0;
    for (var i = 0; i < 4; i++) {
      final a = quad.corners[i];
      final b = quad.corners[(i + 1) % 4];
      final nearBorder = (a.x < 0.015 && b.x < 0.015) ||
          (a.x > 0.985 && b.x > 0.985) ||
          (a.y < 0.015 && b.y < 0.015) ||
          (a.y > 0.985 && b.y > 0.985);
      if (nearBorder) borderEdges++;
    }
    if (borderEdges >= 3) return 0.0;
    final borderPenalty = borderEdges == 2 ? 0.65 : (borderEdges == 1 ? 0.88 : 1.0);

    // 4. Smooth area weight: supports cards (5%..35%) AND A4 pages (35%..85%) fairly,
    // without letting huge messy desk boxes win purely by having larger area.
    final area = quad.normalizedArea;
    final areaWeight = area < 0.08
        ? (0.72 + (area - 0.035) * 6.0)
        : (area > 0.85 ? (1.0 - (area - 0.85) * 2.5) : 1.0 + math.sqrt(area) * 0.28);

    // 5. Gentle center-framing prior (camera users center the document/card roughly in frame).
    final normCx = qCx / math.max(1, w - 1);
    final normCy = qCy / math.max(1, h - 1);
    final distFromCenter =
        math.sqrt(math.pow(normCx - 0.5, 2) + math.pow(normCy - 0.5, 2));
    final centerBonus = (1.12 - distFromCenter * 0.45).clamp(0.75, 1.12);

    // 6. Optional card aspect ratio boost (ISO ID-1 = 85.6 / 54.0 ≈ 1.585).
    var ratioBonus = 1.0;
    if (preferCardRatio) {
      final normAspect = aspect >= 1.0 ? aspect : (1.0 / aspect);
      final diff = (normAspect - 1.585).abs();
      if (diff < 0.35) {
        ratioBonus = 1.24 - diff * 0.55;
      }
    }

    final coverageScore = 0.52 * meanCov + 0.30 * minCov + 0.18 * secondMinCov;
    final edgeScore = 0.54 * coverageScore + 0.30 * meanStr + 0.16 * meanContrast;

    return edgeScore *
        exteriorCleanliness *
        angleQuality *
        areaWeight *
        centerBonus *
        borderPenalty *
        ratioBonus;
  }

  // ---------------------------------------------------------------------------
  // Stage 4: Sub-Pixel Straight-Line Fitting + Corner Intersection Refinement
  // ---------------------------------------------------------------------------

  static ScanQuad? _refineQuadByLineFitting(
    ScanQuad initial,
    _ImageFeatures feat,
  ) {
    final w = feat.w;
    final h = feat.h;
    final cornersPx = initial.corners
        .map((p) => Point2D(p.x * (w - 1), p.y * (h - 1)))
        .toList();

    final qCx = cornersPx.fold<double>(0, (s, p) => s + p.x) * 0.25;
    final qCy = cornersPx.fold<double>(0, (s, p) => s + p.y) * 0.25;

    final fittedLines = <_Line2D>[];

    for (var i = 0; i < 4; i++) {
      final a = cornersPx[i];
      final b = cornersPx[(i + 1) % 4];
      final dx = b.x - a.x;
      final dy = b.y - a.y;
      final len = math.sqrt(dx * dx + dy * dy);
      if (len < 12.0) return null;

      var nx = dy / len;
      var ny = -dx / len;
      final midX = (a.x + b.x) * 0.5;
      final midY = (a.y + b.y) * 0.5;
      if ((midX - qCx) * nx + (midY - qCy) * ny < 0) {
        nx = -nx;
        ny = -ny;
      }

      const slices = 40;
      const searchRad = 6;
      final candidates = <({Point2D pt, double offset, double weight})>[];

      // Exclude 13% near each corner so rounded card corners never bend the fitted line!
      for (var s = 0; s < slices; s++) {
        final t = 0.13 + 0.74 * (s / (slices - 1));
        final bx = a.x + dx * t;
        final by = a.y + dy * t;

        var bestOff = 0.0;
        var bestVal = 0.0;
        var bestOffInt = 0;

        for (var off = -searchRad; off <= searchRad; off++) {
          final sx = (bx + nx * off).round().clamp(1, w - 2);
          final sy = (by + ny * off).round().clamp(1, h - 2);
          final idx = sy * w + sx;
          final val = (feat.gx[idx] * nx + feat.gy[idx] * ny).abs();
          if (val > bestVal) {
            bestVal = val;
            bestOffInt = off;
          }
        }

        if (bestVal < feat.edgeThresh * 0.85) continue;

        // Sub-pixel parabolic peak refinement along the normal.
        bestOff = bestOffInt.toDouble();
        if (bestOffInt > -searchRad && bestOffInt < searchRad) {
          double sampleAt(int o) {
            final sx = (bx + nx * o).round().clamp(1, w - 2);
            final sy = (by + ny * o).round().clamp(1, h - 2);
            final idx = sy * w + sx;
            return (feat.gx[idx] * nx + feat.gy[idx] * ny).abs();
          }

          final vPrev = sampleAt(bestOffInt - 1);
          final vCurr = bestVal;
          final vNext = sampleAt(bestOffInt + 1);
          final denom = vPrev - 2.0 * vCurr + vNext;
          if (denom.abs() > 1e-4) {
            final delta = (0.5 * (vPrev - vNext) / denom).clamp(-0.5, 0.5);
            bestOff += delta;
          }
        }

        candidates.add((
          pt: Point2D(bx + nx * bestOff, by + ny * bestOff),
          offset: bestOff,
          weight: bestVal,
        ));
      }

      if (candidates.length < 10) {
        // Keep original line cleanly if this side lacks enough crisp points.
        fittedLines.add(_Line2D.fromPoints(a, b));
        continue;
      }

      // Robust median-offset trimming rejects fingers / shadows / clutter.
      final offsets = candidates.map((c) => c.offset).toList()..sort();
      final medOff = offsets[offsets.length ~/ 2];
      final inliers = candidates
          .where((c) => (c.offset - medOff).abs() <= 2.6)
          .toList();

      if (inliers.length < 8) {
        fittedLines.add(_Line2D.fromPoints(a, b));
        continue;
      }

      final line = _fitWeightedLine(inliers);
      fittedLines.add(line ?? _Line2D.fromPoints(a, b));
    }

    // Compute exact 4 sharp corners by intersecting adjacent fitted straight lines!
    final refinedPx = <Point2D>[];
    for (var i = 0; i < 4; i++) {
      final lPrev = fittedLines[(i + 3) % 4];
      final lCurr = fittedLines[i];
      final inter = _intersectLine2D(lPrev, lCurr);
      if (inter == null) return null;
      if (inter.x < -w * 0.04 ||
          inter.x > w * 1.04 ||
          inter.y < -h * 0.04 ||
          inter.y > h * 1.04) {
        return null;
      }
      refinedPx.add(inter);
    }

    final norm = refinedPx
        .map(
          (p) => Point2D(
            (p.x / (w - 1)).clamp(0.0, 1.0),
            (p.y / (h - 1)).clamp(0.0, 1.0),
          ),
        )
        .toList();
    return _normalizeAndValidate(ScanQuad.fromUnordered(norm));
  }

  /// Weighted Total-Least-Squares (2D eigenvector) straight-line fit `ax + by + c = 0`.
  static _Line2D? _fitWeightedLine(
    List<({Point2D pt, double offset, double weight})> pts,
  ) {
    var sumW = 0.0;
    var meanX = 0.0;
    var meanY = 0.0;
    for (final p in pts) {
      sumW += p.weight;
      meanX += p.pt.x * p.weight;
      meanY += p.pt.y * p.weight;
    }
    if (sumW < 1e-6) return null;
    meanX /= sumW;
    meanY /= sumW;

    var sxx = 0.0, syy = 0.0, sxy = 0.0;
    for (final p in pts) {
      final dx = p.pt.x - meanX;
      final dy = p.pt.y - meanY;
      sxx += p.weight * dx * dx;
      syy += p.weight * dy * dy;
      sxy += p.weight * dx * dy;
    }

    // Normal direction is eigenvector of smallest eigenvalue of covariance matrix.
    final angle = 0.5 * math.atan2(2.0 * sxy, sxx - syy);
    // Principal axis along the line is (cos(angle), sin(angle)); normal is (-sin, cos).
    final a = -math.sin(angle);
    final b = math.cos(angle);
    final c = -(a * meanX + b * meanY);
    return _Line2D(a, b, c);
  }

  // ---------------------------------------------------------------------------
  // Low-level Image Processing & Geometry Primitives
  // ---------------------------------------------------------------------------

  /// True Canny edge detector: directional non-maximum suppression + hysteresis.
  static Uint8List _cannyEdges(
    Float32List gx,
    Float32List gy,
    Float32List mag,
    int w,
    int h,
    double lowThresh,
    double highThresh,
  ) {
    final nms = Float32List(w * h);
    for (var y = 1; y < h - 1; y++) {
      final row = y * w;
      for (var x = 1; x < w - 1; x++) {
        final idx = row + x;
        final m = mag[idx];
        if (m < lowThresh) continue;

        final ax = gx[idx].abs();
        final ay = gy[idx].abs();
        double m1, m2;

        if (ax > ay * 2.414) {
          // ~0° horizontal gradient -> compare left & right
          m1 = mag[idx - 1];
          m2 = mag[idx + 1];
        } else if (ay > ax * 2.414) {
          // ~90° vertical gradient -> compare up & down
          m1 = mag[idx - w];
          m2 = mag[idx + w];
        } else if ((gx[idx] > 0) == (gy[idx] > 0)) {
          // ~45° diagonal
          m1 = mag[idx - w - 1];
          m2 = mag[idx + w + 1];
        } else {
          // ~135° anti-diagonal
          m1 = mag[idx - w + 1];
          m2 = mag[idx + w - 1];
        }

        if (m >= m1 && m >= m2) {
          nms[idx] = m;
        }
      }
    }

    // Hysteresis BFS from strong edge pixels through connected weak edge pixels.
    final out = Uint8List(w * h);
    final queue = Int32List(w * h);
    var head = 0;
    var tail = 0;

    for (var i = 0; i < nms.length; i++) {
      if (nms[i] >= highThresh) {
        out[i] = 1;
        queue[tail++] = i;
      }
    }

    while (head < tail) {
      final cur = queue[head++];
      final cx = cur % w;
      final cy = cur ~/ w;
      for (var dy = -1; dy <= 1; dy++) {
        final ny = cy + dy;
        if (ny <= 0 || ny >= h - 1) continue;
        final nRow = ny * w;
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final nx = cx + dx;
          if (nx <= 0 || nx >= w - 1) continue;
          final nIdx = nRow + nx;
          if (out[nIdx] == 0 && nms[nIdx] >= lowThresh) {
            out[nIdx] = 1;
            queue[tail++] = nIdx;
          }
        }
      }
    }
    return out;
  }

  /// Flood-fills background pixels reachable from the outer image border so any
  /// enclosed interior holes (portraits, text, chips inside cards) become solid foreground.
  static Uint8List _fillHolesFromBorder(Uint8List mask, int w, int h) {
    final outside = Uint8List(w * h);
    final queue = Int32List(w * h);
    var head = 0;
    var tail = 0;

    void seed(int x, int y) {
      final idx = y * w + x;
      if (mask[idx] == 0 && outside[idx] == 0) {
        outside[idx] = 1;
        queue[tail++] = idx;
      }
    }

    for (var x = 0; x < w; x++) {
      seed(x, 0);
      seed(x, h - 1);
    }
    for (var y = 1; y < h - 1; y++) {
      seed(0, y);
      seed(w - 1, y);
    }

    while (head < tail) {
      final cur = queue[head++];
      final cx = cur % w;
      final cy = cur ~/ w;
      if (cx > 0) {
        final n = cur - 1;
        if (mask[n] == 0 && outside[n] == 0) {
          outside[n] = 1;
          queue[tail++] = n;
        }
      }
      if (cx + 1 < w) {
        final n = cur + 1;
        if (mask[n] == 0 && outside[n] == 0) {
          outside[n] = 1;
          queue[tail++] = n;
        }
      }
      if (cy > 0) {
        final n = cur - w;
        if (mask[n] == 0 && outside[n] == 0) {
          outside[n] = 1;
          queue[tail++] = n;
        }
      }
      if (cy + 1 < h) {
        final n = cur + w;
        if (mask[n] == 0 && outside[n] == 0) {
          outside[n] = 1;
          queue[tail++] = n;
        }
      }
    }

    final filled = Uint8List(w * h);
    for (var i = 0; i < filled.length; i++) {
      filled[i] = outside[i] == 1 ? 0 : 1;
    }
    return filled;
  }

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

  static double _angleDiff180(double a, double b) {
    final diff = (a - b).abs() % 180.0;
    return diff > 90.0 ? 180.0 - diff : diff;
  }

  static Point2D? _intersectLines(_HoughLine l1, _HoughLine l2) {
    final det = l1.cosT * l2.sinT - l2.cosT * l1.sinT;
    if (det.abs() < 1e-5) return null;
    final x = (l2.sinT * l1.rho - l1.sinT * l2.rho) / det;
    final y = (-l2.cosT * l1.rho + l1.cosT * l2.rho) / det;
    return Point2D(x, y);
  }

  static Point2D? _intersectLine2D(_Line2D l1, _Line2D l2) {
    final det = l1.a * l2.b - l2.a * l1.b;
    if (det.abs() < 1e-6) return null;
    final x = (l1.b * l2.c - l2.b * l1.c) / det;
    final y = (l2.a * l1.c - l1.a * l2.c) / det;
    return Point2D(x, y);
  }

  static double _quadDistance(ScanQuad a, ScanQuad b) {
    var sum = 0.0;
    for (var i = 0; i < 4; i++) {
      sum += a.corners[i].distanceTo(b.corners[i]);
    }
    return sum * 0.25;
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

  static double _computeOtsuThreshold(Float32List data) {
    final hist = Int32List(256);
    for (var i = 0; i < data.length; i++) {
      hist[data[i].round().clamp(0, 255)]++;
    }
    final total = data.length;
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

  static Float32List _gaussianBlur3x3(Float32List src, int w, int h) {
    final tmp = Float32List(w * h);
    final dst = Float32List(w * h);

    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        final xl = x > 0 ? x - 1 : 0;
        final xr = x + 1 < w ? x + 1 : w - 1;
        tmp[row + x] = (src[row + xl] + 2.0 * src[row + x] + src[row + xr]) * 0.25;
      }
    }
    for (var y = 0; y < h; y++) {
      final yu = y > 0 ? y - 1 : 0;
      final yd = y + 1 < h ? y + 1 : h - 1;
      final r0 = yu * w;
      final r1 = y * w;
      final r2 = yd * w;
      for (var x = 0; x < w; x++) {
        dst[r1 + x] = (tmp[r0 + x] + 2.0 * tmp[r1 + x] + tmp[r2 + x]) * 0.25;
      }
    }
    return dst;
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

class _ImageFeatures {
  const _ImageFeatures({
    required this.w,
    required this.h,
    required this.r,
    required this.g,
    required this.b,
    required this.gray,
    required this.normGray,
    required this.gx,
    required this.gy,
    required this.gradMag,
    required this.canny,
    required this.bgDist,
    required this.bgOtsu,
    required this.borderBgNoise,
    required this.edgeThresh,
    required this.strongEdgeScale,
  });

  final int w;
  final int h;
  final Float32List r;
  final Float32List g;
  final Float32List b;
  final Float32List gray;
  final Float32List normGray;
  final Float32List gx;
  final Float32List gy;
  final Float32List gradMag;
  final Uint8List canny;
  final Float32List bgDist;
  final double bgOtsu;
  final double borderBgNoise;
  final double edgeThresh;
  final double strongEdgeScale;
}

class _ScoredQuad {
  const _ScoredQuad(this.quad, this.score);
  final ScanQuad quad;
  final double score;
}

class _HoughLine {
  const _HoughLine({
    required this.thetaDeg,
    required this.cosT,
    required this.sinT,
    required this.rho,
    required this.votes,
  });

  final double thetaDeg;
  final double cosT;
  final double sinT;
  final double rho;
  final double votes;
}

class _Line2D {
  const _Line2D(this.a, this.b, this.c);

  factory _Line2D.fromPoints(Point2D p1, Point2D p2) {
    final a = p1.y - p2.y;
    final b = p2.x - p1.x;
    final norm = math.max(1e-6, math.sqrt(a * a + b * b));
    final na = a / norm;
    final nb = b / norm;
    final nc = -(na * p1.x + nb * p1.y);
    return _Line2D(na, nb, nc);
  }

  final double a;
  final double b;
  final double c;
}
