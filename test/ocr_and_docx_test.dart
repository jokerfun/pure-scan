import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pure_scan/app.dart';
import 'package:pure_scan/engine/docx_generator.dart';
import 'package:pure_scan/models/ocr_result.dart';
import 'package:pure_scan/models/scan_document.dart';
import 'package:pure_scan/models/scan_filter.dart';
import 'package:pure_scan/models/scan_quad.dart';
import 'package:pure_scan/services/ocr_service.dart';
import 'package:pure_scan/services/storage_service.dart';
import 'package:pure_scan/state/app_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _InMemoryVault implements LocalVaultStorage {
  final List<ScanDocument> _docs = [];

  @override
  Future<List<ScanDocument>> loadAllDocuments() async => List.of(_docs);

  @override
  Future<void> saveDocument(ScanDocument document) async {
    _docs.removeWhere((d) => d.id == document.id);
    _docs.insert(0, document);
  }

  @override
  Future<void> deleteDocument(String documentId) async {
    _docs.removeWhere((d) => d.id == documentId);
  }

  @override
  Future<int> computeStorageBytes() async => 1024;

  @override
  Future<void> clearAll() async => _docs.clear();
}

class _FakeOcrEngine implements OcrEngine {
  _FakeOcrEngine(this.result);
  final OcrPageResult result;
  int calls = 0;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<OcrPageResult> recognizeBytes(Uint8List imageBytes) async {
    calls++;
    return result;
  }
}

Uint8List _makeDummyJpg({int w = 400, int h = 560}) {
  final canvas = img.Image(width: w, height: h);
  img.fill(canvas, color: img.ColorRgb8(248, 248, 244));
  img.fillRect(
    canvas,
    x1: 40,
    y1: 50,
    x2: 360,
    y2: 90,
    color: img.ColorRgb8(30, 41, 59),
  );
  return Uint8List.fromList(img.encodeJpg(canvas, quality: 88));
}

OcrPageResult _sampleChineseContractOcr() {
  const titleLine = OcrLine(
    text: '房屋租赁补充协议',
    box: OcrRect(left: 0.28, top: 0.06, right: 0.72, bottom: 0.11),
  );
  const body1a = OcrLine(
    text: '本协议由甲乙双方在平等自愿基础上',
    box: OcrRect(left: 0.14, top: 0.16, right: 0.88, bottom: 0.185),
  );
  const body1b = OcrLine(
    text: '协商一致签署，包含租金 & 押金明细。',
    box: OcrRect(left: 0.08, top: 0.193, right: 0.74, bottom: 0.218),
  );
  const tblR0C0 = OcrLine(
    text: '费用项目',
    box: OcrRect(left: 0.08, top: 0.27, right: 0.28, bottom: 0.295),
  );
  const tblR0C1 = OcrLine(
    text: '计费周期',
    box: OcrRect(left: 0.42, top: 0.27, right: 0.60, bottom: 0.295),
  );
  const tblR0C2 = OcrLine(
    text: '金额(元)',
    box: OcrRect(left: 0.72, top: 0.27, right: 0.90, bottom: 0.295),
  );
  const tblR1C0 = OcrLine(
    text: '月度房租',
    box: OcrRect(left: 0.08, top: 0.31, right: 0.28, bottom: 0.335),
  );
  const tblR1C1 = OcrLine(
    text: '按季支付',
    box: OcrRect(left: 0.42, top: 0.31, right: 0.60, bottom: 0.335),
  );
  const tblR1C2 = OcrLine(
    text: '4500.00',
    box: OcrRect(left: 0.72, top: 0.31, right: 0.90, bottom: 0.335),
  );
  const tblR2C0 = OcrLine(
    text: '物业维修费',
    box: OcrRect(left: 0.08, top: 0.35, right: 0.30, bottom: 0.375),
  );
  const tblR2C1 = OcrLine(
    text: '年度结算',
    box: OcrRect(left: 0.42, top: 0.35, right: 0.60, bottom: 0.375),
  );
  const tblR2C2 = OcrLine(
    text: '1200.00',
    box: OcrRect(left: 0.72, top: 0.35, right: 0.90, bottom: 0.375),
  );
  const signDate = OcrLine(
    text: '2026年12月31日',
    box: OcrRect(left: 0.64, top: 0.50, right: 0.89, bottom: 0.525),
  );

  return OcrPageResult(
    imageWidth: 1200,
    imageHeight: 1680,
    fullText: '房屋租赁补充协议\n本协议由甲乙双方在平等自愿基础上\n协商一致签署，包含租金 & 押金明细。',
    blocks: [
      OcrBlock(text: '房屋租赁补充协议', box: titleLine.box, lines: [titleLine]),
      OcrBlock(
        text: '本协议由甲乙双方在平等自愿基础上\n协商一致签署，包含租金 & 押金明细。',
        box: OcrRect(left: 0.08, top: 0.16, right: 0.88, bottom: 0.218),
        lines: [body1a, body1b],
      ),
      OcrBlock(
        text: '费用项目\t计费周期\t金额(元)',
        box: OcrRect(left: 0.08, top: 0.27, right: 0.90, bottom: 0.375),
        lines: [
          tblR0C0,
          tblR0C1,
          tblR0C2,
          tblR1C0,
          tblR1C1,
          tblR1C2,
          tblR2C0,
          tblR2C1,
          tblR2C2,
        ],
      ),
      OcrBlock(text: '2026年12月31日', box: signDate.box, lines: [signDate]),
    ],
  );
}

