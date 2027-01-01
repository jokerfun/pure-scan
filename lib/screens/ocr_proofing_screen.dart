import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/docx_generator.dart';
import '../engine/watermark_painter.dart';
import '../models/ocr_result.dart';
import '../models/scan_document.dart';
import '../services/file_exporter.dart';
import '../services/ocr_service.dart';
import '../state/app_controller.dart';
import '../widgets/filter_pill.dart';

/// Split-view offline OCR proofing & Word (`.docx`) export screen.
///
/// Features:
/// - 100% on-device Chinese & English recognition (ML Kit bundled / Apple Vision)
/// - Interactive scanned image preview with tappable text-block bounding boxes
/// - Editable text proofing area with auto-save to local vault (indexed for Home search)
/// - One-tap Copy, TXT export, and Word (.docx) export in Editable Layout or Image+Text mode
class OcrProofingScreen extends StatefulWidget {
  const OcrProofingScreen({
    super.key,
    required this.documentId,
    required this.controller,
    this.initialPageIndex = 0,
  });

  final String documentId;
  final AppController controller;
  final int initialPageIndex;

  @override
  State<OcrProofingScreen> createState() => _OcrProofingScreenState();
}

class _OcrProofingScreenState extends State<OcrProofingScreen> {
  final TextEditingController _textCtrl = TextEditingController();
  late int _pageIndex;
  int? _selectedBlockIndex;
  bool _showImagePane = true;
  bool _recognizing = false;
  bool _exporting = false;
  String? _statusMessage;
  String? _errorMessage;
  DocxExportMode _docxMode = DocxExportMode.editableLayout;
  Timer? _saveDebounce;

  ScanDocument? get _doc => widget.controller.findDocument(widget.documentId);

