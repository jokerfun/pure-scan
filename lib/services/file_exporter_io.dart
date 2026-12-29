import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'file_exporter.dart';

Future<FileExportResult> exportPlatformFiles({
  required List<ExportedFileItem> files,
  required bool openShareSheet,
  String? shareSubject,
}) async {
  try {
    final baseDir = await getApplicationDocumentsDirectory();
    final exportDir = Directory('${baseDir.path}/purescan_exports');
    if (!await exportDir.exists()) {
      await exportDir.create(recursive: true);
    }

    final savedPaths = <String>[];
    final xFiles = <XFile>[];

    for (final item in files) {
      final safeName = item.filename.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      final file = File('${exportDir.path}/$safeName');
      await file.writeAsBytes(item.bytes, flush: true);
      savedPaths.add(file.path);
      xFiles.add(XFile(file.path, mimeType: item.mimeType, name: safeName));
    }

    var shared = false;
    if (openShareSheet && xFiles.isNotEmpty) {
      await SharePlus.instance.share(
        ShareParams(
          files: xFiles,
          subject: shareSubject,
        ),
      );
      shared = true;
    }

    return FileExportResult(
      success: true,
      savedPaths: savedPaths,
      shared: shared,
    );
  } catch (e) {
    return FileExportResult(
      success: false,
      savedPaths: const [],
      errorMessage: e.toString(),
    );
  }
}
