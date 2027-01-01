import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../l10n/app_strings.dart';
import '../models/scan_document.dart';
import '../models/watermark_config.dart';
import '../services/storage_service.dart';

const _uuid = Uuid();

/// Language selection mode supporting automatic OS locale detection or explicit override.
enum AppLanguageMode {
  system,
  zh,
  en,
}

/// Central reactive application state for Local Scan.
class AppController extends ChangeNotifier {
  AppController({
    LocalVaultStorage? storage,
    AppLanguageMode initialLanguageMode = AppLanguageMode.system,
  })  : _storage = storage ?? createLocalVaultStorage(),
        _languageMode = initialLanguageMode;

  final LocalVaultStorage _storage;

  static const _keyLocale = 'purescan_locale';
  static const _keyTheme = 'purescan_theme';
  static const _keyPresets = 'purescan_custom_presets';

  bool _initialized = false;
  AppLanguageMode _languageMode;
  ThemeMode _themeMode = ThemeMode.system;
  String _selectedFolder = 'all';
  String _searchQuery = '';
  int _storageBytes = 0;

  List<ScanDocument> _documents = [];
  List<WatermarkPreset> _customPresets = [];

  bool get initialized => _initialized;
  AppLanguageMode get languageMode => _languageMode;

  bool get isZh {
    switch (_languageMode) {
      case AppLanguageMode.zh:
        return true;
      case AppLanguageMode.en:
        return false;
      case AppLanguageMode.system:
        final sysLang =
            WidgetsBinding.instance.platformDispatcher.locale.languageCode;
        return sysLang.toLowerCase().startsWith('zh');
    }
  }

  Locale get activeLocale =>
      isZh ? const Locale('zh', 'CN') : const Locale('en', 'US');

  AppStrings get strings => AppStrings(isZh);
  ThemeMode get themeMode => _themeMode;
  String get selectedFolder => _selectedFolder;
  String get searchQuery => _searchQuery;
  int get storageBytes => _storageBytes;

  List<ScanDocument> get allDocuments => List.unmodifiable(_documents);
  List<WatermarkPreset> get customPresets => List.unmodifiable(_customPresets);

  List<WatermarkPreset> get allWatermarkPresets => [
        ..._customPresets,
        ...WatermarkPreset.builtInPresets(isZh: isZh),
      ];

  static const List<String> folders = [
    'all',
    'default',
    'id_card',
    'contract',
    'receipt',
    'notes',
  ];

  List<ScanDocument> get filteredDocuments {
    final q = _searchQuery.trim().toLowerCase();
    return _documents.where((doc) {
      if (_selectedFolder != 'all' && doc.folder != _selectedFolder) {
        return false;
      }
      if (q.isEmpty) return true;
      final folderText = strings.folderLabel(doc.folder).toLowerCase();
      return doc.title.toLowerCase().contains(q) ||
          folderText.contains(q) ||
          doc.combinedOcrText.toLowerCase().contains(q);
    }).toList();
  }

  Future<void> initialize() async {
    if (_initialized) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedLang = prefs.getString(_keyLocale);
      if (savedLang != null) {
        _languageMode = AppLanguageMode.values.firstWhere(
          (m) => m.name == savedLang,
          orElse: () => AppLanguageMode.system,
        );
      }
      final savedTheme = prefs.getString(_keyTheme);
      if (savedTheme != null) {
        _themeMode = ThemeMode.values.firstWhere(
          (t) => t.name == savedTheme,
          orElse: () => ThemeMode.system,
        );
      }
      final rawPresets = prefs.getString(_keyPresets);
      if (rawPresets != null && rawPresets.isNotEmpty) {
        final decoded = jsonDecode(rawPresets) as List<dynamic>;
        _customPresets = decoded
            .whereType<Map<String, dynamic>>()
            .map(WatermarkPreset.fromJson)
            .toList();
      }
    } catch (_) {
      // Safe defaults in headless tests without SharedPreferences mock.
    }

