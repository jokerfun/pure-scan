import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../engine/docx_generator.dart';
import '../engine/export_engine.dart';
import '../engine/watermark_painter.dart';
import '../models/ocr_result.dart';
import '../models/scan_document.dart';
import '../models/watermark_config.dart';
import '../services/file_exporter.dart';
import '../services/ocr_service.dart';
import '../state/app_controller.dart';
import 'watermark_studio_screen.dart';

/// Bottom sheet export studio supporting PDF, Word (.docx), Plain Text (.txt),
/// Long Stitched Image, JPG, and PNG, with transparent watermark status indicator.
Future<void> showExportSheet({
  required BuildContext context,
  required ScanDocument document,
  required AppController controller,
  ExportFormat initialFormat = ExportFormat.pdf,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => _ExportSheetBody(
      initialDocument: document,
      controller: controller,
      initialFormat: initialFormat,
    ),
  );
}

class _ExportSheetBody extends StatefulWidget {
  const _ExportSheetBody({
    required this.initialDocument,
    required this.controller,
    required this.initialFormat,
  });

  final ScanDocument initialDocument;
  final AppController controller;
  final ExportFormat initialFormat;

  @override
  State<_ExportSheetBody> createState() => _ExportSheetBodyState();
}

class _ExportSheetBodyState extends State<_ExportSheetBody> {
  late ScanDocument _doc;
  late ExportOptions _options;
  bool _exporting = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _doc = widget.initialDocument;
    _options = ExportOptions(format: widget.initialFormat);
  }

  Future<void> _editWatermark() async {
    final cover = _doc.coverPage;
    if (cover == null) return;
    final updated = await Navigator.of(context).push<WatermarkConfig>(
      MaterialPageRoute(
        builder: (_) => WatermarkStudioScreen(
          previewImageBytes: cover.processedBytes,
          initialConfig: _doc.watermark,
          controller: widget.controller,
        ),
      ),
    );
    if (updated != null && mounted) {
      final newDoc = _doc.copyWith(watermark: updated);
      await widget.controller.updateDocument(newDoc);
      setState(() => _doc = newDoc);
    }
  }

  Future<List<ScanPage>> _ensurePagesOcr() async {
    final s = widget.controller.strings;
    final pages = List<ScanPage>.from(_doc.pages);
    var updatedAny = false;
    for (var i = 0; i < pages.length; i++) {
      if (pages[i].ocrResult != null) continue;
      if (mounted) {
        setState(() {
          _statusMessage = s.ocrBatchProgress(i + 1, pages.length);
        });
      }
      try {
        final raw = await OcrService.recognizePage(pages[i].processedBytes);
        final clean = OcrLayoutAnalyzer.toCleanPlainText(raw);
        pages[i] = pages[i].copyWith(
          ocrResult: raw.copyWith(
            fullText: clean.isNotEmpty ? clean : raw.fullText,
            recognizedAt: DateTime.now(),
          ),
        );
        updatedAny = true;
      } on OcrUnavailableException {
        if (_options.format == ExportFormat.txt && !_doc.hasOcrText) {
          rethrow;
        }
      }
    }
    if (updatedAny) {
      final newDoc = _doc.copyWith(pages: pages);
      await widget.controller.updateDocument(newDoc);
      if (mounted) {
        setState(() => _doc = newDoc);
      }
    }
    return pages;
  }

  Future<void> _runExport({required bool share}) async {
    if (_exporting || _doc.pages.isEmpty) return;
    setState(() {
      _exporting = true;
      _statusMessage = null;
    });
    final s = widget.controller.strings;

    try {
      final baseName = _doc.title.trim().isEmpty ? 'LocalScan' : _doc.title.trim();
      final items = <ExportedFileItem>[];

      if (_options.format == ExportFormat.docx ||
          _options.format == ExportFormat.txt) {
        final pages = await _ensurePagesOcr();
        final docxInputs = <DocxPageInput>[];
        for (final p in pages) {
          Uint8List? imgBytes;
          if (_options.format == ExportFormat.docx &&
              (_options.docxMode == DocxExportMode.imageAndText ||
                  !p.hasOcrText)) {
            imgBytes = _doc.watermark.isActive
                ? await WatermarkCanvasRenderer.renderWatermarkedImageBytes(
                    p.processedBytes,
                    _doc.watermark,
                    jpegQuality: _options.jpegQuality,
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

        if (_options.format == ExportFormat.docx) {
          final docxBytes = DocxGenerator.buildDocx(
            pages: docxInputs,
            mode: _options.docxMode,
            documentTitle: baseName,
            includePageHeaders: pages.length > 1,
          );
          items.add(
            ExportedFileItem(
              filename: '$baseName.docx',
              bytes: docxBytes,
              mimeType:
                  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
            ),
          );
        } else {
          final txtBytes = DocxGenerator.buildPlainTextBytes(pages: docxInputs);
          items.add(
            ExportedFileItem(
              filename: '$baseName.txt',
              bytes: txtBytes,
              mimeType: 'text/plain',
            ),
          );
        }
      } else {
        // 1. Apply user's custom watermark if enabled; otherwise keep 100% untouched.
        final renderedPages = <Uint8List>[];
        for (final page in _doc.pages) {
          if (_doc.watermark.isActive) {
            final marked =
                await WatermarkCanvasRenderer.renderWatermarkedImageBytes(
              page.processedBytes,
              _doc.watermark,
              jpegQuality: _options.jpegQuality,
              asPng: _options.format == ExportFormat.png,
            );
            renderedPages.add(marked);
          } else if (_options.format == ExportFormat.png) {
            renderedPages.add(
              await ExportEngine.reencodeImage(
                page.processedBytes,
                asPng: true,
              ),
            );
          } else {
            renderedPages.add(page.processedBytes);
          }
        }

        switch (_options.format) {
          case ExportFormat.pdf:
            final pdfBytes = await ExportEngine.buildPdf(
              pageImages: renderedPages,
              options: _options,
              documentTitle: baseName,
            );
            items.add(
              ExportedFileItem(
                filename: '$baseName.pdf',
                bytes: pdfBytes,
                mimeType: 'application/pdf',
              ),
            );
            break;
          case ExportFormat.longImage:
            final longBytes = await ExportEngine.stitchLongImage(
              renderedPages,
              jpegQuality: _options.jpegQuality,
            );
            items.add(
              ExportedFileItem(
                filename: '${baseName}_long.jpg',
                bytes: longBytes,
                mimeType: 'image/jpeg',
              ),
            );
            break;
          case ExportFormat.jpg:
            for (var i = 0; i < renderedPages.length; i++) {
              final suffix = renderedPages.length > 1 ? '_p${i + 1}' : '';
              items.add(
                ExportedFileItem(
                  filename: '$baseName$suffix.jpg',
                  bytes: renderedPages[i],
                  mimeType: 'image/jpeg',
                ),
              );
            }
            break;
          case ExportFormat.png:
            for (var i = 0; i < renderedPages.length; i++) {
              final suffix = renderedPages.length > 1 ? '_p${i + 1}' : '';
              items.add(
                ExportedFileItem(
                  filename: '$baseName$suffix.png',
                  bytes: renderedPages[i],
                  mimeType: 'image/png',
                ),
              );
            }
            break;
          case ExportFormat.docx:
          case ExportFormat.txt:
            break;
        }
      }

      final result = await exportFiles(
        files: items,
        openShareSheet: share,
        shareSubject: baseName,
      );

      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.success
                ? s.exportSuccess(items.map((e) => e.filename).join(', '))
                : (result.errorMessage ?? s.exportFailed),
          ),
        ),
      );
    } on OcrUnavailableException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.ocrUnavailableWeb)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${s.exportFailed}: $e')),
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

  @override
  Widget build(BuildContext context) {
    final s = widget.controller.strings;
    final cs = Theme.of(context).colorScheme;
    final hasMark = _doc.watermark.isActive;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        18,
        0,
        18,
        MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  s.exportTitle,
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                Text(
                  s.pagesCount(_doc.pageCount),
                  style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Transparent Watermark Status Banner
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: hasMark
                    ? const Color(0xFFDC2626).withValues(alpha: 0.08)
                    : cs.primary.withValues(alpha: 0.09),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: hasMark
                      ? const Color(0xFFDC2626).withValues(alpha: 0.3)
                      : cs.primary.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    hasMark
                        ? Icons.branding_watermark_rounded
                        : Icons.verified_user_outlined,
                    size: 19,
                    color: hasMark ? const Color(0xFFDC2626) : cs.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      hasMark
                          ? s.watermarkStatusCustom(_doc.watermark.effectiveText())
                          : s.watermarkStatusClean,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: hasMark ? const Color(0xFFDC2626) : cs.primary,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _editWatermark,
                    child: Text(s.editWatermarkInline),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // Format choices
            Text(
              s.exportFormat,
              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ChoiceChip(
                  key: const Key('export_format_pdf'),
                  selected: _options.format == ExportFormat.pdf,
                  avatar: const Icon(Icons.picture_as_pdf_outlined, size: 17),
                  label: Text(s.formatPdf),
                  onSelected: (_) => setState(
                    () => _options = _options.copyWith(format: ExportFormat.pdf),
                  ),
                ),
                ChoiceChip(
                  key: const Key('export_format_docx'),
                  selected: _options.format == ExportFormat.docx,
                  avatar: const Icon(Icons.article_outlined, size: 17),
                  label: Text(s.formatDocx),
                  onSelected: (_) => setState(
                    () => _options = _options.copyWith(format: ExportFormat.docx),
                  ),
                ),
                ChoiceChip(
                  key: const Key('export_format_txt'),
                  selected: _options.format == ExportFormat.txt,
                  avatar: const Icon(Icons.notes_rounded, size: 17),
                  label: Text(s.formatTxt),
                  onSelected: (_) => setState(
                    () => _options = _options.copyWith(format: ExportFormat.txt),
                  ),
                ),
                ChoiceChip(
                  key: const Key('export_format_longImage'),
                  selected: _options.format == ExportFormat.longImage,
                  avatar: const Icon(Icons.view_day_outlined, size: 17),
                  label: Text(s.formatLongImg),
                  onSelected: (_) => setState(
                    () => _options =
                        _options.copyWith(format: ExportFormat.longImage),
                  ),
                ),
                ChoiceChip(
                  key: const Key('export_format_jpg'),
                  selected: _options.format == ExportFormat.jpg,
                  avatar: const Icon(Icons.image_outlined, size: 17),
                  label: Text(s.formatJpg),
                  onSelected: (_) => setState(
                    () => _options = _options.copyWith(format: ExportFormat.jpg),
                  ),
                ),
                ChoiceChip(
                  key: const Key('export_format_png'),
                  selected: _options.format == ExportFormat.png,
                  avatar: const Icon(Icons.high_quality_outlined, size: 17),
                  label: Text(s.formatPng),
                  onSelected: (_) => setState(
                    () => _options = _options.copyWith(format: ExportFormat.png),
                  ),
                ),
              ],
            ),

            if (_options.format == ExportFormat.docx) ...[
              const SizedBox(height: 14),
              Text(
                s.docxModeLabel,
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    key: const Key('export_docx_editable'),
                    selected: _options.docxMode == DocxExportMode.editableLayout,
                    label: Text(s.docxModeEditable),
                    onSelected: (_) => setState(
                      () => _options = _options.copyWith(
                        docxMode: DocxExportMode.editableLayout,
                      ),
                    ),
                  ),
                  ChoiceChip(
                    key: const Key('export_docx_image_text'),
                    selected: _options.docxMode == DocxExportMode.imageAndText,
                    label: Text(s.docxModeImageText),
                    onSelected: (_) => setState(
                      () => _options = _options.copyWith(
                        docxMode: DocxExportMode.imageAndText,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                _options.docxMode == DocxExportMode.editableLayout
                    ? s.docxModeEditableDesc
                    : s.docxModeImageTextDesc,
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
            ],

            if (_options.format == ExportFormat.pdf) ...[
              const SizedBox(height: 14),
              Text(
                s.pdfSize,
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    selected: _options.pdfPageSize == PdfPageSizeOption.a4,
                    label: const Text('A4'),
                    onSelected: (_) => setState(
                      () => _options =
                          _options.copyWith(pdfPageSize: PdfPageSizeOption.a4),
                    ),
                  ),
                  ChoiceChip(
                    selected: _options.pdfPageSize == PdfPageSizeOption.letter,
                    label: const Text('Letter'),
                    onSelected: (_) => setState(
                      () => _options = _options.copyWith(
                        pdfPageSize: PdfPageSizeOption.letter,
                      ),
                    ),
                  ),
                  ChoiceChip(
                    selected:
                        _options.pdfPageSize == PdfPageSizeOption.fitImage,
                    label: Text(s.isZh ? '原图尺寸' : 'Fit Image'),
                    onSelected: (_) => setState(
                      () => _options = _options.copyWith(
                        pdfPageSize: PdfPageSizeOption.fitImage,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                s.pdfMargin,
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    selected: _options.marginPt == 0,
                    label: Text(s.marginNone),
                    onSelected: (_) => setState(
                      () => _options = _options.copyWith(marginPt: 0),
                    ),
                  ),
                  ChoiceChip(
                    selected: _options.marginPt == 16,
                    label: Text(s.marginSmall),
                    onSelected: (_) => setState(
                      () => _options = _options.copyWith(marginPt: 16),
                    ),
                  ),
                  ChoiceChip(
                    selected: _options.marginPt == 36,
                    label: Text(s.marginStandard),
                    onSelected: (_) => setState(
                      () => _options = _options.copyWith(marginPt: 36),
                    ),
                  ),
                ],
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _options.includePageNumbers,
                onChanged: (v) => setState(
                  () => _options = _options.copyWith(includePageNumbers: v),
                ),
                title: Text(s.pageNumbers, style: const TextStyle(fontSize: 14)),
              ),
            ],

            if (_options.format == ExportFormat.pdf ||
                _options.format == ExportFormat.longImage ||
                _options.format == ExportFormat.jpg ||
                (_options.format == ExportFormat.docx &&
                    _options.docxMode == DocxExportMode.imageAndText)) ...[
              const SizedBox(height: 8),
              Text(
                s.imageQuality,
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    selected: _options.jpegQuality == 80,
                    label: Text(s.qualityStandard),
                    onSelected: (_) => setState(
                      () => _options = _options.copyWith(jpegQuality: 80),
                    ),
                  ),
                  ChoiceChip(
                    selected: _options.jpegQuality == 90,
                    label: Text(s.qualityHigh),
                    onSelected: (_) => setState(
                      () => _options = _options.copyWith(jpegQuality: 90),
                    ),
                  ),
                  ChoiceChip(
                    selected: _options.jpegQuality == 96,
                    label: Text(s.qualityMax),
                    onSelected: (_) => setState(
                      () => _options = _options.copyWith(jpegQuality: 96),
                    ),
                  ),
                ],
              ),
            ],

            const SizedBox(height: 18),

            if (_exporting)
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(),
                      if (_statusMessage != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          _statusMessage!,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: cs.primary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              )
            else
              Row(
                children: [
                  if (!kIsWeb) ...[
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => _runExport(share: false),
                        child: Text(s.saveLocalOnlyBtn),
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      key: const Key('export_confirm_btn'),
                      onPressed: () => _runExport(share: true),
                      icon: const Icon(Icons.ios_share_rounded),
                      label: Text(s.exportAndShareBtn),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
