import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pure_scan/app.dart';
import 'package:pure_scan/models/scan_document.dart';
import 'package:pure_scan/services/storage_service.dart';
import 'package:pure_scan/state/app_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _InMemoryTestVault implements LocalVaultStorage {
  final Map<String, ScanDocument> _docs = {};

  @override
  Future<void> clearAll() async => _docs.clear();

  @override
  Future<int> computeStorageBytes() async {
    var total = 0;
    for (final d in _docs.values) {
      for (final p in d.pages) {
        total += p.rawBytes.length + p.processedBytes.length;
      }
    }
    return total;
  }

  @override
  Future<void> deleteDocument(String documentId) async =>
      _docs.remove(documentId);

  @override
  Future<List<ScanDocument>> loadAllDocuments() async => _docs.values.toList();

  @override
  Future<void> saveDocument(ScanDocument document) async =>
      _docs[document.id] = document;
}

/// Pumps frames while yielding real wall-clock time so background [compute]
/// Isolates complete cleanly in widget tests.
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (predicate()) {
      await tester.pump(const Duration(milliseconds: 100));
      return;
    }
  }
  fail('Timed out waiting for widget test condition');
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      'Full Local Scan flow: bilingual toggle -> sample scan -> crop & card snap -> enhance -> custom CJK watermark -> clean toggle',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = AppController(
      storage: _InMemoryTestVault(),
      initialLanguageMode: AppLanguageMode.zh,
    );
    await tester.pumpWidget(LocalScanApp(controller: controller));
    await tester.pumpAndSettle();

    // 1. Verify Local Scan branding & 1-tap bilingual switch on Home Screen.
    expect(find.text('Local Scan'), findsOneWidget);
    expect(find.textContaining('无广告'), findsWidgets);

    // Tap quick EN toggle -> switches immediately to English!
    await tester.tap(find.byKey(const Key('home_lang_toggle_btn')));
    await tester.pumpAndSettle();
    expect(find.text('Camera Scan'), findsWidgets);
    expect(find.text('中文'), findsOneWidget);

    // Toggle back to Simplified Chinese!
    await tester.tap(find.byKey(const Key('home_lang_toggle_btn')));
    await tester.pumpAndSettle();
    expect(find.text('拍照扫描'), findsWidgets);

    // 2. Tap Try Sample -> runs real Isolate sample generation + auto edge detection -> CropScreen.
    await tester.tap(find.byKey(const Key('quick_sample_btn')));
    await _pumpUntil(
      tester,
      () =>
          find.text('调整文档边界').evaluate().isNotEmpty &&
          find.byType(CircularProgressIndicator).evaluate().isEmpty,
    );
    expect(find.byKey(const Key('crop_card_snap_btn')), findsOneWidget);

    // 3. Confirm Crop -> runs real 8-DOF perspective homography -> EnhanceScreen.
    await tester.tap(find.byKey(const Key('crop_confirm_button')));
    await _pumpUntil(
      tester,
      () =>
          find.text('画质增强与滤镜').evaluate().isNotEmpty &&
          find.byType(CircularProgressIndicator).evaluate().isEmpty,
    );

    // 4. Switch filter to Deshadow and wait for real integral-image filter completion.
    await tester.tap(find.byKey(const Key('filter_chip_deshadow')));
    await _pumpUntil(
      tester,
      () => find.byType(CircularProgressIndicator).evaluate().isEmpty,
    );

    // 5. Open Custom Watermark Studio & verify OFF by default.
    await tester.tap(find.byKey(const Key('enhance_watermark_button')));
    await tester.pumpAndSettle();
    expect(find.text('自定义水印工作台'), findsOneWidget);
    final switchWidget = tester.widget<SwitchListTile>(
      find.byKey(const Key('watermark_enable_switch')),
    );
    expect(switchWidget.value, isFalse);

    // 6. Tap built-in Chinese bank anti-misuse preset and apply.
    await tester.tap(find.byKey(const Key('watermark_preset_builtin_bank')));
    await tester.pumpAndSettle();
    expect(find.textContaining('银行业务'), findsWidgets);

    await tester.tap(find.byKey(const Key('watermark_apply_top_btn')));
    await tester.pumpAndSettle();

    // 7. Save scan -> arrives on DocumentDetailScreen with custom watermark active.
    await tester.tap(find.byKey(const Key('enhance_save_button')));
    await _pumpUntil(
      tester,
      () =>
          controller.allDocuments.length == 1 &&
          find.byKey(const Key('detail_export_btn')).evaluate().isNotEmpty,
    );
    expect(controller.allDocuments.first.watermark.isActive, isTrue);

    // 8. Open ExportSheet and verify custom watermark status banner is shown.
    await tester.tap(find.byKey(const Key('detail_export_btn')));
    await tester.pumpAndSettle();
    expect(find.textContaining('附带你的自定义水印'), findsOneWidget);

    // 9. Close ExportSheet, disable watermark back to clean, and re-verify!
    Navigator.of(tester.element(find.text('导出与分享'))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('detail_watermark_btn')));
    await tester.pumpAndSettle();
    await tester.drag(
      find.byKey(const Key('watermark_controls_list')),
      const Offset(0, -600),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('watermark_disable_btn')));
    await tester.pumpAndSettle();
    expect(controller.allDocuments.first.watermark.isActive, isFalse);

    await tester.tap(find.byKey(const Key('detail_export_btn')));
    await tester.pumpAndSettle();
    expect(find.textContaining('纯净无水印'), findsOneWidget);
  });

  testWidgets('ID Card 1:1 A4 Combo flow and Settings 3-way bilingual toggle',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = AppController(
      storage: _InMemoryTestVault(),
      initialLanguageMode: AppLanguageMode.zh,
    );
    await tester.pumpWidget(LocalScanApp(controller: controller));
    await tester.pumpAndSettle();

    // Open ID Card 1:1 A4 Combo wizard.
    await tester.tap(find.byKey(const Key('quick_id_card_btn')));
    await tester.pumpAndSettle();
    expect(find.text('证件正反面 A4 1:1 拼版'), findsOneWidget);

    // Load sample ID cards (runs upgraded card auto-detect + perspective warp on both sides!).
    await tester.tap(find.byKey(const Key('id_card_load_sample_btn')));
    await _pumpUntil(
      tester,
      () {
        if (find.byType(CircularProgressIndicator).evaluate().isNotEmpty) {
          return false;
        }
        final btn = tester.widget<FilledButton>(
          find.byKey(const Key('id_card_compose_btn')),
        );
        return btn.onPressed != null;
      },
    );
    await tester.pumpAndSettle();

    // Scroll to and tap Compose A4 button.
    await tester.scrollUntilVisible(
      find.byKey(const Key('id_card_compose_btn')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('id_card_compose_btn')));
    await _pumpUntil(
      tester,
      () =>
          controller.allDocuments.length == 1 &&
          find.byKey(const Key('detail_export_btn')).evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();

    expect(controller.allDocuments.first.isIdCard, isTrue);
    expect(controller.allDocuments.first.watermark.isActive, isFalse);

    // Navigate back Home and open Settings Privacy Audit.
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('home_settings_btn')));
    await tester.pumpAndSettle();
    expect(find.text('零广告 · 零网络权限承诺'), findsOneWidget);
    expect(find.text('Local Scan v1.0.2'), findsOneWidget);

    // Toggle UI language to English via Settings 3-way segmented control.
    await tester.tap(find.text('EN'));
    await tester.pumpAndSettle();
    expect(find.text('Zero-Ad & Offline Guarantee'), findsOneWidget);
  });
}
