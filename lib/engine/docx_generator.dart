import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;

import '../models/ocr_result.dart';

/// Word (`.docx`) export layout mode.
enum DocxExportMode {
  /// Reconstructs headings, flowing paragraphs, alignments, and multi-column tables.
  editableLayout,

  /// Embeds the scanned page image followed by editable OCR text underneath.
  imageAndText,
}

enum DocxAlignment { left, center, right }

/// Structured page payload fed into [DocxGenerator].
class DocxPageInput {
  const DocxPageInput({
    required this.ocr,
    this.imageBytes,
    this.imageWidth = 0,
    this.imageHeight = 0,
    this.overrideText,
  });

  final OcrPageResult ocr;
  final Uint8List? imageBytes;
  final int imageWidth;
  final int imageHeight;

  /// Optional user-edited plain text; when non-null and different from [ocr.fullText],
  /// paragraph reconstruction honors the user's edits.
  final String? overrideText;
}

sealed class DocxElement {
  const DocxElement();
}

class DocxParagraphElement extends DocxElement {
  const DocxParagraphElement({
    required this.text,
    this.headingLevel = 0,
    this.alignment = DocxAlignment.left,
    this.firstLineIndent = false,
  });

  final String text;

  /// `0` = normal body, `1` = H1, `2` = H2.
  final int headingLevel;
  final DocxAlignment alignment;
  final bool firstLineIndent;
}

class DocxTableElement extends DocxElement {
  const DocxTableElement({
    required this.rows,
    required this.columnCount,
  });

  final List<List<String>> rows;
  final int columnCount;
}

/// Pure-Dart geometric layout analyzer that turns bounding-boxed OCR lines into
/// structured paragraphs, headings, alignments, and multi-column Word tables.
class OcrLayoutAnalyzer {
  const OcrLayoutAnalyzer._();

  static final RegExp _cjkChar = RegExp(
    r'[\u2E80-\u9FFF\uF900-\uFAFF\u3000-\u303F\uFF00-\uFFEF]',
  );

  /// Joins two adjacent text segments cleanly:
  /// avoids inserting spaces between CJK glyphs while preserving Latin word spacing.
  static String joinSmart(String a, String b) {
    final left = a.trimRight();
    final right = b.trimLeft();
    if (left.isEmpty) return right;
    if (right.isEmpty) return left;
    final lastChar = left.substring(left.length - 1);
    final firstChar = right.substring(0, 1);
    if (_cjkChar.hasMatch(lastChar) || _cjkChar.hasMatch(firstChar)) {
      return '$left$right';
    }
    if (left.endsWith('-') && RegExp(r'^[A-Za-z]').hasMatch(firstChar)) {
      return '${left.substring(0, left.length - 1)}$right';
    }
    return '$left $right';
  }

  /// Formats an [OcrPageResult] into clean, human-readable editable plain text.
  static String toCleanPlainText(OcrPageResult ocr) {
    final elements = analyze(ocr);
    if (elements.isEmpty) return ocr.fullText.trim();
    final buf = StringBuffer();
    for (var i = 0; i < elements.length; i++) {
      final el = elements[i];
      if (i > 0) buf.write('\n\n');
      switch (el) {
        case DocxParagraphElement(:final text):
          buf.write(text);
          break;
        case DocxTableElement(:final rows):
          for (var r = 0; r < rows.length; r++) {
            if (r > 0) buf.write('\n');
            buf.write(rows[r].join('\t'));
          }
          break;
      }
    }
    return buf.toString().trim();
  }

