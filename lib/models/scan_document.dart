import 'dart:typed_data';

import 'scan_filter.dart';
import 'scan_quad.dart';
import 'watermark_config.dart';

/// A single scanned page within a [ScanDocument].
class ScanPage {
  const ScanPage({
    required this.id,
    required this.createdAt,
    required this.rawBytes,
    required this.processedBytes,
    required this.quad,
    required this.adjustments,
    this.rotationQuarterTurns = 0,
    this.width = 0,
    this.height = 0,
    this.rawFilePath,
    this.processedFilePath,
  });

  final String id;
  final DateTime createdAt;

  /// Original captured image bytes (kept so the user can re-crop or change filters non-destructively).
  final Uint8List rawBytes;

  /// Deskewed and filter-enhanced image bytes (without watermark burned in, so watermark stays editable).
  final Uint8List processedBytes;

  final ScanQuad quad;
  final ScanAdjustments adjustments;
  final int rotationQuarterTurns;
  final int width;
  final int height;
  final String? rawFilePath;
  final String? processedFilePath;

  ScanPage copyWith({
    String? id,
    DateTime? createdAt,
    Uint8List? rawBytes,
    Uint8List? processedBytes,
    ScanQuad? quad,
    ScanAdjustments? adjustments,
    int? rotationQuarterTurns,
    int? width,
    int? height,
    String? rawFilePath,
    String? processedFilePath,
  }) =>
      ScanPage(
        id: id ?? this.id,
        createdAt: createdAt ?? this.createdAt,
        rawBytes: rawBytes ?? this.rawBytes,
        processedBytes: processedBytes ?? this.processedBytes,
        quad: quad ?? this.quad,
        adjustments: adjustments ?? this.adjustments,
        rotationQuarterTurns: rotationQuarterTurns ?? this.rotationQuarterTurns,
        width: width ?? this.width,
        height: height ?? this.height,
        rawFilePath: rawFilePath ?? this.rawFilePath,
        processedFilePath: processedFilePath ?? this.processedFilePath,
      );

  Map<String, dynamic> toMetadataJson() => {
        'id': id,
        'createdAt': createdAt.toIso8601String(),
        'quad': quad.toJson(),
        'adjustments': adjustments.toJson(),
        'rotationQuarterTurns': rotationQuarterTurns,
        'width': width,
        'height': height,
        'rawFilePath': rawFilePath,
        'processedFilePath': processedFilePath,
      };
}

/// Multi-page scanned document stored 100% locally.
class ScanDocument {
  const ScanDocument({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    required this.pages,
    this.folder = 'default',
    this.watermark = const WatermarkConfig.none(),
    this.isIdCard = false,
  });

  final String id;
  final String title;
  final String folder;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<ScanPage> pages;

  /// Defaults to [WatermarkConfig.none] — strictly no watermark unless the user enables one.
  final WatermarkConfig watermark;

  final bool isIdCard;

  int get pageCount => pages.length;

  ScanPage? get coverPage => pages.isEmpty ? null : pages.first;

  ScanDocument copyWith({
    String? id,
    String? title,
    String? folder,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<ScanPage>? pages,
    WatermarkConfig? watermark,
    bool? isIdCard,
  }) =>
      ScanDocument(
        id: id ?? this.id,
        title: title ?? this.title,
        folder: folder ?? this.folder,
        createdAt: createdAt ?? this.createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        pages: pages ?? this.pages,
        watermark: watermark ?? this.watermark,
        isIdCard: isIdCard ?? this.isIdCard,
      );

  Map<String, dynamic> toMetadataJson() => {
        'id': id,
        'title': title,
        'folder': folder,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'pages': pages.map((p) => p.toMetadataJson()).toList(),
        'watermark': watermark.toJson(),
        'isIdCard': isIdCard,
      };
}
