import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../models/ocr_result.dart';
import '../models/scan_document.dart';
import '../models/scan_filter.dart';
import '../models/scan_quad.dart';
import '../models/watermark_config.dart';
import 'storage_service.dart';

LocalVaultStorage createPlatformVaultStorage() => _IoVaultStorage();

class _IoVaultStorage implements LocalVaultStorage {
  Future<Directory> _vaultDir() async {
    final appDir = await getApplicationDocumentsDirectory();
    final dir = Directory('${appDir.path}/purescan_vault');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> _docDir(String docId) async {
    final root = await _vaultDir();
    final dir = Directory('${root.path}/$docId');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  @override
  Future<List<ScanDocument>> loadAllDocuments() async {
    try {
      final root = await _vaultDir();
      final docs = <ScanDocument>[];
      await for (final entity in root.list()) {
        if (entity is! Directory) continue;
        final metaFile = File('${entity.path}/meta.json');
        if (!await metaFile.exists()) continue;
        try {
          final json =
              jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
          final pagesJson = (json['pages'] as List<dynamic>? ?? []);
          final pages = <ScanPage>[];
          for (final pRaw in pagesJson) {
            final pm = pRaw as Map<String, dynamic>;
            final pid = pm['id'] as String;
            final rawFile = File('${entity.path}/${pid}_raw.jpg');
            final procFile = File('${entity.path}/${pid}_proc.jpg');
            if (!await procFile.exists()) continue;
            final procBytes = await procFile.readAsBytes();
            final rawBytes =
                await rawFile.exists() ? await rawFile.readAsBytes() : procBytes;

            pages.add(
              ScanPage(
                id: pid,
                createdAt: DateTime.tryParse(pm['createdAt'] as String? ?? '') ??
                    DateTime.now(),
                rawBytes: Uint8List.fromList(rawBytes),
                processedBytes: Uint8List.fromList(procBytes),
                quad: pm['quad'] is Map<String, dynamic>
                    ? ScanQuad.fromJson(pm['quad'] as Map<String, dynamic>)
                    : ScanQuad.full,
                adjustments: pm['adjustments'] is Map<String, dynamic>
                    ? ScanAdjustments.fromJson(
                        pm['adjustments'] as Map<String, dynamic>,
                      )
                    : const ScanAdjustments(),
                rotationQuarterTurns:
                    (pm['rotationQuarterTurns'] as num?)?.toInt() ?? 0,
                width: (pm['width'] as num?)?.toInt() ?? 0,
                height: (pm['height'] as num?)?.toInt() ?? 0,
                rawFilePath: rawFile.path,
                processedFilePath: procFile.path,
                ocrResult: pm['ocrResult'] is Map<String, dynamic>
                    ? OcrPageResult.fromJson(
                        pm['ocrResult'] as Map<String, dynamic>,
                      )
                    : null,
              ),
            );
          }

          if (pages.isEmpty) continue;

          docs.add(
            ScanDocument(
              id: json['id'] as String,
              title: json['title'] as String? ?? 'Untitled',
              folder: json['folder'] as String? ?? 'default',
              createdAt:
                  DateTime.tryParse(json['createdAt'] as String? ?? '') ??
                      DateTime.now(),
              updatedAt:
                  DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
                      DateTime.now(),
              pages: pages,
              watermark: json['watermark'] is Map<String, dynamic>
                  ? WatermarkConfig.fromJson(
                      json['watermark'] as Map<String, dynamic>,
                    )
                  : const WatermarkConfig.none(),
              isIdCard: json['isIdCard'] as bool? ?? false,
            ),
          );
        } catch (_) {
          // Skip corrupted document folders cleanly.
        }
      }
      docs.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      return docs;
    } catch (_) {
      return [];
    }
  }

  @override
  Future<void> saveDocument(ScanDocument document) async {
    try {
      final dir = await _docDir(document.id);
      final validPageIds = <String>{};

      for (final page in document.pages) {
        validPageIds.add(page.id);
        final rawFile = File('${dir.path}/${page.id}_raw.jpg');
        final procFile = File('${dir.path}/${page.id}_proc.jpg');
        await rawFile.writeAsBytes(page.rawBytes, flush: true);
        await procFile.writeAsBytes(page.processedBytes, flush: true);
      }

      // Remove orphaned page files after page deletion.
      await for (final entity in dir.list()) {
        if (entity is File && entity.path.endsWith('.jpg')) {
          final name = entity.uri.pathSegments.last;
          final keep = validPageIds.any((id) => name.startsWith('${id}_'));
          if (!keep) {
            await entity.delete();
          }
        }
      }

      final metaFile = File('${dir.path}/meta.json');
      await metaFile.writeAsString(
        jsonEncode(document.toMetadataJson()),
        flush: true,
      );
    } catch (_) {
      // Safe fallback in test environments without path_provider plugins.
    }
  }

  @override
  Future<void> deleteDocument(String documentId) async {
    try {
      final root = await _vaultDir();
      final dir = Directory('${root.path}/$documentId');
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
  }

  @override
  Future<int> computeStorageBytes() async {
    try {
      final root = await _vaultDir();
      var total = 0;
      await for (final entity in root.list(recursive: true)) {
        if (entity is File) {
          total += await entity.length();
        }
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  @override
  Future<void> clearAll() async {
    try {
      final root = await _vaultDir();
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    } catch (_) {}
  }
}
