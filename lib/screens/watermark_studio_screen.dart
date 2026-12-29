import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/watermark_config.dart';
import '../state/app_controller.dart';
import '../widgets/filter_pill.dart';
import '../widgets/watermark_preview_overlay.dart';

/// Full-featured Custom Watermark Studio.
///
/// Watermark is OFF by default across the app; users can optionally compose
/// CJK/Latin anti-misuse watermarks with live WYSIWYG preview and reusable presets.
class WatermarkStudioScreen extends StatefulWidget {
  const WatermarkStudioScreen({
    super.key,
    required this.previewImageBytes,
    required this.initialConfig,
    required this.controller,
  });

  final Uint8List previewImageBytes;
  final WatermarkConfig initialConfig;
  final AppController controller;

  @override
  State<WatermarkStudioScreen> createState() => _WatermarkStudioScreenState();
}

class _WatermarkStudioScreenState extends State<WatermarkStudioScreen> {
  late WatermarkConfig _config;
  late TextEditingController _textController;

  static const List<int> _palette = [
    0xFF334155, // Classic Slate
    0xFFDC2626, // Warning Red
    0xFF1D4ED8, // Official Blue
    0xFF0F766E, // Deep Teal
    0xFF111827, // Deep Black
    0xFF6B7280, // Neutral Gray
  ];

  @override
  void initState() {
    super.initState();
    _config = widget.initialConfig;
    _textController = TextEditingController(text: _config.text);
  }

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  void _applyPreset(WatermarkPreset preset) {
    setState(() {
      _config = preset.config.copyWith(enabled: true);
      _textController.text = _config.text;
    });
  }

