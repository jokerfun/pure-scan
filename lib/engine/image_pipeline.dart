import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../models/scan_filter.dart';
import '../models/scan_quad.dart';
import 'document_filters.dart';
import 'edge_detector.dart';
import 'homography.dart';

/// Output of full scan pipeline processing (deskew + filter + JPEG encode).
class ProcessedScanResult {
  const ProcessedScanResult({
    required this.jpegBytes,
    required this.width,
    required this.height,
  });

  final Uint8List jpegBytes;
  final int width;
  final int height;
}

class _DetectRequest {
  const _DetectRequest(
    this.rawBytes,
    this.rotationQuarterTurns,
    this.preferCardRatio,
  );
  final Uint8List rawBytes;
  final int rotationQuarterTurns;
  final bool preferCardRatio;
}

class _ProcessRequest {
  const _ProcessRequest({
    required this.rawBytes,
    required this.quad,
    required this.adjustments,
    required this.rotationQuarterTurns,
    required this.maxDimension,
    required this.jpegQuality,
  });

  final Uint8List rawBytes;
  final ScanQuad quad;
  final ScanAdjustments adjustments;
  final int rotationQuarterTurns;
  final int maxDimension;
  final int jpegQuality;
}

class _FilterOnlyRequest {
  const _FilterOnlyRequest({
    required this.deskewedBytes,
    required this.adjustments,
    required this.jpegQuality,
  });

  final Uint8List deskewedBytes;
  final ScanAdjustments adjustments;
  final int jpegQuality;
}

class _RotateRequest {
  const _RotateRequest(this.bytes, this.quarterTurns);
  final Uint8List bytes;
  final int quarterTurns;
}

/// Top-level Isolate-safe scan pipeline orchestrator.
class ImagePipeline {
  const ImagePipeline._();

  /// Decodes raw bytes, normalizes EXIF orientation, and caps overly huge camera
  /// images to 2400px max edge so mobile memory stays lean and fast.
  static Future<Uint8List> normalizeInputImage(Uint8List rawBytes) =>
      compute(_normalizeInputSync, rawBytes);

  /// Automatically detects document or card corners on a background Isolate (mobile) or async (web).
  static Future<ScanQuad> detectDocumentQuad(
    Uint8List rawBytes, {
    int rotationQuarterTurns = 0,
    bool preferCardRatio = false,
  }) =>
      compute(
        _detectQuadSync,
        _DetectRequest(rawBytes, rotationQuarterTurns, preferCardRatio),
      );

  /// Executes full perspective unwarping + filter enhancement + JPEG compression.
  static Future<ProcessedScanResult> processScan({
    required Uint8List rawBytes,
    required ScanQuad quad,
    required ScanAdjustments adjustments,
    int rotationQuarterTurns = 0,
    int maxDimension = 1800,
    int jpegQuality = 90,
  }) =>
      compute(
        _processScanSync,
        _ProcessRequest(
          rawBytes: rawBytes,
          quad: quad,
          adjustments: adjustments,
          rotationQuarterTurns: rotationQuarterTurns,
          maxDimension: maxDimension,
          jpegQuality: jpegQuality,
        ),
      );

  /// Fast filter re-application directly on an already deskewed image (used for
  /// responsive live previews in the Enhance screen).
  static Future<ProcessedScanResult> applyFilterOnly({
    required Uint8List deskewedBytes,
    required ScanAdjustments adjustments,
    int jpegQuality = 88,
  }) =>
      compute(
        _applyFilterOnlySync,
        _FilterOnlyRequest(
          deskewedBytes: deskewedBytes,
          adjustments: adjustments,
          jpegQuality: jpegQuality,
        ),
      );

  /// Rotates an image by 90° * [quarterTurns].
  static Future<Uint8List> rotateImage(Uint8List bytes, int quarterTurns) =>
      compute(_rotateSync, _RotateRequest(bytes, quarterTurns));
}

Uint8List _normalizeInputSync(Uint8List rawBytes) {
  final decoded = img.decodeImage(rawBytes);
  if (decoded == null) return rawBytes;
  var oriented = img.bakeOrientation(decoded);
  const maxSide = 2200;
  if (oriented.width > maxSide || oriented.height > maxSide) {
    if (oriented.width >= oriented.height) {
      oriented = img.copyResize(oriented, width: maxSide);
    } else {
      oriented = img.copyResize(oriented, height: maxSide);
    }
  }
  return Uint8List.fromList(img.encodeJpg(oriented, quality: 92));
}

ScanQuad _detectQuadSync(_DetectRequest req) {
  var decoded = img.decodeImage(req.rawBytes);
  if (decoded == null) return ScanQuad.defaultInset;
  decoded = _applyQuarterTurns(decoded, req.rotationQuarterTurns);
  return DocumentEdgeDetector.detect(
    decoded,
    preferCardRatio: req.preferCardRatio,
  );
}

ProcessedScanResult _processScanSync(_ProcessRequest req) {
  var decoded = img.decodeImage(req.rawBytes);
  if (decoded == null) {
    return ProcessedScanResult(jpegBytes: req.rawBytes, width: 0, height: 0);
  }
  decoded = _applyQuarterTurns(decoded, req.rotationQuarterTurns);

  final deskewed = warpPerspective(
    decoded,
    req.quad,
    maxDimension: req.maxDimension,
    forcedAspectRatio: req.adjustments.aspectLock.targetRatio,
  );

  final enhanced = DocumentFilters.apply(deskewed, req.adjustments);
  final encoded = Uint8List.fromList(
    img.encodeJpg(enhanced, quality: req.jpegQuality),
  );
  return ProcessedScanResult(
    jpegBytes: encoded,
    width: enhanced.width,
    height: enhanced.height,
  );
}

ProcessedScanResult _applyFilterOnlySync(_FilterOnlyRequest req) {
  final decoded = img.decodeImage(req.deskewedBytes);
  if (decoded == null) {
    return ProcessedScanResult(
      jpegBytes: req.deskewedBytes,
      width: 0,
      height: 0,
    );
  }
  final enhanced = DocumentFilters.apply(decoded, req.adjustments);
  final encoded = Uint8List.fromList(
    img.encodeJpg(enhanced, quality: req.jpegQuality),
  );
  return ProcessedScanResult(
    jpegBytes: encoded,
    width: enhanced.width,
    height: enhanced.height,
  );
}

Uint8List _rotateSync(_RotateRequest req) {
  final decoded = img.decodeImage(req.bytes);
  if (decoded == null) return req.bytes;
  final rotated = _applyQuarterTurns(decoded, req.quarterTurns);
  return Uint8List.fromList(img.encodeJpg(rotated, quality: 92));
}

img.Image _applyQuarterTurns(img.Image src, int quarterTurns) {
  final turns = ((quarterTurns % 4) + 4) % 4;
  if (turns == 0) return src;
  return img.copyRotate(src, angle: turns * 90);
}
