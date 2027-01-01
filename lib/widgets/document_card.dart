import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/app_strings.dart';
import '../models/scan_document.dart';

/// Stationery-styled card for a scanned document in the Home library.
class DocumentCard extends StatelessWidget {
  const DocumentCard({
    super.key,
    required this.document,
    required this.strings,
    required this.onTap,
    required this.onExport,
    required this.onWatermark,
    required this.onRename,
    required this.onDelete,
    this.onOcr,
  });

  final ScanDocument document;
  final AppStrings strings;
  final VoidCallback onTap;
  final VoidCallback onExport;
  final VoidCallback onWatermark;
  final VoidCallback onRename;
  final VoidCallback onDelete;
  final VoidCallback? onOcr;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final cover = document.coverPage;
    final dateText = DateFormat('MM-dd HH:mm').format(document.updatedAt);

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              // Document cover thumbnail with clean paper frame.
              Container(
                width: 68,
                height: 88,
                decoration: BoxDecoration(
                  color: cs.surfaceContainer,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: cs.outlineVariant, width: 1),
                ),
                clipBehavior: Clip.antiAlias,
                child: cover != null
                    ? Image.memory(
                        cover.processedBytes,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                      )
                    : Icon(Icons.description_outlined, color: cs.outline),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      document.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        _MiniBadge(
                          label: strings.pagesCount(document.pageCount),
                          bg: cs.surfaceContainer,
                          fg: cs.onSurfaceVariant,
                        ),
                        if (document.isIdCard)
                          _MiniBadge(
                            label: strings.idCardBadge,
                            bg: cs.secondary.withValues(alpha: 0.14),
                            fg: cs.secondary,
                          ),
                        if (document.hasOcrText)
                          _MiniBadge(
                            label: strings.ocrDoneBadge,
                            icon: Icons.text_fields_rounded,
                            bg: const Color(0xFF0369A1).withValues(alpha: 0.12),
                            fg: const Color(0xFF0369A1),
                          ),
                        _MiniBadge(
                          label: document.watermark.isActive
                              ? strings.watermarkOnBadge
                              : strings.watermarkOffBadge,
                          icon: document.watermark.isActive
                              ? Icons.branding_watermark_rounded
                              : Icons.verified_outlined,
                          bg: document.watermark.isActive
                              ? const Color(0xFFDC2626).withValues(alpha: 0.12)
                              : cs.primary.withValues(alpha: 0.12),
                          fg: document.watermark.isActive
                              ? const Color(0xFFDC2626)
                              : cs.primary,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Icon(
                          Icons.folder_outlined,
                          size: 14,
                          color: cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          strings.folderLabel(document.folder),
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          dateText,
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: strings.exportBtn,
                    icon: Icon(Icons.ios_share_rounded, color: cs.primary, size: 21),
                    onPressed: onExport,
                  ),
                  PopupMenuButton<String>(
                    icon: Icon(Icons.more_horiz_rounded, color: cs.onSurfaceVariant),
                    onSelected: (value) {
                      switch (value) {
                        case 'ocr':
                          onOcr?.call();
                          break;
                        case 'watermark':
                          onWatermark();
                          break;
                        case 'rename':
                          onRename();
                          break;
                        case 'delete':
                          onDelete();
                          break;
                      }
                    },
                    itemBuilder: (context) => [
                      if (onOcr != null)
                        PopupMenuItem(
                          value: 'ocr',
                          child: Row(
                            children: [
                              const Icon(Icons.text_fields_rounded, size: 18),
                              const SizedBox(width: 10),
                              Text(strings.ocrAndWordAction),
                            ],
                          ),
                        ),
                      PopupMenuItem(
                        value: 'watermark',
                        child: Row(
                          children: [
                            const Icon(Icons.branding_watermark_outlined, size: 18),
                            const SizedBox(width: 10),
                            Text(strings.customWatermarkBtn),
                          ],
                        ),
                      ),
                      PopupMenuItem(
                        value: 'rename',
                        child: Row(
                          children: [
                            const Icon(Icons.edit_outlined, size: 18),
                            const SizedBox(width: 10),
                            Text(strings.renameDoc),
                          ],
                        ),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Row(
                          children: [
                            const Icon(
                              Icons.delete_outline,
                              size: 18,
                              color: Color(0xFFDC2626),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              strings.deleteDoc,
                              style: const TextStyle(color: Color(0xFFDC2626)),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniBadge extends StatelessWidget {
  const _MiniBadge({
    required this.label,
    required this.bg,
    required this.fg,
    this.icon,
  });

  final String label;
  final Color bg;
  final Color fg;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: fg),
            const SizedBox(width: 3),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }
}