  /// Analyzes [ocr] lines with bounding boxes into structured [DocxElement]s.
  static List<DocxElement> analyze(OcrPageResult ocr) {
    final rawLines = ocr.allLines.where((l) => l.text.trim().isNotEmpty).toList();
    if (rawLines.isEmpty) {
      return parsePlainText(ocr.fullText);
    }

    // Check if lines carry valid geometry; if not, fall back to plain-text parsing.
    final hasGeometry = rawLines.any((l) => l.box.height > 0.002 && l.box.width > 0.002);
    if (!hasGeometry) {
      return parsePlainText(ocr.fullText);
    }

    final heights = rawLines.map((l) => l.box.height).toList()..sort();
    final hMed = math.max(0.012, heights[heights.length ~/ 2]);

    // Sort top-to-bottom then left-to-right.
    final sorted = List<OcrLine>.from(rawLines)
      ..sort((a, b) {
        final dy = a.box.centerY - b.box.centerY;
        if (dy.abs() > hMed * 0.45) return dy.compareTo(0);
        return a.box.left.compareTo(b.box.left);
      });

    // Cluster into visual horizontal rows.
    final rows = <List<OcrLine>>[];
    for (final line in sorted) {
      if (rows.isEmpty) {
        rows.add([line]);
        continue;
      }
      final prevRow = rows.last;
      final rowCy = prevRow.fold<double>(0.0, (s, l) => s + l.box.centerY) /
          prevRow.length;
      final rowH = prevRow.fold<double>(0.0, (s, l) => math.max(s, l.box.height));
      if ((line.box.centerY - rowCy).abs() <= math.max(hMed, rowH) * 0.58) {
        prevRow.add(line);
      } else {
        rows.add([line]);
      }
    }

    for (final r in rows) {
      r.sort((a, b) => a.box.left.compareTo(b.box.left));
    }

    // Merge tiny inline splits within the same row into distinct horizontal cells.
    final cellRows = rows.map((r) => _groupRowIntoCells(r, hMed)).toList();

    // Estimate page content left/right margins for alignment & wrapping checks.
    final lefts = cellRows.map((r) => r.first.box.left).toList()..sort();
    final rights = cellRows.map((r) => r.last.box.right).toList()..sort();
    final pageLeft = lefts[(lefts.length * 0.15).floor()];
    final pageRight = rights[(rights.length * 0.85).floor()];
    final contentWidth = math.max(0.25, pageRight - pageLeft);

    final elements = <DocxElement>[];
    var i = 0;

    while (i < cellRows.length) {
      // Detect consecutive multi-column table rows (>= 2 rows, each >= 2 cells).
      if (cellRows[i].length >= 2) {
        var j = i + 1;
        while (j < cellRows.length && cellRows[j].length >= 2) {
          final prevBot = cellRows[j - 1]
              .fold<double>(0.0, (m, c) => math.max(m, c.box.bottom));
          final curTop = cellRows[j]
              .fold<double>(1.0, (m, c) => math.min(m, c.box.top));
          if (curTop - prevBot > hMed * 2.4) break;
          j++;
        }
        if (j - i >= 2) {
          elements.add(_buildTable(cellRows.sublist(i, j)));
          i = j;
          continue;
        }
      }

      // Single-row text (or isolated 2-fragment row -> join with spacing).
      final rowCells = cellRows[i];
      final rowText = rowCells.length == 1
          ? rowCells.first.text
          : rowCells.map((c) => c.text).join('    ');
      final rowLeft = rowCells.first.box.left;
      final rowRight = rowCells.last.box.right;
      final rowTop = rowCells.fold<double>(1.0, (m, c) => math.min(m, c.box.top));
      final rowBottom =
          rowCells.fold<double>(0.0, (m, c) => math.max(m, c.box.bottom));
      final rowHeight = math.max(0.008, rowBottom - rowTop);
      final rowWidth = math.max(0.0, rowRight - rowLeft);
      final rowCenterX = (rowLeft + rowRight) * 0.5;
      final pageCenterX = (pageLeft + pageRight) * 0.5;

      // Alignment heuristic.
      DocxAlignment align = DocxAlignment.left;
      if (rowWidth < contentWidth * 0.78 &&
          (rowCenterX - pageCenterX).abs() < 0.075 &&
          rowLeft > pageLeft + 0.05) {
        align = DocxAlignment.center;
      } else if (rowWidth < contentWidth * 0.62 &&
          rowLeft > pageLeft + contentWidth * 0.42 &&
          (pageRight - rowRight).abs() < 0.08) {
        align = DocxAlignment.right;
      }

      // Heading heuristic.
      var headingLevel = 0;
      if (rowHeight >= hMed * 1.50 && rowText.length <= 48) {
        headingLevel = 1;
      } else if ((rowHeight >= hMed * 1.28 && rowText.length <= 56) ||
          (align == DocxAlignment.center &&
              i <= 2 &&
              rowText.length <= 36 &&
              rowHeight >= hMed * 1.05)) {
        headingLevel = 2;
      }

      if (headingLevel > 0 || align != DocxAlignment.left) {
        elements.add(
          DocxParagraphElement(
            text: rowText,
            headingLevel: headingLevel,
            alignment: align,
          ),
        );
        i++;
        continue;
      }

      // Accumulate wrapped body lines into one flowing paragraph.
      final firstIndent = (rowLeft - pageLeft) >= math.max(0.028, hMed * 1.1) &&
          (rowLeft - pageLeft) <= 0.14;
      var paraText = rowText;
      var prevBottom = rowBottom;
      var prevRight = rowRight;
      var k = i + 1;

      while (k < cellRows.length && cellRows[k].length == 1) {
        final next = cellRows[k].first;
        final vGap = next.box.top - prevBottom;
        final nextHeight = next.box.height;
        final nextLeft = next.box.left;
        final nextCenter = next.box.centerX;
        final nextWidth = next.box.width;

        final looksHeading = nextHeight >= hMed * 1.28 && next.text.length <= 56;
        final looksCentered = nextWidth < contentWidth * 0.72 &&
            (nextCenter - pageCenterX).abs() < 0.075 &&
            nextLeft > pageLeft + 0.05;
        final looksNewIndent = (nextLeft - pageLeft) >= math.max(0.028, hMed * 1.1) &&
            (nextLeft - pageLeft) <= 0.14;
        final looksBullet = RegExp(r'^([•\-–—*]|\d+[\.\)、]|[（(]?[一二三四五六七八九十]+[)）、\.])')
            .hasMatch(next.text.trim());
        final prevFilledLine = prevRight >= pageLeft + contentWidth * 0.70;
        final tightSpacing = vGap <= hMed * 0.85;

        if (looksHeading ||
            looksCentered ||
            looksNewIndent ||
            looksBullet ||
            !tightSpacing ||
            !prevFilledLine) {
          break;
        }

        paraText = joinSmart(paraText, next.text);
        prevBottom = next.box.bottom;
        prevRight = next.box.right;
        k++;
      }

      elements.add(
        DocxParagraphElement(
          text: paraText,
          firstLineIndent: firstIndent,
        ),
      );
      i = k;
    }

    return elements;
  }

