import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../engine/image_pipeline.dart';
import '../l10n/app_strings.dart';
import '../models/scan_filter.dart';
import '../models/watermark_config.dart';
import '../state/app_controller.dart';
import '../widgets/filter_pill.dart';
import '../widgets/watermark_preview_overlay.dart';
import 'watermark_studio_screen.dart';

class EnhanceScreenResult {
  const EnhanceScreenResult({
    required this.processedBytes,
    required this.adjustments,
    required this.watermark,
    required this.width,
    required this.height,
  });

  final Uint8List processedBytes;
  final ScanAdjustments adjustments;
  final WatermarkConfig watermark;
  final int width;
  final int height;
}

class EnhanceScreen extends StatefulWidget {
  const EnhanceScreen({
    super.key,
    required this.deskewedOriginalBytes,
    required this.controller,
    this.initialAdjustments = const ScanAdjustments(),
    this.initialWatermark = const WatermarkConfig.none(),
    this.allowWatermarkConfig = true,
  });

  final Uint8List deskewedOriginalBytes;
  final AppController controller;
  final ScanAdjustments initialAdjustments;
  final WatermarkConfig initialWatermark;
  final bool allowWatermarkConfig;

  @override
  State<EnhanceScreen> createState() => _EnhanceScreenState();
}

class _EnhanceScreenState extends State<EnhanceScreen> {
  late ScanAdjustments _adjustments;
  late WatermarkConfig _watermark;
  late Uint8List _previewBytes;
  int _width = 0;
  int _height = 0;
  bool _processing = false;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _adjustments = widget.initialAdjustments;
    _watermark = widget.initialWatermark;
    _previewBytes = widget.deskewedOriginalBytes;
    _applyCurrentAdjustments();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _applyCurrentAdjustments() async {
    setState(() => _processing = true);
    try {
      final result = await ImagePipeline.applyFilterOnly(
        deskewedBytes: widget.deskewedOriginalBytes,
        adjustments: _adjustments,
        jpegQuality: 90,
      );
      if (!mounted) return;
      setState(() {
        _previewBytes = result.jpegBytes;
        _width = result.width;
        _height = result.height;
      });
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  void _scheduleApply() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 160), _applyCurrentAdjustments);
  }

  Future<void> _openWatermarkStudio() async {
    final updated = await Navigator.of(context).push<WatermarkConfig>(
      MaterialPageRoute(
        builder: (_) => WatermarkStudioScreen(
          previewImageBytes: _previewBytes,
          initialConfig: _watermark,
          controller: widget.controller,
        ),
      ),
    );
    if (updated != null && mounted) {
      setState(() => _watermark = updated);
    }
  }

  void _save() {
    Navigator.of(context).pop(
      EnhanceScreenResult(
        processedBytes: _previewBytes,
        adjustments: _adjustments,
        watermark: _watermark,
        width: _width,
        height: _height,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final AppStrings s = widget.controller.strings;
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(s.enhanceTitle),
        actions: [
          if (widget.allowWatermarkConfig)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: TextButton.icon(
                key: const Key('enhance_watermark_button'),
                onPressed: _openWatermarkStudio,
                icon: Icon(
                  _watermark.isActive
                      ? Icons.branding_watermark_rounded
                      : Icons.branding_watermark_outlined,
                  size: 18,
                  color: _watermark.isActive
                      ? const Color(0xFFDC2626)
                      : cs.primary,
                ),
                label: Text(
                  _watermark.isActive
                      ? s.watermarkOnBadge
                      : s.customWatermarkBtn,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: _watermark.isActive
                        ? const Color(0xFFDC2626)
                        : cs.primary,
                  ),
                ),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          // Live WYSIWYG page preview
          Expanded(
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              color: cs.surfaceContainer,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  InteractiveViewer(
                    minScale: 1.0,
                    maxScale: 3.5,
                    child: WatermarkedPageView(
                      imageBytes: _previewBytes,
                      watermark: _watermark,
                    ),
                  ),
                  if (_processing)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              s.processing,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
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

          // Filter selector + manual fine sliders
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              decoration: BoxDecoration(
                color: cs.surface,
                border: Border(top: BorderSide(color: cs.outlineVariant)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: 40,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: ScanFilterType.values.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, index) {
                        final filter = ScanFilterType.values[index];
                        final selected = _adjustments.filter == filter;
                        return FilterPill(
                          key: Key('filter_chip_${filter.name}'),
                          selected: selected,
                          showCheckmark: true,
                          label: s.filterLabel(filter),
                          onTap: () {
                            setState(() {
                              _adjustments =
                                  _adjustments.copyWith(filter: filter);
                            });
                            _applyCurrentAdjustments();
                          },
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      SizedBox(
                        width: 56,
                        child: Text(
                          s.brightness,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          value: _adjustments.brightness,
                          min: -0.3,
                          max: 0.3,
                          onChanged: (v) {
                            setState(() {
                              _adjustments =
                                  _adjustments.copyWith(brightness: v);
                            });
                            _scheduleApply();
                          },
                        ),
                      ),
                      SizedBox(
                        width: 44,
                        child: Text(
                          '${(_adjustments.brightness * 100).round()}',
                          textAlign: TextAlign.right,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      SizedBox(
                        width: 56,
                        child: Text(
                          s.contrast,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          value: _adjustments.contrast,
                          min: 0.65,
                          max: 1.55,
                          onChanged: (v) {
                            setState(() {
                              _adjustments =
                                  _adjustments.copyWith(contrast: v);
                            });
                            _scheduleApply();
                          },
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          setState(() {
                            _adjustments = _adjustments.copyWith(
                              brightness: 0.0,
                              contrast: 1.0,
                            );
                          });
                          _applyCurrentAdjustments();
                        },
                        child: Text(s.resetAdjust, style: const TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      key: const Key('enhance_save_button'),
                      onPressed: _processing ? null : _save,
                      icon: const Icon(Icons.check_rounded),
                      label: Text(s.saveScan),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
