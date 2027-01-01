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
import '../widgets/watermark_preview_overlay.dart';
import 'crop_screen.dart';
import 'enhance_screen.dart';
import 'export_sheet.dart';
import 'ocr_proofing_screen.dart';
import 'watermark_studio_screen.dart';

const _uuid = Uuid();

class DocumentDetailScreen extends StatefulWidget {
  const DocumentDetailScreen({
    super.key,
    required this.documentId,
    required this.controller,
  });

  final String documentId;
  final AppController controller;

  @override
  State<DocumentDetailScreen> createState() => _DocumentDetailScreenState();
}

class _DocumentDetailScreenState extends State<DocumentDetailScreen> {
  final PageController _pageController = PageController();
  final ImagePicker _picker = ImagePicker();
  int _currentIndex = 0;

  ScanDocument? get _doc => widget.controller.findDocument(widget.documentId);

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _openOcrProofing(ScanDocument doc) async {
    if (doc.pages.isEmpty) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => OcrProofingScreen(
          documentId: doc.id,
          controller: widget.controller,
          initialPageIndex: _currentIndex.clamp(0, doc.pages.length - 1),
        ),
      ),
    );
  }

  Future<void> _openWatermarkStudio(ScanDocument doc) async {
    if (doc.pages.isEmpty) return;
    final page = doc.pages[_currentIndex.clamp(0, doc.pages.length - 1)];
    final updated = await Navigator.of(context).push<WatermarkConfig>(
      MaterialPageRoute(
        builder: (_) => WatermarkStudioScreen(
          previewImageBytes: page.processedBytes,
          initialConfig: doc.watermark,
          controller: widget.controller,
        ),
      ),
    );
    if (updated != null && mounted) {
      await widget.controller.updateDocument(doc.copyWith(watermark: updated));
    }
  }

  Future<void> _reCropCurrentPage(ScanDocument doc) async {
    if (doc.pages.isEmpty) return;
    final idx = _currentIndex.clamp(0, doc.pages.length - 1);
    final page = doc.pages[idx];

    final cropRes = await Navigator.of(context).push<CropScreenResult>(
      MaterialPageRoute(
        builder: (_) => CropScreen(
          rawBytes: page.rawBytes,
          strings: widget.controller.strings,
          initialQuad: page.quad,
          initialRotation: page.rotationQuarterTurns,
          initialAspectLock: page.adjustments.aspectLock,
        ),
      ),
    );
    if (cropRes == null || !mounted) return;

    final enhanceRes = await Navigator.of(context).push<EnhanceScreenResult>(
      MaterialPageRoute(
        builder: (_) => EnhanceScreen(
          deskewedOriginalBytes: cropRes.deskewedOriginalBytes,
          controller: widget.controller,
          initialAdjustments:
              page.adjustments.copyWith(aspectLock: cropRes.aspectLock),
          initialWatermark: doc.watermark,
          allowWatermarkConfig: true,
        ),
      ),
    );
    if (enhanceRes == null || !mounted) return;

    final updatedPage = page.copyWith(
      processedBytes: enhanceRes.processedBytes,
      quad: cropRes.quad,
      rotationQuarterTurns: cropRes.rotationQuarterTurns,
      adjustments: enhanceRes.adjustments,
      width: enhanceRes.width,
      height: enhanceRes.height,
      clearOcr: true,
    );
    await widget.controller.replacePageInDocument(doc.id, idx, updatedPage);
    if (enhanceRes.watermark != doc.watermark) {
      final refreshed = widget.controller.findDocument(doc.id);
      if (refreshed != null) {
        await widget.controller.updateDocument(
          refreshed.copyWith(watermark: enhanceRes.watermark),
        );
      }
    }
  }

  Future<void> _reFilterCurrentPage(ScanDocument doc) async {
    if (doc.pages.isEmpty) return;
    final idx = _currentIndex.clamp(0, doc.pages.length - 1);
    final page = doc.pages[idx];

    // Re-generate clean deskewed original from rawBytes for lossless filter switch.
    final deskewed = await ImagePipeline.processScan(
      rawBytes: page.rawBytes,
      quad: page.quad,
      adjustments: ScanAdjustments(
        filter: ScanFilterType.original,
        aspectLock: page.adjustments.aspectLock,
      ),
      rotationQuarterTurns: page.rotationQuarterTurns,
      maxDimension: 1800,
      jpegQuality: 93,
    );
    if (!mounted) return;

    final enhanceRes = await Navigator.of(context).push<EnhanceScreenResult>(
      MaterialPageRoute(
        builder: (_) => EnhanceScreen(
          deskewedOriginalBytes: deskewed.jpegBytes,
          controller: widget.controller,
          initialAdjustments: page.adjustments,
          initialWatermark: doc.watermark,
          allowWatermarkConfig: true,
        ),
      ),
    );
    if (enhanceRes == null || !mounted) return;

    await widget.controller.replacePageInDocument(
      doc.id,
      idx,
      page.copyWith(
        processedBytes: enhanceRes.processedBytes,
        adjustments: enhanceRes.adjustments,
        width: enhanceRes.width,
        height: enhanceRes.height,
      ),
    );
    if (enhanceRes.watermark != doc.watermark) {
      final refreshed = widget.controller.findDocument(doc.id);
      if (refreshed != null) {
        await widget.controller.updateDocument(
          refreshed.copyWith(watermark: enhanceRes.watermark),
        );
      }
    }
  }

  Future<void> _addPageFlow(ScanDocument doc) async {
    final s = widget.controller.strings;
    final source = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: Text(s.quickCamera),
              onTap: () => Navigator.pop(ctx, 'camera'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: Text(s.quickGallery),
              onTap: () => Navigator.pop(ctx, 'gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.auto_awesome_outlined),
              title: Text(s.quickSample),
              onTap: () => Navigator.pop(ctx, 'sample'),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;

    Uint8List? raw;
    if (source == 'camera') {
      final file = await _picker.pickImage(source: ImageSource.camera);
      if (file != null) raw = await file.readAsBytes();
    } else if (source == 'gallery') {
      final file = await _picker.pickImage(source: ImageSource.gallery);
      if (file != null) raw = await file.readAsBytes();
    } else if (source == 'sample') {
      raw = await SampleScanGenerator.generateCrookedDocumentSample();
    }
    if (raw == null || !mounted) return;

    final normalized = await ImagePipeline.normalizeInputImage(raw);
    if (!mounted) return;

    final cropRes = await Navigator.of(context).push<CropScreenResult>(
      MaterialPageRoute(
        builder: (_) => CropScreen(
          rawBytes: normalized,
          strings: s,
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
          initialWatermark: doc.watermark,
          allowWatermarkConfig: false,
        ),
      ),
    );
    if (enhanceRes == null || !mounted) return;

    final newPage = ScanPage(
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
    await widget.controller.appendPageToDocument(doc.id, newPage);
    if (!mounted) return;
    final refreshed = widget.controller.findDocument(doc.id);
    if (refreshed != null) {
      final target = refreshed.pages.length - 1;
      setState(() => _currentIndex = target);
      if (_pageController.hasClients) {
        _pageController.animateToPage(
          target,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOut,
        );
      }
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

  Future<void> _changeFolder(ScanDocument doc) async {
    final s = widget.controller.strings;
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(s.moveFolder),
        children: AppController.folders
            .where((f) => f != 'all')
            .map(
              (f) => SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, f),
                child: Row(
                  children: [
                    Icon(
                      doc.folder == f
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                    Text(s.folderLabel(f)),
                  ],
                ),
              ),
            )
            .toList(),
      ),
    );
    if (chosen != null) {
      await widget.controller.updateDocument(doc.copyWith(folder: chosen));
    }
  }

  Future<void> _deleteCurrentPage(ScanDocument doc) async {
    final s = widget.controller.strings;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.confirmDelete),
        content: Text(
          doc.pages.length <= 1
              ? (s.isZh ? '这是最后一页，删除后将移除整个文档。' : 'Deleting the last page removes this document.')
              : (s.isZh ? '确定删除当前第 ${_currentIndex + 1} 页？' : 'Delete page ${_currentIndex + 1}?'),
        ),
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
    if (ok != true || !mounted) return;

    final removedDoc = await widget.controller
        .deletePageFromDocument(doc.id, _currentIndex);
    if (!mounted) return;
    if (removedDoc) {
      Navigator.of(context).pop();
    } else {
      final newLen = widget.controller.findDocument(doc.id)?.pages.length ?? 1;
      setState(() => _currentIndex = _currentIndex.clamp(0, newLen - 1));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final doc = _doc;
        final s = widget.controller.strings;
        final cs = Theme.of(context).colorScheme;

        if (doc == null || doc.pages.isEmpty) {
          return Scaffold(
            appBar: AppBar(),
            body: Center(child: Text(s.emptyTitle)),
          );
        }

        final safeIndex = _currentIndex.clamp(0, doc.pages.length - 1);

        return Scaffold(
          appBar: AppBar(
            title: GestureDetector(
              onTap: () => _renameDocument(doc),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    doc.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
                  ),
                  Text(
                    '${safeIndex + 1} / ${doc.pages.length}  ·  ${doc.watermark.isActive ? s.watermarkOnBadge : s.watermarkOffBadge}',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: doc.watermark.isActive
                          ? const Color(0xFFDC2626)
                          : cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              FilledButton.tonalIcon(
                key: const Key('detail_export_btn'),
                onPressed: () => showExportSheet(
                  context: context,
                  document: doc,
                  controller: widget.controller,
                ),
                icon: const Icon(Icons.ios_share_rounded, size: 17),
                label: Text(s.exportBtn, style: const TextStyle(fontSize: 13)),
              ),
              PopupMenuButton<String>(
                onSelected: (v) {
                  switch (v) {
                    case 'rename':
                      _renameDocument(doc);
                      break;
                    case 'folder':
                      _changeFolder(doc);
                      break;
                    case 'deletePage':
                      _deleteCurrentPage(doc);
                      break;
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'rename', child: Text(s.renameDoc)),
                  PopupMenuItem(value: 'folder', child: Text(s.moveFolder)),
                  PopupMenuItem(
                    value: 'deletePage',
                    child: Text(
                      s.deletePage,
                      style: const TextStyle(color: Color(0xFFDC2626)),
                    ),
                  ),
                ],
              ),
            ],
          ),
          body: Column(
            children: [
              // Main interactive PageView
              Expanded(
                child: Container(
                  color: cs.surfaceContainer,
                  child: PageView.builder(
                    controller: _pageController,
                    itemCount: doc.pages.length,
                    onPageChanged: (i) => setState(() => _currentIndex = i),
                    itemBuilder: (context, index) {
                      final page = doc.pages[index];
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: InteractiveViewer(
                            minScale: 1.0,
                            maxScale: 4.0,
                            child: WatermarkedPageView(
                              imageBytes: page.processedBytes,
                              watermark: doc.watermark,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),

              // Multi-page thumbnail strip with quick reorder buttons
              if (doc.pages.length > 1)
                Container(
                  height: 76,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: cs.surface,
                    border: Border(top: BorderSide(color: cs.outlineVariant)),
                  ),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: s.movePageLeft,
                        icon: const Icon(Icons.chevron_left_rounded, size: 20),
                        onPressed: safeIndex > 0
                            ? () async {
                                await widget.controller.movePageInDocument(
                                  doc.id,
                                  safeIndex,
                                  safeIndex - 1,
                                );
                                setState(() => _currentIndex = safeIndex - 1);
                                _pageController.jumpToPage(safeIndex - 1);
                              }
                            : null,
                      ),
                      Expanded(
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: doc.pages.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (context, idx) {
                            final active = idx == safeIndex;
                            return GestureDetector(
                              onTap: () {
                                setState(() => _currentIndex = idx);
                                _pageController.animateToPage(
                                  idx,
                                  duration: const Duration(milliseconds: 220),
                                  curve: Curves.easeOut,
                                );
                              },
                              child: Container(
                                width: 46,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: active
                                        ? cs.primary
                                        : cs.outlineVariant,
                                    width: active ? 2.4 : 1,
                                  ),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    Image.memory(
                                      doc.pages[idx].processedBytes,
                                      fit: BoxFit.cover,
                                    ),
                                    Positioned(
                                      right: 2,
                                      bottom: 2,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 4,
                                          vertical: 1,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.black.withValues(alpha: 0.65),
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          '${idx + 1}',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      IconButton(
                        tooltip: s.movePageRight,
                        icon: const Icon(Icons.chevron_right_rounded, size: 20),
                        onPressed: safeIndex < doc.pages.length - 1
                            ? () async {
                                await widget.controller.movePageInDocument(
                                  doc.id,
                                  safeIndex,
                                  safeIndex + 1,
                                );
                                setState(() => _currentIndex = safeIndex + 1);
                                _pageController.jumpToPage(safeIndex + 1);
                              }
                            : null,
                      ),
                    ],
                  ),
                ),

              // Bottom Action Toolbar
              SafeArea(
                top: false,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                  decoration: BoxDecoration(
                    color: cs.surface,
                    border: Border(top: BorderSide(color: cs.outlineVariant)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: _BottomAction(
                          key: const Key('detail_add_page_btn'),
                          icon: Icons.add_a_photo_outlined,
                          label: s.addPage,
                          onTap: () => _addPageFlow(doc),
                        ),
                      ),
                      Expanded(
                        child: _BottomAction(
                          key: const Key('detail_recrop_btn'),
                          icon: Icons.crop_rotate_rounded,
                          label: s.editCrop,
                          onTap: () => _reCropCurrentPage(doc),
                        ),
                      ),
                      Expanded(
                        child: _BottomAction(
                          key: const Key('detail_filter_btn'),
                          icon: Icons.auto_fix_high_outlined,
                          label: s.editFilter,
                          onTap: () => _reFilterCurrentPage(doc),
                        ),
                      ),
                      Expanded(
                        child: _BottomAction(
                          key: const Key('detail_ocr_btn'),
                          icon: Icons.text_fields_rounded,
                          label: s.ocrAction,
                          accentColor: doc.pages[safeIndex].hasOcrText
                              ? cs.primary
                              : null,
                          onTap: () => _openOcrProofing(doc),
                        ),
                      ),
                      Expanded(
                        child: _BottomAction(
                          key: const Key('detail_watermark_btn'),
                          icon: doc.watermark.isActive
                              ? Icons.branding_watermark_rounded
                              : Icons.branding_watermark_outlined,
                          label: s.watermark,
                          accentColor: doc.watermark.isActive
                              ? const Color(0xFFDC2626)
                              : null,
                          onTap: () => _openWatermarkStudio(doc),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _BottomAction extends StatelessWidget {
  const _BottomAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.accentColor,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = accentColor ?? cs.onSurface;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 22, color: color),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
