import 'dart:math' as math;

/// A 2D point in normalized `[0.0, 1.0]` image coordinates (or pixel coordinates).
class Point2D {
  const Point2D(this.x, this.y);

  final double x;
  final double y;

  Point2D clampNormalized() => Point2D(
        x.clamp(0.0, 1.0),
        y.clamp(0.0, 1.0),
      );

  double distanceTo(Point2D other) {
    final dx = x - other.x;
    final dy = y - other.y;
    return math.sqrt(dx * dx + dy * dy);
  }

  Point2D operator +(Point2D other) => Point2D(x + other.x, y + other.y);
  Point2D operator -(Point2D other) => Point2D(x - other.x, y - other.y);
  Point2D operator *(double scalar) => Point2D(x * scalar, y * scalar);

  Map<String, dynamic> toJson() => {'x': x, 'y': y};

  factory Point2D.fromJson(Map<String, dynamic> json) => Point2D(
        (json['x'] as num).toDouble(),
        (json['y'] as num).toDouble(),
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Point2D &&
          (x - other.x).abs() < 1e-6 &&
          (y - other.y).abs() < 1e-6;

  @override
  int get hashCode => Object.hash(x.toStringAsFixed(5), y.toStringAsFixed(5));

  @override
  String toString() =>
      'Point2D(${x.toStringAsFixed(3)}, ${y.toStringAsFixed(3)})';
}

/// Normalized four-corner quadrilateral ordered clockwise:
/// [topLeft], [topRight], [bottomRight], [bottomLeft].
class ScanQuad {
  const ScanQuad({
    required this.topLeft,
    required this.topRight,
    required this.bottomRight,
    required this.bottomLeft,
  });

  final Point2D topLeft;
  final Point2D topRight;
  final Point2D bottomRight;
  final Point2D bottomLeft;

  static const ScanQuad full = ScanQuad(
    topLeft: Point2D(0.0, 0.0),
    topRight: Point2D(1.0, 0.0),
    bottomRight: Point2D(1.0, 1.0),
    bottomLeft: Point2D(0.0, 1.0),
  );

  static const ScanQuad defaultInset = ScanQuad(
    topLeft: Point2D(0.06, 0.06),
    topRight: Point2D(0.94, 0.06),
    bottomRight: Point2D(0.94, 0.94),
    bottomLeft: Point2D(0.06, 0.94),
  );

  List<Point2D> get corners => [topLeft, topRight, bottomRight, bottomLeft];

  /// Midpoints of the four edges: top, right, bottom, left.
  List<Point2D> get edgeMidpoints => [
        Point2D((topLeft.x + topRight.x) / 2, (topLeft.y + topRight.y) / 2),
        Point2D(
            (topRight.x + bottomRight.x) / 2, (topRight.y + bottomRight.y) / 2),
        Point2D((bottomRight.x + bottomLeft.x) / 2,
            (bottomRight.y + bottomLeft.y) / 2),
        Point2D(
            (bottomLeft.x + topLeft.x) / 2, (bottomLeft.y + topLeft.y) / 2),
      ];

  /// Orders 4 arbitrary points into canonical [topLeft, topRight, bottomRight, bottomLeft].
  factory ScanQuad.fromUnordered(List<Point2D> pts) {
    assert(pts.length == 4, 'ScanQuad requires exactly 4 points');
    final cx = pts.fold<double>(0, (s, p) => s + p.x) / 4.0;
    final cy = pts.fold<double>(0, (s, p) => s + p.y) / 4.0;

    // Sort clockwise around centroid starting from top-left (-pi to pi in screen coords where y grows downward).
    final sorted = List<Point2D>.from(pts)
      ..sort((a, b) {
        final angA = math.atan2(a.y - cy, a.x - cx);
        final angB = math.atan2(b.y - cy, b.x - cx);
        return angA.compareTo(angB);
      });

    // Rotate cyclic order so index 0 is the true top-left corner relative to the
    // quad's bounding box (normalizing x and y avoids mislabeling wide cards).
    var minX = double.infinity, maxX = -double.infinity;
    var minY = double.infinity, maxY = -double.infinity;
    for (final p in sorted) {
      if (p.x < minX) minX = p.x;
      if (p.x > maxX) maxX = p.x;
      if (p.y < minY) minY = p.y;
      if (p.y > maxY) maxY = p.y;
    }
    final spanX = math.max(1e-6, maxX - minX);
    final spanY = math.max(1e-6, maxY - minY);

    var tlIdx = 0;
    var minScore = double.infinity;
    for (var i = 0; i < 4; i++) {
      final nx = (sorted[i].x - minX) / spanX;
      final ny = (sorted[i].y - minY) / spanY;
      final score = nx + ny;
      if (score < minScore) {
        minScore = score;
        tlIdx = i;
      }
    }

    return ScanQuad(
      topLeft: sorted[tlIdx],
      topRight: sorted[(tlIdx + 1) % 4],
      bottomRight: sorted[(tlIdx + 2) % 4],
      bottomLeft: sorted[(tlIdx + 3) % 4],
    );
  }

