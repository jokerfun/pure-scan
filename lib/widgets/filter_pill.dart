import 'package:flutter/material.dart';

import '../engine/watermark_painter.dart';

/// Crisp editorial stationery pill button for horizontal scrollable chip bars.
///
/// Avoids Material `_RenderChip`'s dry-layout width pinning + fade-clipping bug
/// when CJK fallback fonts load asynchronously inside unconstrained horizontal scrollers.
class FilterPill extends StatelessWidget {
  const FilterPill({
    super.key,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.icon,
    this.iconColor,
    this.showCheckmark = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool selected;
  final IconData? icon;
  final Color? iconColor;
  final bool showCheckmark;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bgColor =
        selected ? cs.primary.withValues(alpha: 0.14) : cs.surface;
    final borderColor =
        selected ? cs.primary.withValues(alpha: 0.55) : cs.outlineVariant;
    final fgColor = selected ? cs.primary : cs.onSurface;

    return Material(
      color: bgColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: borderColor, width: selected ? 1.3 : 1.0),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showCheckmark && selected) ...[
                Icon(Icons.check_rounded, size: 16, color: fgColor),
                const SizedBox(width: 5),
              ] else if (icon != null) ...[
                Icon(icon, size: 16, color: iconColor ?? fgColor),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: fgColor,
                  fontFamilyFallback: WatermarkCanvasRenderer.cjkFontFallbacks,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
