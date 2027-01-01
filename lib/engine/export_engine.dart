import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'docx_generator.dart';

enum ExportFormat {
  pdf,
  docx,
  txt,
  longImage,
  jpg,
  png,
}

enum PdfPageSizeOption {
  a4,
  letter,
  fitImage,
}

class ExportOptions {
  const ExportOptions({
    this.format = ExportFormat.pdf,
    this.pdfPageSize = PdfPageSizeOption.a4,
    this.marginPt = 0.0,
    this.jpegQuality = 90,
    this.includePageNumbers = false,
    this.docxMode = DocxExportMode.editableLayout,
  });

  final ExportFormat format;
  final PdfPageSizeOption pdfPageSize;
  final double marginPt;
  final int jpegQuality;
  final bool includePageNumbers;
  final DocxExportMode docxMode;

  ExportOptions copyWith({
    ExportFormat? format,
    PdfPageSizeOption? pdfPageSize,
    double? marginPt,
    int? jpegQuality,
    bool? includePageNumbers,
    DocxExportMode? docxMode,
  }) =>
      ExportOptions(
        format: format ?? this.format,
        pdfPageSize: pdfPageSize ?? this.pdfPageSize,
        marginPt: marginPt ?? this.marginPt,
        jpegQuality: jpegQuality ?? this.jpegQuality,
        includePageNumbers: includePageNumbers ?? this.includePageNumbers,
        docxMode: docxMode ?? this.docxMode,
      );
}

class _LongImageReq {
  const _LongImageReq({
    required this.pages,
    required this.targetWidth,
    required this.gapPx,
    required this.jpegQuality,
  });

  final List<Uint8List> pages;
  final int targetWidth;
  final int gapPx;
  final int jpegQuality;
}

class _ReencodeReq {
  const _ReencodeReq({
    required this.bytes,
    required this.asPng,
    required this.jpegQuality,
  });

  final Uint8List bytes;
  final bool asPng;
  final int jpegQuality;
}

/// Pure offline PDF, JPG, PNG, and Long-Stitched-Image export engine.
///
/// Guarantees ZERO forced watermarks, ZERO app footers, and ZERO branding metadata.
class ExportEngine {
  const ExportEngine._();

