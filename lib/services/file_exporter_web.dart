import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'file_exporter.dart';

Future<FileExportResult> exportPlatformFiles({
  required List<ExportedFileItem> files,
  required bool openShareSheet,
  String? shareSubject,
}) async {
  try {
    final names = <String>[];
    for (final item in files) {
      final safeName = item.filename.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      final jsBytes = item.bytes.toJS;
      final blob = web.Blob(
        <JSAny>[jsBytes].toJS,
        web.BlobPropertyBag(type: item.mimeType),
      );
      final url = web.URL.createObjectURL(blob);
      final anchor = web.document.createElement('a') as web.HTMLAnchorElement
        ..href = url
        ..download = safeName
        ..style.display = 'none';
      web.document.body?.append(anchor);
      anchor.click();
      anchor.remove();
      web.URL.revokeObjectURL(url);
      names.add(safeName);
    }
    return FileExportResult(
      success: true,
      savedPaths: names,
      shared: false,
    );
  } catch (e) {
    return FileExportResult(
      success: false,
      savedPaths: const [],
      errorMessage: e.toString(),
    );
  }
}
