/// Document enhancement filter modes.
enum ScanFilterType {
  original,
  smartEnhance,
  deshadow,
  blackAndWhite,
  grayscale,
  inkSave,
}

/// Optional output aspect ratio lock during perspective deskew.
enum AspectRatioLock {
  auto,
  a4Portrait,
  a4Landscape,
  idCard,
  letter,
}

extension AspectRatioLockExt on AspectRatioLock {
  double? get targetRatio {
    switch (this) {
      case AspectRatioLock.auto:
        return null;
      case AspectRatioLock.a4Portrait:
        return 210.0 / 297.0;
      case AspectRatioLock.a4Landscape:
        return 297.0 / 210.0;
      case AspectRatioLock.idCard:
        return 85.6 / 54.0;
      case AspectRatioLock.letter:
        return 8.5 / 11.0;
    }
  }
}

/// Per-page enhancement & crop configuration.
class ScanAdjustments {
  const ScanAdjustments({
    this.filter = ScanFilterType.smartEnhance,
    this.brightness = 0.0,
    this.contrast = 1.0,
    this.aspectLock = AspectRatioLock.auto,
  });

  final ScanFilterType filter;

  /// Range `[-0.35, 0.35]`, 0.0 is neutral.
  final double brightness;

  /// Range `[0.6, 1.6]`, 1.0 is neutral.
  final double contrast;

  final AspectRatioLock aspectLock;

  ScanAdjustments copyWith({
    ScanFilterType? filter,
    double? brightness,
    double? contrast,
    AspectRatioLock? aspectLock,
  }) =>
      ScanAdjustments(
        filter: filter ?? this.filter,
        brightness: brightness ?? this.brightness,
        contrast: contrast ?? this.contrast,
        aspectLock: aspectLock ?? this.aspectLock,
      );

  Map<String, dynamic> toJson() => {
        'filter': filter.name,
        'brightness': brightness,
        'contrast': contrast,
        'aspectLock': aspectLock.name,
      };

  factory ScanAdjustments.fromJson(Map<String, dynamic> json) =>
      ScanAdjustments(
        filter: ScanFilterType.values.firstWhere(
          (e) => e.name == json['filter'],
          orElse: () => ScanFilterType.smartEnhance,
        ),
        brightness: (json['brightness'] as num?)?.toDouble() ?? 0.0,
        contrast: (json['contrast'] as num?)?.toDouble() ?? 1.0,
        aspectLock: AspectRatioLock.values.firstWhere(
          (e) => e.name == json['aspectLock'],
          orElse: () => AspectRatioLock.auto,
        ),
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ScanAdjustments &&
          filter == other.filter &&
          (brightness - other.brightness).abs() < 1e-4 &&
          (contrast - other.contrast).abs() < 1e-4 &&
          aspectLock == other.aspectLock;

  @override
  int get hashCode => Object.hash(
        filter,
        brightness.toStringAsFixed(3),
        contrast.toStringAsFixed(3),
        aspectLock,
      );
}
