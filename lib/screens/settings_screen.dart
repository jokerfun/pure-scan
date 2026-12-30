import 'package:flutter/material.dart';

import '../state/app_controller.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.controller,
  });

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final s = controller.strings;
        final cs = Theme.of(context).colorScheme;

        return Scaffold(
          appBar: AppBar(title: Text(s.settingsTitle)),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              // Privacy & Zero-Ad Verification Card
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.09),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: cs.primary.withValues(alpha: 0.28)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.verified_user_rounded, color: cs.primary),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            s.privacyAuditHeader,
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              color: cs.primary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      s.privacyAuditBody,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.6,
                        color: cs.onSurface,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 18),

              // Language & Theme
              Card(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.language_rounded, size: 22),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Text(
                                  s.languageLabel,
                                  style: const TextStyle(fontSize: 15),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          SizedBox(
                            width: double.infinity,
                            child: SegmentedButton<AppLanguageMode>(
                              showSelectedIcon: false,
                              segments: [
                                ButtonSegment(
                                  value: AppLanguageMode.system,
                                  label: Text(s.languageSystem),
                                ),
                                const ButtonSegment(
                                  value: AppLanguageMode.zh,
                                  label: Text('中文'),
                                ),
                                const ButtonSegment(
                                  value: AppLanguageMode.en,
                                  label: Text('EN'),
                                ),
                              ],
                              selected: {controller.languageMode},
                              onSelectionChanged: (set) =>
                                  controller.setLanguageMode(set.first),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.palette_outlined, size: 22),
                              const SizedBox(width: 14),
                              Text(
                                s.themeLabel,
                                style: const TextStyle(fontSize: 15),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          SizedBox(
                            width: double.infinity,
                            child: SegmentedButton<ThemeMode>(
                              showSelectedIcon: false,
                              segments: [
                                ButtonSegment(
                                  value: ThemeMode.system,
                                  label: Text(s.themeSystem),
                                ),
                                ButtonSegment(
                                  value: ThemeMode.light,
                                  label: Text(s.themeLight),
                                ),
                                ButtonSegment(
                                  value: ThemeMode.dark,
                                  label: Text(s.themeDark),
                                ),
                              ],
                              selected: {controller.themeMode},
                              onSelectionChanged: (set) =>
                                  controller.setThemeMode(set.first),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 18),

              // Saved Custom Watermark Presets
              Text(
                s.myPresets,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: controller.customPresets.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          s.noCustomPresets,
                          style: TextStyle(
                            fontSize: 13,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      )
                    : Column(
                        children: controller.customPresets.map((p) {
                          return ListTile(
                            leading: Icon(
                              Icons.branding_watermark_rounded,
                              color: Color(p.config.colorValue),
                            ),
                            title: Text(p.name),
                            subtitle: Text(
                              p.config.text,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: IconButton(
                              icon: const Icon(Icons.delete_outline, size: 20),
                              onPressed: () =>
                                  controller.deleteCustomPreset(p.id),
                            ),
                          );
                        }).toList(),
                      ),
              ),

              const SizedBox(height: 18),

              // Local Storage & Version
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.storage_outlined),
                      title: Text(s.localStorage),
                      trailing: Text(
                        controller.formatStorageSize(),
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: cs.primary,
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(Icons.info_outline_rounded),
                      title: Text(s.appVersionLabel),
                      trailing: Text(
                        'Local Scan v1.0.1',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(
                        Icons.delete_sweep_outlined,
                        color: Color(0xFFDC2626),
                      ),
                      title: Text(
                        s.clearAllData,
                        style: const TextStyle(color: Color(0xFFDC2626)),
                      ),
                      onTap: controller.allDocuments.isEmpty
                          ? null
                          : () async {
                              final ok = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: Text(s.confirmDelete),
                                  content: Text(s.clearAllConfirm),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(ctx, false),
                                      child: Text(s.cancel),
                                    ),
                                    FilledButton(
                                      style: FilledButton.styleFrom(
                                        backgroundColor:
                                            const Color(0xFFDC2626),
                                      ),
                                      onPressed: () => Navigator.pop(ctx, true),
                                      child: Text(s.confirm),
                                    ),
                                  ],
                                ),
                              );
                              if (ok == true) {
                                await controller.clearAllLocalDocuments();
                              }
                            },
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
