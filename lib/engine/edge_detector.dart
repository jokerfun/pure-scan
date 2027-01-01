import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../models/scan_quad.dart';

/// Multi-strategy on-device automatic 4-corner detector (v3) engineered for:
/// - Full-page documents AND small / rounded-corner cards (ID, bank, business cards)
/// - Similar-color / low-contrast backgrounds (e.g., beige card on woven beige cloth,
///   white card on smooth off-white desk with faint contact shadow)
/// - High-contrast internal distractions (black magnetic stripes, dark logos, text columns)
///
/// Pipeline:
/// 1. Multi-scale feature extraction:
///    - Fine 3x3 & coarse 7x7 texture-suppressed RGB + Luminance Sobel gradients
///    - Local micro-texture smoothness map (`texMap`) & texture gradient (`∇T`)
///    - Contact-shadow valley map (detects faint thin edge shadows on same-color desks)
///    - Joint Color + Texture border-background deviation map (`deskDev`)
///    - Dual-scale Canny edges (fine + coarse low-contrast)
/// 2. Four complementary candidate generators:
///    - (A) Joint Color+Texture `deskDev` segmentation + border hole-fill
///    - (B) Raw & locally-normalized luminance segmentation + border hole-fill
///    - (C) Closed Canny edge-loop regions (fine & coarse) + per-contour fitting
///    - (D) Saturated-weight dual-scale Hough transform 4-line rectangle finder
/// 3. Unified directional physics scorer (directional gradient + texture step +
///    contact shadow + exterior desk cleanliness + interior foreground presence).
/// 4. 1D Coherent Outward Parallel-Edge Expansion (recovers outer card/paper sides
///    when high-contrast internal magnetic stripes or text lines trap an initial edge).
/// 5. Sub-pixel weighted TLS straight-line fitting + exact 4-line corner intersection.
class DocumentEdgeDetector {
  const DocumentEdgeDetector._();

  static const int _analysisMaxSide = 320;

  /// Detects document or card boundaries in [src] and returns a normalized [ScanQuad].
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
    final rawCandidates = <({int family, ScanQuad quad})>[];

    // Generator A (family 0): Joint Color + Texture-Smoothness deviation segmentation + banner bridging.
    for (final q in _generateFromDeskDeviation(feat)) {
      rawCandidates.add((family: 0, quad: q));
    }

    // Generator B (family 1): Raw & locally-normalized luminance segmentation + hole-fill.
    for (final q in _generateFromLuminance(feat)) {
      rawCandidates.add((family: 1, quad: q));
    }

    // Generator C (family 2): Closed Canny edge-loop regions (fine & coarse low-contrast).
    for (final q in _generateFromCannyRegions(feat)) {
      rawCandidates.add((family: 2, quad: q));
    }

    // Generator D (family 3): Saturated-weight dual-scale Hough 4-line rectangles.
    for (final q in _generateFromHoughLines(feat)) {
      rawCandidates.add((family: 3, quad: q));
    }

    final validCandidates = <({int family, ScanQuad quad, double baseScore})>[];
    for (final item in rawCandidates) {
      final q = _normalizeAndValidate(item.quad);
      if (q == null) continue;
      final score = _scoreQuad(q, feat, preferCardRatio: preferCardRatio);
      if (score > 0.0) {
        validCandidates.add((family: item.family, quad: q, baseScore: score));
      }
    }

    if (validCandidates.isEmpty) {
      return ScanQuad.defaultInset;
    }

    // Multi-generator consensus bonus: when 2+ independent pipelines (segmentation,
    // luminance, Canny loops, Hough lines) agree on the same physical perimeter,
    // boost confidence to eliminate frame-to-frame edge jitter.
    final scored = <_ScoredQuad>[];
    for (final c in validCandidates) {
      var familyMask = 1 << c.family;
      for (final other in validCandidates) {
        if (other.family == c.family) continue;
        if (other.baseScore < c.baseScore * 0.55) continue;
        if (_quadDistance(c.quad, other.quad) < 0.048) {
          familyMask |= (1 << other.family);
        }
      }
      var agreeingFamilies = 0;
      for (var b = 0; b < 4; b++) {
        if ((familyMask & (1 << b)) != 0) agreeingFamilies++;
      }
      final consensusBonus = agreeingFamilies >= 3
          ? 1.12
          : (agreeingFamilies == 2 ? 1.06 : 1.0);
      scored.add(_ScoredQuad(c.quad, c.baseScore * consensusBonus));
    }

    scored.sort((a, b) => b.score.compareTo(a.score));

    // Select top 6 distinct finalists for outward side-expansion & line-fit refinement.
    final finalists = <_ScoredQuad>[];
    for (final cand in scored) {
      final isDup =
          finalists.any((f) => _quadDistance(f.quad, cand.quad) < 0.035);
      if (isDup) continue;
      finalists.add(cand);
      if (finalists.length >= 6) break;
    }

    // Outward expansion pass: if a finalist clipped inside a magnetic stripe,
    // horizontal banner divider, or text column, expand each clipped side outward
    // across internal stripes to the true coherent card/document perimeter.
    final expandedPool = <_ScoredQuad>[...finalists];
    for (final f in finalists) {
      final expanded = _expandClippedSidesOutward(f.quad, feat);
      if (expanded != null && _quadDistance(expanded, f.quad) > 0.015) {
        final expScore =
            _scoreQuad(expanded, feat, preferCardRatio: preferCardRatio);
        if (expScore > 0.0) {
          expandedPool.add(_ScoredQuad(expanded, expScore));
        }
      }
    }
    expandedPool.sort((a, b) => b.score.compareTo(a.score));

    // Deduplicate top 5 after expansion and apply sub-pixel line-fit corner snapping.
    final toRefine = <_ScoredQuad>[];
    for (final c in expandedPool) {
      if (toRefine.any((r) => _quadDistance(r.quad, c.quad) < 0.025)) continue;
      toRefine.add(c);
      if (toRefine.length >= 5) break;
    }

    final refinedPool = <_ScoredQuad>[];
    for (final f in toRefine) {
      final refined = _refineQuadByLineFitting(f.quad, feat);
      if (refined != null) {
        final refScore =
            _scoreQuad(refined, feat, preferCardRatio: preferCardRatio);
        if (refScore >= f.score * 0.94) {
          refinedPool.add(_ScoredQuad(refined, refScore));
          continue;
        }
      }
      refinedPool.add(f);
    }
    refinedPool.sort((a, b) => b.score.compareTo(a.score));

    _ScoredQuad best = refinedPool.first;

    // Outer-Boundary Preference: if a high-scoring valid candidate strictly encloses
    // a smaller inner high-contrast box (e.g. colored title banner, half-cover split by
    // a desk-colored stripe, magnetic stripe, or printed table), prefer the true physical
    // outer perimeter — ONLY when the newly enclosed ring actually contains real foreground
    // (preventing tight cards from bloating onto empty tablecloth!).
    final bestArea = best.quad.normalizedArea;
    for (final cand in [...refinedPool.skip(1), ...expandedPool, ...scored.take(40)]) {
      if (cand.score < best.score * 0.72) continue;
      final candArea = cand.quad.normalizedArea;
      if (candArea > 0.88) continue;
      final ratio = candArea / math.max(1e-4, bestArea);
      if (ratio < 1.08 || ratio > 5.5) continue;
      if (_countBorderEdges(cand.quad) > _countBorderEdges(best.quad)) continue;
      if (_quadEncloses(cand.quad, best.quad)) {
        if (feat.scoreOtsu >= 14.0 || feat.borderTexMedian >= 2.2) {
          final isSmoothContactShadowCard = feat.borderTexMedian < 2.2 &&
              _hasContinuousContactShadow(cand.quad, feat);
          if (!isSmoothContactShadowCard) {
            final ringFg = _addedRingForegroundRatio(cand.quad, best.quad, feat);
            if (ringFg < 0.36) continue;
          }
        }
        final refinedOuter = _refineQuadByLineFitting(cand.quad, feat);
        if (refinedOuter != null) {
          final rScore =
              _scoreQuad(refinedOuter, feat, preferCardRatio: preferCardRatio);
          if (rScore >= cand.score * 0.92 &&
              _quadEncloses(refinedOuter, best.quad)) {
            best = _ScoredQuad(refinedOuter, rScore);
            break;
          }
        }
        best = cand;
        break;
      }
    }

