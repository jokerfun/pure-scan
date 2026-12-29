# 净扫 PureScan

> **无广告 · 默认零水印（支持中文自定义防盗水印） · 纯本地离线文档扫描 App**
>
> 基于 Flutter 构建，一套代码覆盖 **Android / iOS / Web (PWA)**，所有计算机视觉处理、增强滤镜、水印渲染与 PDF 导出均 100% 在本机离线运行。

## 核心特性

### 1. 零广告 · 零强制水印 · 零云端上传
- **Android 正式版不申请 `INTERNET` 权限**，操作系统层面保证文档绝不上传。
- **零广告 SDK、零埋点分析、零登录弹窗**。
- **默认导出 100% 无水印**：绝不注入任何软件 Logo、推广页脚或隐形标识。

### 2. 端侧自研计算机视觉流水线（Pure Dart + Isolate 多线程）
- **自动文档四角检测 (`DocumentEdgeDetector`)**：5×5 高斯平滑 + Otsu 亮纸分割 / Sobel 边缘轮廓双路融合 + 凸包四边形逼近，自动锁定倾斜纸张边缘。
- **交互式裁切与放大镜 (`QuadCropOverlay`)**：支持拖拽四角及四边中点，拖动时实时显示 2.4× 圆形局部放大镜精准对焦；支持 90° 旋转、全图与比例锁定（自适应 / A4 竖横 / 身份证 85.6×54mm / Letter）。
- **精确 8 自由度透视矫正 (`HomographyMatrix`)**：高斯消元法求解逆单应矩阵 + 双线性插值展开无畸变扫描件。
- **6 种专业文档滤镜 (`DocumentFilters`)**：
  - `原图`、`智能增强`、`去阴影增白`（积分图光照除法，**保留红色公章与蓝色签字原色**）、`黑白扫描`（Sauvola/Bradley 积分图自适应阈值）、`灰度清晰`（2%–98% 自动色阶拉伸）、`省墨打印`。

### 3. 专业自定义水印工作台（全中文支持）
- 默认**完全关闭**；需要时可随时开启并实时所见即所得预览。
- **完整支持中文/英文/符号/日期自动附加**，直接通过 Canvas 高 DPI 渲染后嵌入图片与 PDF，彻底解决传统开源 PDF 工具（仅支持 WinAnsi 拉丁字体）无法写入中文水印的痛点。
- **4 种排版模式**：全屏斜排交错平铺、居中印章、四角标记、白边防伪声明。
- **自由微调**：透明度、字号、旋转角度、平铺间距、色板、**防 AI 去水印微扰动**（确定性错落角度与位移）。
- 内置银行开户、租房备案、入职社保、机密文件、白边声明 5 套常用模板，支持保存与管理个人自定义模板。

### 4. 证件 A4 1:1 拼版与多格式导出
- **身份证/证件正反面 A4 1:1 拼版**：按 ISO 7810 ID-1 真实物理比例（85.6×54mm）居中排版至 200 DPI 标准 A4，可选裁剪参考线，一键叠加防盗水印。
- **多格式导出**：多页 PDF（A4 / Letter / 原图尺寸、页边距、可选页码）、**微信分享长图拼接**、高清 JPG、无损 PNG。

## 构建与测试

```bash
# 安装依赖
flutter pub get

# 运行全部 CV 算法、水印、导出与端到端 UI 测试
flutter test

# 构建 Android Release APK（零网络权限）
flutter build apk --release

# 构建 iOS（需 macOS + Xcode）
flutter build ipa --release

# 构建 Web / PWA
flutter build web --release
```

## 目录结构

- `lib/engine/`：单应透视矫正 (`homography.dart`)、自动边缘检测 (`edge_detector.dart`)、文档滤镜 (`document_filters.dart`)、多线程管道 (`image_pipeline.dart`)、中文水印渲染器 (`watermark_painter.dart`)、证件 A4 拼版 (`id_card_composer.dart`)、PDF/长图导出 (`export_engine.dart`)。
- `lib/models/`：`ScanQuad`、`ScanAdjustments`、`WatermarkConfig`、`ScanDocument`。
- `lib/screens/`：首页文档库、交互裁切页、画质增强页、自定义水印工作台、多页文档详情、证件 A4 拼版向导、导出弹窗、设置与隐私审计页。
- `test/`：核心 CV 单元测试、水印/PDF/长图单元测试、全流程 Widget 端到端测试。
