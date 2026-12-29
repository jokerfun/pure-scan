/// Watermark visual layout pattern.
enum WatermarkMode {
  /// Full-page staggered diagonal grid (recommended for ID cards & contracts).
  tiled,

  /// Single large centered diagonal watermark.
  diagonalCenter,

  /// Clean single-position stamp in a corner or bottom center.
  corner,

  /// Clean declaration banner rendered on a white bottom strip.
  marginStamp,
}

/// Anchor location used when [WatermarkMode.corner] is active.
enum WatermarkCorner {
  topLeft,
  topRight,
  bottomLeft,
  bottomRight,
  bottomCenter,
}

/// User-controlled custom watermark configuration.
///
/// Privacy & zero-forced-watermark guarantee:
/// [WatermarkConfig.none] is ALWAYS the default (`enabled: false`).
/// The app never injects any branding, logo, or forced watermark.
class WatermarkConfig {
  const WatermarkConfig({
    this.enabled = false,
    this.text = '',
    this.includeDate = false,
    this.mode = WatermarkMode.tiled,
    this.corner = WatermarkCorner.bottomRight,
    this.opacity = 0.24,
    this.fontSize = 24.0,
    this.angleDegrees = -30.0,
    this.spacing = 1.15,
    this.colorValue = 0xFF334155,
    this.antiTamperJitter = false,
    this.bold = true,
  });

  /// Default state: completely OFF (zero watermark).
  const WatermarkConfig.none() : this(enabled: false, text: '');

  final bool enabled;
  final String text;
  final bool includeDate;
  final WatermarkMode mode;
  final WatermarkCorner corner;

  /// Opacity in `[0.05, 0.85]`.
  final double opacity;

  /// Relative font size (`12.0` to `64.0`) normalized against a 1000px short edge.
  final double fontSize;

  /// Rotation angle in degrees (`-60.0` to `60.0`).
  final double angleDegrees;

  /// Density multiplier (`0.65` dense to `2.2` sparse) for [WatermarkMode.tiled].
  final double spacing;

  /// ARGB color integer.
  final int colorValue;

  /// Adds subtle deterministic per-tile offset & ±2.5° angle perturbation
  /// to resist automated periodic watermark removal.
  final bool antiTamperJitter;

  final bool bold;

  bool get isActive => enabled && effectiveText().isNotEmpty;

  /// Computes the final rendered string, optionally appending the date.
  String effectiveText({DateTime? now}) {
    final base = text.trim();
    if (base.isEmpty) return '';
    if (!includeDate) return base;
    final d = now ?? DateTime.now();
    final dateStr =
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return '$base · $dateStr';
  }

  WatermarkConfig copyWith({
    bool? enabled,
    String? text,
    bool? includeDate,
    WatermarkMode? mode,
    WatermarkCorner? corner,
    double? opacity,
    double? fontSize,
    double? angleDegrees,
    double? spacing,
    int? colorValue,
    bool? antiTamperJitter,
    bool? bold,
  }) =>
      WatermarkConfig(
        enabled: enabled ?? this.enabled,
        text: text ?? this.text,
        includeDate: includeDate ?? this.includeDate,
        mode: mode ?? this.mode,
        corner: corner ?? this.corner,
        opacity: opacity ?? this.opacity,
        fontSize: fontSize ?? this.fontSize,
        angleDegrees: angleDegrees ?? this.angleDegrees,
        spacing: spacing ?? this.spacing,
        colorValue: colorValue ?? this.colorValue,
        antiTamperJitter: antiTamperJitter ?? this.antiTamperJitter,
        bold: bold ?? this.bold,
      );

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'text': text,
        'includeDate': includeDate,
        'mode': mode.name,
        'corner': corner.name,
        'opacity': opacity,
        'fontSize': fontSize,
        'angleDegrees': angleDegrees,
        'spacing': spacing,
        'colorValue': colorValue,
        'antiTamperJitter': antiTamperJitter,
        'bold': bold,
      };

  factory WatermarkConfig.fromJson(Map<String, dynamic> json) =>
      WatermarkConfig(
        enabled: json['enabled'] as bool? ?? false,
        text: json['text'] as String? ?? '',
        includeDate: json['includeDate'] as bool? ?? false,
        mode: WatermarkMode.values.firstWhere(
          (e) => e.name == json['mode'],
          orElse: () => WatermarkMode.tiled,
        ),
        corner: WatermarkCorner.values.firstWhere(
          (e) => e.name == json['corner'],
          orElse: () => WatermarkCorner.bottomRight,
        ),
        opacity: (json['opacity'] as num?)?.toDouble() ?? 0.24,
        fontSize: (json['fontSize'] as num?)?.toDouble() ?? 24.0,
        angleDegrees: (json['angleDegrees'] as num?)?.toDouble() ?? -30.0,
        spacing: (json['spacing'] as num?)?.toDouble() ?? 1.15,
        colorValue: (json['colorValue'] as num?)?.toInt() ?? 0xFF334155,
        antiTamperJitter: json['antiTamperJitter'] as bool? ?? false,
        bold: json['bold'] as bool? ?? true,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WatermarkConfig &&
          enabled == other.enabled &&
          text == other.text &&
          includeDate == other.includeDate &&
          mode == other.mode &&
          corner == other.corner &&
          (opacity - other.opacity).abs() < 1e-4 &&
          (fontSize - other.fontSize).abs() < 1e-4 &&
          (angleDegrees - other.angleDegrees).abs() < 1e-4 &&
          (spacing - other.spacing).abs() < 1e-4 &&
          colorValue == other.colorValue &&
          antiTamperJitter == other.antiTamperJitter &&
          bold == other.bold;

  @override
  int get hashCode => Object.hash(
        enabled,
        text,
        includeDate,
        mode,
        corner,
        opacity.toStringAsFixed(3),
        fontSize.toStringAsFixed(2),
        angleDegrees.toStringAsFixed(2),
        spacing.toStringAsFixed(2),
        colorValue,
        antiTamperJitter,
        bold,
      );
}

