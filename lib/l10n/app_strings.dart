import '../models/scan_filter.dart';
import '../models/watermark_config.dart';

/// Bilingual (Simplified Chinese default + English) UI strings.
class AppStrings {
  const AppStrings(this.isZh);

  final bool isZh;

  String get appName => 'Local Scan';
  String get appTagline =>
      isZh ? '无广告 · 默认零水印 · 纯本地离线' : 'No Ads · Zero Forced Watermark · Offline';
  String get langToggleLabel => isZh ? 'EN' : '中文';
  String get langToggleTooltip => isZh ? 'Switch to English' : '切换为简体中文';

  // Home screen
  String get searchHint => isZh
      ? '搜索文档名称、分类或已识别文字...'
      : 'Search titles, folders, or OCR text...';
  String get allDocs => isZh ? '全部' : 'All';
  String get folderDefault => isZh ? '文档' : 'Docs';
  String get folderIdCard => isZh ? '证件' : 'ID Cards';
  String get folderContract => isZh ? '合同' : 'Contracts';
  String get folderReceipt => isZh ? '票据' : 'Receipts';
  String get folderNotes => isZh ? '笔记' : 'Notes';

  String folderLabel(String key) {
    switch (key) {
      case 'all':
        return allDocs;
      case 'id_card':
        return folderIdCard;
      case 'contract':
        return folderContract;
      case 'receipt':
        return folderReceipt;
      case 'notes':
        return folderNotes;
      default:
        return folderDefault;
    }
  }

  String get quickCamera => isZh ? '拍照扫描' : 'Camera Scan';
  String get quickGallery => isZh ? '相册导入' : 'From Gallery';
  String get quickIdCard => isZh ? '证件 A4 拼版' : 'ID Card A4';
  String get quickSample => isZh ? '示例体验' : 'Try Sample';

  String get emptyTitle => isZh ? '还没有扫描文档' : 'No scanned documents yet';
  String get emptySubtitle => isZh
      ? '完全离线运行，绝无广告与强制水印。\n支持拍照、相册批量导入、离线文字识别、转 Word 与证件 1:1 拼版。'
      : '100% on-device offline processing with zero ads and zero forced watermarks.\nScan via camera, gallery, offline OCR, Word (.docx) export, or ID card A4 mode.';
  String get emptyTrySampleBtn =>
      isZh ? '载入倾斜阴影示例，体验自动切边与水印' : 'Load crooked sample to test edge crop & watermark';

  String pagesCount(int n) => isZh ? '$n 页' : '$n ${n == 1 ? 'page' : 'pages'}';
  String get watermarkOffBadge => isZh ? '无水印' : 'No Watermark';
  String get watermarkOnBadge => isZh ? '自定义水印' : 'Custom Mark';
  String get idCardBadge => isZh ? '证件 1:1' : 'ID 1:1';
  String get ocrDoneBadge => isZh ? '已识字' : 'OCR';

  // Crop screen
  String get cropTitle => isZh ? '调整文档边界' : 'Adjust Document Edges';
  String get cropHint => isZh
      ? '拖动四角或边中点精准对齐，支持实时放大镜'
      : 'Drag any corner or edge midpoint with live loupe';
  String get autoDetect => isZh ? '自动识别' : 'Auto Detect';
  String get cardDetect => isZh ? '卡片识别' : 'Card Snap';
  String get fullFrame => isZh ? '全图' : 'Full';
  String get rotate90 => isZh ? '旋转' : 'Rotate';
  String get nextStep => isZh ? '下一步：增强' : 'Next: Enhance';
  String get aspectAuto => isZh ? '自适应比例' : 'Auto Ratio';
  String get aspectA4 => isZh ? 'A4 竖版' : 'A4 Portrait';
  String get aspectA4Land => isZh ? 'A4 横版' : 'A4 Land';
  String get aspectIdCard => isZh ? '卡片 / 证件' : 'ID / Card';
  String get aspectLetter => isZh ? 'Letter' : 'Letter';

  String aspectLabel(AspectRatioLock lock) {
    switch (lock) {
      case AspectRatioLock.auto:
        return aspectAuto;
      case AspectRatioLock.a4Portrait:
        return aspectA4;
      case AspectRatioLock.a4Landscape:
        return aspectA4Land;
      case AspectRatioLock.idCard:
        return aspectIdCard;
      case AspectRatioLock.letter:
        return aspectLetter;
    }
  }

