import '../models/scan_document.dart';
import 'storage_service.dart';

LocalVaultStorage createPlatformVaultStorage() => _WebVaultStorage();

class _WebVaultStorage implements LocalVaultStorage {
  final Map<String, ScanDocument> _store = {};

  @override
  Future<List<ScanDocument>> loadAllDocuments() async {
    final list = _store.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  @override
  Future<void> saveDocument(ScanDocument document) async {
    _store[document.id] = document;
  }

  @override
  Future<void> deleteDocument(String documentId) async {
    _store.remove(documentId);
  }

  @override
  Future<int> computeStorageBytes() async {
    var total = 0;
    for (final doc in _store.values) {
      for (final p in doc.pages) {
        total += p.rawBytes.length + p.processedBytes.length;
      }
    }
    return total;
  }

  @override
  Future<void> clearAll() async {
    _store.clear();
  }
}
