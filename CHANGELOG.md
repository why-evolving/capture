# 更新日志 · Changelog

## 0.14.0 · 2026-12-18 · Public preview

[对比 v0.7.1 / Compare](https://github.com/why-evolving/capture/compare/v0.7.1...v0.14.0) · [安装和升级 / Install](docs/distribution.md) · [对应源码 / Source](https://github.com/why-evolving/capture/archive/refs/tags/v0.14.0.zip)

### 中文

- **连续截图**：自动美化可沿用上次主动选中的预设，重启后仍有效。可固定样式，或只给这一张试用。取消选区、预览和仅取字不会改下一张。
- **窗口与选区**：冻结后跟随鼠标预选窗口，单击锁定或直接拖选。拖选中按空格平移，点尺寸输入像素、比例或预览「贴合内容」。浮条可移动，按住 Z 放大取色。
- **就地标记**：文字、序号、画笔、直线、椭圆、聚光、定位标签、水印及涂抹遮挡。支持多选、箭头反向、复制标记与直接拖动端点。
- **复制前核对**：图上逐行 OCR、二维码定位和整码实心遮挡；可开启复制前隐私检查。截后提示是否已修改，支持重新复制、复制无美化版、复制并保存 PNG。修正重做遮挡后仍显示旧取色值的问题。
- **整理截图**：长图向上或向下续接、手调接缝、撤销、裁头尾和可选自动下滚。最近截图可多选拖出或按顺序拼图。置顶图错开放置，可滚轮缩放或临时隐藏。
- **录制与剪短**：直接录制 5 / 10 / 15 秒上限的无声 GIF，或将 MP4 片段导出为视频或 GIF 副本。视频新增电平、临时静音、演示提示与标记。可从选区转录制，开始前可取消返回。
- **界面与分发**：调整窄窗口、选区工具栏、快捷键录入、浅深色和减少动态效果；帮助支持搜索。预览包仅包含签名应用和五份说明文件，去除额外 ZIP 字段。

**升级与隐私**：仍可读取 v1/v2。采集倍率和新效果可能分别写入 v3/v4，请用 0.14.0 打开。无美化版保留遮挡，原始截图和可编辑项目包含未遮挡内容。识别可能漏项，部分遮挡的二维码可能仍可读取；请核对最终图片。

### English

- **Repeat a style.** Keep the last preset selected for a new screenshot across captures and restarts, pin one, or apply it once. Cancellation, previews and text-only actions leave the next shot alone.
- **Select precisely.** Hover to preview a frozen window, click to lock or drag freely. Hold Space to move a drag, enter pixel dimensions or a ratio, preview a tighter fit and hold Z to sample a color.
- **Mark up in place.** Add text, steps, strokes, lines, ellipses, spotlights, labels, watermarks or brush redactions. Select multiple marks, reverse an arrow, duplicate it or drag its endpoints.
- **Review before copying.** Inspect OCR lines and QR codes, add solid covers and optionally review sensitive areas. See when the clipboard is out of date. Copy without styling or copy and save a PNG together. Redoing a mask now clears the previous color sample.
- **Organize shots.** Extend a scroll in either direction, correct seams, undo, trim or opt into automatic scrolling. Drag multiple recent exports, combine shots in order, zoom or hide pinned references.
- **Record and trim.** Record silent GIFs with 5 / 10 / 15 second limits. Save a trimmed MP4 or GIF copy. Video adds audio meters, temporary mute, presentation cues and marks. Cancel a handoff before recording to return to the selection.
- **Refine the interface and archive.** Updated compact layouts, shortcut recording, appearance and reduced motion; searchable help. The sanitized ZIP contains the signed app and five accompanying documents.

**Upgrading and sharing:** v1/v2 projects still open. Capture scale and new effects can require v3/v4; use 0.14.0. Copy without styling keeps redactions. Originals and editable projects retain unredacted pixels. Check the final image: recognition can miss data and partial QR codes can still scan.

## 0.7.1 · Public preview

- Mark up a frozen region or window before copying: draw arrows and boxes, pixelate a region or apply solid redaction. Hold Option on release to pause a single quick capture.
- Change an existing arrow or box without changing the next stroke. Five swatches, custom hex colors and 1–12 pt widths; one slider drag is one undo.
- Retry a failed copy without losing the selection. Projects with selection marks use format v2; use a flattened image when sharing redactions.

- Redesigned the Chinese README and added an English edition, original cover artwork, generated-sample UI screenshots and direct preview downloads.

## 0.6.2

- Native screenshot capture, editing, decoration, presets and local recording.
- Resizable recording selection and independent capture/recording controls.
- AGPL-3.0-only license, with commercial use permitted and corresponding-source obligations.
- Portable build scripts, generic application identity and credential-free CI.
