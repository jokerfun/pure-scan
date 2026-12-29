import 'dart:typed_data';

import 'file_exporter_io.dart'
    if (dart.library.js_interop) 'file_exporter_web.dart' as impl;

class ExportedFileItem {
  const ExportedFileItem({
    required this.filename,
    required this.bytes,
    required this.mimeType,
  });

  final String filename;
  final Uint8List bytes;
  final String mimeType;
}

class FileExportResult {
  const FileExportResult({
    required this.success,
    required this.savedPaths,
    this.shared = false,
    this.errorMessage,
  });

  final bool success;
  final List<String> savedPaths;
  final bool shared;
  final String? errorMessage;
}

/// Saves and/or shares exported files on Android, iOS, or triggers download on Web.
Future<FileExportResult> exportFiles({
  required List<ExportedFileItem> files,
  required bool openShareSheet,
  String? shareSubject,
}) =>
    impl.exportPlatformFiles(
      files: files,
      openShareSheet: openShareSheet,
      shareSubject: shareSubject,
    );
