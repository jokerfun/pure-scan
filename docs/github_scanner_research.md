# GitHub 开源手机端文档扫描 App 调研报告

> 调研日期：2026-12-29 | 核心筛选条件：**无广告 · 无强制水印 · 支持离线隐私 · 自定义水印能力（尤其支持中文证件水印）**

## 1. 主流开源项目横向对比

通过 GitHub API 与源码审计，梳理出目前最活跃、口碑最好的开源移动端扫描项目：

| 项目 | Stars | 平台 | 技术栈 | 协议 | 无广告 / 无强制水印 | 自定义水印 | 中文水印支持 | 亮点与不足 |
| --- | ---: | --- | --- | --- | :---: | :---: | :---: | --- |
| [**OSS-DocumentScanner**](https://github.com/ossappscollective/OSS-DocumentScanner) | 2,816 | Android / iOS | NativeScript + C++ OpenCV | MIT | ✅ / ✅ | ❌ | ❌ | 功能最全（自动切边、多滤镜、离线 Tesseract OCR、PDF 加密、WebDAV 同步），但**不支持自定义水印** |
| [**OpenScan**](https://github.com/ethereal-developers/OpenScan) | 1,911 | Android | Flutter (Dart) | BSD-3 | ✅ / ✅ | ❌ | ❌ | 轻量、无广告、隐私友好，但功能较基础、无自定义水印 |
| [**OpenNoteScanner**](https://github.com/allgood/OpenNoteScanner) | 1,548 | Android | Kotlin + OpenCV | GPL-3.0 | ✅ / ✅ | ❌ | ❌ | 老牌经典，手写笔记扫描好，但界面较旧、无自定义水印 |
| [**FairScan**](https://github.com/pynicolas/FairScan) | 1,194 | Android | Kotlin + LiteRT ML | GPL-3.0 | ✅ / ✅ | ❌ | ❌ | 极简设计、端侧 ML 自动分割文档、权限极少（无网络权限），但不可加自定义水印 |
| [**OpenScanner**](https://github.com/pencilresearch/OpenScanner) | 1,123 | iOS / visionOS | SwiftUI + VisionKit | MIT | ✅ / ✅ | ❌ | ❌ | 苹果生态原生体验、调用系统 VisionKit，但仅限 iOS 且无自定义水印 |
| [**MakeACopy**](https://github.com/egdels/makeacopy) | 675 | Android | Java + NCNN + PaddleOCR V5 | Apache-2.0 | ✅ / ✅ | ❌ | ❌ | 完全离线、内置 PaddleOCR V5 支持中英双语可搜索 PDF，但无自定义水印（Full 版约 110 MB） |
| [**PDF Tools**](https://github.com/sammyZi/pdf-tools) | 183 | Android | Kotlin + Jetpack Compose | MIT | ✅ / ✅ | ⚠️ 仅英文 | ❌ | 24 个 PDF 工具 + 扫描 + 证件模式 + 水印工具；但审计源码 [`Pdf.kt`](https://github.com/sammyZi/pdf-tools/blob/main/app/src/main/java/com/sammyi57/pdftools/Pdf.kt) 发现其水印使用 `PDType1Font.HELVETICA_BOLD` (WinAnsi)，**输入中文会直接报错拒绝** |
| [**Scammer**](https://github.com/tamaraw01/scammer) | 4 | Web / Android / iOS | TypeScript + Rust/WASM | MIT | ✅ / ✅ | ✅ | ✅ | 支持四角/四边拖拽+放大镜、9 种滤镜、导出时可选自定义水印；但偏 Web/PWA 形态，缺少中文证件正反面 A4 拼版与预设防盗水印模板 |

> [!IMPORTANT]
> **核心缺口发现**：
> 1. 几乎所有高星开源扫描 App（`OSS-DocumentScanner`、`FairScan`、`MakeACopy`、`OpenScanner`）都做到了「无广告、无强制水印」，但**均缺少内置自定义水印工作台**。
> 2. 唯一内置扫描 + 水印的原生 Android 项目 `sammyZi/pdf-tools`，其底层 PDF 水印仅支持 WinAnsi 拉丁字符，**无法写入中文防盗用水印**（如「仅供办理 XX 业务使用，他用无效」）。
> 3. GitHub 上中文证件水印类工具（如 `zsxeee/watermark-helper`、`tqluffy/zjsy`）仅有网页加水印能力，没有相机扫描、自动切边、透视矫正、阴影消除与多页 PDF 管理。

## 2. 现有开源 App 推荐（如果你需要立即可用的第三方成品）

- **全能跨平台扫描（Android + iOS）**：首选 [OSS-DocumentScanner](https://github.com/ossappscollective/OSS-DocumentScanner/releases)（无广告、无水印、可离线 OCR）。
- **离线中文 OCR 可搜索 PDF（Android）**：首选 [MakeACopy](https://github.com/egdels/makeacopy/releases)（内置 PaddleOCR V5）。
- **iPhone 极简原生扫描**：首选 [OpenScanner](https://github.com/pencilresearch/OpenScanner)。
- **浏览器免安装 + 自定义水印**：可尝试 [Scammer](https://github.com/tamaraw01/scammer)。

## 3. 自研方案：PureScan（净扫）核心设计目标

针对上述生态缺口，我们将基于 **Flutter（Android / iOS / Web 三端统一代码库）** 自研并构建一款开源、纯离线、零广告、默认零水印且具备专业中文自定义水印能力的文档扫描 App —— **PureScan（净扫）**：

1. **零广告 · 零追踪 · 默认零水印**：
   - Release Android 清单不申请 `INTERNET` 权限，系统级保证文档数据永不离机。
   - 默认导出 **100% 无水印**；不附带任何软件 Logo 或推广页脚。
2. **自研端侧计算机视觉流水线（Pure Dart + Isolate 多线程）**：
   - **自动文档边缘检测**：下采样高斯平滑 → 梯度边缘提取 → 连通轮廓与多边形逼近（Douglas-Peucker）→ 最大凸四边形四角定位。
   - **精确 8 自由度透视矫正（Homography）**：高斯消元法求解精确逆单应矩阵 $H^{-1}$，双线性插值还原无畸变扫描件。
   - **6 种专业文档滤镜 + 亮度/对比度微调**：原图、智能增强、去阴影增白（背景光照估计除法，保留红章色彩）、自适应黑白（Sauvola/Bradley 积分图算法）、灰度增强、省墨打印。
   - **交互式裁切与放大镜（Loupe）**：支持拖拽四角与四边中点，拖动时实时显示局部放大镜精准对焦。
3. **专业自定义水印工作台（中文全支持）**：
   - 支持自定义任意中英文内容、一键插入日期、快捷证件防盗模板（银行开户、租房备案、入职社保、机密文件等）与个人模板保存。
   - **4 种排版模式**：全屏斜向交错平铺（推荐防盗）、居中单行斜印、四角/底栏标记、白边防伪声明。
   - 自由调节透明度、字号、旋转角度、疏密间距、颜色，并支持**防 AI 去水印微扰动**开关。
   - 渲染直接落图并嵌入高 DPI PDF，确保中文、符号、半透明斜排在图片与 PDF 中 100% 像素级一致。
4. **高频办公增强**：
   - **证件正反面 A4 1:1 拼版模式**：扫描正反面自动按身份证比例（85.6×54mm）排版至标准 A4，一键叠加防盗水印导出打印 PDF。
   - **多页文档管理与多格式导出**：支持多页 PDF（A4 / Letter / 原尺寸、页边距、质量、页码）、单页/批量 JPG/PNG、以及微信分享高频刚需的**竖向拼接长图**。
