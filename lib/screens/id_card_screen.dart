import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import '../engine/id_card_composer.dart';
import '../engine/image_pipeline.dart';
import '../models/scan_document.dart';
import '../models/scan_filter.dart';
import '../models/scan_quad.dart';
import '../models/watermark_config.dart';
import '../services/sample_generator.dart';
import '../state/app_controller.dart';
import 'crop_screen.dart';
import 'document_detail_screen.dart';

const _uuid = Uuid();

/// Dedicated wizard that scans Front & Back of an ID card / certificate and
/// composes them at true 1:1 physical ratio (85.6x54mm) onto an A4 sheet.
class IdCardComboScreen extends StatefulWidget {
  const IdCardComboScreen({
    super.key,
    required this.controller,
  });

  final AppController controller;

  @override
  State<IdCardComboScreen> createState() => _IdCardComboScreenState();
}

class _IdCardComboScreenState extends State<IdCardComboScreen> {
  final ImagePicker _picker = ImagePicker();
  Uint8List? _frontBytes;
  Uint8List? _backBytes;
  bool _showCutGuides = true;
  bool _busy = false;

  Future<void> _captureSide({required bool isFront}) async {
    final s = widget.controller.strings;
    final src = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: Text(s.quickCamera),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: Text(s.quickGallery),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (src == null || !mounted) return;

    final file = await _picker.pickImage(source: src);
    if (file == null || !mounted) return;
    final raw = await ImagePipeline.normalizeInputImage(await file.readAsBytes());
    if (!mounted) return;

    final cropRes = await Navigator.of(context).push<CropScreenResult>(
      MaterialPageRoute(
        builder: (_) => CropScreen(
          rawBytes: raw,
          strings: s,
          initialAspectLock: AspectRatioLock.idCard,
          confirmButtonLabel: s.confirm,
        ),
      ),
    );
    if (cropRes == null || !mounted) return;

    final enhanced = await ImagePipeline.applyFilterOnly(
      deskewedBytes: cropRes.deskewedOriginalBytes,
      adjustments: const ScanAdjustments(
        filter: ScanFilterType.smartEnhance,
        aspectLock: AspectRatioLock.idCard,
      ),
      jpegQuality: 92,
    );
    if (!mounted) return;
    setState(() {
      if (isFront) {
        _frontBytes = enhanced.jpegBytes;
      } else {
        _backBytes = enhanced.jpegBytes;
      }
    });
  }

  Future<void> _loadSampleIdCards() async {
    setState(() => _busy = true);
    try {
      final pair = await SampleScanGenerator.generateIdCardSamples();
      // Auto-detect & deskew both sample cards cleanly with our real CV engine!
      final frontQuad = await ImagePipeline.detectDocumentQuad(
        pair.front,
        preferCardRatio: true,
      );
      final backQuad = await ImagePipeline.detectDocumentQuad(
        pair.back,
        preferCardRatio: true,
      );

      final frontProc = await ImagePipeline.processScan(
        rawBytes: pair.front,
        quad: frontQuad,
        adjustments: const ScanAdjustments(
          filter: ScanFilterType.smartEnhance,
          aspectLock: AspectRatioLock.idCard,
        ),
        maxDimension: 1200,
      );
      final backProc = await ImagePipeline.processScan(
        rawBytes: pair.back,
        quad: backQuad,
        adjustments: const ScanAdjustments(
          filter: ScanFilterType.smartEnhance,
          aspectLock: AspectRatioLock.idCard,
        ),
        maxDimension: 1200,
      );

      if (!mounted) return;
      setState(() {
        _frontBytes = frontProc.jpegBytes;
        _backBytes = backProc.jpegBytes;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _composeAndSave() async {
    if (_frontBytes == null || _backBytes == null || _busy) return;
    setState(() => _busy = true);
    try {
      final sheetBytes = await IdCardComposer.composeA4Sheet(
        frontBytes: _frontBytes!,
        backBytes: _backBytes!,
        showCutGuides: _showCutGuides,
      );

      final page = ScanPage(
        id: _uuid.v4(),
        createdAt: DateTime.now(),
        rawBytes: sheetBytes,
        processedBytes: sheetBytes,
        quad: ScanQuad.full,
        adjustments: const ScanAdjustments(
          filter: ScanFilterType.original,
          aspectLock: AspectRatioLock.a4Portrait,
        ),
        width: IdCardComposer.a4Width,
        height: IdCardComposer.a4Height,
      );

      // Default watermark stays strictly OFF — user can tap Watermark in Detail screen!
      final doc = await widget.controller.createDocument(
        pages: [page],
        isIdCard: true,
        folder: 'id_card',
        watermark: const WatermarkConfig.none(),
      );

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => DocumentDetailScreen(
            documentId: doc.id,
            controller: widget.controller,
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.controller.strings;
    final cs = Theme.of(context).colorScheme;
    final ready = _frontBytes != null && _backBytes != null;

    return Scaffold(
      appBar: AppBar(
        title: Text(s.idCardTitle),
        actions: [
          TextButton.icon(
            key: const Key('id_card_load_sample_btn'),
            onPressed: _busy ? null : _loadSampleIdCards,
            icon: const Icon(Icons.auto_awesome_outlined, size: 17),
            label: Text(s.loadSampleId, style: const TextStyle(fontSize: 12.5)),
          ),
        ],
      ),
      body: Stack(
        children: [
          ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: cs.primary.withValues(alpha: 0.2)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.badge_outlined, color: cs.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        s.idCardSubtitle,
                        style: TextStyle(fontSize: 13, color: cs.onSurface),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              _IdSideCard(
                label: s.frontSide,
                placeholderHint: s.tapToCapture,
                imageBytes: _frontBytes,
                onTap: () => _captureSide(isFront: true),
              ),
              const SizedBox(height: 14),
              _IdSideCard(
                label: s.backSide,
                placeholderHint: s.tapToCapture,
                imageBytes: _backBytes,
                onTap: () => _captureSide(isFront: false),
              ),
              const SizedBox(height: 14),
              Card(
                child: SwitchListTile(
                  value: _showCutGuides,
                  onChanged: (v) => setState(() => _showCutGuides = v),
                  title: Text(s.cutGuides, style: const TextStyle(fontSize: 14)),
                ),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const Key('id_card_compose_btn'),
                  onPressed: ready && !_busy ? _composeAndSave : null,
                  icon: const Icon(Icons.layers_rounded),
                  label: Text(s.composeA4),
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
    );
  }
}

class _IdSideCard extends StatelessWidget {
  const _IdSideCard({
    required this.label,
    required this.placeholderHint,
    required this.imageBytes,
    required this.onTap,
  });

  final String label;
  final String placeholderHint;
  final Uint8List? imageBytes;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  if (imageBytes != null)
                    Icon(Icons.check_circle_rounded, color: cs.primary, size: 20),
                ],
              ),
              const SizedBox(height: 10),
              AspectRatio(
                aspectRatio: 85.6 / 54.0,
                child: Container(
                  decoration: BoxDecoration(
                    color: cs.surfaceContainer,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: cs.outlineVariant),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: imageBytes != null
                      ? Image.memory(imageBytes!, fit: BoxFit.cover)
                      : Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.add_a_photo_outlined,
                              size: 32,
                              color: cs.primary,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              placeholderHint,
                              style: TextStyle(
                                color: cs.onSurfaceVariant,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