    _documents = await _storage.loadAllDocuments();
    _storageBytes = await _storage.computeStorageBytes();
    _initialized = true;
    notifyListeners();
  }

  Future<void> setLanguageMode(AppLanguageMode mode) async {
    if (_languageMode == mode) return;
    _languageMode = mode;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyLocale, mode.name);
    } catch (_) {}
  }

  Future<void> setLanguage({required bool isZh}) =>
      setLanguageMode(isZh ? AppLanguageMode.zh : AppLanguageMode.en);

  Future<void> toggleLanguage() =>
      setLanguageMode(isZh ? AppLanguageMode.en : AppLanguageMode.zh);

  Future<void> setThemeMode(ThemeMode mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyTheme, mode.name);
    } catch (_) {}
  }

  void setSelectedFolder(String folder) {
    if (_selectedFolder == folder) return;
    _selectedFolder = folder;
    notifyListeners();
  }

  void setSearchQuery(String query) {
    if (_searchQuery == query) return;
    _searchQuery = query;
    notifyListeners();
  }

  ScanDocument? findDocument(String id) {
    for (final d in _documents) {
      if (d.id == id) return d;
    }
    return null;
  }

  String generateDefaultTitle({bool isIdCard = false}) {
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    if (isIdCard) {
      return isZh ? '证件拼版_$stamp' : 'ID_Card_$stamp';
    }
    return isZh ? '扫描文档_$stamp' : 'Scan_$stamp';
  }

  /// Creates and saves a brand-new document.
  /// Watermark defaults strictly to [WatermarkConfig.none] unless explicitly supplied.
  Future<ScanDocument> createDocument({
    required List<ScanPage> pages,
    String? title,
    String folder = 'default',
    WatermarkConfig watermark = const WatermarkConfig.none(),
    bool isIdCard = false,
  }) async {
    final now = DateTime.now();
    final doc = ScanDocument(
      id: _uuid.v4(),
      title: (title?.trim().isNotEmpty ?? false)
          ? title!.trim()
          : generateDefaultTitle(isIdCard: isIdCard),
      folder: isIdCard ? 'id_card' : folder,
      createdAt: now,
      updatedAt: now,
      pages: pages,
      watermark: watermark,
      isIdCard: isIdCard,
    );

    _documents = [doc, ..._documents];
    await _storage.saveDocument(doc);
    _storageBytes = await _storage.computeStorageBytes();
    notifyListeners();
    return doc;
  }

  Future<void> updateDocument(ScanDocument updated) async {
    final stamped = updated.copyWith(updatedAt: DateTime.now());
    final idx = _documents.indexWhere((d) => d.id == stamped.id);
    if (idx >= 0) {
      final copy = List<ScanDocument>.from(_documents);
      copy[idx] = stamped;
      copy.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      _documents = copy;
    } else {
      _documents = [stamped, ..._documents];
    }
    await _storage.saveDocument(stamped);
    _storageBytes = await _storage.computeStorageBytes();
    notifyListeners();
  }

  Future<void> appendPageToDocument(String docId, ScanPage page) async {
    final doc = findDocument(docId);
    if (doc == null) return;
    await updateDocument(doc.copyWith(pages: [...doc.pages, page]));
  }

  Future<void> replacePageInDocument(
    String docId,
    int pageIndex,
    ScanPage newPage,
  ) async {
    final doc = findDocument(docId);
    if (doc == null || pageIndex < 0 || pageIndex >= doc.pages.length) return;
    final pages = List<ScanPage>.from(doc.pages);
    pages[pageIndex] = newPage;
    await updateDocument(doc.copyWith(pages: pages));
  }

  Future<void> movePageInDocument(String docId, int oldIndex, int newIndex) async {
    final doc = findDocument(docId);
    if (doc == null) return;
    if (oldIndex < 0 ||
        oldIndex >= doc.pages.length ||
        newIndex < 0 ||
        newIndex >= doc.pages.length ||
        oldIndex == newIndex) {
      return;
    }
    final pages = List<ScanPage>.from(doc.pages);
    final moved = pages.removeAt(oldIndex);
    pages.insert(newIndex, moved);
    await updateDocument(doc.copyWith(pages: pages));
  }

  Future<bool> deletePageFromDocument(String docId, int pageIndex) async {
    final doc = findDocument(docId);
    if (doc == null || pageIndex < 0 || pageIndex >= doc.pages.length) {
      return false;
    }
    if (doc.pages.length <= 1) {
      await deleteDocument(docId);
      return true;
    }
    final pages = List<ScanPage>.from(doc.pages)..removeAt(pageIndex);
    await updateDocument(doc.copyWith(pages: pages));
    return false;
  }

  Future<void> deleteDocument(String docId) async {
    _documents = _documents.where((d) => d.id != docId).toList();
    await _storage.deleteDocument(docId);
    _storageBytes = await _storage.computeStorageBytes();
    notifyListeners();
  }

  Future<void> saveCustomPreset({
    required String name,
    required WatermarkConfig config,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final preset = WatermarkPreset(
      id: _uuid.v4(),
      name: trimmed,
      config: config.copyWith(enabled: true),
      isBuiltIn: false,
    );
    _customPresets = [preset, ..._customPresets];
    notifyListeners();
    await _persistCustomPresets();
  }

  Future<void> deleteCustomPreset(String presetId) async {
    _customPresets = _customPresets.where((p) => p.id != presetId).toList();
    notifyListeners();
    await _persistCustomPresets();
  }

  Future<void> _persistCustomPresets() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _keyPresets,
        jsonEncode(_customPresets.map((p) => p.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<void> clearAllLocalDocuments() async {
    _documents = [];
    await _storage.clearAll();
    _storageBytes = 0;
    notifyListeners();
  }

  String formatStorageSize() {
    if (_storageBytes < 1024) return '$_storageBytes B';
    if (_storageBytes < 1024 * 1024) {
      return '${(_storageBytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(_storageBytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}