  // Enhance screen
  String get enhanceTitle => isZh ? '画质增强与滤镜' : 'Enhance & Filters';
  String get brightness => isZh ? '亮度' : 'Brightness';
  String get contrast => isZh ? '对比度' : 'Contrast';
  String get resetAdjust => isZh ? '重置' : 'Reset';
  String get saveScan => isZh ? '完成保存' : 'Save Scan';
  String get customWatermarkBtn => isZh ? '自定义水印' : 'Watermark';

  String filterLabel(ScanFilterType type) {
    switch (type) {
      case ScanFilterType.original:
        return isZh ? '原图' : 'Original';
      case ScanFilterType.smartEnhance:
        return isZh ? '智能增强' : 'Smart HD';
      case ScanFilterType.deshadow:
        return isZh ? '去阴影增白' : 'Deshadow';
      case ScanFilterType.blackAndWhite:
        return isZh ? '黑白扫描' : 'B&W Scan';
      case ScanFilterType.grayscale:
        return isZh ? '灰度清晰' : 'Grayscale';
      case ScanFilterType.inkSave:
        return isZh ? '省墨打印' : 'Ink Save';
    }
  }

  // Watermark Studio
  String get watermarkStudioTitle => isZh ? '自定义水印工作台' : 'Custom Watermark Studio';
  String get watermarkEnableLabel => isZh ? '启用自定义水印' : 'Enable Custom Watermark';
  String get watermarkDefaultOffNote => isZh
      ? '默认完全关闭，导出 100% 无水印；仅在你需要防盗用或标注用途时开启'
      : 'OFF by default for 100% clean exports. Enable only when you want your own watermark.';
  String get watermarkTextLabel => isZh ? '水印文字（支持中文/英文/符号）' : 'Watermark text (CJK & Latin supported)';
  String get watermarkTextHint =>
      isZh ? '例：仅限办理银行业务使用 · 他用无效' : 'e.g. FOR VERIFICATION ONLY · DO NOT COPY';
  String get watermarkIncludeDate => isZh ? '自动附加今日日期' : 'Append today\'s date';
  String get watermarkAntiTamper => isZh ? '防 AI 去水印微扰动' : 'Anti-AI micro-jitter';
  String get watermarkAntiTamperDesc =>
      isZh ? '为平铺网格加入细微角度与位移错落，提高证件防盗用强度' : 'Subtle per-tile offset & angle jitter to deter automated stripping';
  String get watermarkPresets => isZh ? '快捷模板' : 'Quick Presets';
  String get saveAsPreset => isZh ? '存为我的模板' : 'Save Preset';
  String get applyWatermark => isZh ? '应用水印设置' : 'Apply Watermark';
  String get clearWatermark => isZh ? '关闭水印（还原纯净）' : 'Disable (Clean Export)';
  String get layoutMode => isZh ? '排版样式' : 'Layout';
  String get opacityLabel => isZh ? '透明度' : 'Opacity';
  String get fontSizeLabel => isZh ? '字号' : 'Size';
  String get angleLabel => isZh ? '旋转角度' : 'Angle';
  String get spacingLabel => isZh ? '平铺间距' : 'Spacing';
  String get colorLabel => isZh ? '文字颜色' : 'Color';
  String get cornerPositionLabel => isZh ? '位置' : 'Position';

  String watermarkModeLabel(WatermarkMode mode) {
    switch (mode) {
      case WatermarkMode.tiled:
        return isZh ? '全屏斜排平铺' : 'Tiled Grid';
      case WatermarkMode.diagonalCenter:
        return isZh ? '居中印章' : 'Center Stamp';
      case WatermarkMode.corner:
        return isZh ? '角落标记' : 'Corner';
      case WatermarkMode.marginStamp:
        return isZh ? '白边声明' : 'White Margin';
    }
  }

  String cornerLabel(WatermarkCorner corner) {
    switch (corner) {
      case WatermarkCorner.topLeft:
        return isZh ? '左上' : 'Top-L';
      case WatermarkCorner.topRight:
        return isZh ? '右上' : 'Top-R';
      case WatermarkCorner.bottomLeft:
        return isZh ? '左下' : 'Bot-L';
      case WatermarkCorner.bottomRight:
        return isZh ? '右下' : 'Bot-R';
      case WatermarkCorner.bottomCenter:
        return isZh ? '底居中' : 'Bot-C';
    }
  }