  @override
  void initState() {
    super.initState();
    final doc = _doc;
    final maxIdx = doc == null || doc.pages.isEmpty ? 0 : doc.pages.length - 1;
    _pageIndex = widget.initialPageIndex.clamp(0, maxIdx);
    _syncEditorFromCurrentPage();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _autoRecognizeIfNeeded();
    });
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    _flushEditsSync();
    _textCtrl.dispose();
    super.dispose();
  }

  void _syncEditorFromCurrentPage() {
    final doc = _doc;
    if (doc == null || doc.pages.isEmpty) return;
    final page = doc.pages[_pageIndex.clamp(0, doc.pages.length - 1)];
    final ocr = page.ocrResult;
    final display = ocr == null
        ? ''
        : (ocr.fullText.trim().isNotEmpty
            ? ocr.fullText
            : OcrLayoutAnalyzer.toCleanPlainText(ocr));
    if (_textCtrl.text != display) {
      _textCtrl.text = display;
    }
    _selectedBlockIndex = null;
  }

  Future<void> _autoRecognizeIfNeeded() async {
    final doc = _doc;
    if (doc == null || doc.pages.isEmpty) return;
    final page = doc.pages[_pageIndex.clamp(0, doc.pages.length - 1)];
    if (page.ocrResult == null) {
      await _recognizeCurrentPage();
    }
  }

  void _onTextEdited(String value) {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 350), () {
      _persistCurrentText(value);
    });
    setState(() {});
  }

  void _flushEditsSync() {
    final doc = _doc;
    if (doc == null || doc.pages.isEmpty) return;
    final idx = _pageIndex.clamp(0, doc.pages.length - 1);
    final page = doc.pages[idx];
    final currentText = _textCtrl.text.trim();
    if (currentText == (page.ocrResult?.fullText.trim() ?? '')) return;
    final updatedOcr = (page.ocrResult ?? const OcrPageResult.empty())
        .copyWith(fullText: currentText, recognizedAt: DateTime.now());
    widget.controller.replacePageInDocument(
      doc.id,
      idx,
      page.copyWith(ocrResult: updatedOcr),
    );
  }

  Future<void> _persistCurrentText(String value) async {
    final doc = _doc;
    if (doc == null || doc.pages.isEmpty) return;
    final idx = _pageIndex.clamp(0, doc.pages.length - 1);
    final page = doc.pages[idx];
    final trimmed = value.trim();
    if (trimmed == (page.ocrResult?.fullText.trim() ?? '')) return;
    final updatedOcr = (page.ocrResult ?? const OcrPageResult.empty())
        .copyWith(fullText: trimmed, recognizedAt: DateTime.now());
    await widget.controller.replacePageInDocument(
      doc.id,
      idx,
      page.copyWith(ocrResult: updatedOcr),
    );
  }

  Future<void> _recognizeCurrentPage() async {
    final doc = _doc;
    if (doc == null || doc.pages.isEmpty || _recognizing) return;
    final s = widget.controller.strings;
    final idx = _pageIndex.clamp(0, doc.pages.length - 1);
    final page = doc.pages[idx];

    setState(() {
      _recognizing = true;
      _errorMessage = null;
      _statusMessage = s.ocrRunning;
    });

    try {
      final rawResult = await OcrService.recognizePage(page.processedBytes);
      final cleanText = OcrLayoutAnalyzer.toCleanPlainText(rawResult);
      final normalized = rawResult.copyWith(
        fullText: cleanText.isNotEmpty ? cleanText : rawResult.fullText,
        recognizedAt: DateTime.now(),
      );
      await widget.controller.replacePageInDocument(
        doc.id,
        idx,
        page.copyWith(ocrResult: normalized),
      );
      if (!mounted) return;
      setState(() {
        _textCtrl.text = normalized.fullText;
        _selectedBlockIndex = null;
        if (!normalized.hasText) {
          _errorMessage = s.ocrEmptyResult;
        }
      });
    } on OcrUnavailableException {
      if (!mounted) return;
      setState(() => _errorMessage = s.ocrUnavailableWeb);
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.toString());
    } finally {
      if (mounted) {
        setState(() {
          _recognizing = false;
          _statusMessage = null;
        });
      }
    }
  }

  Future<void> _recognizeAllPages() async {
    final doc = _doc;
    if (doc == null || doc.pages.isEmpty || _recognizing) return;
    final s = widget.controller.strings;

    setState(() {
      _recognizing = true;
      _errorMessage = null;
    });

    try {
      final updatedPages = List<ScanPage>.from(doc.pages);
      for (var i = 0; i < updatedPages.length; i++) {
        if (!mounted) return;
        setState(() {
          _statusMessage = s.ocrBatchProgress(i + 1, updatedPages.length);
        });
        final rawResult =
            await OcrService.recognizePage(updatedPages[i].processedBytes);
        final cleanText = OcrLayoutAnalyzer.toCleanPlainText(rawResult);
        updatedPages[i] = updatedPages[i].copyWith(
          ocrResult: rawResult.copyWith(
            fullText: cleanText.isNotEmpty ? cleanText : rawResult.fullText,
            recognizedAt: DateTime.now(),
          ),
        );
      }
      await widget.controller.updateDocument(doc.copyWith(pages: updatedPages));
      if (!mounted) return;
      _syncEditorFromCurrentPage();
    } on OcrUnavailableException {
      if (!mounted) return;
      setState(() => _errorMessage = s.ocrUnavailableWeb);
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.toString());
    } finally {
      if (mounted) {
        setState(() {
          _recognizing = false;
          _statusMessage = null;
        });
      }
    }
  }

  Future<void> _copyText() async {
    final s = widget.controller.strings;
    await _persistCurrentText(_textCtrl.text);
    final doc = _doc;
    final allText = doc != null && doc.pageCount > 1
        ? doc.combinedOcrText
        : _textCtrl.text.trim();
    if (allText.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: allText));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(s.ocrCopiedNotice)),
    );
  }

  Future<void> _exportDocument({required bool asWord}) async {
    if (_exporting || _recognizing) return;
    await _persistCurrentText(_textCtrl.text);
    var doc = _doc;
    if (doc == null || doc.pages.isEmpty) return;
    final s = widget.controller.strings;

    setState(() {
      _exporting = true;
      _errorMessage = null;
    });

    try {
      // Auto-OCR any pages that haven't been recognized yet so multi-page export is complete.
      final pages = List<ScanPage>.from(doc.pages);
      var changed = false;
      for (var i = 0; i < pages.length; i++) {
        if (pages[i].ocrResult == null) {
          setState(() {
            _statusMessage = s.ocrBatchProgress(i + 1, pages.length);
          });
          try {
            final res = await OcrService.recognizePage(pages[i].processedBytes);
            final clean = OcrLayoutAnalyzer.toCleanPlainText(res);
            pages[i] = pages[i].copyWith(
              ocrResult: res.copyWith(
                fullText: clean.isNotEmpty ? clean : res.fullText,
                recognizedAt: DateTime.now(),
              ),
            );
            changed = true;
          } on OcrUnavailableException {
            // Allow graceful image-only or edited-text export if native OCR unavailable.
          }
        }
      }
      if (changed) {
        doc = doc.copyWith(pages: pages);
        await widget.controller.updateDocument(doc);
      }

      final docxInputs = <DocxPageInput>[];
      for (final p in pages) {
        Uint8List? imgBytes;
        if (asWord &&
            (_docxMode == DocxExportMode.imageAndText || !p.hasOcrText)) {
          imgBytes = doc.watermark.isActive
              ? await WatermarkCanvasRenderer.renderWatermarkedImageBytes(
                  p.processedBytes,
                  doc.watermark,
                )
              : p.processedBytes;
        }
        docxInputs.add(
          DocxPageInput(
            ocr: p.ocrResult ?? const OcrPageResult.empty(),
            imageBytes: imgBytes,
            imageWidth: p.width,
            imageHeight: p.height,
            overrideText: p.ocrResult?.fullText,
          ),
        );
      }

      final baseName = doc.title.trim().isEmpty ? 'LocalScan' : doc.title.trim();
      final ExportedFileItem item;
      if (asWord) {
        final bytes = DocxGenerator.buildDocx(
          pages: docxInputs,
          mode: _docxMode,
          documentTitle: baseName,
          includePageHeaders: pages.length > 1,
        );
        item = ExportedFileItem(
          filename: '$baseName.docx',
          bytes: bytes,
          mimeType:
              'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        );
      } else {
        final bytes = DocxGenerator.buildPlainTextBytes(pages: docxInputs);
        item = ExportedFileItem(
          filename: '$baseName.txt',
          bytes: bytes,
          mimeType: 'text/plain',
        );
      }

      final res = await exportFiles(
        files: [item],
        openShareSheet: true,
        shareSubject: baseName,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res.success
                ? s.exportSuccess(item.filename)
                : (res.errorMessage ?? s.exportFailed),
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _exporting = false;
          _statusMessage = null;
        });
      }
    }
  }

  void _selectBlock(int blockIndex, OcrBlock block) {
    setState(() => _selectedBlockIndex = blockIndex);
    final needle = block.text.split('\n').first.trim();
    if (needle.isEmpty) return;
    final pos = _textCtrl.text.indexOf(needle);
    if (pos >= 0) {
      _textCtrl.selection = TextSelection(
        baseOffset: pos,
        extentOffset: math.min(_textCtrl.text.length, pos + needle.length),
      );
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
            appBar: AppBar(title: Text(s.ocrScreenTitle)),
            body: const SizedBox.shrink(),
          );
        }

        final safeIdx = _pageIndex.clamp(0, doc.pages.length - 1);
        final page = doc.pages[safeIdx];
        final blocks = page.ocrResult?.blocks ?? const <OcrBlock>[];
        final charCount = _textCtrl.text.replaceAll(RegExp(r'\s+'), '').length;

        return Scaffold(
          appBar: AppBar(
            title: Text(s.ocrScreenTitle),
            actions: [
              IconButton(
                tooltip: s.ocrTogglePreview,
                icon: Icon(
                  _showImagePane
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                onPressed: () =>
                    setState(() => _showImagePane = !_showImagePane),
              ),
              if (doc.pages.length > 1)
                TextButton.icon(
                  key: const Key('ocr_all_pages_btn'),
                  onPressed: _recognizing ? null : _recognizeAllPages,
                  icon: const Icon(Icons.auto_awesome_motion_rounded, size: 18),
                  label: Text(s.ocrAllPagesBtn),
                ),
            ],
          ),
          body: Column(
            children: [
              // Multi-page switcher bar
              if (doc.pages.length > 1)
                Container(
                  height: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  alignment: Alignment.centerLeft,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: List.generate(doc.pages.length, (i) {
                        final hasOcr = doc.pages[i].hasOcrText;
                        return Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: FilterPill(
                            label: hasOcr ? 'P${i + 1} ✓' : 'P${i + 1}',
                            selected: i == safeIdx,
                            onTap: () async {
                              await _persistCurrentText(_textCtrl.text);
                              setState(() {
                                _pageIndex = i;
                                _errorMessage = null;
                              });
                              _syncEditorFromCurrentPage();
                              await _autoRecognizeIfNeeded();
                            },
                          ),
                        );
                      }),
                    ),
                  ),
                ),

              // Progress banner
              if (_recognizing || _exporting)
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  color: cs.primary.withValues(alpha: 0.10),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: cs.primary,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _statusMessage ?? s.processing,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: cs.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              if (_errorMessage != null)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(14, 8, 14, 4),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: cs.errorContainer.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline_rounded,
                          size: 18, color: cs.onErrorContainer),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _errorMessage!,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: cs.onErrorContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              // Top collapsible scanned image pane with interactive OCR block overlays
              if (_showImagePane)
                Expanded(
                  flex: 4,
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(14, 8, 14, 6),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0E1117),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: cs.outlineVariant),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        InteractiveViewer(
                          minScale: 1.0,
                          maxScale: 4.0,
                          child: Center(
                            child: _OcrInteractiveImage(
                              imageBytes: page.processedBytes,
                              imageWidth: page.width,
                              imageHeight: page.height,
                              blocks: blocks,
                              selectedIndex: _selectedBlockIndex,
                              accentColor: cs.primary,
                              onTapBlock: _selectBlock,
                            ),
                          ),
                        ),
                        if (blocks.isNotEmpty)
                          Positioned(
                            left: 8,
                            bottom: 8,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.64),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                s.ocrTapBlockHint,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),

              // Word export mode selector + stats row
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
                child: Row(
                  children: [
                    FilterPill(
                      key: const Key('ocr_mode_editable'),
                      label: s.docxModeEditable,
                      selected: _docxMode == DocxExportMode.editableLayout,
                      onTap: () => setState(
                        () => _docxMode = DocxExportMode.editableLayout,
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilterPill(
                      key: const Key('ocr_mode_image_text'),
                      label: s.docxModeImageText,
                      selected: _docxMode == DocxExportMode.imageAndText,
                      onTap: () => setState(
                        () => _docxMode = DocxExportMode.imageAndText,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      s.ocrCharCount(charCount),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),

              // Editable OCR text proofing box
              Expanded(
                flex: 5,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
                  child: TextField(
                    key: const Key('ocr_text_editor'),
                    controller: _textCtrl,
                    onChanged: _onTextEdited,
                    maxLines: null,
                    expands: true,
                    textAlignVertical: TextAlignVertical.top,
                    style: const TextStyle(fontSize: 14.5, height: 1.55),
                    decoration: InputDecoration(
                      hintText: s.ocrEditorHint,
                      contentPadding: const EdgeInsets.all(14),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                  ),
                ),
              ),

              // Bottom Action Bar
              SafeArea(
                top: false,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                  decoration: BoxDecoration(
                    color: cs.surface,
                    border: Border(top: BorderSide(color: cs.outlineVariant)),
                  ),
                  child: Row(
                    children: [
                      IconButton.outlined(
                        key: const Key('ocr_rerun_btn'),
                        tooltip: s.ocrRerunBtn,
                        onPressed:
                            _recognizing ? null : _recognizeCurrentPage,
                        icon: const Icon(Icons.refresh_rounded, size: 20),
                      ),
                      const SizedBox(width: 6),
                      OutlinedButton.icon(
                        key: const Key('ocr_copy_btn'),
                        onPressed: _copyText,
                        icon: const Icon(Icons.copy_rounded, size: 17),
                        label: Text(s.ocrCopyAllBtn),
                      ),
                      const SizedBox(width: 6),
                      OutlinedButton(
                        key: const Key('ocr_export_txt_btn'),
                        onPressed: _exporting
                            ? null
                            : () => _exportDocument(asWord: false),
                        child: Text(s.ocrExportTxtBtn),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          key: const Key('ocr_export_word_btn'),
                          onPressed: _exporting
                              ? null
                              : () => _exportDocument(asWord: true),
                          icon: const Icon(Icons.article_outlined, size: 18),
                          label: Text(
                            s.ocrExportWordBtn,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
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

class _OcrInteractiveImage extends StatelessWidget {
  const _OcrInteractiveImage({
    required this.imageBytes,
    required this.imageWidth,
    required this.imageHeight,
    required this.blocks,
    required this.selectedIndex,
    required this.accentColor,
    required this.onTapBlock,
  });

  final Uint8List imageBytes;
  final int imageWidth;
  final int imageHeight;
  final List<OcrBlock> blocks;
  final int? selectedIndex;
  final Color accentColor;
  final void Function(int index, OcrBlock block) onTapBlock;

  @override
  Widget build(BuildContext context) {
    final aspect = (imageWidth > 0 && imageHeight > 0)
        ? imageWidth / imageHeight
        : 210.0 / 297.0;
    return AspectRatio(
      aspectRatio: aspect.clamp(0.4, 2.4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          return GestureDetector(
            onTapUp: (details) {
              if (blocks.isEmpty || size.isEmpty) return;
              final nx = details.localPosition.dx / size.width;
              final ny = details.localPosition.dy / size.height;
              for (var i = 0; i < blocks.length; i++) {
                final b = blocks[i].box;
                if (nx >= b.left - 0.015 &&
                    nx <= b.right + 0.015 &&
                    ny >= b.top - 0.015 &&
                    ny <= b.bottom + 0.015) {
                  onTapBlock(i, blocks[i]);
                  return;
                }
              }
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                Image.memory(
                  imageBytes,
                  fit: BoxFit.fill,
                  gaplessPlayback: true,
                ),
                if (blocks.isNotEmpty)
                  CustomPaint(
                    painter: _OcrBlocksOverlayPainter(
                      blocks: blocks,
                      selectedIndex: selectedIndex,
                      accentColor: accentColor,
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _OcrBlocksOverlayPainter extends CustomPainter {
  const _OcrBlocksOverlayPainter({
    required this.blocks,
    required this.selectedIndex,
    required this.accentColor,
  });

  final List<OcrBlock> blocks;
  final int? selectedIndex;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < blocks.length; i++) {
      final b = blocks[i].box;
      final rect = Rect.fromLTRB(
        b.left * size.width,
        b.top * size.height,
        b.right * size.width,
        b.bottom * size.height,
      );
      final selected = i == selectedIndex;
      final fill = Paint()
        ..color = selected
            ? accentColor.withValues(alpha: 0.28)
            : accentColor.withValues(alpha: 0.09);
      final stroke = Paint()
        ..color = selected
            ? accentColor
            : accentColor.withValues(alpha: 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = selected ? 2.2 : 1.0;

      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(3));
      canvas.drawRRect(rrect, fill);
      canvas.drawRRect(rrect, stroke);
    }
  }

  @override
  bool shouldRepaint(covariant _OcrBlocksOverlayPainter oldDelegate) =>
      oldDelegate.blocks != blocks ||
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.accentColor != accentColor;
}