/// A named reusable watermark template.
class WatermarkPreset {
  const WatermarkPreset({
    required this.id,
    required this.name,
    required this.config,
    this.isBuiltIn = false,
  });

  final String id;
  final String name;
  final WatermarkConfig config;
  final bool isBuiltIn;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'config': config.toJson(),
        'isBuiltIn': isBuiltIn,
      };

  factory WatermarkPreset.fromJson(Map<String, dynamic> json) =>
      WatermarkPreset(
        id: json['id'] as String,
        name: json['name'] as String,
        config:
            WatermarkConfig.fromJson(json['config'] as Map<String, dynamic>),
        isBuiltIn: json['isBuiltIn'] as bool? ?? false,
      );

  /// Practical built-in templates for common real-world Chinese & English scenarios.
  static List<WatermarkPreset> builtInPresets({required bool isZh}) => [
        WatermarkPreset(
          id: 'builtin_bank',
          name: isZh ? '银行开户防盗用' : 'Bank Verification',
          isBuiltIn: true,
          config: WatermarkConfig(
            enabled: true,
            text: isZh
                ? '仅限办理银行业务使用 · 他用无效'
                : 'FOR BANKING USE ONLY · DO NOT COPY',
            includeDate: true,
            mode: WatermarkMode.tiled,
            opacity: 0.24,
            fontSize: 22.0,
            angleDegrees: -30.0,
            spacing: 1.1,
            colorValue: 0xFFDC2626,
            antiTamperJitter: true,
          ),
        ),
        WatermarkPreset(
          id: 'builtin_rent',
          name: isZh ? '租房备案专用' : 'Rental Lease Only',
          isBuiltIn: true,
          config: WatermarkConfig(
            enabled: true,
            text: isZh
                ? '仅供租房签约备案使用 · 复印无效'
                : 'FOR RENTAL AGREEMENT ONLY',
            includeDate: true,
            mode: WatermarkMode.tiled,
            opacity: 0.22,
            fontSize: 22.0,
            angleDegrees: -28.0,
            spacing: 1.15,
            colorValue: 0xFF334155,
            antiTamperJitter: true,
          ),
        ),
        WatermarkPreset(
          id: 'builtin_hr',
          name: isZh ? '入职 / 社保办理' : 'HR / Onboarding',
          isBuiltIn: true,
          config: WatermarkConfig(
            enabled: true,
            text: isZh
                ? '仅供办理入职及社保使用 · 他用无效'
                : 'FOR HR ONBOARDING ONLY',
            includeDate: true,
            mode: WatermarkMode.tiled,
            opacity: 0.22,
            fontSize: 22.0,
            angleDegrees: -30.0,
            spacing: 1.15,
            colorValue: 0xFF1D4ED8,
            antiTamperJitter: false,
          ),
        ),
        WatermarkPreset(
          id: 'builtin_confidential',
          name: isZh ? '机密文件居中印' : 'Confidential Stamp',
          isBuiltIn: true,
          config: WatermarkConfig(
            enabled: true,
            text: isZh ? '机密文件 · 禁止外传' : 'CONFIDENTIAL',
            includeDate: false,
            mode: WatermarkMode.diagonalCenter,
            opacity: 0.28,
            fontSize: 44.0,
            angleDegrees: -32.0,
            colorValue: 0xFFDC2626,
          ),
        ),
        WatermarkPreset(
          id: 'builtin_margin',
          name: isZh ? '白边防伪声明' : 'Footer Declaration',
          isBuiltIn: true,
          config: WatermarkConfig(
            enabled: true,
            text: isZh
                ? '声明：本扫描件仅限指定业务办理，涂改或他用无效'
                : 'NOTICE: Authorized for specified verification only.',
            includeDate: true,
            mode: WatermarkMode.marginStamp,
            opacity: 0.85,
            fontSize: 20.0,
            angleDegrees: 0.0,
            colorValue: 0xFF1E293B,
          ),
        ),
      ];
}