    return best.quad.clamp();
  }

  /// Fraction of pixels in the added ring (`outer \ inner`) that belong to foreground.
  /// High (~0.70-0.95) when `outer` recovers a clipped book/card margin; near-zero (~0.05-0.15)
  /// when `outer` merely bloats a tight card out onto empty desk/tablecloth.
  static double _addedRingForegroundRatio(
    ScanQuad outer,
    ScanQuad inner,
    _ImageFeatures feat,
  ) {
    final w = feat.w;
    final h = feat.h;
    final oc = outer.corners.map((p) => Point2D(p.x * (w - 1), p.y * (h - 1))).toList();
    final ic = inner.corners.map((p) => Point2D(p.x * (w - 1), p.y * (h - 1))).toList();

    bool pointInPoly(double x, double y, List<Point2D> poly) {
      for (var i = 0; i < 4; i++) {
        final a = poly[i];
        final b = poly[(i + 1) % 4];
        if ((b.x - a.x) * (y - a.y) - (b.y - a.y) * (x - a.x) < 0) {
          return false;
        }
      }
      return true;
    }

    var minX = w - 1, maxX = 0, minY = h - 1, maxY = 0;
    for (final p in oc) {
      if (p.x.floor() < minX) minX = p.x.floor().clamp(0, w - 1);
      if (p.x.ceil() > maxX) maxX = p.x.ceil().clamp(0, w - 1);
      if (p.y.floor() < minY) minY = p.y.floor().clamp(0, h - 1);
      if (p.y.ceil() > maxY) maxY = p.y.ceil().clamp(0, h - 1);
    }

    final scoreField = feat.scoreDev;
    final fgThresh = feat.scoreFgThresh;
    var ringTotal = 0;
    var ringFg = 0;
    for (var y = minY; y <= maxY; y += 2) {
      final row = y * w;
      for (var x = minX; x <= maxX; x += 2) {
        final xd = x.toDouble();
        final yd = y.toDouble();
        if (pointInPoly(xd, yd, oc) && !pointInPoly(xd, yd, ic)) {
          ringTotal++;
          if (scoreField[row + x] >= fgThresh) {
            ringFg++;
          }
        }
      }
    }
    if (ringTotal < 12) return 0.0;
    return ringFg / ringTotal;
  }

  static bool _hasContinuousContactShadow(ScanQuad quad, _ImageFeatures feat) {
    final w = feat.w;
    final h = feat.h;
    final cornersPx =
        quad.corners.map((p) => Point2D(p.x * (w - 1), p.y * (h - 1))).toList();
    final qCx = cornersPx.fold<double>(0, (s, p) => s + p.x) * 0.25;
    final qCy = cornersPx.fold<double>(0, (s, p) => s + p.y) * 0.25;
    final valleyThresh = math.max(3.2, feat.borderTexMedian * 2.2);

    var sumCov = 0.0;
    var minCov = 1.0;
    for (var i = 0; i < 4; i++) {
      final a = cornersPx[i];
      final b = cornersPx[(i + 1) % 4];
      final dx = b.x - a.x;
      final dy = b.y - a.y;
      final len = math.max(1.0, math.sqrt(dx * dx + dy * dy));
      var nx = dy / len;
      var ny = -dx / len;
      if (((a.x + b.x) * 0.5 - qCx) * nx + ((a.y + b.y) * 0.5 - qCy) * ny < 0) {
        nx = -nx;
        ny = -ny;
      }
      const samples = 24;
      var hits = 0;
      for (var s = 0; s < samples; s++) {
        final t = 0.12 + 0.76 * (s / (samples - 1));
        final px = a.x + dx * t;
        final py = a.y + dy * t;
        var bestVal = 0.0;
        for (var off = -2; off <= 2; off++) {
          final sx = (px + nx * off).round().clamp(1, w - 2);
          final sy = (py + ny * off).round().clamp(1, h - 2);
          final v = feat.shadowValley[sy * w + sx];
          if (v > bestVal) bestVal = v;
        }
        if (bestVal >= valleyThresh) hits++;
      }
      final cov = hits / samples;
      sumCov += cov;
      if (cov < minCov) minCov = cov;
    }
    return (sumCov * 0.25) >= 0.52 && minCov >= 0.32;
  }

  static int _countBorderEdges(ScanQuad quad) {
    var count = 0;
    for (var i = 0; i < 4; i++) {
      final a = quad.corners[i];
      final b = quad.corners[(i + 1) % 4];
      final mx = (a.x + b.x) * 0.5;
      final my = (a.y + b.y) * 0.5;
      final nearBorder = (a.x < 0.018 && b.x < 0.018) ||
          (a.x > 0.982 && b.x > 0.982) ||
          (a.y < 0.018 && b.y < 0.018) ||
          (a.y > 0.982 && b.y > 0.982) ||
          ((a.x < 0.008 || b.x < 0.008) && mx < 0.022) ||
          ((a.x > 0.992 || b.x > 0.992) && mx > 0.978) ||
          ((a.y < 0.008 || b.y < 0.008) && my < 0.022) ||
          ((a.y > 0.992 || b.y > 0.992) && my > 0.978);
      if (nearBorder) count++;
    }
    return count;
  }

  /// Returns true when all 4 corners of [inner] lie inside (or within a tiny
  /// tolerance of) the convex quadrilateral [outer].
  static bool _quadEncloses(ScanQuad outer, ScanQuad inner) {
    final oc = outer.corners;
    const eps = 0.014;
    for (final p in inner.corners) {
      for (var i = 0; i < 4; i++) {
        final a = oc[i];
        final b = oc[(i + 1) % 4];
        final ex = b.x - a.x;
        final ey = b.y - a.y;
        final len = math.sqrt(ex * ex + ey * ey);
        if (len < 1e-6) return false;
        // Clockwise in image coords (y down): interior has cross(edge, p-a) >= 0.
        final signedDist = (ex * (p.y - a.y) - ey * (p.x - a.x)) / len;
        if (signedDist < -eps) return false;
      }
    }
    return true;
  }

  // ---------------------------------------------------------------------------
  // Stage 1: Multi-Scale Color, Texture-Smoothness & Contact-Shadow Features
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

    // Fine scale (3x3 Gaussian): preserves crisp edges on clean surfaces.
    final rBlur = _gaussianBlur3x3(rRaw, w, h);
    final gBlur = _gaussianBlur3x3(gRaw, w, h);
    final bBlur = _gaussianBlur3x3(bRaw, w, h);
    final grayBlur = _gaussianBlur3x3(grayRaw, w, h);

    // Coarse texture-suppressing scale (double 5x5 box blur ≈ Gaussian σ≈2.2):
    // averages out woven cloth / wood grain while keeping step card edges intact!
    final rCoarse = _boxBlur(_boxBlur(rRaw, w, h, 2), w, h, 2);
    final gCoarse = _boxBlur(_boxBlur(gRaw, w, h, 2), w, h, 2);
    final bCoarse = _boxBlur(_boxBlur(bRaw, w, h, 2), w, h, 2);
    final grayCoarse = _boxBlur(_boxBlur(grayRaw, w, h, 2), w, h, 2);

    // Local micro-texture map: high on woven cloth/wood/fabric, near-zero on smooth cards/paper!
    // Clamping rawTex before 5x5 smoothing prevents high-contrast text/magnetic stripes
    // from bleeding texture across narrow 3px smooth outer card margins!
    final grayMed = _boxBlur(grayBlur, w, h, 1);
    final rawTex = Float32List(n);
    for (var i = 0; i < n; i++) {
      final fineHighFreq = (grayRaw[i] - grayBlur[i]).abs();
      final medHighFreq = (grayBlur[i] - grayMed[i]).abs();
      rawTex[i] = (2.0 * fineHighFreq + 0.5 * medHighFreq).clamp(0.0, 12.0);
    }
    final texMap = _boxBlur(rawTex, w, h, 2);

    // Contact-shadow valley map: detects even razor-thin 1px dark shadow troughs along
    // flat paper/card edges when card and desk have identical color & smoothness.
    final localMean9 = _boxBlur(grayBlur, w, h, 4);
    final shadowValley = Float32List(n);
    for (var i = 0; i < n; i++) {
      final dipBlur = localMean9[i] - grayBlur[i];
      final dipRaw = (localMean9[i] - grayRaw[i]) * 0.82;
      final dip = math.max(dipBlur, dipRaw);
      shadowValley[i] = dip > 1.2 ? dip : 0.0;
    }

    // Fine multi-channel color Sobel gradient.
    final fineGx = Float32List(n);
    final fineGy = Float32List(n);
    final fineMag = Float32List(n);
    _computeMultiChannelSobel(rBlur, gBlur, bBlur, grayBlur, w, h, fineGx, fineGy, fineMag);

    // Coarse texture-suppressed multi-channel Sobel gradient.
    final coarseGx = Float32List(n);
    final coarseGy = Float32List(n);
    final coarseMag = Float32List(n);
    _computeMultiChannelSobel(
      rCoarse,
      gCoarse,
      bCoarse,
      grayCoarse,
      w,
      h,
      coarseGx,
      coarseGy,
      coarseMag,
    );

    // Texture-step Sobel gradient (lights up smooth-card vs woven-tablecloth edges!).
    final borderTex = _computeBorderTextureStats(texMap, w, h);
    final texGx = Float32List(n);
    final texGy = Float32List(n);
    final texMag = Float32List(n);
    // Scale texture gradient cleanly when the border desk is actually textured.
    final texScale = borderTex.median >= 2.2
        ? (30.0 / math.max(2.0, borderTex.median)).clamp(2.5, 11.0)
        : 0.0;
    if (texScale > 0.0) {
      for (var y = 1; y < h - 1; y++) {
        final r0 = (y - 1) * w;
        final r1 = y * w;
        final r2 = (y + 1) * w;
        for (var x = 1; x < w - 1; x++) {
          final idx = r1 + x;
          final tx = _sobelX(texMap, r0, r1, r2, x) * 0.25 * texScale;
          final ty = _sobelY(texMap, r0, r1, r2, x) * 0.25 * texScale;
          texGx[idx] = tx;
          texGy[idx] = ty;
          texMag[idx] = math.sqrt(tx * tx + ty * ty);
        }
      }
    }

    // Unified directional gradient combining fine color, coarse texture-suppressed color,
    // and texture-smoothness transitions.
    final gx = Float32List(n);
    final gy = Float32List(n);
    final gradMag = Float32List(n);
    final coarsePlusTexGx = Float32List(n);
    final coarsePlusTexGy = Float32List(n);
    final coarsePlusTexMag = Float32List(n);

    for (var i = 0; i < n; i++) {
      // Coarse + texture vector (immune to high-freq cloth weave!).
      final cm = coarseMag[i] * 1.25;
      final tm = texMag[i];
      if (tm > cm) {
        coarsePlusTexGx[i] = texGx[i];
        coarsePlusTexGy[i] = texGy[i];
        coarsePlusTexMag[i] = tm;
      } else {
        coarsePlusTexGx[i] = coarseGx[i] * 1.25;
        coarsePlusTexGy[i] = coarseGy[i] * 1.25;
        coarsePlusTexMag[i] = cm;
      }

      // Unified vector chooses the strongest among fine, coarse, and texture edges.
      final fm = fineMag[i];
      final ctm = coarsePlusTexMag[i];
      if (ctm >= fm) {
        gx[i] = coarsePlusTexGx[i];
        gy[i] = coarsePlusTexGy[i];
        gradMag[i] = ctm;
      } else {
        gx[i] = fineGx[i];
        gy[i] = fineGy[i];
        gradMag[i] = fm;
      }
    }

    // Fine Canny edges.
    final sortedFine = Float32List.fromList(fineMag)..sort();
    final p75 = sortedFine[(n * 0.75).floor()];
    final p88 = sortedFine[(n * 0.88).floor()];
    final p95 = sortedFine[(n * 0.95).floor()];
    final fineHigh = math.max(11.0, math.min(46.0, p88 * 1.0));
    final fineLow = math.max(5.0, fineHigh * 0.42);
    final cannyFine = _cannyEdges(fineGx, fineGy, fineMag, w, h, fineLow, fineHigh);

    // Coarse + Texture low-contrast Canny edges: uses a modest cap so a black magnetic
    // stripe CANNOT starve subtle beige-on-beige card edges!
    final sortedCoarse = Float32List.fromList(coarsePlusTexMag)..sort();
    final cp75 = sortedCoarse[(n * 0.75).floor()];
    final cp86 = sortedCoarse[(n * 0.86).floor()];
    final coarseHigh = math.max(6.5, math.min(20.0, cp86 * 0.88));
    final coarseLow = math.max(3.0, coarseHigh * 0.45);
    final cannyCoarse = _cannyEdges(
      coarsePlusTexGx,
      coarsePlusTexGy,
      coarsePlusTexMag,
      w,
      h,
      coarseLow,
      coarseHigh,
    );

    // 4-border interpolated color distance map:
    // - bgColorDist (coarse): smooth noise-free foreground segmentation
    // - bgColorDistFine (3x3 blur): bleed-free edge exterior/interior scoring!
    final bgColorDist =
        _computeBorderBackgroundDistance(rCoarse, gCoarse, bCoarse, w, h);
    final bgColorDistFine =
        _computeBorderBackgroundDistance(rBlur, gBlur, bBlur, w, h);
    final colorOtsu = _computeOtsuThreshold(bgColorDist);
    // Use central 60% median color distance so a dark magnetic stripe on an otherwise
    // same-color beige card cannot fool Otsu into disabling micro-texture smoothness!
    final centerColorSamples = <double>[];
    final cy0 = (h * 0.20).round();
    final cy1 = (h * 0.80).round();
    final cx0 = (w * 0.20).round();
    final cx1 = (w * 0.80).round();
    for (var y = cy0; y < cy1; y += 2) {
      final row = y * w;
      for (var x = cx0; x < cx1; x += 2) {
        centerColorSamples.add(bgColorDistFine[row + x]);
      }
    }
    centerColorSamples.sort();
    final centerColorMedian = centerColorSamples.isEmpty
        ? 0.0
        : centerColorSamples[centerColorSamples.length ~/ 2];
    final isColorSeparated = colorOtsu >= 25.0 && centerColorMedian >= 26.0;

    // Joint Color + Texture-Smoothness foreground deviation map!
    // On textured desks with LOW color contrast (e.g., beige card on woven cloth),
    // smooth plastic/paper margins pop out via micro-texture smoothness.
    // On HIGH color-contrast scenes (colored books/documents), rely on bleed-free
    // color distance for scoring so out-of-focus smooth desk patches never trigger false outFg!
    final deskDev = Float32List(n);
    final borderHasTexture = borderTex.median >= 2.2;
    final texDeadzone = math.max(1.0, borderTex.mad * 1.45);
    for (var i = 0; i < n; i++) {
      var d = bgColorDist[i];
      if (borderHasTexture && !isColorSeparated) {
        final deficit = borderTex.median - texMap[i];
        // Continuous smooth deadzone (zero step cliff): natural border weave fluctuations
        // (<= 1.45*MAD) stay at 0 without causing threshold jumps across exposure changes,
        // while smooth plastic/paper cards still reach strong foreground scores.
        if (deficit > texDeadzone) {
          final excess = deficit - texDeadzone;
          final normSmooth =
              (excess / math.max(1.5, borderTex.median - texDeadzone)) * 96.0;
          if (normSmooth > d) d = normSmooth;
        }
      }
      deskDev[i] = d.clamp(0.0, 255.0);
    }

    final deskOtsu = _computeOtsuThreshold(deskDev);
    final borderDeskNoise = _computeBorderPercentile(deskDev, w, h, 0.80);

    final scoreDev = isColorSeparated ? bgColorDistFine : deskDev;
    final scoreOtsu = isColorSeparated ? colorOtsu : deskOtsu;
    final borderScoreNoise = isColorSeparated
        ? _computeBorderPercentile(bgColorDistFine, w, h, 0.82)
        : borderDeskNoise;
    // Ensure scoreFgThresh never drops below the desk border's own 80th-percentile noise
    // on textured tablecloths, while staying sensitive on clean smooth desks.
    final rawFgThresh =
        math.max(6.5, math.min(scoreOtsu * 0.55, borderScoreNoise * 2.15));
    final noiseProtectedThresh = !isColorSeparated && borderHasTexture
        ? math.max(rawFgThresh, math.min(scoreOtsu * 0.92, borderScoreNoise * 1.15))
        : rawFgThresh;
    final scoreFgThresh = noiseProtectedThresh.clamp(6.5, 42.0);

    // Illumination-normalized luminance for shadow-heavy paper sheets.
    final normGray = _computeLocallyNormalizedGray(grayBlur, w, h);

    return _ImageFeatures(
      w: w,
      h: h,
      r: rCoarse,
      g: gCoarse,
      b: bCoarse,
      gray: grayBlur,
      normGray: normGray,
      texMap: texMap,
      borderTexMedian: borderTex.median,
      borderTexMad: borderTex.mad,
      shadowValley: shadowValley,
      gx: gx,
      gy: gy,
      gradMag: gradMag,
      coarseGx: coarsePlusTexGx,
      coarseGy: coarsePlusTexGy,
      coarseMag: coarsePlusTexMag,
      cannyFine: cannyFine,
      cannyCoarse: cannyCoarse,
      deskDev: deskDev,
      bgColorDist: bgColorDist,
      scoreDev: scoreDev,
      scoreOtsu: scoreOtsu,
      scoreFgThresh: scoreFgThresh,
      isColorSeparated: isColorSeparated,
      deskOtsu: deskOtsu,
      borderDeskNoise: borderDeskNoise,
      edgeThresh: math.max(6.5, math.min(22.0, (p75 + cp75) * 0.52)),
      coarseEdgeThresh: math.max(4.5, math.min(14.0, cp75 * 0.85)),
      strongEdgeScale: math.max(18.0, p95),
    );
  }

  static void _computeMultiChannelSobel(
    Float32List r,
    Float32List g,
    Float32List b,
    Float32List l,
    int w,
    int h,
    Float32List gxOut,
    Float32List gyOut,
    Float32List magOut,
  ) {
    for (var y = 1; y < h - 1; y++) {
      final r0 = (y - 1) * w;
      final r1 = y * w;
      final r2 = (y + 1) * w;
      for (var x = 1; x < w - 1; x++) {
        final idx = r1 + x;
        final gxL = _sobelX(l, r0, r1, r2, x);
        final gyL = _sobelY(l, r0, r1, r2, x);
        var bestSq = gxL * gxL + gyL * gyL;
        var bestX = gxL;
        var bestY = gyL;

        final gxR = _sobelX(r, r0, r1, r2, x);
        final gyR = _sobelY(r, r0, r1, r2, x);
        final sqR = (gxR * gxR + gyR * gyR) * 0.92;
        if (sqR > bestSq) {
          bestSq = sqR;
          bestX = gxR;
          bestY = gyR;
        }

        final gxG = _sobelX(g, r0, r1, r2, x);
        final gyG = _sobelY(g, r0, r1, r2, x);
        final sqG = (gxG * gxG + gyG * gyG) * 0.92;
        if (sqG > bestSq) {
          bestSq = sqG;
          bestX = gxG;
          bestY = gyG;
        }

        final gxB = _sobelX(b, r0, r1, r2, x);
        final gyB = _sobelY(b, r0, r1, r2, x);
        final sqB = (gxB * gxB + gyB * gyB) * 0.92;
        if (sqB > bestSq) {
          bestSq = sqB;
          bestX = gxB;
          bestY = gyB;
        }

        gxOut[idx] = bestX * 0.25;
        gyOut[idx] = bestY * 0.25;
        magOut[idx] = math.sqrt(bestSq) * 0.25;
      }
    }
  }

  static ({double median, double mad}) _computeBorderTextureStats(
    Float32List texMap,
    int w,
    int h,
  ) {
    final mx = math.max(4, (w * 0.045).round());
    final my = math.max(4, (h * 0.045).round());
    final vals = <double>[];
    for (var y = 2; y < h - 2; y++) {
      final row = y * w;
      for (var x = 2; x < w - 2; x++) {
        if (x < mx || x >= w - mx || y < my || y >= h - my) {
          vals.add(texMap[row + x]);
        }
      }
    }
    if (vals.isEmpty) return (median: 0.0, mad: 0.5);
    vals.sort();
    final med = vals[vals.length ~/ 2];
    final devs = vals.map((v) => (v - med).abs()).toList()..sort();
    final mad = devs[devs.length ~/ 2];
    return (median: med, mad: mad);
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

    final cornerW = math.max(6, (w * 0.065).round());
    final cornerH = math.max(6, (h * 0.065).round());
    final tl = medianBox(0, 0, cornerW, cornerH);
    final tr = medianBox(w - cornerW, 0, w, cornerH);
    final bl = medianBox(0, h - cornerH, cornerW, h);
    final br = medianBox(w - cornerW, h - cornerH, w, h);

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
        final dRG = (r[i] - g[i]) - (bgR - bgG);
        final dBY = (b[i] - 0.5 * (r[i] + g[i])) - (bgB - 0.5 * (bgR + bgG));

        dist[i] = math
            .sqrt(
              0.30 * dr * dr +
                  0.50 * dg * dg +
                  0.20 * db * db +
                  0.65 * dRG * dRG +
                  0.85 * dBY * dBY,
            )
            .clamp(0.0, 255.0);
      }
    }
    return dist;
  }

  static Float32List _computeLocallyNormalizedGray(
    Float32List gray,
    int w,
    int h,
  ) {
    final radius = math.max(24, math.min(w, h) ~/ 3);
    final localMean = _boxBlur(gray, w, h, radius);
    final out = Float32List(w * h);
    for (var i = 0; i < out.length; i++) {
      out[i] = (gray[i] - localMean[i] + 128.0).clamp(0.0, 255.0);
    }
    return out;
  }

  static double _computeBorderPercentile(
    Float32List field,
    int w,
    int h,
    double q,
  ) {
    final mx = math.max(3, (w * 0.04).round());
    final my = math.max(3, (h * 0.04).round());
    final vals = <double>[];
    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        if (x < mx || x >= w - mx || y < my || y >= h - my) {
          vals.add(field[row + x]);
        }
      }
    }
    if (vals.isEmpty) return 8.0;
    vals.sort();
    return vals[(vals.length * q).floor().clamp(0, vals.length - 1)];
  }

  // ---------------------------------------------------------------------------
  // Stage 2: Four Complementary Candidate Generators
  // ---------------------------------------------------------------------------

  static List<ScanQuad> _generateFromDeskDeviation(_ImageFeatures feat) {
    final w = feat.w;
    final h = feat.h;
    final otsu = feat.deskOtsu;
    final bn = feat.borderDeskNoise;
    // Dense threshold ladder spanning both clean borders and noisy woven tablecloths
    // so cards sitting just above borderDeskNoise never fall into a threshold dead-zone!
    final thresholds = <double>{
      math.max(6.5, bn * 1.25),
      math.max(10.0, bn * 1.60),
      math.max(14.0, bn * 2.10),
      math.max(18.0, otsu * 0.55),
      math.max(22.0, otsu),
      math.max(26.0, (otsu + bn * 1.5) * 0.5),
    };

    final quads = <ScanQuad>[];
    for (final thresh in thresholds) {
      final mask = Uint8List(w * h);
      for (var i = 0; i < mask.length; i++) {
        mask[i] = feat.deskDev[i] >= thresh ? 1 : 0;
      }
      // Close small edge breaks -> flood-fill internal holes from border -> remove speckles.
      final solid = _morphOpen(
        _fillHolesFromBorder(_morphClose(mask, w, h), w, h),
        w,
        h,
      );
      quads.addAll(_extractQuadsFromComponents(solid, w, h, maxComponents: 5));

      // Banner-bridging pass: bridges desk-colored horizontal/vertical banners inside
      // color-separated book covers/forms (skipped on low-color textured tablecloths so
      // nearby stains on the cloth are never merged into a card!).
      if (feat.isColorSeparated && thresh >= 18.0) {
        var bridged = mask;
        for (var k = 0; k < 4; k++) {
          bridged = _dilate3x3(bridged, w, h);
        }
        bridged = _fillHolesFromBorder(bridged, w, h);
        for (var k = 0; k < 4; k++) {
          bridged = _erode3x3(bridged, w, h);
        }
        quads.addAll(_extractQuadsFromComponents(bridged, w, h, maxComponents: 3));
      }
    }

    // Pure chroma/color pass when texture map was mixed into deskDev: catches neutral
    // white/gray ID cards sitting on warm yellow-beige tablecloths cleanly via chroma step!
    if (!feat.isColorSeparated && feat.borderTexMedian >= 2.2) {
      final cOtsu = _computeOtsuThreshold(feat.bgColorDist);
      final cBorder = _computeBorderPercentile(feat.bgColorDist, w, h, 0.85);
      for (final ct in <double>{
        math.max(10.0, cBorder * 1.25),
        math.max(14.0, cBorder * 1.60),
        math.max(14.0, cOtsu),
      }) {
        final mask = Uint8List(w * h);
        for (var i = 0; i < mask.length; i++) {
          mask[i] = feat.bgColorDist[i] >= ct ? 1 : 0;
        }
        final solid = _morphOpen(
          _fillHolesFromBorder(_morphClose(mask, w, h), w, h),
          w,
          h,
        );
        quads.addAll(_extractQuadsFromComponents(solid, w, h, maxComponents: 4));
      }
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
        final solid = _morphOpen(
          _fillHolesFromBorder(_morphClose(mask, w, h), w, h),
          w,
          h,
        );
        quads.addAll(_extractQuadsFromComponents(solid, w, h, maxComponents: 4));
      }
    }
    return quads;
  }

  static List<ScanQuad> _generateFromCannyRegions(_ImageFeatures feat) {
    final w = feat.w;
    final h = feat.h;
    final quads = <ScanQuad>[];

    // Adaptive contact-shadow edge map: on smooth same-color desks (ΔRGB ≈ 0),
    // the faint dark contact shadow around a white sheet/card forms a closed loop!
    final valleyThresh = math.max(3.2, feat.borderTexMedian * 2.2);
    final shadowLoop = Uint8List(w * h);
    for (var i = 0; i < shadowLoop.length; i++) {
      if (feat.cannyCoarse[i] == 1 || feat.shadowValley[i] >= valleyThresh) {
        shadowLoop[i] = 1;
      }
    }

    for (var pass = 0; pass < 3; pass++) {
      final canny = pass == 0
          ? feat.cannyFine
          : (pass == 1 ? feat.cannyCoarse : shadowLoop);
      final closedEdges = _dilate3x3(canny, w, h);
      final trappedRegions = _fillHolesFromBorder(closedEdges, w, h);
      final interiors = pass == 2
          ? _erode3x3(_erode3x3(trappedRegions, w, h), w, h)
          : _morphOpen(trappedRegions, w, h);
      quads.addAll(_extractQuadsFromComponents(interiors, w, h, maxComponents: 5));
      if (pass < 2) {
        quads.addAll(
          _extractQuadsFromComponents(
            closedEdges,
            w,
            h,
            maxComponents: 5,
            minPixelCountRatio: 0.006,
          ),
        );
      }
    }
    return quads;
  }

  /// Saturated-weight dual-scale Hough Transform 4-line rectangle finder.
  /// Bounding per-pixel vote weight prevents black magnetic stripes / dark headers
  /// from drowning out long, straight, low-contrast card edges!
  static List<ScanQuad> _generateFromHoughLines(_ImageFeatures feat) {
    final quads = <ScanQuad>[];
    quads.addAll(
      _runSingleHough(
        w: feat.w,
        h: feat.h,
        canny: feat.cannyCoarse,
        gx: feat.coarseGx,
        gy: feat.coarseGy,
        mag: feat.coarseMag,
        minMag: 3.0,
        maxQuads: 60,
      ),
    );
    quads.addAll(
      _runSingleHough(
        w: feat.w,
        h: feat.h,
        canny: feat.cannyFine,
        gx: feat.gx,
        gy: feat.gy,
        mag: feat.gradMag,
        minMag: 5.0,
        maxQuads: 50,
      ),
    );
    return quads;
  }

  static List<ScanQuad> _runSingleHough({
    required int w,
    required int h,
    required Uint8List canny,
    required Float32List gx,
    required Float32List gy,
    required Float32List mag,
    required double minMag,
    required int maxQuads,
  }) {
    const thetaBins = 180;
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

    for (var y = 2; y < h - 2; y++) {
      final row = y * w;
      for (var x = 2; x < w - 2; x++) {
        final idx = row + x;
        if (canny[idx] == 0) continue;
        final m = mag[idx];
        if (m < minMag) continue;

        var deg = (math.atan2(gy[idx], gx[idx]) * 180.0 / math.pi).round();
        deg = ((deg % 180) + 180) % 180;

        // Saturated vote weight in [1.0 .. 2.2]: prioritizes LONG straight lines
        // over short ultra-high-contrast internal stripes!
        final weight = 1.0 + 0.6 * math.min(m / math.max(6.0, minMag * 2.5), 2.0);

        for (var dt = -4; dt <= 4; dt++) {
          final t = (deg + dt + thetaBins) % thetaBins;
          final rho = x * cosTable[t] + y * sinTable[t];
          final rBin = ((rho + rhoOffset) / rhoStep).round();
          if (rBin >= 0 && rBin < rhoCount) {
            final falloff = dt == 0 ? 1.0 : (1.0 - dt.abs() / 6.0);
            acc[t * rhoCount + rBin] += weight * falloff;
          }
        }
      }
    }

    final peaks = <_HoughLine>[];
    const nmsTheta = 6;
    const nmsRho = 6;
    final minVotes = math.min(w, h) * 0.14;

    for (var t = 0; t < thetaBins; t++) {
      for (var r = 1; r < rhoCount - 1; r++) {
        final v = acc[t * rhoCount + r];
        if (v < minVotes) continue;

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
    final topLines = peaks.take(26).toList();

    final minSep = math.min(w, h) * 0.10;
    final pairs = <(_HoughLine, _HoughLine, double)>[];
    for (var i = 0; i < topLines.length; i++) {
      for (var j = i + 1; j < topLines.length; j++) {
        final a = topLines[i];
        final b = topLines[j];
        final dTheta = _angleDiff180(a.thetaDeg, b.thetaDeg);
        if (dTheta > 18.0) continue;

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
    final topPairs = pairs.take(28).toList();

    final quads = <ScanQuad>[];
    for (var i = 0; i < topPairs.length; i++) {
      final p1 = topPairs[i];
      for (var j = i + 1; j < topPairs.length; j++) {
        final p2 = topPairs[j];
        final orthoDiff = _angleDiff180(p1.$1.thetaDeg, p2.$1.thetaDeg);
        if (orthoDiff < 55.0 || orthoDiff > 125.0) continue;

        final c1 = _intersectLines(p1.$1, p2.$1);
        final c2 = _intersectLines(p1.$1, p2.$2);
        final c3 = _intersectLines(p1.$2, p2.$2);
        final c4 = _intersectLines(p1.$2, p2.$1);
        if (c1 == null || c2 == null || c3 == null || c4 == null) continue;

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
        if (quads.length >= maxQuads) return quads;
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

      final poly4 = _reducePolygonToQuad(hull);
      if (poly4 != null && poly4.length == 4) {
        quads.add(
          ScanQuad.fromUnordered(
            poly4.map((p) => Point2D(p.x / (w - 1), p.y / (h - 1))).toList(),
          ),
        );
      }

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
  // Stage 3: Unified Physics Scorer (Directional Edge + Texture + Shadow + Clean Exterior)
  // ---------------------------------------------------------------------------

  static ScanQuad? _normalizeAndValidate(ScanQuad raw) {
    final clamped = raw.clamp();
    final ordered = ScanQuad.fromUnordered(clamped.corners);
    if (!ordered.isConvex) return null;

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

    final topBotRatio =
        math.max(sideLens[0], sideLens[2]) / math.max(1.0, math.min(sideLens[0], sideLens[2]));
    final leftRightRatio =
        math.max(sideLens[1], sideLens[3]) / math.max(1.0, math.min(sideLens[1], sideLens[3]));
    if (topBotRatio > 2.35 || leftRightRatio > 2.35) return 0.0;

    final avgW = (sideLens[0] + sideLens[2]) * 0.5;
    final avgH = (sideLens[1] + sideLens[3]) * 0.5;
    final aspect = avgW / math.max(1.0, avgH);
    if (aspect < 0.28 || aspect > 3.4) return 0.0;

    final sideCoverages = Float64List(4);
    final sideStrengths = Float64List(4);
    final sideContrasts = Float64List(4);
    final sideOutFg = Float64List(4);
    final sideInFg = Float64List(4);
    final sideShadowCov = Float64List(4);
    final scoreField = feat.scoreDev;
    final fgThresh = feat.scoreFgThresh;
    final valleyThresh = math.max(3.2, feat.borderTexMedian * 2.2);

    final qCx = cornersPx.fold<double>(0, (s, p) => s + p.x) * 0.25;
    final qCy = cornersPx.fold<double>(0, (s, p) => s + p.y) * 0.25;

    for (var i = 0; i < 4; i++) {
      final a = cornersPx[i];
      final b = cornersPx[(i + 1) % 4];
      final dx = b.x - a.x;
      final dy = b.y - a.y;
      final len = math.max(1.0, math.sqrt(dx * dx + dy * dy));
      var nx = dy / len;
      var ny = -dx / len;
      final midX = (a.x + b.x) * 0.5;
      final midY = (a.y + b.y) * 0.5;
      if ((midX - qCx) * nx + (midY - qCy) * ny < 0) {
        nx = -nx;
        ny = -ny;
      }

      const samples = 34;
      var hits = 0;
      var shadowHits = 0;
      var strengthSum = 0.0;
      var contrastSum = 0.0;
      var outFgHits = 0;
      var inFgHits = 0;
      var validSamples = 0;

      for (var s = 0; s < samples; s++) {
        final t = 0.10 + 0.80 * (s / (samples - 1));
        final px = a.x + dx * t;
        final py = a.y + dy * t;

        var bestNormalGrad = 0.0;
        var bestCoarseGrad = 0.0;
        var bestValley = 0.0;
        for (var off = -2; off <= 2; off++) {
          final sx = (px + nx * off).round().clamp(1, w - 2);
          final sy = (py + ny * off).round().clamp(1, h - 2);
          final idx = sy * w + sx;
          final aligned = (feat.gx[idx] * nx + feat.gy[idx] * ny).abs();
          if (aligned > bestNormalGrad) bestNormalGrad = aligned;
          final cAligned = (feat.coarseGx[idx] * nx + feat.coarseGy[idx] * ny).abs();
          if (cAligned > bestCoarseGrad) bestCoarseGrad = cAligned;
          final val = feat.shadowValley[idx];
          if (val > bestValley) bestValley = val;
        }

        // Count hit if fine directional gradient, coarse+texture gradient, OR contact shadow triggers!
        final isShadowHit = bestValley >= valleyThresh;
        if (isShadowHit) shadowHits++;
        final isEdgeHit = bestNormalGrad >= feat.edgeThresh ||
            bestCoarseGrad >= feat.coarseEdgeThresh ||
            isShadowHit;
        if (isEdgeHit) hits++;

        // Gently saturate strength so ultra-dark internal stripes don't overpower real outer borders.
        final normStr = math.min(bestNormalGrad / (feat.edgeThresh * 2.2), 1.0);
        final coarseStr = math.min(bestCoarseGrad / (feat.coarseEdgeThresh * 2.0), 1.0);
        final shadowStr = isShadowHit ? math.min(bestValley / 8.0, 0.90) : 0.0;
        strengthSum += math.max(normStr, math.max(coarseStr, shadowStr));

        // Sample BOTH near (-2.5px / +3.5px) and mid (-5.5px / +7.5px) across the edge
        // using bleed-free scoreDev so thick-book cast shadows and coarse blur bleed never
        // falsely penalize real outer book boundaries!
        final nearInX = (px - nx * 2.5).round().clamp(0, w - 1);
        final nearInY = (py - ny * 2.5).round().clamp(0, h - 1);
        final midInX = (px - nx * 5.5).round().clamp(0, w - 1);
        final midInY = (py - ny * 5.5).round().clamp(0, h - 1);
        final nearOutOff = feat.isColorSeparated ? 3.5 : 3.0;
        final midOutOff = feat.isColorSeparated ? 7.5 : 6.5;
        final nearOutX = (px + nx * nearOutOff).round().clamp(0, w - 1);
        final nearOutY = (py + ny * nearOutOff).round().clamp(0, h - 1);
        final midOutX = (px + nx * midOutOff).round().clamp(0, w - 1);
        final midOutY = (py + ny * midOutOff).round().clamp(0, h - 1);

        final nearInIdx = nearInY * w + nearInX;
        final midInIdx = midInY * w + midInX;
        final nearOutIdx = nearOutY * w + nearOutX;
        final midOutIdx = midOutY * w + midOutX;

        final nearOutIsShadow = feat.shadowValley[nearOutIdx] >= 2.0 ||
            (feat.isColorSeparated &&
                feat.gray[nearOutIdx] < feat.gray[midOutIdx] - 9.0 &&
                scoreField[midOutIdx] < fgThresh);
        if ((!nearOutIsShadow && scoreField[nearOutIdx] >= fgThresh) ||
            scoreField[midOutIdx] >= fgThresh) {
          outFgHits++;
        }
        if (scoreField[nearInIdx] >= fgThresh ||
            scoreField[midInIdx] >= fgThresh) {
          inFgHits++;
        }

        final dr = feat.r[nearInIdx] - feat.r[midOutIdx];
        final dg = feat.g[nearInIdx] - feat.g[midOutIdx];
        final db = feat.b[nearInIdx] - feat.b[midOutIdx];
        final cJump = math.sqrt((dr * dr + dg * dg + db * db) / 3.0);
        var texJump = 0.0;
        if (feat.borderTexMedian >= 2.2) {
          // True outer edge transitions from smooth card inside (-2.5..-5.5px) to
          // consistently textured desk outside.
          final outTex = math.min(feat.texMap[nearOutIdx], feat.texMap[midOutIdx]);
          final inTex = math.min(feat.texMap[nearInIdx], feat.texMap[midInIdx]);
          texJump = (outTex - inTex).clamp(0.0, 10.0) /
              math.max(1.8, feat.borderTexMedian * 0.65);
        }
        contrastSum += math.min(
          math.max(cJump / 40.0, math.max(texJump, shadowStr * 0.75)),
          1.15,
        );
        validSamples++;
      }

      sideCoverages[i] = hits / math.max(1, validSamples);
      sideShadowCov[i] = shadowHits / math.max(1, validSamples);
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

    if (meanCov < 0.34 || secondMinCov < 0.28 || minCov < 0.14) return 0.0;

    // Exterior desk cleanliness: true outer card/document boundaries have clean desk
    // outside ALL 4 edges and genuine foreground inside ALL 4 edges!
    var exteriorCleanliness = 1.0;
    if (feat.scoreOtsu >= 14.0 || feat.borderTexMedian >= 2.2) {
      final maxOutFg = sideOutFg.reduce(math.max);
      final meanOutFg =
          (sideOutFg[0] + sideOutFg[1] + sideOutFg[2] + sideOutFg[3]) * 0.25;
      final minInFg = sideInFg.reduce(math.min);
      final meanInFg =
          (sideInFg[0] + sideInFg[1] + sideInFg[2] + sideInFg[3]) * 0.25;
      final minShadowCov = sideShadowCov.reduce(math.min);
      final meanShadowCov =
          (sideShadowCov[0] + sideShadowCov[1] + sideShadowCov[2] + sideShadowCov[3]) * 0.25;
      final outClean =
          (1.0 - 0.65 * maxOutFg) * (1.0 - 0.40 * meanOutFg);
      var inPresence = 0.36 + 0.36 * meanInFg + 0.28 * minInFg;
      // On identical-color smooth desks (ΔRGB ≈ 0), a white card/paper with blank margins
      // shows its true perimeter via a continuous 4-sided contact shadow!
      if (feat.borderTexMedian < 2.2 &&
          meanShadowCov >= 0.55 &&
          minShadowCov >= 0.35) {
        inPresence = math.max(inPresence, 0.92);
      }
      exteriorCleanliness = (outClean * inPresence).clamp(0.14, 1.08);
    }

    // Corridor-Continuation Anti-Banner Penalty:
    // If a candidate cuts across an internal horizontal/vertical banner (even a wide
    // desk-colored stripe inside a book cover!), BOTH dense foreground AND continuing
    // flanking physical book edges appear directly past that side in the same width
    // corridor. Cluttered desk objects (keyboards/mugs) lack continuing flanking rails!
    var corridorPenalty = 1.0;
    if (feat.scoreOtsu >= 16.0) {
      corridorPenalty = _computeCorridorCutPenalty(cornersPx, qCx, qCy, feat);
    }

    final borderEdges = _countBorderEdges(quad);
    if (borderEdges >= 3) return 0.0;
    final borderPenalty = borderEdges == 2 ? 0.54 : (borderEdges == 1 ? 0.78 : 1.0);

    final area = quad.normalizedArea;
    final areaWeight = area < 0.08
        ? (0.72 + (area - 0.035) * 6.0)
        : (area > 0.87 ? (1.0 - (area - 0.87) * 2.5) : 1.0 + math.sqrt(area) * 0.34);

    final normCx = qCx / math.max(1, w - 1);
    final normCy = qCy / math.max(1, h - 1);
    final distFromCenter =
        math.sqrt(math.pow(normCx - 0.5, 2) + math.pow(normCy - 0.5, 2));
    final centerBonus = (1.12 - distFromCenter * 0.45).clamp(0.75, 1.12);

    // Subtle standard-form-factor bonus (A4 ≈ 1.414, ID/Bank Card ≈ 1.585, Letter ≈ 1.294).
    final normAspect = aspect >= 1.0 ? aspect : (1.0 / aspect);
    var ratioBonus = 1.0;
    if (preferCardRatio) {
      final diff = (normAspect - 1.585).abs();
      if (diff < 0.35) {
        ratioBonus = 1.24 - diff * 0.55;
      }
    } else if (normAspect > 2.25) {
      // Gently discourage overly skinny clipped strips (e.g., partial card or top title strip).
      ratioBonus = (1.0 - (normAspect - 2.25) * 0.18).clamp(0.72, 1.0);
    }

    final coverageScore = 0.52 * meanCov + 0.30 * minCov + 0.18 * secondMinCov;
    final edgeScore = 0.56 * coverageScore + 0.26 * meanStr + 0.18 * meanContrast;

    return edgeScore *
        exteriorCleanliness *
        corridorPenalty *
        angleQuality *
        areaWeight *
        centerBonus *
        borderPenalty *
        ratioBonus;
  }

  /// Measures whether any side of [cornersPx] slices through the interior of a larger
  /// physical document/book cover (indicated by dense foreground continuing past the side
  /// ALONG WITH continuing straight flanking edges along both adjacent side rails).
  static double _computeCorridorCutPenalty(
    List<Point2D> cornersPx,
    double qCx,
    double qCy,
    _ImageFeatures feat,
  ) {
    final w = feat.w;
    final h = feat.h;
    final scoreField = feat.scoreDev;
    final fgThresh = feat.scoreFgThresh;
    final maxDim = math.max(w, h).toDouble();
    final minDepth = (maxDim * 0.12).round().clamp(10, 48);
    final maxDepth = (maxDim * 0.48).round().clamp(24, 160);

    var penalty = 1.0;

    for (var i = 0; i < 4; i++) {
      final a = cornersPx[i];
      final b = cornersPx[(i + 1) % 4];
      final dx = b.x - a.x;
      final dy = b.y - a.y;
      final len = math.sqrt(dx * dx + dy * dy);
      if (len < 20.0) continue;

      var nx = dy / len;
      var ny = -dx / len;
      if (((a.x + b.x) * 0.5 - qCx) * nx + ((a.y + b.y) * 0.5 - qCy) * ny < 0) {
        nx = -nx;
        ny = -ny;
      }

      // Compute outward continuation directions of the two flanking sides (prev -> a, next -> b)
      // so perspective-tilted books are tracked along their true vanishing lines!
      final prev = cornersPx[(i + 3) % 4];
      final next = cornersPx[(i + 2) % 4];
      var r1x = a.x - prev.x;
      var r1y = a.y - prev.y;
      final r1Len = math.max(1.0, math.sqrt(r1x * r1x + r1y * r1y));
      r1x /= r1Len;
      r1y /= r1Len;
      var r2x = b.x - next.x;
      var r2y = b.y - next.y;
      final r2Len = math.max(1.0, math.sqrt(r2x * r2x + r2y * r2y));
      r2x /= r2Len;
      r2y /= r2Len;

      // Normal vectors perpendicular to the two flanking rails for directional gradient checks.
      final n1x = -r1y;
      final n1y = r1x;
      final n2x = -r2y;
      final n2y = r2x;

      var steps = 0;
      var fgSteps = 0;
      var rail1Hits = 0;
      var rail2Hits = 0;

      // Sample every 4px outward from 10px to maxDepth (skips narrow 3-8px shadows,
      // and crosses 15-25px desk-colored banners straight into the rest of the book!).
      for (var d = 10; d <= maxDepth; d += 4) {
        final laX = a.x + r1x * d;
        final laY = a.y + r1y * d;
        final lbX = b.x + r2x * d;
        final lbY = b.y + r2y * d;
        if (laX < 3 ||
            laX > w - 4 ||
            laY < 3 ||
            laY > h - 4 ||
            lbX < 3 ||
            lbX > w - 4 ||
            lbY < 3 ||
            lbY > h - 4) {
          break;
        }
        steps++;

        // Check foreground density across the corridor span [0.16 .. 0.84].
        var rowFg = 0;
        const rowSamples = 9;
        for (var s = 0; s < rowSamples; s++) {
          final t = 0.16 + 0.68 * (s / (rowSamples - 1));
          final px = (laX + (lbX - laX) * t).round().clamp(0, w - 1);
          final py = (laY + (lbY - laY) * t).round().clamp(0, h - 1);
          if (scoreField[py * w + px] >= fgThresh) rowFg++;
        }
        if (rowFg >= 4) fgSteps++;

        // Check whether BOTH flanking physical book edges continue straight along rails 1 & 2!
        bool railHasEdge(double rx, double ry, double rnx, double rny) {
          for (var off = -3; off <= 3; off++) {
            final sx = (rx + rnx * off).round().clamp(1, w - 2);
            final sy = (ry + rny * off).round().clamp(1, h - 2);
            final idx = sy * w + sx;
            final g1 = (feat.gx[idx] * rnx + feat.gy[idx] * rny).abs();
            final g2 = (feat.coarseGx[idx] * rnx + feat.coarseGy[idx] * rny).abs();
            if (g1 >= feat.edgeThresh || g2 >= feat.coarseEdgeThresh) {
              return true;
            }
          }
          return false;
        }

        if (railHasEdge(laX, laY, n1x, n1y)) rail1Hits++;
        if (railHasEdge(lbX, lbY, n2x, n2y)) rail2Hits++;
      }

      if (steps < (minDepth ~/ 4)) continue;

      final fgRatio = fgSteps / steps;
      final rail1Ratio = rail1Hits / steps;
      final rail2Ratio = rail2Hits / steps;
      final minRail = math.min(rail1Ratio, rail2Ratio);
      final meanRail = (rail1Ratio + rail2Ratio) * 0.5;

      // Trigger ONLY when substantial foreground lies past this side AND BOTH flanking
      // document edges visibly continue straight past this side!
      if (fgRatio >= 0.34 && minRail >= 0.38 && meanRail >= 0.50) {
        final severity = ((fgRatio - 0.25) * 1.15 * meanRail).clamp(0.0, 1.0);
        penalty *= (1.0 - 0.56 * severity).clamp(0.42, 1.0);
      }
    }

    return penalty;
  }

  // ---------------------------------------------------------------------------
  // Stage 4: 1D Coherent Outward Parallel-Edge Expansion
  // ---------------------------------------------------------------------------

  /// Sweeps outward along each side's normal whenever foreground content (smooth
  /// card margin, printed text, logo, or book cover continuing past an internal banner)
  /// spills outside an initially detected side.
  static ScanQuad? _expandClippedSidesOutward(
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
    final scoreField = feat.scoreDev;
    final fgThresh = feat.scoreFgThresh;

    final lines = <_Line2D>[];
    var expandedAny = false;

    for (var i = 0; i < 4; i++) {
      final a = cornersPx[i];
      final b = cornersPx[(i + 1) % 4];
      final dx = b.x - a.x;
      final dy = b.y - a.y;
      final len = math.sqrt(dx * dx + dy * dy);
      if (len < 16.0) {
        lines.add(_Line2D.fromPoints(a, b));
        continue;
      }

      var nx = dy / len;
      var ny = -dx / len;
      final midX = (a.x + b.x) * 0.5;
      final midY = (a.y + b.y) * 0.5;
      if ((midX - qCx) * nx + (midY - qCy) * ny < 0) {
        nx = -nx;
        ny = -ny;
      }

      // Check BOTH near-outside spill (3..10px) AND deep-corridor spill (16..50px,
      // which jumps across desk-colored internal banners inside book covers!).
      const samples = 36;
      var outFgCount = 0;
      var deepFgCount = 0;
      for (var s = 0; s < samples; s++) {
        final t = 0.08 + 0.84 * (s / (samples - 1));
        final px = a.x + dx * t;
        final py = a.y + dy * t;
        var nearHit = false;
        for (final off in [3.0, 6.0, 10.0]) {
          final ox = (px + nx * off).round().clamp(0, w - 1);
          final oy = (py + ny * off).round().clamp(0, h - 1);
          if (scoreField[oy * w + ox] >= fgThresh) {
            nearHit = true;
            break;
          }
        }
        if (nearHit) outFgCount++;

        var deepHit = false;
        for (final off in [18.0, 32.0, 48.0]) {
          final ox = (px + nx * off).round();
          final oy = (py + ny * off).round();
          if (ox < 3 || ox >= w - 3 || oy < 3 || oy >= h - 3) break;
          if (scoreField[oy * w + ox] >= fgThresh) {
            deepHit = true;
            break;
          }
        }
        if (deepHit) deepFgCount++;
      }

      final spillRatio = outFgCount / samples;
      final deepSpillRatio = deepFgCount / samples;
      final minTrigger = feat.borderTexMedian >= 2.2 ? 0.12 : 0.18;
      if (spillRatio < minTrigger && deepSpillRatio < 0.45) {
        lines.add(_Line2D.fromPoints(a, b));
        continue;
      }

      // Sweep outward up to 62% of the image along this normal so a 30%-height banner
      // or 50%-height half-book can reach the true opposite edge of the full document!
      final maxSweep = (math.max(w, h) * 0.62).round();
      var bestShift = 0;
      var bestShiftScore = 0.0;

      for (var d = 3; d <= maxSweep; d++) {
        final saX = a.x + nx * d;
        final saY = a.y + ny * d;
        final sbX = b.x + nx * d;
        final sbY = b.y + ny * d;
        if (saX < 4 ||
            saX > w - 5 ||
            saY < 4 ||
            saY > h - 5 ||
            sbX < 4 ||
            sbX > w - 5 ||
            sbY < 4 ||
            sbY > h - 5) {
          break;
        }

        var signedCoarseSum = 0.0;
        var absCoarseSum = 0.0;
        var shadowSum = 0.0;
        var texJumpSum = 0.0;
        var colorStepSum = 0.0;
        var cleanOutsideHits = 0;
        var fgInsideHits = 0;

        for (var s = 0; s < samples; s++) {
          final t = 0.08 + 0.84 * (s / (samples - 1));
          final px = saX + dx * t;
          final py = saY + dy * t;
          final ix = px.round().clamp(1, w - 2);
          final iy = py.round().clamp(1, h - 2);
          final idx = iy * w + ix;

          final proj = feat.coarseGx[idx] * nx + feat.coarseGy[idx] * ny;
          signedCoarseSum += proj;
          absCoarseSum += proj.abs();
          shadowSum += feat.shadowValley[idx];

          final nearInX = (px - nx * 2.5).round().clamp(0, w - 1);
          final nearInY = (py - ny * 2.5).round().clamp(0, h - 1);
          final midInX = (px - nx * 5.5).round().clamp(0, w - 1);
          final midInY = (py - ny * 5.5).round().clamp(0, h - 1);
          final nearOutX = (px + nx * 3.5).round().clamp(0, w - 1);
          final nearOutY = (py + ny * 3.5).round().clamp(0, h - 1);
          final midOutX = (px + nx * 7.5).round().clamp(0, w - 1);
          final midOutY = (py + ny * 7.5).round().clamp(0, h - 1);

          final nearInIdx = nearInY * w + nearInX;
          final midInIdx = midInY * w + midInX;
          final nearOutIdx = nearOutY * w + nearOutX;
          final midOutIdx = midOutY * w + midOutX;

          if (scoreField[nearOutIdx] < fgThresh &&
              scoreField[midOutIdx] < fgThresh) {
            cleanOutsideHits++;
          }
          if (scoreField[nearInIdx] >= fgThresh ||
              scoreField[midInIdx] >= fgThresh) {
            fgInsideHits++;
          }

          final dr = feat.r[nearInIdx] - feat.r[midOutIdx];
          final dg = feat.g[nearInIdx] - feat.g[midOutIdx];
          final db = feat.b[nearInIdx] - feat.b[midOutIdx];
          colorStepSum += math.sqrt((dr * dr + dg * dg + db * db) / 3.0);

          if (feat.borderTexMedian >= 2.2) {
            final outTex =
                math.min(feat.texMap[nearOutIdx], feat.texMap[midOutIdx]);
            final inTex =
                math.min(feat.texMap[nearInIdx], feat.texMap[midInIdx]);
            texJumpSum += (outTex - inTex).clamp(0.0, 10.0);
          }
        }

        final cleanOutRatio = cleanOutsideHits / samples;
        final fgInRatio = fgInsideHits / samples;
        if (cleanOutRatio < 0.62 || fgInRatio < 0.50) continue;

        final coherentGrad = (signedCoarseSum / samples).abs();
        final avgAbsGrad = absCoarseSum / samples;
        final avgShadow = shadowSum / samples;
        final avgColorStep = colorStepSum / samples;
        final avgTexJump = feat.borderTexMedian >= 2.2
            ? (texJumpSum / samples) / math.max(1.8, feat.borderTexMedian * 0.65)
            : 0.0;

        // Strong coherent line signal: consistent-sign gradient + color step + shadow + texture jump.
        final lineSignal = (coherentGrad / 8.0).clamp(0.0, 1.4) +
            (avgAbsGrad / 16.0).clamp(0.0, 0.7) +
            (avgColorStep / 24.0).clamp(0.0, 0.9) +
            (avgShadow / 4.5).clamp(0.0, 1.2) +
            avgTexJump.clamp(0.0, 1.5);

        if (lineSignal < 0.68) continue;

        // Favor clean desk outside and genuine foreground enclosed inside, with a mild
        // outward-reach preference so we don't stall on an intermediate internal banner.
        final reachBonus = 1.0 + (d / math.max(1.0, maxSweep.toDouble())) * 0.18;
        final candidateScore =
            lineSignal * cleanOutRatio * (0.45 + 0.55 * fgInRatio) * reachBonus;
        if (candidateScore > bestShiftScore) {
          bestShiftScore = candidateScore;
          bestShift = d;
        }
      }

      if (bestShift >= 3) {
        expandedAny = true;
        lines.add(
          _Line2D.fromPoints(
            Point2D(a.x + nx * bestShift, a.y + ny * bestShift),
            Point2D(b.x + nx * bestShift, b.y + ny * bestShift),
          ),
        );
      } else {
        lines.add(_Line2D.fromPoints(a, b));
      }
    }

    if (!expandedAny) return null;

    final newCorners = <Point2D>[];
    for (var i = 0; i < 4; i++) {
      final inter = _intersectLine2D(lines[(i + 3) % 4], lines[i]);
      if (inter == null) return null;
      if (inter.x < -w * 0.03 ||
          inter.x > w * 1.03 ||
          inter.y < -h * 0.03 ||
          inter.y > h * 1.03) {
        return null;
      }
      newCorners.add(
        Point2D(
          (inter.x / (w - 1)).clamp(0.0, 1.0),
          (inter.y / (h - 1)).clamp(0.0, 1.0),
        ),
      );
    }

    return _normalizeAndValidate(ScanQuad.fromUnordered(newCorners));
  }

  // ---------------------------------------------------------------------------
  // Stage 5: Sub-Pixel Straight-Line Fitting + Corner Intersection Refinement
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
    final scoreField = feat.scoreDev;
    final fgThresh = feat.scoreFgThresh;
    final checkExterior = feat.scoreOtsu >= 14.0 || feat.borderTexMedian >= 2.2;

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
      const searchRad = 5;
      final candidates = <({Point2D pt, double offset, double weight})>[];

      double edgeResponseAt(double bx, double by, int off) {
        final sx = (bx + nx * off).round().clamp(1, w - 2);
        final sy = (by + ny * off).round().clamp(1, h - 2);
        final idx = sy * w + sx;
        final gFine = (feat.gx[idx] * nx + feat.gy[idx] * ny).abs();
        final gCoarse = (feat.coarseGx[idx] * nx + feat.coarseGy[idx] * ny).abs();
        final valley = feat.shadowValley[idx] * 2.2;
        var resp = math.max(gFine, math.max(gCoarse * 1.15, valley));

        // Guard against inward pull onto adjacent internal magnetic stripes or printed text!
        if (checkExterior && resp > 0.0) {
          final ox = (bx + nx * (off + 3.5)).round().clamp(0, w - 1);
          final oy = (by + ny * (off + 3.5)).round().clamp(0, h - 1);
          final outIsFg = scoreField[oy * w + ox] >= fgThresh;
          if (outIsFg) {
            resp *= 0.22;
          } else {
            final ix = (bx + nx * (off - 2.5)).round().clamp(0, w - 1);
            final iy = (by + ny * (off - 2.5)).round().clamp(0, h - 1);
            if (scoreField[iy * w + ix] >= fgThresh) {
              resp *= 1.12;
            }
          }
        }
        return resp;
      }

      // Exclude outer 13% near corners so rounded card corners never pull fitted lines inward!
      for (var s = 0; s < slices; s++) {
        final t = 0.13 + 0.74 * (s / (slices - 1));
        final bx = a.x + dx * t;
        final by = a.y + dy * t;

        var bestVal = 0.0;
        var bestOffInt = 0;

        for (var off = -searchRad; off <= searchRad; off++) {
          final val = edgeResponseAt(bx, by, off);
          if (val > bestVal) {
            bestVal = val;
            bestOffInt = off;
          }
        }

        if (bestVal < feat.coarseEdgeThresh * 0.85) continue;

        var bestOff = bestOffInt.toDouble();
        if (bestOffInt > -searchRad && bestOffInt < searchRad) {
          final vPrev = edgeResponseAt(bx, by, bestOffInt - 1);
          final vCurr = bestVal;
          final vNext = edgeResponseAt(bx, by, bestOffInt + 1);
          final denom = vPrev - 2.0 * vCurr + vNext;
          if (denom.abs() > 1e-4) {
            bestOff += (0.5 * (vPrev - vNext) / denom).clamp(-0.5, 0.5);
          }
        }

        candidates.add((
          pt: Point2D(bx + nx * bestOff, by + ny * bestOff),
          offset: bestOff,
          weight: math.min(bestVal, 40.0),
        ));
      }

      if (candidates.length < 10) {
        fittedLines.add(_Line2D.fromPoints(a, b));
        continue;
      }

      final offsets = candidates.map((c) => c.offset).toList()..sort();
      final medOff = offsets[offsets.length ~/ 2];
      final inliers =
          candidates.where((c) => (c.offset - medOff).abs() <= 2.6).toList();

      if (inliers.length < 8) {
        fittedLines.add(_Line2D.fromPoints(a, b));
        continue;
      }

      final line = _fitWeightedLine(inliers);
      fittedLines.add(line ?? _Line2D.fromPoints(a, b));
    }

    final refinedPx = <Point2D>[];
    for (var i = 0; i < 4; i++) {
      final inter = _intersectLine2D(fittedLines[(i + 3) % 4], fittedLines[i]);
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

    final angle = 0.5 * math.atan2(2.0 * sxy, sxx - syy);
    final a = -math.sin(angle);
    final b = math.cos(angle);
    final c = -(a * meanX + b * meanY);
    return _Line2D(a, b, c);
  }

  // ---------------------------------------------------------------------------
  // Low-level Image Processing & Geometry Primitives
  // ---------------------------------------------------------------------------

  /// O(W*H) integral-image box blur of arbitrary radius.
  static Float32List _boxBlur(Float32List src, int w, int h, int radius) {
    final stride = w + 1;
    final integral = Float64List(stride * (h + 1));
    for (var y = 0; y < h; y++) {
      var rowSum = 0.0;
      final srcRow = y * w;
      final dstRow = (y + 1) * stride;
      final prevRow = y * stride;
      for (var x = 0; x < w; x++) {
        rowSum += src[srcRow + x];
        integral[dstRow + x + 1] = integral[prevRow + x + 1] + rowSum;
      }
    }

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
        out[row + x] = sum / area;
      }
    }
    return out;
  }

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
          m1 = mag[idx - 1];
          m2 = mag[idx + 1];
        } else if (ay > ax * 2.414) {
          m1 = mag[idx - w];
          m2 = mag[idx + w];
        } else if ((gx[idx] > 0) == (gy[idx] > 0)) {
          m1 = mag[idx - w - 1];
          m2 = mag[idx + w + 1];
        } else {
          m1 = mag[idx - w + 1];
          m2 = mag[idx + w - 1];
        }

        if (m >= m1 && m >= m2) {
          nms[idx] = m;
        }
      }
    }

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
        tmp[row + x] =
            (src[row + xl] + 2.0 * src[row + x] + src[row + xr]) * 0.25;
      }
    }
    for (var y = 0; y < h; y++) {
      final yu = y > 0 ? y - 1 : 0;
      final yd = y + 1 < h ? y + 1 : h - 1;
      final r0 = yu * w;
      final r1 = y * w;
      final r2 = yd * w;
      for (var x = 0; x < w; x++) {
        dst[r1 + x] =
            (tmp[r0 + x] + 2.0 * tmp[r1 + x] + tmp[r2 + x]) * 0.25;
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
    required this.texMap,
    required this.borderTexMedian,
    required this.borderTexMad,
    required this.shadowValley,
    required this.gx,
    required this.gy,
    required this.gradMag,
    required this.coarseGx,
    required this.coarseGy,
    required this.coarseMag,
    required this.cannyFine,
    required this.cannyCoarse,
    required this.deskDev,
    required this.bgColorDist,
    required this.scoreDev,
    required this.scoreOtsu,
    required this.scoreFgThresh,
    required this.isColorSeparated,
    required this.deskOtsu,
    required this.borderDeskNoise,
    required this.edgeThresh,
    required this.coarseEdgeThresh,
    required this.strongEdgeScale,
  });

  final int w;
  final int h;
  final Float32List r;
  final Float32List g;
  final Float32List b;
  final Float32List gray;
  final Float32List normGray;
  final Float32List texMap;
  final double borderTexMedian;
  final double borderTexMad;
  final Float32List shadowValley;
  final Float32List gx;
  final Float32List gy;
  final Float32List gradMag;
  final Float32List coarseGx;
  final Float32List coarseGy;
  final Float32List coarseMag;
  final Uint8List cannyFine;
  final Uint8List cannyCoarse;
  final Float32List deskDev;
  final Float32List bgColorDist;
  final Float32List scoreDev;
  final double scoreOtsu;
  final double scoreFgThresh;
  final bool isColorSeparated;
  final double deskOtsu;
  final double borderDeskNoise;
  final double edgeThresh;
  final double coarseEdgeThresh;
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