  /// Generates a clean multi-page PDF containing [pageImages].
  ///
  /// Any user-configured custom watermark should be rendered onto [pageImages]
  /// beforehand so CJK glyphs, angles, and opacity match preview 1:1.
  static Future<Uint8List> buildPdf({
    required List<Uint8List> pageImages,
    required ExportOptions options,
    String? documentTitle,
  }) async {
    final pdf = pw.Document(
      title: documentTitle ?? 'Scanned Document',
      creator: '',
      producer: '',
    );

    final total = pageImages.length;

    for (var i = 0; i < total; i++) {
      final bytes = pageImages[i];
      final memImage = pw.MemoryImage(bytes);

      PdfPageFormat pageFormat;
      switch (options.pdfPageSize) {
        case PdfPageSizeOption.a4:
          pageFormat = PdfPageFormat.a4;
          break;
        case PdfPageSizeOption.letter:
          pageFormat = PdfPageFormat.letter;
          break;
        case PdfPageSizeOption.fitImage:
          final decoded = img.decodeImage(bytes);
          if (decoded != null && decoded.width > 0 && decoded.height > 0) {
            // Standard 150 DPI equivalent -> 72 pt per inch.
            const ptPerPx = 72.0 / 150.0;
            pageFormat = PdfPageFormat(
              decoded.width * ptPerPx,
              decoded.height * ptPerPx,
            );
          } else {
            pageFormat = PdfPageFormat.a4;
          }
          break;
      }

      // Auto-orient A4/Letter pages to landscape if the scanned image is clearly landscape.
      if (options.pdfPageSize != PdfPageSizeOption.fitImage) {
        final decoded = img.decodeImage(bytes);
        if (decoded != null && decoded.width > decoded.height * 1.12) {
          pageFormat = pageFormat.landscape;
        }
      }

      final margin = options.marginPt.clamp(0.0, 72.0);
      final pageNum = i + 1;

      pdf.addPage(
        pw.Page(
          pageFormat: pageFormat,
          margin: pw.EdgeInsets.all(margin),
          build: (context) {
            final imgWidget = pw.Center(
              child: pw.Image(memImage, fit: pw.BoxFit.contain),
            );
            if (!options.includePageNumbers) {
              return imgWidget;
            }
            return pw.Stack(
              children: [
                pw.Positioned.fill(child: imgWidget),
                pw.Positioned(
                  bottom: 8,
                  left: 0,
                  right: 0,
                  child: pw.Center(
                    child: pw.Container(
                      padding: const pw.EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: pw.BoxDecoration(
                        color: const PdfColor(1, 1, 1, 0.78),
                        borderRadius: pw.BorderRadius.circular(4),
                      ),
                      child: pw.Text(
                        '$pageNum / $total',
                        style: const pw.TextStyle(
                          fontSize: 9,
                          color: PdfColor.fromInt(0xFF475569),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      );
    }

    return pdf.save();
  }

  /// Vertically stitches multiple scanned pages into a single high-res long JPEG image.
  static Future<Uint8List> stitchLongImage(
    List<Uint8List> pages, {
    int targetWidth = 1240,
    int gapPx = 16,
    int jpegQuality = 90,
  }) =>
      compute(
        _stitchLongImageSync,
        _LongImageReq(
          pages: pages,
          targetWidth: targetWidth,
          gapPx: gapPx,
          jpegQuality: jpegQuality,
        ),
      );

  /// Re-encodes an image into PNG or JPEG with requested quality.
  static Future<Uint8List> reencodeImage(
    Uint8List bytes, {
    required bool asPng,
    int jpegQuality = 92,
  }) =>
      compute(
        _reencodeSync,
        _ReencodeReq(bytes: bytes, asPng: asPng, jpegQuality: jpegQuality),
      );
}

Uint8List _stitchLongImageSync(_LongImageReq req) {
  final decodedList = <img.Image>[];
  for (final bytes in req.pages) {
    final decoded = img.decodeImage(bytes);
    if (decoded != null) {
      decodedList.add(decoded);
    }
  }
  if (decodedList.isEmpty) return Uint8List(0);
  if (decodedList.length == 1) {
    return Uint8List.fromList(
      img.encodeJpg(decodedList.first, quality: req.jpegQuality),
    );
  }

  final outW = math.min(
    req.targetWidth,
    decodedList.map((e) => e.width).reduce(math.max),
  );
  final resized = <img.Image>[];
  var totalH = 0;

  for (var i = 0; i < decodedList.length; i++) {
    final d = decodedList[i];
    final r = d.width == outW
        ? d
        : img.copyResize(
            d,
            width: outW,
            interpolation: img.Interpolation.linear,
          );
    resized.add(r);
    totalH += r.height;
    if (i < decodedList.length - 1) {
      totalH += req.gapPx;
    }
  }

  final canvas = img.Image(width: outW, height: totalH);
  img.fill(canvas, color: img.ColorRgb8(241, 245, 249));

  var y = 0;
  for (var i = 0; i < resized.length; i++) {
    img.compositeImage(canvas, resized[i], dstX: 0, dstY: y);
    y += resized[i].height + req.gapPx;
  }

  return Uint8List.fromList(img.encodeJpg(canvas, quality: req.jpegQuality));
}

Uint8List _reencodeSync(_ReencodeReq req) {
  final decoded = img.decodeImage(req.bytes);
  if (decoded == null) return req.bytes;
  if (req.asPng) {
    return Uint8List.fromList(img.encodePng(decoded));
  }
  return Uint8List.fromList(img.encodeJpg(decoded, quality: req.jpegQuality));
}
