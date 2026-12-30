import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../engine/image_pipeline.dart';
import '../l10n/app_strings.dart';
import '../models/scan_filter.dart';
import '../models/scan_quad.dart';
import '../widgets/quad_crop_overlay.dart';

/// Result returned from [CropScreen] to proceed to [EnhanceScreen] or direct composition.
class CropScreenResult {
  const CropScreenResult({
    required this.rawBytes,
    required this.deskewedOriginalBytes,
    required this.quad,
    required this.rotationQuarterTurns,
    required this.aspectLock,
    required this.width,
    required this.height,
  });

  final Uint8List rawBytes;
  final Uint8List deskewedOriginalBytes;
  final ScanQuad quad;
  final int rotationQuarterTurns;
  final AspectRatioLock aspectLock;
  final int width;
  final int height;
}

class CropScreen extends StatefulWidget {
  const CropScreen({
    super.key,
    required this.rawBytes,
    required this.strings,
    this.initialQuad,
    this.initialRotation = 0,
    this.initialAspectLock = AspectRatioLock.auto,
    this.confirmButtonLabel,
  });

  final Uint8List rawBytes;
  final AppStrings strings;
  final ScanQuad? initialQuad;
  final int initialRotation;
  final AspectRatioLock initialAspectLock;
  final String? confirmButtonLabel;

  @override
  State<CropScreen> createState() => _CropScreenState();
}

class _CropScreenState extends State<CropScreen> {
  late Uint8List _displayRawBytes;
  late ScanQuad _quad;
  late int _rotation;
  late AspectRatioLock _aspectLock;
  bool _detecting = false;
  bool _warping = false;

  @override
  void initState() {
    super.initState();
    _displayRawBytes = widget.rawBytes;
    _rotation = widget.initialRotation;
    _aspectLock = widget.initialAspectLock;
    _quad = widget.initialQuad ?? ScanQuad.defaultInset;
    _initImageAndDetect();
  }

  Future<void> _initImageAndDetect() async {
    setState(() => _detecting = true);
    try {
      var imgBytes = widget.rawBytes;
      if (_rotation % 4 != 0) {
        imgBytes = await ImagePipeline.rotateImage(imgBytes, _rotation);
      }
      ScanQuad quad = widget.initialQuad ??
          await ImagePipeline.detectDocumentQuad(
            imgBytes,
            preferCardRatio: _aspectLock == AspectRatioLock.idCard,
          );
      if (!mounted) return;
      setState(() {
        _displayRawBytes = imgBytes;
        _quad = quad;
      });
    } finally {
      if (mounted) setState(() => _detecting = false);
    }
  }

  Future<void> _runAutoDetect() async {
    setState(() => _detecting = true);
    try {
      final detected = await ImagePipeline.detectDocumentQuad(
        _displayRawBytes,
        preferCardRatio: _aspectLock == AspectRatioLock.idCard,
      );
      if (!mounted) return;
      setState(() => _quad = detected);
    } finally {
      if (mounted) setState(() => _detecting = false);
    }
  }

  Future<void> _rotateClockwise() async {
    if (_detecting || _warping) return;
    setState(() => _detecting = true);
    try {
      final rotatedBytes = await ImagePipeline.rotateImage(_displayRawBytes, 1);
      final rotatedQuad = _quad.rotateClockwise90();
      if (!mounted) return;
      setState(() {
        _rotation = (_rotation + 1) % 4;
        _displayRawBytes = rotatedBytes;
        _quad = rotatedQuad;
      });
    } finally {
      if (mounted) setState(() => _detecting = false);
    }
  }