  /// Parses manually edited or non-geometric plain text into paragraphs and tab-tables.
  static List<DocxElement> parsePlainText(String text) {
    final normalized = text.replaceAll('\r\n', '\n').trim();
    if (normalized.isEmpty) return const [];

    final blocks = normalized.split(RegExp(r'\n{2,}'));
    final elements = <DocxElement>[];

    for (final rawBlock in blocks) {
      final lines = rawBlock
          .split('\n')
          .map((l) => l.trimRight())
          .where((l) => l.trim().isNotEmpty)
          .toList();
      if (lines.isEmpty) continue;

      final isTabTable =
          lines.length >= 2 && lines.every((l) => l.contains('\t'));
      if (isTabTable) {
        final rows = lines
            .map((l) => l.split('\t').map((c) => c.trim()).toList())
            .toList();
        final colCount =
            rows.fold<int>(2, (m, r) => math.max(m, r.length));
        elements.add(
          DocxTableElement(
            rows: rows
                .map(
                  (r) => [
                    ...r,
                    ...List.filled(math.max(0, colCount - r.length), ''),
                  ],
                )
                .toList(),
            columnCount: colCount,
          ),
        );
      } else {
        for (final line in lines) {
          elements.add(DocxParagraphElement(text: line.trim()));
        }
      }
    }
    return elements;
  }

