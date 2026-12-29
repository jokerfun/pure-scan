import '../models/scan_document.dart';
import 'storage_io.dart' if (dart.library.js_interop) 'storage_web.dart' as impl;

/// Cross-platform 100% offline local document vault.
abstract class LocalVaultStorage {
  Future<List<ScanDocument>> loadAllDocuments();
  Future<void> saveDocument(ScanDocument document);
  Future<void> deleteDocument(String documentId);
  Future<int> computeStorageBytes();
  Future<void> clearAll();
}

LocalVaultStorage createLocalVaultStorage() => impl.createPlatformVaultStorage();
