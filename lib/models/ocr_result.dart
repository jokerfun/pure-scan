import 'dart:math' as math;

/// Normalized bounding box in `[0.0 .. 1.0]` image coordinates (top-left origin).
class OcrRect {
  const OcrRect({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  factory OcrRect.fromJson(Map<String, dynamic> json) => OcrRect(
        left: ((json['left'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
        top: ((json['top'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
        right: ((json['right'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
        bottom: ((json['bottom'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
      );

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => math.max(0.0, right - left);
  double get height => math.max(0.0, bottom - top);
  double get centerX => (left + right) * 0.5;
  double get centerY => (top + bottom) * 0.5;

  Map<String, dynamic> toJson() => {
        'left': left,
        'top': top,
        'right': right,
        'bottom': bottom,
      };
}

/// A single recognized line of text with normalized image coordinates.
class OcrLine {
  const OcrLine({
    required this.text,
    required this.box,
    this.confidence = 0.92,
  });

  factory OcrLine.fromJson(Map<String, dynamic> json) => OcrLine(
        text: (json['text'] as String? ?? '').trim(),
        box: json['box'] is Map<String, dynamic>
            ? OcrRect.fromJson(json['box'] as Map<String, dynamic>)
            : OcrRect.fromJson(json),
        confidence: ((json['confidence'] as num?)?.toDouble() ?? 0.92)
            .clamp(0.0, 1.0),
      );

  final String text;
  final OcrRect box;
  final double confidence;

  Map<String, dynamic> toJson() => {
        'text': text,
        'left': box.left,
        'top': box.top,
        'right': box.right,
        'bottom': box.bottom,
        'confidence': confidence,
      };
}

/// A logical text block grouping adjacent lines returned by on-device OCR.
class OcrBlock {
  const OcrBlock({
    required this.text,
    required this.box,
    required this.lines,
  });

  factory OcrBlock.fromJson(Map<String, dynamic> json) {
    final rawLines = json['lines'] as List<dynamic>? ?? const [];
    final parsedLines = rawLines
        .whereType<Map>()
        .map((m) => OcrLine.fromJson(Map<String, dynamic>.from(m)))
        .where((l) => l.text.isNotEmpty)
        .toList();
    final box = json['box'] is Map<String, dynamic>
        ? OcrRect.fromJson(json['box'] as Map<String, dynamic>)
        : OcrRect.fromJson(json);
    final rawText = (json['text'] as String? ?? '').trim();
    return OcrBlock(
      text: rawText.isNotEmpty
          ? rawText
          : parsedLines.map((l) => l.text).join('\n'),
      box: box,
      lines: parsedLines,
    );
  }

  final String text;
  final OcrRect box;
  final List<OcrLine> lines;

  Map<String, dynamic> toJson() => {
        'text': text,
        'left': box.left,
        'top': box.top,
        'right': box.right,
        'bottom': box.bottom,
        'lines': lines.map((l) => l.toJson()).toList(),
      };
}

/// Complete on-device OCR result for a single scanned page.
class OcrPageResult {
  const OcrPageResult({
    required this.blocks,
    required this.fullText,
    this.imageWidth = 0,
    this.imageHeight = 0,
    this.recognizedAt,
  });

  const OcrPageResult.empty()
      : blocks = const [],
        fullText = '',
        imageWidth = 0,
        imageHeight = 0,
        recognizedAt = null;

  factory OcrPageResult.fromJson(Map<String, dynamic> json) {
    final rawBlocks = json['blocks'] as List<dynamic>? ?? const [];
    final parsedBlocks = rawBlocks
        .whereType<Map>()
        .map((m) => OcrBlock.fromJson(Map<String, dynamic>.from(m)))
        .where((b) => b.text.isNotEmpty || b.lines.isNotEmpty)
        .toList();

    // Sort blocks in natural reading order (top-to-bottom, left-to-right).
    parsedBlocks.sort((a, b) {
      final yDiff = a.box.top - b.box.top;
      if (yDiff.abs() > 0.025) return yDiff.compareTo(0);
      return a.box.left.compareTo(b.box.left);
    });

    final rawFull = (json['fullText'] as String? ?? '').trim();
    final effectiveFull = rawFull.isNotEmpty
        ? rawFull
        : parsedBlocks.map((b) => b.text).join('\n\n');

    return OcrPageResult(
      blocks: parsedBlocks,
      fullText: effectiveFull,
      imageWidth: (json['imageWidth'] as num?)?.toInt() ?? 0,
      imageHeight: (json['imageHeight'] as num?)?.toInt() ?? 0,
      recognizedAt: DateTime.tryParse(json['recognizedAt'] as String? ?? ''),
    );
  }

  /// Creates an edited/manual text result while preserving existing block coordinates
  /// when possible.
  factory OcrPageResult.fromPlainText(
    String text, {
    List<OcrBlock> existingBlocks = const [],
    int imageWidth = 0,
    int imageHeight = 0,
  }) =>
      OcrPageResult(
        blocks: existingBlocks,
        fullText: text.trim(),
        imageWidth: imageWidth,
        imageHeight: imageHeight,
        recognizedAt: DateTime.now(),
      );

  final List<OcrBlock> blocks;
  final String fullText;
  final int imageWidth;
  final int imageHeight;
  final DateTime? recognizedAt;

  bool get hasText => fullText.trim().isNotEmpty;

  /// Flattens all lines across blocks in reading order.
  List<OcrLine> get allLines {
    final out = <OcrLine>[];
    for (final b in blocks) {
      if (b.lines.isNotEmpty) {
        out.addAll(b.lines);
      } else if (b.text.isNotEmpty) {
        out.add(OcrLine(text: b.text, box: b.box));
      }
    }
    return out;
  }

  OcrPageResult copyWith({
    List<OcrBlock>? blocks,
    String? fullText,
    int? imageWidth,
    int? imageHeight,
    DateTime? recognizedAt,
  }) =>
      OcrPageResult(
        blocks: blocks ?? this.blocks,
        fullText: fullText ?? this.fullText,
        imageWidth: imageWidth ?? this.imageWidth,
        imageHeight: imageHeight ?? this.imageHeight,
        recognizedAt: recognizedAt ?? this.recognizedAt,
      );

  Map<String, dynamic> toJson() => {
        'fullText': fullText,
        'imageWidth': imageWidth,
        'imageHeight': imageHeight,
        'recognizedAt': (recognizedAt ?? DateTime.now()).toIso8601String(),
        'blocks': blocks.map((b) => b.toJson()).toList(),
      };
}