  /// Checks whether the 4 corners form a strictly convex non-degenerate quadrilateral.
  bool get isConvex {
    final pts = corners;
    double? sign;
    for (var i = 0; i < 4; i++) {
      final a = pts[i];
      final b = pts[(i + 1) % 4];
      final c = pts[(i + 2) % 4];
      final cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x);
      if (cross.abs() < 1e-6) return false;
      if (sign == null) {
        sign = cross;
      } else if ((sign > 0) != (cross > 0)) {
        return false;
      }
    }
    return true;
  }

  /// Polygon area in normalized `[0, 1]` space via Shoelace formula.
  double get normalizedArea {
    final pts = corners;
    var sum = 0.0;
    for (var i = 0; i < 4; i++) {
      final a = pts[i];
      final b = pts[(i + 1) % 4];
      sum += (a.x * b.y - b.x * a.y);
    }
    return sum.abs() * 0.5;
  }

  /// Estimates natural aspect ratio (width / height) in source pixel space.
  double estimatedAspectRatio(int srcWidth, int srcHeight) {
    Point2D px(Point2D p) => Point2D(p.x * srcWidth, p.y * srcHeight);
    final tl = px(topLeft);
    final tr = px(topRight);
    final br = px(bottomRight);
    final bl = px(bottomLeft);

    final widthTop = tl.distanceTo(tr);
    final widthBottom = bl.distanceTo(br);
    final heightLeft = tl.distanceTo(bl);
    final heightRight = tr.distanceTo(br);

    final avgW = (widthTop + widthBottom) * 0.5;
    final avgH = (heightLeft + heightRight) * 0.5;
    if (avgH < 1.0) return 1.0;
    return (avgW / avgH).clamp(0.25, 4.0);
  }

  /// Transforms quad coordinates when the underlying image is rotated 90° clockwise.
  ScanQuad rotateClockwise90() {
    Point2D rot(Point2D p) => Point2D(1.0 - p.y, p.x);
    return ScanQuad.fromUnordered(corners.map(rot).toList());
  }

  /// Transforms quad coordinates when the underlying image is rotated 90° counter-clockwise.
  ScanQuad rotateCounterClockwise90() {
    Point2D rot(Point2D p) => Point2D(p.y, 1.0 - p.x);
    return ScanQuad.fromUnordered(corners.map(rot).toList());
  }

  ScanQuad clamp() => ScanQuad(
        topLeft: topLeft.clampNormalized(),
        topRight: topRight.clampNormalized(),
        bottomRight: bottomRight.clampNormalized(),
        bottomLeft: bottomLeft.clampNormalized(),
      );

  ScanQuad withCorner(int index, Point2D value) {
    final clamped = value.clampNormalized();
    switch (index) {
      case 0:
        return copyWith(topLeft: clamped);
      case 1:
        return copyWith(topRight: clamped);
      case 2:
        return copyWith(bottomRight: clamped);
      case 3:
        return copyWith(bottomLeft: clamped);
      default:
        return this;
    }
  }

  ScanQuad copyWith({
    Point2D? topLeft,
    Point2D? topRight,
    Point2D? bottomRight,
    Point2D? bottomLeft,
  }) =>
      ScanQuad(
        topLeft: topLeft ?? this.topLeft,
        topRight: topRight ?? this.topRight,
        bottomRight: bottomRight ?? this.bottomRight,
        bottomLeft: bottomLeft ?? this.bottomLeft,
      );

  Map<String, dynamic> toJson() => {
        'tl': topLeft.toJson(),
        'tr': topRight.toJson(),
        'br': bottomRight.toJson(),
        'bl': bottomLeft.toJson(),
      };

  factory ScanQuad.fromJson(Map<String, dynamic> json) => ScanQuad(
        topLeft: Point2D.fromJson(json['tl'] as Map<String, dynamic>),
        topRight: Point2D.fromJson(json['tr'] as Map<String, dynamic>),
        bottomRight: Point2D.fromJson(json['br'] as Map<String, dynamic>),
        bottomLeft: Point2D.fromJson(json['bl'] as Map<String, dynamic>),
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ScanQuad &&
          topLeft == other.topLeft &&
          topRight == other.topRight &&
          bottomRight == other.bottomRight &&
          bottomLeft == other.bottomLeft;

  @override
  int get hashCode => Object.hash(topLeft, topRight, bottomRight, bottomLeft);

  @override
  String toString() =>
      'ScanQuad(tl: $topLeft, tr: $topRight, br: $bottomRight, bl: $bottomLeft)';
}