  // Document detail
  String get addPage => isZh ? '续拍 / 加页' : 'Add Page';
  String get editCrop => isZh ? '重新切边' : 'Re-Crop';
  String get editFilter => isZh ? '滤镜' : 'Filter';
  String get ocrAction => isZh ? '文字识别' : 'OCR Text';
  String get ocrAndWordAction => isZh ? '文字识别 / 转 Word' : 'OCR & Word';
  String get watermark => isZh ? '水印' : 'Watermark';
  String get exportBtn => isZh ? '导出 / 分享' : 'Export / Share';
  String get renameDoc => isZh ? '重命名文档' : 'Rename Document';
  String get moveFolder => isZh ? '移动分类' : 'Change Folder';
  String get deleteDoc => isZh ? '删除文档' : 'Delete Document';
  String get deletePage => isZh ? '删除当前页' : 'Delete Page';
  String get movePageLeft => isZh ? '前移一页' : 'Move Page Left';
  String get movePageRight => isZh ? '后移一页' : 'Move Page Right';
  String get confirmDelete => isZh ? '确认删除' : 'Confirm Delete';
  String get cancel => isZh ? '取消' : 'Cancel';
  String get confirm => isZh ? '确定' : 'Confirm';
  String get processing => isZh ? '正在本地处理...' : 'Processing locally...';

  // OCR Proofing & Word Conversion
  String get ocrScreenTitle => isZh ? '离线文字识别与校对' : 'Offline OCR & Proofing';
  String get ocrRunning => isZh ? '正在纯本地离线识字...' : 'Recognizing text offline...';
  String ocrBatchProgress(int current, int total) =>
      isZh ? '正在离线识别第 $current / $total 页...' : 'Offline OCR page $current / $total...';
  String get ocrAllPagesBtn => isZh ? '识别全部页' : 'OCR All';
  String get ocrRerunBtn => isZh ? '重新识别' : 'Re-OCR';
  String get ocrCopyAllBtn => isZh ? '复制全文' : 'Copy';
  String get ocrCopiedNotice => isZh ? '已复制识别文字到剪贴板' : 'Copied recognized text to clipboard';
  String get ocrExportWordBtn => isZh ? '导出 Word' : 'Export Word';
  String get ocrExportTxtBtn => isZh ? 'TXT' : 'TXT';
  String get ocrTogglePreview => isZh ? '显隐原图对照' : 'Toggle image';
  String get ocrTapBlockHint =>
      isZh ? '点击图中文字框可高亮定位，下方文字可直接编辑' : 'Tap text boxes above to highlight; edit freely below';
  String get ocrEditorHint =>
      isZh ? '点击「重新识别」提取本页文字，或在此手动输入 / 修改...' : 'Tap Re-OCR to extract text, or edit directly here...';
  String ocrCharCount(int n) => isZh ? '$n 字' : '$n chars';
  String get ocrEmptyResult =>
      isZh ? '本页未检测到明显文字，可尝试切换高清滤镜后重新识别' : 'No text detected on this page. Try another filter and re-run OCR.';
  String get ocrUnavailableWeb =>
      isZh ? '纯离线中英文 OCR 引擎内置于 Android / iOS 手机端 App；网页预览暂不可用。' : 'On-device offline OCR runs in the Android & iOS apps (unavailable in Web preview).';
  String get ocrSavedHint => isZh ? '已本地保存，支持首页全文搜索' : 'Saved locally & indexed for search';

  // ID Card Combo
  String get idCardTitle => isZh ? '证件正反面 A4 1:1 拼版' : 'ID Card 1:1 A4 Combo';
  String get idCardSubtitle => isZh
      ? '按身份证真实尺寸（85.6×54mm）排版至标准 A4，可直接打印或一键叠加防盗水印'
      : 'Composes front & back at exact 85.6×54mm scale onto A4, ready for print or custom watermark.';
  String get frontSide => isZh ? '人像面（正面）' : 'Front Side';
  String get backSide => isZh ? '国徽面（反面）' : 'Back Side';
  String get tapToCapture => isZh ? '拍照或从相册选取' : 'Camera or Gallery';
  String get loadSampleId => isZh ? '载入示例证件体验' : 'Load Sample ID';
  String get composeA4 => isZh ? '生成 A4 拼版并进入水印/导出' : 'Generate A4 Sheet';
  String get cutGuides => isZh ? '显示裁剪对齐参考线' : 'Show subtle cut guides';