  static List<OcrLine> _groupRowIntoCells(List<OcrLine> row, double hMed) {
    if (row.length <= 1) return row;
    final cells = <OcrLine>[row.first];
    final cellGapThresh = math.max(0.045, hMed * 1.65);

    for (var i = 1; i < row.length; i++) {
      final prev = cells.last;
      final cur = row[i];
      final gap = cur.box.left - prev.box.right;
      if (gap < cellGapThresh) {
        cells[cells.length - 1] = OcrLine(
          text: joinSmart(prev.text, cur.text),
          box: OcrRect(
            left: math.min(prev.box.left, cur.box.left),
            top: math.min(prev.box.top, cur.box.top),
            right: math.max(prev.box.right, cur.box.right),
            bottom: math.max(prev.box.bottom, cur.box.bottom),
          ),
          confidence: (prev.confidence + cur.confidence) * 0.5,
        );
      } else {
        cells.add(cur);
      }
    }
    return cells;
  }

  static DocxTableElement _buildTable(List<List<OcrLine>> tableRows) {
    // Discover canonical column X anchors from cell left boundaries.
    final colAnchors = <double>[];
    final allLefts = <double>[
      for (final r in tableRows)
        for (final c in r) c.box.left,
    ]..sort();

    for (final x in allLefts) {
      if (colAnchors.isEmpty || (x - colAnchors.last).abs() > 0.085) {
        colAnchors.add(x);
      }
    }

    final maxCols = tableRows.fold<int>(2, (m, r) => math.max(m, r.length));
    final colCount = math.max(maxCols, colAnchors.length).clamp(2, 8);
    while (colAnchors.length > colCount) {
      // Merge the two closest anchors.
      var bestIdx = 0;
      var bestDist = double.infinity;
      for (var i = 0; i < colAnchors.length - 1; i++) {
        final d = colAnchors[i + 1] - colAnchors[i];
        if (d < bestDist) {
          bestDist = d;
          bestIdx = i;
        }
      }
      colAnchors[bestIdx] = (colAnchors[bestIdx] + colAnchors[bestIdx + 1]) * 0.5;
      colAnchors.removeAt(bestIdx + 1);
    }

    final gridRows = <List<String>>[];
    for (final r in tableRows) {
      final rowCells = List<String>.filled(colAnchors.length, '');
      for (final cell in r) {
        var bestCol = 0;
        var bestDist = double.infinity;
        for (var c = 0; c < colAnchors.length; c++) {
          final d = (cell.box.left - colAnchors[c]).abs();
          if (d < bestDist) {
            bestDist = d;
            bestCol = c;
          }
        }
        rowCells[bestCol] = rowCells[bestCol].isEmpty
            ? cell.text
            : joinSmart(rowCells[bestCol], cell.text);
      }
      gridRows.add(rowCells);
    }

    return DocxTableElement(rows: gridRows, columnCount: colAnchors.length);
  }
}

/// Pure-Dart standard Microsoft Word (`.docx` / OpenXML) generator.
///
/// Produces standards-compliant `.docx` packages compatible with Microsoft Word,
/// WPS Office, LibreOffice Writer, and Apple Pages — 100% offline with zero branding.
class DocxGenerator {
  const DocxGenerator._();

