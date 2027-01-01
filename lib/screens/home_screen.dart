import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import '../engine/image_pipeline.dart';
import '../models/scan_document.dart';
import '../models/scan_filter.dart';
import '../models/watermark_config.dart';
import '../services/sample_generator.dart';
import '../state/app_controller.dart';
import '../widgets/document_card.dart';
import '../widgets/filter_pill.dart';
import 'crop_screen.dart';
import 'document_detail_screen.dart';
import 'enhance_screen.dart';
import 'export_sheet.dart';
import 'id_card_screen.dart';
import 'ocr_proofing_screen.dart';
import 'settings_screen.dart';
import 'watermark_studio_screen.dart';

const _uuid = Uuid();

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.controller,
  });

  final AppController controller;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final ImagePicker _picker = ImagePicker();
  final TextEditingController _searchCtrl = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _scanFromCamera() async {
    try {
      final file = await _picker.pickImage(source: ImageSource.camera);
      if (file == null || !mounted) return;
      final bytes = await file.readAsBytes();
      await _runSingleScanPipeline(bytes);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    }
  }

  Future<void> _importFromGallery() async {
    try {
      final files = await _picker.pickMultiImage();
      if (files.isEmpty || !mounted) return;

      if (files.length == 1) {
        final bytes = await files.first.readAsBytes();
        await _runSingleScanPipeline(bytes);
        return;
      }

      // Batch import multiple gallery photos: auto-detect corners & enhance cleanly.
      setState(() => _busy = true);
      final pages = <ScanPage>[];
      try {
        for (final f in files) {
          final raw = await ImagePipeline.normalizeInputImage(
            await f.readAsBytes(),
          );
          final quad = await ImagePipeline.detectDocumentQuad(raw);
          final processed = await ImagePipeline.processScan(
            rawBytes: raw,
            quad: quad,
            adjustments: const ScanAdjustments(
              filter: ScanFilterType.smartEnhance,
            ),
          );
          pages.add(
            ScanPage(
              id: _uuid.v4(),
              createdAt: DateTime.now(),
              rawBytes: raw,
              processedBytes: processed.jpegBytes,
              quad: quad,
              adjustments: const ScanAdjustments(
                filter: ScanFilterType.smartEnhance,
              ),
              width: processed.width,
              height: processed.height,
            ),
          );
        }
      } finally {
        if (mounted) setState(() => _busy = false);
      }

      if (pages.isNotEmpty && mounted) {
        final doc = await widget.controller.createDocument(
          pages: pages,
          watermark: const WatermarkConfig.none(),
        );
        if (!mounted) return;
        _openDocument(doc);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    }
  }

  Future<void> _tryCrookedSample() async {
    setState(() => _busy = true);
    Uint8List sampleBytes;
    try {
      sampleBytes = await SampleScanGenerator.generateCrookedDocumentSample();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    await _runSingleScanPipeline(sampleBytes);
  }

  Future<void> _runSingleScanPipeline(Uint8List rawBytes) async {
    setState(() => _busy = true);
    Uint8List normalized;
    try {
      normalized = await ImagePipeline.normalizeInputImage(rawBytes);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;

    final cropRes = await Navigator.of(context).push<CropScreenResult>(
      MaterialPageRoute(
        builder: (_) => CropScreen(
          rawBytes: normalized,
          strings: widget.controller.strings,
        ),
      ),
    );
    if (cropRes == null || !mounted) return;

    final enhanceRes = await Navigator.of(context).push<EnhanceScreenResult>(
      MaterialPageRoute(
        builder: (_) => EnhanceScreen(
          deskewedOriginalBytes: cropRes.deskewedOriginalBytes,
          controller: widget.controller,
          initialAdjustments: ScanAdjustments(aspectLock: cropRes.aspectLock),
          initialWatermark: const WatermarkConfig.none(),
        ),
      ),
    );
    if (enhanceRes == null || !mounted) return;

    final page = ScanPage(
      id: _uuid.v4(),
      createdAt: DateTime.now(),
      rawBytes: cropRes.rawBytes,
      processedBytes: enhanceRes.processedBytes,
      quad: cropRes.quad,
      adjustments: enhanceRes.adjustments,
      rotationQuarterTurns: cropRes.rotationQuarterTurns,
      width: enhanceRes.width,
      height: enhanceRes.height,
    );

    final doc = await widget.controller.createDocument(
      pages: [page],
      watermark: enhanceRes.watermark,
    );
    if (!mounted) return;
    _openDocument(doc);
  }

  void _openDocument(ScanDocument doc) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DocumentDetailScreen(
          documentId: doc.id,
          controller: widget.controller,
        ),
      ),
    );
  }

  Future<void> _openDocumentWatermark(ScanDocument doc) async {
    final cover = doc.coverPage;
    if (cover == null) return;
    final updated = await Navigator.of(context).push<WatermarkConfig>(
      MaterialPageRoute(
        builder: (_) => WatermarkStudioScreen(
          previewImageBytes: cover.processedBytes,
          initialConfig: doc.watermark,
          controller: widget.controller,
        ),
      ),
    );
    if (updated != null && mounted) {
      await widget.controller.updateDocument(doc.copyWith(watermark: updated));
    }
  }

  Future<void> _renameDocument(ScanDocument doc) async {
    final s = widget.controller.strings;
    final ctrl = TextEditingController(text: doc.title);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.renameDoc),
        content: TextField(controller: ctrl, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.confirm),
          ),
        ],
      ),
    );
    if (ok == true && ctrl.text.trim().isNotEmpty) {
      await widget.controller
          .updateDocument(doc.copyWith(title: ctrl.text.trim()));
    }
    ctrl.dispose();
  }

  Future<void> _deleteDocument(ScanDocument doc) async {
    final s = widget.controller.strings;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.confirmDelete),
        content: Text(doc.title),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.confirm),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.controller.deleteDocument(doc.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final s = widget.controller.strings;
        final cs = Theme.of(context).colorScheme;
        final docs = widget.controller.filteredDocuments;

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 16,
            title: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: cs.primary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.document_scanner_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.appName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                        ),
                      ),
                      Text(
                        s.appTagline,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w500,
                          color: cs.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 2),
                child: Tooltip(
                  message: s.langToggleTooltip,
                  child: InkWell(
                    key: const Key('home_lang_toggle_btn'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: widget.controller.toggleLanguage,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: cs.primary.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: cs.primary.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Text(
                        s.langToggleLabel,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: cs.primary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                key: const Key('home_settings_btn'),
                tooltip: s.settingsTitle,
                icon: const Icon(Icons.shield_outlined),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => SettingsScreen(controller: widget.controller),
                  ),
                ),
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: Stack(
            children: [
              CustomScrollView(
                slivers: [
                  // Quick Action Strip (4 clean tactile actions)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: _QuickActionTile(
                              key: const Key('quick_camera_btn'),
                              icon: Icons.camera_alt_rounded,
                              label: s.quickCamera,
                              color: cs.primary,
                              onTap: _scanFromCamera,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _QuickActionTile(
                              key: const Key('quick_gallery_btn'),
                              icon: Icons.photo_library_rounded,
                              label: s.quickGallery,
                              color: const Color(0xFF0369A1),
                              onTap: _importFromGallery,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _QuickActionTile(
                              key: const Key('quick_id_card_btn'),
                              icon: Icons.badge_rounded,
                              label: s.quickIdCard,
                              color: const Color(0xFFB45309),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => IdCardComboScreen(
                                    controller: widget.controller,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _QuickActionTile(
                              key: const Key('quick_sample_btn'),
                              icon: Icons.auto_awesome_rounded,
                              label: s.quickSample,
                              color: const Color(0xFF6D28D9),
                              onTap: _tryCrookedSample,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  // Search bar & Folder Filter Chips
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Column(
                        children: [
                          TextField(
                            controller: _searchCtrl,
                            decoration: InputDecoration(
                              hintText: s.searchHint,
                              prefixIcon: const Icon(Icons.search_rounded, size: 20),
                              isDense: true,
                              suffixIcon: widget.controller.searchQuery.isNotEmpty
                                  ? IconButton(
                                      icon: const Icon(Icons.clear, size: 18),
                                      onPressed: () {
                                        _searchCtrl.clear();
                                        widget.controller.setSearchQuery('');
                                      },
                                    )
                                  : null,
                            ),
                            onChanged: widget.controller.setSearchQuery,
                          ),
                          const SizedBox(height: 10),
                          SizedBox(
                            height: 40,
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  for (var i = 0; i < AppController.folders.length; i++) ...[
                                    if (i > 0) const SizedBox(width: 8),
                                    FilterPill(
                                      selected: widget.controller.selectedFolder ==
                                          AppController.folders[i],
                                      showCheckmark: true,
                                      label: s.folderLabel(AppController.folders[i]),
                                      onTap: () => widget.controller
                                          .setSelectedFolder(AppController.folders[i]),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
                      ),
                    ),
                  ),

                  // Document List or Clean Empty State
                  if (docs.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 28),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 72,
                              height: 72,
                              decoration: BoxDecoration(
                                color: cs.primary.withValues(alpha: 0.1),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.document_scanner_outlined,
                                size: 34,
                                color: cs.primary,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              s.emptyTitle,
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              s.emptySubtitle,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13.5,
                                height: 1.5,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 20),
                            OutlinedButton.icon(
                              key: const Key('empty_try_sample_btn'),
                              onPressed: _tryCrookedSample,
                              icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                              label: Text(s.emptyTrySampleBtn),
                            ),
                            const SizedBox(height: 60),
                          ],
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
                      sliver: SliverList.separated(
                        itemCount: docs.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final doc = docs[index];
                          return DocumentCard(
                            document: doc,
                            strings: s,
                            onTap: () => _openDocument(doc),
                            onOcr: () => Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => OcrProofingScreen(
                                  documentId: doc.id,
                                  controller: widget.controller,
                                ),
                              ),
                            ),
                            onExport: () => showExportSheet(
                              context: context,
                              document: doc,
                              controller: widget.controller,
                            ),
                            onWatermark: () => _openDocumentWatermark(doc),
                            onRename: () => _renameDocument(doc),
                            onDelete: () => _deleteDocument(doc),
                          );
                        },
                      ),
                    ),
                ],
              ),
              if (_busy)
                Positioned.fill(
                  child: Container(
                    color: Colors.black38,
                    child: Center(
                      child: Card(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const CircularProgressIndicator(),
                              const SizedBox(height: 12),
                              Text(s.processing),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            key: const Key('home_fab_scan'),
            onPressed: _scanFromCamera,
            backgroundColor: cs.primary,
            foregroundColor: cs.onPrimary,
            icon: const Icon(Icons.document_scanner_rounded),
            label: Text(
              s.quickCamera,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        );
      },
    );
  }
}

class _QuickActionTile extends StatelessWidget {
  const _QuickActionTile({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: cs.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, color: color, size: 20),
              ),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