  // Export Sheet
  String get exportTitle => isZh ? '导出与分享' : 'Export & Share';
  String get exportFormat => isZh ? '导出格式' : 'Format';
  String get formatPdf => isZh ? '多页 PDF' : 'Multi-page PDF';
  String get formatDocx => isZh ? 'Word (.docx)' : 'Word (.docx)';
  String get formatTxt => isZh ? '纯文本 (.txt)' : 'Plain Text (.txt)';
  String get formatLongImg => isZh ? '拼接长图' : 'Long Image';
  String get formatJpg => isZh ? '高清 JPG' : 'HD JPG';
  String get formatPng => isZh ? '无损 PNG' : 'Lossless PNG';
  String get docxModeLabel => isZh ? 'Word 排版模式' : 'Word Layout Mode';
  String get docxModeEditable => isZh ? '智能可编辑排版' : 'Editable Layout';
  String get docxModeImageText => isZh ? '原图 + 文字对照' : 'Image + Text';
  String get docxModeEditableDesc =>
      isZh ? '自动还原标题、段落、对齐与多列表格，WPS / Word 打开直接编辑' : 'Reconstructs headings, paragraphs, alignments & tables for direct editing';
  String get docxModeImageTextDesc =>
      isZh ? '每页上方保留清晰扫描原图，下方附带可编辑文字，适合绘本/证书/图章页' : 'Keeps crisp scan image on top with editable text below';
  String get pdfSize => isZh ? 'PDF 纸张尺寸' : 'PDF Page Size';
  String get pdfMargin => isZh ? '页边距' : 'Margins';
  String get marginNone => isZh ? '无边距' : 'None';
  String get marginSmall => isZh ? '窄 (16pt)' : 'Narrow';
  String get marginStandard => isZh ? '标准 (36pt)' : 'Standard';
  String get pageNumbers => isZh ? '添加页码 (1/N)' : 'Page Numbers (1/N)';
  String get imageQuality => isZh ? '画质压缩' : 'Quality';
  String get qualityStandard => isZh ? '均衡 (80%)' : 'Balanced';
  String get qualityHigh => isZh ? '高清 (90%)' : 'High';
  String get qualityMax => isZh ? '超清 (96%)' : 'Max';
  String get watermarkStatusClean =>
      isZh ? '当前导出：纯净无水印（0 广告、0 软件标识）' : 'Current export: 100% Clean (Zero Watermark)';
  String watermarkStatusCustom(String text) =>
      isZh ? '当前导出将附带你的自定义水印：$text' : 'Custom watermark active: $text';
  String get editWatermarkInline => isZh ? '设置水印' : 'Configure';
  String get exportAndShareBtn => isZh ? '生成并分享 / 下载' : 'Export & Share';
  String get saveLocalOnlyBtn => isZh ? '仅保存到本地' : 'Save Locally';
  String get exportFailed => isZh ? '导出失败' : 'Export failed';
  String exportSuccess(String info) => isZh ? '导出成功：$info' : 'Exported: $info';

  // Settings & Privacy Audit
  String get settingsTitle => isZh ? '设置与隐私审计' : 'Settings & Privacy';
  String get privacyAuditHeader => isZh ? '零广告 · 零网络权限承诺' : 'Zero-Ad & Offline Guarantee';
  String get privacyAuditBody => isZh
      ? '• Android 正式版清单不申请 INTERNET 权限（离线 OCR 与 Word 生成均 100% 端侧运行）\n• 零广告 SDK、零埋点分析、零云端上传\n• 默认导出 100% 无水印，绝不植入软件 Logo\n• 所有扫描件、识别文字与自定义水印模板仅保存在你的手机本地'
      : '• Release Android manifest requests ZERO INTERNET permission (OCR & Word export run 100% on-device)\n• Zero ad SDKs, zero analytics, zero cloud uploads\n• Default exports are 100% watermark-free with zero app branding\n• All scans, OCR text, and custom watermark templates stay strictly on-device';
  String get languageLabel => isZh ? '界面语言 (中英双语)' : 'Language (Bilingual)';
  String get languageSystem => isZh ? '跟随系统' : 'Auto';
  String get themeLabel => isZh ? '外观主题' : 'Appearance';
  String get themeSystem => isZh ? '跟随系统' : 'System';
  String get themeLight => isZh ? '纸感浅色' : 'Light';
  String get themeDark => isZh ? '护眼深色' : 'Dark';
  String get myPresets => isZh ? '我的自定义水印模板' : 'My Watermark Presets';
  String get noCustomPresets =>
      isZh ? '暂无自建模板，可在水印工作台中一键保存常用文案' : 'No saved custom presets yet.';
  String get localStorage => isZh ? '本地存储占用' : 'Local Vault Storage';
  String get clearAllData => isZh ? '清空本地扫描数据' : 'Clear All Local Scans';
  String get clearAllConfirm =>
      isZh ? '将永久删除本机保存的所有扫描文档（不会影响已导出的文件），确定继续？' : 'Permanently delete all scans stored inside the app vault?';
  String get appVersionLabel => isZh ? '版本信息' : 'Version';
}