  /// Generates a complete `.docx` file byte buffer from one or more scanned pages.
  static Uint8List buildDocx({
    required List<DocxPageInput> pages,
    required DocxExportMode mode,
    String? documentTitle,
    bool includePageHeaders = false,
  }) {
    final archive = Archive();
    final mediaFiles = <({String rId, String name, Uint8List bytes})>[];
    final bodyXml = StringBuffer();

    var nextRelId = 2; // rId1 is reserved for word/styles.xml
    var nextDocPrId = 1;

    for (var pIdx = 0; pIdx < pages.length; pIdx++) {
      final page = pages[pIdx];
      if (pIdx > 0) {
        bodyXml.write('<w:p><w:r><w:br w:type="page"/></w:r></w:p>');
      }

      if (includePageHeaders && pages.length > 1) {
        bodyXml.write(
          _buildParagraphXml(
            DocxParagraphElement(
              text: 'Page ${pIdx + 1} / ${pages.length}',
              alignment: DocxAlignment.right,
            ),
            colorHex: '64748B',
            fontSizeHalfPt: 18,
          ),
        );
      }

      // Embed scanned page image in Image+Text mode (or if page has no OCR text).
      final shouldEmbedImage = page.imageBytes != null &&
          page.imageBytes!.isNotEmpty &&
          (mode == DocxExportMode.imageAndText ||
              ((page.overrideText ?? page.ocr.fullText).trim().isEmpty));

      if (shouldEmbedImage) {
        final rawImg = page.imageBytes!;
        final rId = 'rId${nextRelId++}';
        final isPng = _looksLikePng(rawImg);
        final mediaName = 'image${mediaFiles.length + 1}.${isPng ? 'png' : 'jpg'}';
        mediaFiles.add((rId: rId, name: mediaName, bytes: rawImg));

        var imgW = page.imageWidth;
        var imgH = page.imageHeight;
        if (imgW <= 0 || imgH <= 0) {
          final decoded = img.decodeImage(rawImg);
          imgW = decoded?.width ?? 1240;
          imgH = decoded?.height ?? 1754;
        }
        bodyXml.write(
          _buildImageParagraphXml(
            rId: rId,
            docPrId: nextDocPrId++,
            name: mediaName,
            pixelWidth: imgW,
            pixelHeight: imgH,
            compactForImageAndText: mode == DocxExportMode.imageAndText &&
                (page.overrideText ?? page.ocr.fullText).trim().isNotEmpty,
          ),
        );
      }

      // Determine structured elements from user-edited text or geometric OCR result.
      final List<DocxElement> elements;
      final edited = page.overrideText?.trim();
      final autoPlain = OcrLayoutAnalyzer.toCleanPlainText(page.ocr);
      if (edited != null && edited != autoPlain && edited != page.ocr.fullText.trim()) {
        elements = OcrLayoutAnalyzer.parsePlainText(edited);
      } else {
        elements = OcrLayoutAnalyzer.analyze(page.ocr);
      }

      for (final el in elements) {
        switch (el) {
          case DocxParagraphElement():
            bodyXml.write(_buildParagraphXml(el));
            break;
          case DocxTableElement():
            bodyXml.write(_buildTableXml(el));
            break;
        }
      }
    }

    if (bodyXml.isEmpty) {
      bodyXml.write(
        _buildParagraphXml(const DocxParagraphElement(text: '')),
      );
    }

    // Section properties: standard A4 portrait (210mm x 297mm = 11906 x 16838 twips).
    bodyXml.write(
      '<w:sectPr>'
      '<w:pgSz w:w="11906" w:h="16838"/>'
      '<w:pgMar w:top="1080" w:right="1080" w:bottom="1080" w:left="1080" '
      'w:header="708" w:footer="708" w:gutter="0"/>'
      '</w:sectPr>',
    );

    final documentXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        '<w:document '
        'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
        'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" '
        'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">'
        '<w:body>$bodyXml</w:body>'
        '</w:document>';

    _addUtf8File(archive, '[Content_Types].xml', _buildContentTypesXml(mediaFiles));
    _addUtf8File(archive, '_rels/.rels', _rootRelsXml);
    _addUtf8File(
      archive,
      'word/_rels/document.xml.rels',
      _buildDocumentRelsXml(mediaFiles),
    );
    _addUtf8File(archive, 'word/styles.xml', _stylesXml);
    _addUtf8File(archive, 'word/document.xml', documentXml);

    for (final media in mediaFiles) {
      archive.addFile(
        ArchiveFile('word/media/${media.name}', media.bytes.length, media.bytes),
      );
    }

    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded);
  }

  /// Generates a clean UTF-8 plain text (`.txt`) export across all pages.
  static Uint8List buildPlainTextBytes({
    required List<DocxPageInput> pages,
  }) {
    final buf = StringBuffer();
    for (var i = 0; i < pages.length; i++) {
      if (i > 0) {
        buf.write('\n\n--- Page ${i + 1} ---\n\n');
      }
      final p = pages[i];
      final txt = (p.overrideText ?? OcrLayoutAnalyzer.toCleanPlainText(p.ocr)).trim();
      buf.write(txt);
    }
    return Uint8List.fromList(utf8.encode(buf.toString()));
  }

  static void _addUtf8File(Archive archive, String path, String content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(path, bytes.length, bytes));
  }

  static bool _looksLikePng(Uint8List bytes) =>
      bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47;

  static String _escapeXml(String input) {
    // Strip illegal XML 1.0 control characters before entity escaping.
    final buf = StringBuffer();
    for (final rune in input.runes) {
      if (rune == 0x09 ||
          rune == 0x0A ||
          rune == 0x0D ||
          (rune >= 0x20 && rune <= 0xD7FF) ||
          (rune >= 0xE000 && rune <= 0xFFFD) ||
          (rune >= 0x10000 && rune <= 0x10FFFF)) {
        switch (rune) {
          case 0x26:
            buf.write('&amp;');
            break;
          case 0x3C:
            buf.write('&lt;');
            break;
          case 0x3E:
            buf.write('&gt;');
            break;
          case 0x22:
            buf.write('&quot;');
            break;
          case 0x27:
            buf.write('&apos;');
            break;
          default:
            buf.writeCharCode(rune);
        }
      }
    }
    return buf.toString();
  }

  static String _buildParagraphXml(
    DocxParagraphElement el, {
    String? colorHex,
    int? fontSizeHalfPt,
  }) {
    final pPr = StringBuffer('<w:pPr>');
    if (el.headingLevel == 1) {
      pPr.write('<w:pStyle w:val="Heading1"/>');
    } else if (el.headingLevel == 2) {
      pPr.write('<w:pStyle w:val="Heading2"/>');
    }
    pPr.write('<w:spacing w:before="60" w:after="120" w:line="300" w:lineRule="auto"/>');
    if (el.firstLineIndent && el.headingLevel == 0) {
      // Standard 2-character Chinese first-line indent (420 twips).
      pPr.write('<w:ind w:firstLine="420"/>');
    }
    if (el.alignment == DocxAlignment.center) {
      pPr.write('<w:jc w:val="center"/>');
    } else if (el.alignment == DocxAlignment.right) {
      pPr.write('<w:jc w:val="right"/>');
    }
    pPr.write('</w:pPr>');

    final rPr = StringBuffer('<w:rPr>');
    rPr.write(
      '<w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Microsoft YaHei" w:cs="Calibri"/>',
    );
    if (el.headingLevel == 1 || el.headingLevel == 2) {
      rPr.write('<w:b/>');
    }
    if (colorHex != null) {
      rPr.write('<w:color w:val="$colorHex"/>');
    }
    if (el.headingLevel == 1) {
      rPr.write('<w:sz w:val="32"/><w:szCs w:val="32"/>');
    } else if (el.headingLevel == 2) {
      rPr.write('<w:sz w:val="26"/><w:szCs w:val="26"/>');
    } else {
      final sz = fontSizeHalfPt ?? 22;
      rPr.write('<w:sz w:val="$sz"/><w:szCs w:val="$sz"/>');
    }
    rPr.write('</w:rPr>');

    final escaped = _escapeXml(el.text);
    return '<w:p>$pPr<w:r>$rPr<w:t xml:space="preserve">$escaped</w:t></w:r></w:p>';
  }

  static String _buildTableXml(DocxTableElement table) {
    // Total A4 content width = 11906 - 2*1080 = 9746 twips.
    const totalWidthTwips = 9746;
    final cols = math.max(1, table.columnCount);
    final colW = totalWidthTwips ~/ cols;

    final buf = StringBuffer();
    buf.write('<w:tbl>');
    buf.write(
      '<w:tblPr>'
      '<w:tblW w:w="$totalWidthTwips" w:type="dxa"/>'
      '<w:tblBorders>'
      '<w:top w:val="single" w:sz="4" w:space="0" w:color="CBD5E1"/>'
      '<w:left w:val="single" w:sz="4" w:space="0" w:color="CBD5E1"/>'
      '<w:bottom w:val="single" w:sz="4" w:space="0" w:color="CBD5E1"/>'
      '<w:right w:val="single" w:sz="4" w:space="0" w:color="CBD5E1"/>'
      '<w:insideH w:val="single" w:sz="4" w:space="0" w:color="E2E8F0"/>'
      '<w:insideV w:val="single" w:sz="4" w:space="0" w:color="E2E8F0"/>'
      '</w:tblBorders>'
      '<w:tblCellMar>'
      '<w:top w:w="80" w:type="dxa"/>'
      '<w:left w:w="120" w:type="dxa"/>'
      '<w:bottom w:w="80" w:type="dxa"/>'
      '<w:right w:w="120" w:type="dxa"/>'
      '</w:tblCellMar>'
      '</w:tblPr>',
    );

    buf.write('<w:tblGrid>');
    for (var c = 0; c < cols; c++) {
      buf.write('<w:gridCol w:w="$colW"/>');
    }
    buf.write('</w:tblGrid>');

    for (var r = 0; r < table.rows.length; r++) {
      final row = table.rows[r];
      final isHeader = r == 0;
      buf.write('<w:tr>');
      for (var c = 0; c < cols; c++) {
        final cellText = c < row.length ? row[c] : '';
        buf.write('<w:tc>');
        buf.write('<w:tcPr><w:tcW w:w="$colW" w:type="dxa"/>');
        if (isHeader) {
          buf.write('<w:shd w:val="clear" w:color="auto" w:fill="F1F5F9"/>');
        }
        buf.write('</w:tcPr>');
        buf.write(
          '<w:p><w:pPr><w:spacing w:before="20" w:after="20"/></w:pPr>'
          '<w:r><w:rPr>'
          '<w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Microsoft YaHei" w:cs="Calibri"/>'
          '${isHeader ? '<w:b/>' : ''}'
          '<w:sz w:val="20"/><w:szCs w:val="20"/>'
          '</w:rPr>'
          '<w:t xml:space="preserve">${_escapeXml(cellText)}</w:t></w:r></w:p>',
        );
        buf.write('</w:tc>');
      }
      buf.write('</w:tr>');
    }

    buf.write('</w:tbl>');
    buf.write('<w:p><w:pPr><w:spacing w:before="0" w:after="80"/></w:pPr></w:p>');
    return buf.toString();
  }

  static String _buildImageParagraphXml({
    required String rId,
    required int docPrId,
    required String name,
    required int pixelWidth,
    required int pixelHeight,
    required bool compactForImageAndText,
  }) {
    // 1 inch = 914400 EMUs. Max A4 printable width (~168mm) ≈ 6050000 EMUs.
    const maxW = 5800000;
    final maxH = compactForImageAndText ? 4800000 : 7800000;
    final aspect = pixelWidth / math.max(1, pixelHeight);
    var cx = maxW;
    var cy = (cx / aspect).round();
    if (cy > maxH) {
      cy = maxH;
      cx = (cy * aspect).round();
    }

    return '<w:p>'
        '<w:pPr><w:spacing w:before="40" w:after="160"/><w:jc w:val="center"/></w:pPr>'
        '<w:r><w:drawing>'
        '<wp:inline distT="0" distB="0" distL="0" distR="0">'
        '<wp:extent cx="$cx" cy="$cy"/>'
        '<wp:effectExtent l="0" t="0" r="0" b="0"/>'
        '<wp:docPr id="$docPrId" name="${_escapeXml(name)}"/>'
        '<wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr>'
        '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
        '<pic:pic>'
        '<pic:nvPicPr>'
        '<pic:cNvPr id="${docPrId + 10000}" name="${_escapeXml(name)}"/>'
        '<pic:cNvPicPr/>'
        '</pic:nvPicPr>'
        '<pic:blipFill>'
        '<a:blip r:embed="$rId"/>'
        '<a:stretch><a:fillRect/></a:stretch>'
        '</pic:blipFill>'
        '<pic:spPr>'
        '<a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm>'
        '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>'
        '</pic:spPr>'
        '</pic:pic>'
        '</a:graphicData></a:graphic>'
        '</wp:inline>'
        '</w:drawing></w:r>'
        '</w:p>';
  }

  static String _buildContentTypesXml(
    List<({String rId, String name, Uint8List bytes})> mediaFiles,
  ) {
    final hasPng = mediaFiles.any((m) => m.name.endsWith('.png'));
    final hasJpg = mediaFiles.any((m) => m.name.endsWith('.jpg'));
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '${hasJpg ? '<Default Extension="jpg" ContentType="image/jpeg"/>' : ''}'
        '${hasPng ? '<Default Extension="png" ContentType="image/png"/>' : ''}'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>'
        '</Types>';
  }

  static String _buildDocumentRelsXml(
    List<({String rId, String name, Uint8List bytes})> mediaFiles,
  ) {
    final buf = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n')
      ..write(
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">',
      )
      ..write(
        '<Relationship Id="rId1" '
        'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" '
        'Target="styles.xml"/>',
      );
    for (final m in mediaFiles) {
      buf.write(
        '<Relationship Id="${m.rId}" '
        'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" '
        'Target="media/${m.name}"/>',
      );
    }
    buf.write('</Relationships>');
    return buf.toString();
  }

  static const String _rootRelsXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" '
      'Target="word/document.xml"/>'
      '</Relationships>';

  static const String _stylesXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
      '<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
      '<w:docDefaults><w:rPrDefault><w:rPr>'
      '<w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Microsoft YaHei" w:cs="Calibri"/>'
      '<w:sz w:val="22"/><w:szCs w:val="22"/>'
      '</w:rPr></w:rPrDefault></w:docDefaults>'
      '<w:style w:type="paragraph" w:default="1" w:styleId="Normal">'
      '<w:name w:val="Normal"/>'
      '</w:style>'
      '<w:style w:type="paragraph" w:styleId="Heading1">'
      '<w:name w:val="heading 1"/><w:basedOn w:val="Normal"/>'
      '<w:pPr><w:keepNext/><w:spacing w:before="200" w:after="120"/></w:pPr>'
      '<w:rPr><w:b/><w:sz w:val="32"/><w:szCs w:val="32"/></w:rPr>'
      '</w:style>'
      '<w:style w:type="paragraph" w:styleId="Heading2">'
      '<w:name w:val="heading 2"/><w:basedOn w:val="Normal"/>'
      '<w:pPr><w:keepNext/><w:spacing w:before="160" w:after="80"/></w:pPr>'
      '<w:rPr><w:b/><w:sz w:val="26"/><w:szCs w:val="26"/></w:rPr>'
      '</w:style>'
      '</w:styles>';
}