void main() {
  group('OcrLayoutAnalyzer & DocxGenerator', () {
    test('joinSmart preserves CJK continuity and English word spacing', () {
      expect(
        OcrLayoutAnalyzer.joinSmart('本协议由甲乙双方', '协商一致签署。'),
        '本协议由甲乙双方协商一致签署。',
      );
      expect(
        OcrLayoutAnalyzer.joinSmart('Local offline', 'document scanner.'),
        'Local offline document scanner.',
      );
      expect(
        OcrLayoutAnalyzer.joinSmart('auto-', 'detect'),
        'autodetect',
      );
    });

    test('analyze detects centered Heading1, indented CJK paragraph, 3-column table, and right-aligned date', () {
      final ocr = _sampleChineseContractOcr();
      final elements = OcrLayoutAnalyzer.analyze(ocr);

      expect(elements.length, 4);

      final heading = elements[0] as DocxParagraphElement;
      expect(heading.text, '房屋租赁补充协议');
      expect(heading.headingLevel, 1);
      expect(heading.alignment, DocxAlignment.center);

      final body = elements[1] as DocxParagraphElement;
      expect(body.text, '本协议由甲乙双方在平等自愿基础上协商一致签署，包含租金 & 押金明细。');
      expect(body.firstLineIndent, isTrue);

      final table = elements[2] as DocxTableElement;
      expect(table.columnCount, 3);
      expect(table.rows.length, 3);
      expect(table.rows[0], ['费用项目', '计费周期', '金额(元)']);
      expect(table.rows[1], ['月度房租', '按季支付', '4500.00']);
      expect(table.rows[2], ['物业维修费', '年度结算', '1200.00']);

      final footer = elements[3] as DocxParagraphElement;
      expect(footer.text, '2026年12月31日');
      expect(footer.alignment, DocxAlignment.right);
    });

    test('buildDocx outputs valid OpenXML package with CJK fonts, tables, XML escaping & page breaks', () {
      final ocr = _sampleChineseContractOcr();
      final page2 = const OcrPageResult(
        fullText: 'Second Page <Special & "Quoted"> Text',
        blocks: [
          OcrBlock(
            text: 'Second Page <Special & "Quoted"> Text',
            box: OcrRect(left: 0.1, top: 0.1, right: 0.8, bottom: 0.14),
            lines: [
              OcrLine(
                text: 'Second Page <Special & "Quoted"> Text',
                box: OcrRect(left: 0.1, top: 0.1, right: 0.8, bottom: 0.14),
              ),
            ],
          ),
        ],
      );

      final docxBytes = DocxGenerator.buildDocx(
        pages: [
          DocxPageInput(ocr: ocr),
          DocxPageInput(ocr: page2),
        ],
        mode: DocxExportMode.editableLayout,
        documentTitle: '租赁协议',
        includePageHeaders: true,
      );

      expect(docxBytes.length, greaterThan(500));
      final archive = ZipDecoder().decodeBytes(docxBytes);
      final fileNames = archive.files.map((f) => f.name).toSet();

      expect(fileNames, contains('[Content_Types].xml'));
      expect(fileNames, contains('_rels/.rels'));
      expect(fileNames, contains('word/_rels/document.xml.rels'));
      expect(fileNames, contains('word/styles.xml'));
      expect(fileNames, contains('word/document.xml'));

      final docXml = utf8.decode(
        archive.findFile('word/document.xml')!.content as List<int>,
      );
      expect(docXml, contains('房屋租赁补充协议'));
      expect(docXml, contains('w:pStyle w:val="Heading1"'));
      expect(docXml, contains('<w:tbl>'));
      expect(docXml, contains('4500.00'));
      expect(docXml, contains('Microsoft YaHei'));
      expect(docXml, contains('&lt;Special &amp; &quot;Quoted&quot;&gt;'));
      expect(docXml, contains('<w:br w:type="page"/>'));
      // Strictly zero forced app branding watermarks
      expect(docXml.contains('Scanned by'), isFalse);
      expect(docXml.contains('CamScanner'), isFalse);
    });

    test('buildDocx imageAndText mode embeds JPEG media with matching relationship IDs', () {
      final jpg = _makeDummyJpg();
      final ocr = _sampleChineseContractOcr();

      final docxBytes = DocxGenerator.buildDocx(
        pages: [
          DocxPageInput(
            ocr: ocr,
            imageBytes: jpg,
            imageWidth: 400,
            imageHeight: 560,
          ),
        ],
        mode: DocxExportMode.imageAndText,
      );

      final archive = ZipDecoder().decodeBytes(docxBytes);
      final media = archive.findFile('word/media/image1.jpg');
      expect(media, isNotNull);
      expect((media!.content as List<int>).length, jpg.length);

      final relsXml = utf8.decode(
        archive.findFile('word/_rels/document.xml.rels')!.content as List<int>,
      );
      expect(relsXml, contains('Target="media/image1.jpg"'));

      final docXml = utf8.decode(
        archive.findFile('word/document.xml')!.content as List<int>,
      );
      expect(docXml, contains('<w:drawing>'));
      expect(docXml, contains('r:embed="rId2"'));
      expect(docXml, contains('房屋租赁补充协议'));
    });

    test('buildPlainTextBytes outputs clean UTF-8 text across multi-page scans', () {
      final bytes = DocxGenerator.buildPlainTextBytes(
        pages: [
          DocxPageInput(ocr: _sampleChineseContractOcr()),
          const DocxPageInput(
            ocr: OcrPageResult(fullText: '第二页补充条款', blocks: []),
          ),
        ],
      );
      final txt = utf8.decode(bytes);
      expect(txt, contains('房屋租赁补充协议'));
      expect(txt, contains('4500.00'));
      expect(txt, contains('--- Page 2 ---'));
      expect(txt, contains('第二页补充条款'));
    });
  });

  group('Offline OCR Proofing UI, Word Export Sheet & Full-Text Search', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });
    tearDown(OcrService.resetEngine);

    testWidgets('OCR proofing auto-recognizes, edits persist, and Home full-text search matches OCR content', (tester) async {
      final fakeOcr = _FakeOcrEngine(_sampleChineseContractOcr());
      OcrService.setTestEngine(fakeOcr);

      final controller = AppController(
        storage: _InMemoryVault(),
        initialLanguageMode: AppLanguageMode.zh,
      );
      await controller.initialize();

      final jpg = _makeDummyJpg();
      await controller.createDocument(
        title: '测试扫描件_001',
        pages: [
          ScanPage(
            id: 'p1',
            createdAt: DateTime(2026, 12, 31),
            rawBytes: jpg,
            processedBytes: jpg,
            quad: ScanQuad.full,
            adjustments: const ScanAdjustments(),
            width: 400,
            height: 560,
          ),
        ],
      );

      await tester.pumpWidget(PureScanApp(controller: controller));
      await tester.pumpAndSettle();

      // Open document detail screen
      await tester.tap(find.text('测试扫描件_001'));
      await tester.pumpAndSettle();

      // Tap OCR Text button in bottom action bar
      expect(find.byKey(const Key('detail_ocr_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('detail_ocr_btn')));
      await tester.pumpAndSettle();

      // Verify auto-OCR ran and populated the editable text proofing box
      expect(fakeOcr.calls, 1);
      final editorFinder = find.byKey(const Key('ocr_text_editor'));
      expect(editorFinder, findsOneWidget);
      final textField = tester.widget<TextField>(editorFinder);
      expect(textField.controller!.text, contains('房屋租赁补充协议'));
      expect(textField.controller!.text, contains('4500.00'));

      // Edit text slightly (adds unique keyword for full-text search verification)
      await tester.enterText(
        editorFinder,
        '${textField.controller!.text}\n备注：核验暗号XYZ998',
      );
      await tester.pump(const Duration(milliseconds: 500));

      // Switch Word export mode chip cleanly
      await tester.tap(find.byKey(const Key('ocr_mode_image_text')));
      await tester.pumpAndSettle();

      // Navigate back to Detail -> Home
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      // Verify ExportSheet shows Word (.docx) & Plain Text (.txt) chips
      await tester.tap(find.byKey(const Key('detail_export_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('export_format_docx')), findsOneWidget);
      expect(find.byKey(const Key('export_format_txt')), findsOneWidget);
      await tester.tap(find.byKey(const Key('export_format_docx')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('export_docx_editable')), findsOneWidget);
      expect(find.byKey(const Key('export_docx_image_text')), findsOneWidget);

      // Dismiss bottom sheet and return to Home
      Navigator.of(tester.element(find.byKey(const Key('export_format_docx')))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      // Verify Home card displays '已识字' OCR badge
      expect(find.text('已识字'), findsOneWidget);

      // Verify Home search finds the document by OCR text keyword NOT in title!
      await tester.enterText(find.byType(TextField).first, '核验暗号XYZ998');
      await tester.pumpAndSettle();
      expect(find.text('测试扫描件_001'), findsOneWidget);

      // Unmatched query hides the document
      await tester.enterText(find.byType(TextField).first, '不存在的关键词');
      await tester.pumpAndSettle();
      expect(find.text('测试扫描件_001'), findsNothing);
    });
  });
}
