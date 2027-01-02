# Local Scan

> **无广告 · 默认零水印（支持中文自定义防盗水印） · 纯本地离线文档扫描 App**
>
> **Ad-Free · Zero Forced Watermark (Customizable) · 100% Offline Mobile Document & Card Scanner**
>
> Built with Flutter for **Android / iOS / Web (PWA)** — bilingual **简体中文 / English** interface, all computer vision, image enhancement, watermarking, and PDF export run strictly on-device.

---

## 核心特性 | Key Features

### 1. 零广告 · 零网络权限 · 默认零水印 | Zero Ads · Zero Network · Clean by Default
- **Android 正式版不申请 `INTERNET` 权限**（CI 构建含 `aapt2` 自动门禁校验），操作系统级保证文档绝不离机。
- Release Android APKs declare **ZERO `INTERNET` permission** (verified automatically in CI via `aapt2`), zero ad SDKs, and zero telemetry.
- 默认导出 **100% 无水印**，绝不植入软件 Logo 或推广页脚 / Exports are **100% watermark-free by default**.

### 2. 多策略端侧视觉引擎（文档 & 卡片高精度四角校准 v4.1）| Multi-Strategy Edge & Card Detection v4.1
- **颜色相近、编织桌布 & 书籍封面专项突破**：结合连续平滑死区 `5×5` 微纹理图、强冷暖色度分离、无串色前景图、双尺度纹理抑制梯度、反内部横条走廊延续惩罚、外环前景密度守卫、62% 大跨度 1D 一致性外扩与多生成器共识加权，精准锁定同色桌布上的银行卡/身份证、带横幅分割线的书籍封面、翻开绘本及零色差白纸放白桌四角。
- **圆角卡片 & 杂乱桌面专项优化**：结合多通道色差背景建模、边界洪泛内部填洞、最小外接旋转矩形（Rotating Calipers）、防内拉亚像素直线拟合角点求交，精准锁定小面积圆角卡片（身份证、银行卡、名片）与倾斜纸张四角，抵抗桌布污渍与低曝光投射阴影。
- **透视纵横比自动恢复**：采用张正友（Zhang）透视矩形比例恢复公式 + 8 自由度单应透视矫正，消除斜拍压扁变形；裁切页支持 **2.4× 局部放大镜**、四角/四边中点微调及一键「卡片识别」。
- **6 种积分图文档滤镜**：原图、智能增强、去阴影增白（保留红色公章原色）、Sauvola 自适应黑白、灰度清晰、省墨打印。

### 3. 中英双语 & 专业自定义水印工作台 | Bilingual UI & Custom Watermark Studio
- **中英双语界面**：默认跟随系统语言自动切换，首页右上角提供一键 `中 / EN` 快捷切换，设置页支持「跟随系统 / 中文 / EN」。
- **中文全支持自定义水印**：支持任意中英文、自动附加日期、4 种模式（全屏斜排平铺、居中印章、角落标记、白边防伪声明）、透明度/字号/角度/间距/配色、**防 AI 去水印微扰动**与个人模板保存，Canvas 高 DPI 所见即所得落图并嵌入 PDF。

### 4. 证件 A4 1:1 拼版与多格式导出 | ID Card 1:1 A4 Combo & Multi-Format Export
- 身份证/证件正反面按 ISO 7810 ID-1（85.6×54mm）1:1 物理比例居中排版至 200 DPI 标准 A4。
- 支持多页 PDF（A4 / Letter / 原图尺寸、页边距、可选页码）、**Word（`.docx`）**、**纯文本（`.txt`）**、竖向拼接长图、高清 JPG、无损 PNG。

### 5. 纯离线中英文 OCR 识字 & 转 Word（`.docx`）| Offline OCR & Word Export
- **原生端侧离线 OCR**：Android 静态内嵌 ML Kit 中文+英文模型（无需 Google Play 服务，Release 清单移除 `INTERNET` 及遥测服务），iOS 调用系统原生 Apple Vision，零云端传输。
- **图文对照校对 & 首页全文检索**：点击原图文字框高亮定位、自由编辑修正并持久化到本地文档库，首页搜索框支持直接按扫描正文内容检索。
- **纯 Dart 标准 `.docx` 生成**：支持「智能可编辑排版」（自动识别标题、首行缩进段落、对齐及多列表格）与「原图 + 文字对照」双模式，WPS / Microsoft Word 直接打开编辑。

---

## 构建与测试 | Build & Test

```bash
# Install dependencies
flutter pub get

# Run all CV, card-detection, watermark, export, and widget tests
flutter test

# Build Android Release APKs (zero INTERNET permission)
flutter build apk --release --split-per-abi
flutter build apk --release

# Build iOS (requires macOS + Xcode)
flutter build ipa --release

# Build Web / PWA
flutter build web --release
```

## 官方正式签名指纹 | Official Release Signing Certificate

所有从 GitHub Releases 发布的正式 Android APK（自 `v1.0.2` 起）均由固定正式证书启用 **APK Signature Scheme v1 + v2 + v3** 签发，支持所有后续版本直接覆盖升级：

```text
Package: app.purescan.pure_scan
Owner:   CN=Local Scan, OU=Mobile, O=Local Scan Open Source, L=Global, ST=Global, C=CN
SHA-256: 35:3F:2C:E8:FF:4D:34:F0:32:08:E7:16:F4:3A:D8:3B:DD:AB:BB:A6:37:20:4F:70:5F:8A:4C:EF:23:9B:9E:2A
```

## 开源调研 | Research
详见 / See [`docs/github_scanner_research.md`](docs/github_scanner_research.md).

## License
[MIT License](LICENSE)