  Future<void> _proceed() async {
    if (_warping) return;
    setState(() => _warping = true);
    try {
      final deskewed = await ImagePipeline.processScan(
        rawBytes: _displayRawBytes,
        quad: _quad,
        adjustments: ScanAdjustments(
          filter: ScanFilterType.original,
          aspectLock: _aspectLock,
        ),
        rotationQuarterTurns: 0,
        maxDimension: 1800,
        jpegQuality: 93,
      );
      if (!mounted) return;
      Navigator.of(context).pop(
        CropScreenResult(
          rawBytes: widget.rawBytes,
          deskewedOriginalBytes: deskewed.jpegBytes,
          quad: _quad,
          rotationQuarterTurns: _rotation,
          aspectLock: _aspectLock,
          width: deskewed.width,
          height: deskewed.height,
        ),
      );
    } finally {
      if (mounted) setState(() => _warping = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: const Color(0xFF0E1117),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0E1117),
        foregroundColor: Colors.white,
        title: Text(
          s.cropTitle,
          style: const TextStyle(color: Colors.white, fontSize: 18),
        ),
        actions: [
          PopupMenuButton<AspectRatioLock>(
            tooltip: s.aspectLabel(_aspectLock),
            icon: const Icon(Icons.aspect_ratio_rounded, color: Colors.white),
            onSelected: (lock) => setState(() => _aspectLock = lock),
            itemBuilder: (context) => AspectRatioLock.values
                .map(
                  (lock) => PopupMenuItem(
                    value: lock,
                    child: Row(
                      children: [
                        if (_aspectLock == lock)
                          Icon(Icons.check, size: 18, color: cs.primary)
                        else
                          const SizedBox(width: 18),
                        const SizedBox(width: 8),
                        Text(s.aspectLabel(lock)),
                      ],
                    ),
                  ),
                )
                .toList(),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Row(
              children: [
                const Icon(Icons.touch_app_outlined,
                    size: 15, color: Colors.white60),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    s.cropHint,
                    style: const TextStyle(fontSize: 12.5, color: Colors.white70),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.white12,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    s.aspectLabel(_aspectLock),
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: QuadCropOverlay(
                    imageBytes: _displayRawBytes,
                    quad: _quad,
                    onChanged: (q) => setState(() => _quad = q),
                  ),
                ),
                if (_detecting || _warping)
                  Positioned.fill(
                    child: Container(
                      color: Colors.black45,
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CircularProgressIndicator(color: Colors.white),
                            const SizedBox(height: 12),
                            Text(
                              s.processing,
                              style: const TextStyle(color: Colors.white),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              decoration: const BoxDecoration(
                color: Color(0xFF161B22),
                border: Border(top: BorderSide(color: Color(0xFF2B3442))),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _ToolButton(
                        icon: Icons.auto_fix_high_rounded,
                        label: s.autoDetect,
                        onTap: _detecting ? null : _runAutoDetect,
                      ),
                      _ToolButton(
                        key: const Key('crop_card_snap_btn'),
                        icon: Icons.credit_card_rounded,
                        label: s.cardDetect,
                        highlighted: _aspectLock == AspectRatioLock.idCard,
                        onTap: _detecting
                            ? null
                            : () async {
                                setState(
                                  () => _aspectLock = AspectRatioLock.idCard,
                                );
                                await _runAutoDetect();
                              },
                      ),
                      _ToolButton(
                        icon: Icons.crop_free_rounded,
                        label: s.fullFrame,
                        onTap: () => setState(() => _quad = ScanQuad.full),
                      ),
                      _ToolButton(
                        icon: Icons.rotate_right_rounded,
                        label: s.rotate90,
                        onTap: _detecting ? null : _rotateClockwise,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      key: const Key('crop_confirm_button'),
                      onPressed: _warping ? null : _proceed,
                      icon: const Icon(Icons.arrow_forward_rounded),
                      label: Text(widget.confirmButtonLabel ?? s.nextStep),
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

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.highlighted = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final fg = highlighted ? const Color(0xFF2DD4BF) : Colors.white;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: fg, size: 22),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                color: highlighted ? fg : Colors.white70,
                fontSize: 11.5,
                fontWeight: highlighted ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