  Future<void> _saveCurrentAsPreset() async {
    final s = widget.controller.strings;
    if (_config.text.trim().isEmpty) return;

    final nameCtrl = TextEditingController(
      text: _config.text.trim().length > 10
          ? _config.text.trim().substring(0, 10)
          : _config.text.trim(),
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.saveAsPreset),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: InputDecoration(
            hintText: s.isZh ? '输入模板名称，例如：银行开户' : 'Template name',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(s.confirm),
          ),
        ],
      ),
    );

    if (confirmed == true && nameCtrl.text.trim().isNotEmpty) {
      await widget.controller.saveCustomPreset(
        name: nameCtrl.text.trim(),
        config: _config,
      );
      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              s.isZh ? '已保存为我的自定义水印模板' : 'Saved to your watermark presets',
            ),
          ),
        );
      }
    }
    nameCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.controller.strings;
    final cs = Theme.of(context).colorScheme;
    final presets = widget.controller.allWatermarkPresets;

    return Scaffold(
      appBar: AppBar(
        title: Text(s.watermarkStudioTitle),
        actions: [
          TextButton(
            key: const Key('watermark_apply_top_btn'),
            onPressed: () => Navigator.of(context).pop(_config),
            child: Text(
              s.confirm,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // Live WYSIWYG Preview Area
          Container(
            height: 230,
            width: double.infinity,
            color: cs.surfaceContainer,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Center(
              child: WatermarkedPageView(
                imageBytes: widget.previewImageBytes,
                watermark: _config,
                borderRadius: 8,
              ),
            ),
          ),

          // Scrollable Controls
          Expanded(
            child: ListView(
              key: const Key('watermark_controls_list'),
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
              children: [
                // Master Switch Card
                Card(
                  child: SwitchListTile(
                    key: const Key('watermark_enable_switch'),
                    value: _config.enabled,
                    onChanged: (enabled) {
                      setState(() {
                        var nextText = _config.text;
                        if (enabled && nextText.trim().isEmpty) {
                          nextText = s.isZh
                              ? '仅供办理业务使用 · 他用无效'
                              : 'FOR VERIFICATION ONLY · DO NOT COPY';
                          _textController.text = nextText;
                        }
                        _config = _config.copyWith(
                          enabled: enabled,
                          text: nextText,
                        );
                      });
                    },
                    title: Text(
                      s.watermarkEnableLabel,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      s.watermarkDefaultOffNote,
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                    ),
                  ),
                ),

                const SizedBox(height: 14),

                // Quick Presets Row
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      s.watermarkPresets,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (_config.enabled && _config.text.trim().isNotEmpty)
                      TextButton.icon(
                        key: const Key('save_watermark_preset_btn'),
                        onPressed: _saveCurrentAsPreset,
                        icon: const Icon(Icons.bookmark_add_outlined, size: 17),
                        label: Text(s.saveAsPreset, style: const TextStyle(fontSize: 12.5)),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                SizedBox(
                  height: 40,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: presets.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (context, index) {
                      final preset = presets[index];
                      return FilterPill(
                        key: Key('watermark_preset_${preset.id}'),
                        icon: preset.isBuiltIn
                            ? Icons.shield_outlined
                            : Icons.star_rounded,
                        iconColor: Color(preset.config.colorValue),
                        label: preset.name,
                        onTap: () => _applyPreset(preset),
                      );
                    },
                  ),
                ),

                if (_config.enabled) ...[
                  const SizedBox(height: 16),

                  // Custom text input
                  TextField(
                    key: const Key('watermark_text_field'),
                    controller: _textController,
                    maxLength: 60,
                    decoration: InputDecoration(
                      labelText: s.watermarkTextLabel,
                      hintText: s.watermarkTextHint,
                      suffixIcon: _textController.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 18),
                              onPressed: () {
                                _textController.clear();
                                setState(
                                  () => _config = _config.copyWith(text: ''),
                                );
                              },
                            )
                          : null,
                    ),
                    onChanged: (val) =>
                        setState(() => _config = _config.copyWith(text: val)),
                  ),

                  const SizedBox(height: 8),

                  // Date & Anti-Tamper switches
                  Card(
                    child: Column(
                      children: [
                        SwitchListTile(
                          dense: true,
                          value: _config.includeDate,
                          onChanged: (v) => setState(
                            () => _config = _config.copyWith(includeDate: v),
                          ),
                          title: Text(s.watermarkIncludeDate),
                        ),
                        if (_config.mode == WatermarkMode.tiled) ...[
                          const Divider(height: 1),
                          SwitchListTile(
                            dense: true,
                            value: _config.antiTamperJitter,
                            onChanged: (v) => setState(
                              () => _config =
                                  _config.copyWith(antiTamperJitter: v),
                            ),
                            title: Text(s.watermarkAntiTamper),
                            subtitle: Text(
                              s.watermarkAntiTamperDesc,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),

                  const SizedBox(height: 16),

                  // Layout mode
                  Text(
                    s.layoutMode,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: WatermarkMode.values.map((mode) {
                      return ChoiceChip(
                        key: Key('watermark_mode_${mode.name}'),
                        selected: _config.mode == mode,
                        label: Text(s.watermarkModeLabel(mode)),
                        onSelected: (_) => setState(
                          () => _config = _config.copyWith(mode: mode),
                        ),
                      );
                    }).toList(),
                  ),

                  if (_config.mode == WatermarkMode.corner) ...[
                    const SizedBox(height: 12),
                    Text(
                      s.cornerPositionLabel,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      children: WatermarkCorner.values.map((corner) {
                        return ChoiceChip(
                          selected: _config.corner == corner,
                          label: Text(s.cornerLabel(corner)),
                          onSelected: (_) => setState(
                            () => _config = _config.copyWith(corner: corner),
                          ),
                        );
                      }).toList(),
                    ),
                  ],

                  const SizedBox(height: 16),

                  // Color swatches
                  Text(
                    s.colorLabel,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: _palette.map((colorVal) {
                      final selected = _config.colorValue == colorVal;
                      return Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: GestureDetector(
                          onTap: () => setState(
                            () => _config = _config.copyWith(
                              colorValue: colorVal,
                            ),
                          ),
                          child: Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              color: Color(colorVal),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: selected ? cs.primary : cs.outlineVariant,
                                width: selected ? 3 : 1.5,
                              ),
                            ),
                            child: selected
                                ? const Icon(
                                    Icons.check,
                                    size: 18,
                                    color: Colors.white,
                                  )
                                : null,
                          ),
                        ),
                      );
                    }).toList(),
                  ),

                  const SizedBox(height: 16),

                  // Sliders card
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                      child: Column(
                        children: [
                          _SliderRow(
                            label: s.opacityLabel,
                            valueText: '${(_config.opacity * 100).round()}%',
                            value: _config.opacity,
                            min: 0.06,
                            max: 0.85,
                            onChanged: (v) => setState(
                              () => _config = _config.copyWith(opacity: v),
                            ),
                          ),
                          _SliderRow(
                            label: s.fontSizeLabel,
                            valueText: '${_config.fontSize.round()}',
                            value: _config.fontSize,
                            min: 14,
                            max: 58,
                            onChanged: (v) => setState(
                              () => _config = _config.copyWith(fontSize: v),
                            ),
                          ),
                          if (_config.mode == WatermarkMode.tiled ||
                              _config.mode == WatermarkMode.diagonalCenter)
                            _SliderRow(
                              label: s.angleLabel,
                              valueText: '${_config.angleDegrees.round()}°',
                              value: _config.angleDegrees,
                              min: -60,
                              max: 60,
                              onChanged: (v) => setState(
                                () =>
                                    _config = _config.copyWith(angleDegrees: v),
                              ),
                            ),
                          if (_config.mode == WatermarkMode.tiled)
                            _SliderRow(
                              label: s.spacingLabel,
                              valueText: _config.spacing.toStringAsFixed(2),
                              value: _config.spacing,
                              min: 0.7,
                              max: 2.1,
                              onChanged: (v) => setState(
                                () => _config = _config.copyWith(spacing: v),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],

                const SizedBox(height: 18),
                Row(
                  children: [
                    if (_config.enabled) ...[
                      Expanded(
                        child: OutlinedButton(
                          key: const Key('watermark_disable_btn'),
                          onPressed: () {
                            Navigator.of(context)
                                .pop(const WatermarkConfig.none());
                          },
                          child: Text(s.clearWatermark),
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: FilledButton.icon(
                        key: const Key('watermark_confirm_btn'),
                        onPressed: () => Navigator.of(context).pop(_config),
                        icon: const Icon(Icons.check_rounded),
                        label: Text(s.applyWatermark),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 68,
          child: Text(label, style: const TextStyle(fontSize: 13)),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(
            valueText,
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }
}
