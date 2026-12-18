import SwiftUI
import AppKit
import CaptureCore
import UniformTypeIdentifiers

// Use the public property-wrapper type explicitly. The macOS 27 SDK also exposes
// a same-named macro whose plugin is shipped with Xcode, not Command Line Tools.
private typealias LocalViewState<Value> = SwiftUI.State<Value>

enum EditorTab: String, CaseIterable {
    case background = "背景", markup = "标注", layout = "布局", effects = "效果", export = "导出"
    var symbol: String {
        switch self { case .background: return "paintpalette"; case .markup: return "pencil.tip.crop.circle"; case .layout: return "rectangle.inset.filled"; case .effects: return "slider.horizontal.3"; case .export: return "square.and.arrow.up" }
    }
}

struct EditorView: View {
    @ObservedObject var document: CaptureDocument
    @ObservedObject var store: AppStore
    @ObservedObject var app: AppController
    var initialTab: EditorTab = .background
    // Optional binding lets the native regression fixture observe real button actions.
    var tabSelection: Binding<EditorTab>? = nil
    @LocalViewState private var localTab: EditorTab = .background
    private var tab: EditorTab {
        get { tabSelection?.wrappedValue ?? localTab }
        nonmutating set { if let tabSelection { tabSelection.wrappedValue = newValue } else { localTab = newValue } }
    }
    @LocalViewState private var markupTool: MarkupTool = .annotation(.arrow)
    @LocalViewState private var annotationColor = CaptureCore.RGBColor(hex: "FF453A")
    @LocalViewState private var annotationWidth = 6.0
    @LocalViewState private var annotationText = "添加文字"
    @LocalViewState private var brush = false
    @LocalViewState private var brushDiameter = 20.0
    @LocalViewState private var blurRadius = 12.0
    @LocalViewState private var watermarkOpacity = 0.45
    @LocalViewState private var zoom = 0.0
    private var selectedAnnotation: UUID? {
        get { document.selectedAnnotationID }
        nonmutating set { document.selectedAnnotationID = newValue }
    }
    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider()
            HStack(spacing: 0) {
                toolRail
                Divider()
                canvas
                Divider()
                inspector.frame(width: 296)
            }
        }
        .background(CaptureTheme.chrome)
        .buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 800, minHeight: 580)
        .onAppear { tab = initialTab }
        .sheet(isPresented: $document.showingRecognition) { RecognitionView(document: document, pasteboard: app.clipboard) }
        .onDrop(of: [UTType.fileURL.identifier, UTType.png.identifier, UTType.tiff.identifier], isTargeted: nil) { app.importDroppedImage($0) }
    }
    private var titleBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo").font(.system(size: 14)).foregroundStyle(.secondary)
            Text(document.isSample ? "样式预览" : document.filename)
                .font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                .help(document.isSample ? "示例图片" : document.filename)
            if document.isSample { Text("示例图片").font(.system(size: 11)).foregroundStyle(.secondary) }
            Spacer(minLength: 8)
            ShareImageButton(document: document).frame(width: 32, height: 32)
            Button { document.showingRecognition = true } label: { Image(systemName: "text.viewfinder").frame(width: 12) }
                .help("提取文字与二维码").accessibilityLabel("提取文字与二维码")
            Button { app.pin(document) } label: { Image(systemName: "pin").frame(width: 12) }
                .help("置顶参考图").accessibilityLabel("置顶参考图").disabled(app.pinning)
            Divider().frame(height: 20).padding(.horizontal, 4)
            Button { app.promptSavePreset(document) } label: { StudioLabel("存为预设", systemImage: "square.stack") }
            Button { Task { await app.copy(document) } } label: {
                StudioLabel(app.copying ? "复制中…" : "复制", systemImage: "doc.on.doc").frame(width: 66)
            }.buttonStyle(CaptureActionStyle(primary: true)).disabled(app.copying)
            Menu {
                AdditionalCopyActions(document: document, app: app)
                Divider()
                Button("保存 PNG…") { document.outputFormat = .png; app.save(document) }
                Button("保存 JPEG…") { document.outputFormat = .jpeg; app.save(document) }
                Divider()
                Button("复制原始截图（不含编辑）") { Task { await app.copy(document, originalOnly: true) } }
                Button("保存原始截图（不含编辑）…") { app.save(document, originalOnly: true) }
                Button("保存可编辑项目…") { app.saveProject(document) }
                Button("更多导出设置") { tab = .export }
            } label: {
                HStack(spacing: 4) {
                    Text(app.saving ? "保存中…" : "导出")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }.frame(width: 62)
            }.menuIndicator(.hidden).fixedSize().disabled(app.saving)
        }
        .padding(.leading, 84).padding(.trailing, 20).frame(height: 62)
    }
    private var toolRail: some View {
        VStack(spacing: 10) {
            ForEach(EditorTab.allCases, id: \.self) { item in
                Button { tab = item } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.symbol).font(.system(size: 16)).frame(width: 20, height: 20)
                        Text(item.rawValue).font(.system(size: 11, weight: tab == item ? .medium : .regular))
                    }
                        .frame(width: 44, height: 52)
                        // Plain buttons otherwise ignore the transparent gaps in this label.
                        .contentShape(Rectangle())
                        .foregroundStyle(tab == item ? CaptureTheme.accentText : .secondary)
                        .background(tab == item ? CaptureTheme.accent.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 10))

                }.buttonStyle(.plain).accessibilityLabel(item.rawValue).accessibilityValue(tab == item ? "已选中" : "")
            }
            Spacer()
            Button { document.reset() } label: {
                VStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 15)).frame(height: 20)
                    Text("还原").font(.system(size: 11))
                }.frame(width: 44, height: 48).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("还原样式").help("还原美化设置，可以撤销")
        }.padding(.horizontal, 6).padding(.vertical, 14).frame(width: 57).background(CaptureTheme.chrome)
    }
    private var canvas: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button { document.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 32, height: 32).contentShape(Rectangle()) }
                    .disabled(!document.canUndo).help("撤销 ⌘Z").accessibilityLabel("撤销")
                Button { document.redo() } label: { Image(systemName: "arrow.uturn.forward").frame(width: 32, height: 32).contentShape(Rectangle()) }
                    .disabled(!document.canRedo).help("重做 ⇧⌘Z").accessibilityLabel("重做")
                Divider().frame(height: 16).padding(.horizontal, 8)
                Text(document.rendering ? "正在渲染…" : (document.showOriginal ? "原图对比" : tab == .markup ? "编辑截图内容" : "成品预览"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button { document.showOriginal.toggle() } label: {
                    StudioLabel(document.showOriginal ? "返回编辑" : "查看原图", systemImage: "rectangle.split.2x1")
                        .font(.system(size: 12)).foregroundStyle(document.showOriginal ? CaptureTheme.accentText : .secondary)
                        .frame(height: 32).contentShape(Rectangle())
                }.help("对比原始截图；复制与导出仍保留当前编辑")
            }.buttonStyle(.plain).padding(.leading, 12).padding(.trailing, 20).frame(height: 52)
            if document.showOriginal {
                Label("正在对比原图；复制与导出仍保留编辑和遮挡。", systemImage: "eye")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 8)
            }
            ZStack {
                if tab == .markup && !document.showOriginal {
                    AnnotationCanvas(document: document, tool: $markupTool, color: annotationColor, lineWidth: annotationWidth, text: annotationText,
                                     brush: brush, brushWidth: brushDiameter * (document.edits.captureScale ?? 1),
                                     blurRadius: blurRadius, watermarkOpacity: watermarkOpacity, selected: $document.selectedAnnotationID)
                } else if zoom > 0 {
                    PixelPreview(document: document, zoom: zoom)
                } else if document.showOriginal {
                    Image(nsImage: document.originalImage()).resizable().interpolation(.high).scaledToFit().padding(30)
                } else if let image = document.preview {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                        .background { if document.useStyle && document.style.background == .transparent { Checkerboard() } }
                        .padding(30).onDrag { document.itemProvider() }
                } else { ProgressView("生成预览…").controlSize(.small) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if document.saveError != nil || document.message != nil || document.savedMessage != nil || document.showsCopyNotice {
                DeliveryNotice(document: document, app: app)
            }
            Divider()
            HStack {
                CaptureChoice("预览缩放", selection: $zoom, options: [(0.0,"适应"),(0.5,"50%"),(1.0,"100%"),(2.0,"200%"),(4.0,"400%")])
                    .frame(width: 88).disabled(tab == .markup).help("100% 对应真实屏幕像素；仅改变预览")
                Text("输出 \(document.exportLabel)").monospacedDigit().lineLimit(1)
                    .help("按当前导出倍率计算，预览缩放不影响成品")
                Spacer(minLength: 4)
                if tab == .markup {
                    Button("查看成品") { tab = .background }
                } else {
                    Toggle("美化此图", isOn: Binding(get: { document.useStyle }, set: { document.change(style: document.style, enabled: $0) }))
                        .toggleStyle(.switch).controlSize(.small).fixedSize()
                }
            }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 20).frame(height: 56)
        }.background(CaptureTheme.canvas)
    }
    private var inspector: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(tab.rawValue).font(.system(size: 16, weight: .semibold)).fixedSize()
                Spacer(minLength: 0)
                if tab == .background {
                    Text(activeName).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary).help(activeName)
                }
            }.frame(height: 52).padding(.horizontal, 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch tab {
                    case .background: backgroundPanel
                    case .markup: markupPanel
                    case .layout: layoutPanel
                    case .effects: effectsPanel
                    case .export: exportPanel
                    }
                }.frame(width: 256, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 20)
            }.id(tab)
            .overlay(alignment: .bottom) {
                // Leave a soft scroll edge above the persistent next-capture controls.
                LinearGradient(stops: [.init(color: CaptureTheme.surface.opacity(0), location: 0),
                                       .init(color: CaptureTheme.surface, location: 0.78)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 18).padding(.trailing, 8).allowsHitTesting(false).accessibilityHidden(true)
            }
            Divider()
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("新截图自动美化").font(.system(size: 12, weight: .medium))
                    Text(store.saveWarning ?? store.nextStyleLabel).help(store.saveWarning ?? store.nextStyleLabel)
                        .font(.system(size: 11)).foregroundStyle(store.saveWarning == nil ? .secondary : Color.orange).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Toggle("新截图自动美化", isOn: Binding(get: { store.preferences.automaticStyle }, set: { enabled in
                    store.update { $0.automaticStyle = enabled }
                })).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }.padding(.horizontal, 20).frame(height: 56)
        }.background(CaptureTheme.surface)
    }
    private var activePreset: StylePreset? { document.selectedPreset(in: store.presets) }
    private var activeName: String { activePreset?.name ?? "自定义" }
    private var backgroundPanel: some View {
        Group {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    smallLabel("常用预设")
                    Spacer()
                    Menu {
                        if !store.preferences.customPresets.isEmpty {
                            Section("我的预设（\(store.preferences.customPresets.count)）") {
                                ForEach(store.preferences.customPresets) { preset in presetMenuItem(preset) }
                            }
                        }
                        Section("内置预设（\(StylePreset.builtIns.count)）") {
                            ForEach(StylePreset.builtIns) { preset in presetMenuItem(preset) }
                        }
                        Divider()
                        if app.canFollowPreset(in: document) {
                            Menu("仅本图应用") {
                                ForEach(store.presets) { preset in
                                    Button(preset.name) { app.applyPreset(preset, to: document, thisImageOnly: true) }
                                }
                            }
                        }
                        Button("预览与管理全部预设…") { app.showPresets(document: document) }
                    } label: {
                        HStack(spacing: 6) {
                            Text("全部预设（\(store.presets.count)）")
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }
                    }.menuIndicator(.hidden).fixedSize().help(app.canFollowPreset(in: document) ? "选中的预设将在下次截图沿用，也可选择「仅本图应用」" : "仅应用到当前图片")
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 12) {
                    ForEach(StylePreset.builtIns.prefix(6)) { preset in
                        let current = document.useStyle && activePreset?.id == preset.id
                        Button { app.applyPreset(preset, to: document) } label: {
                            VStack(spacing: 5) {
                                RoundedRectangle(cornerRadius: 9)
                                    .fill(LinearGradient(colors: [preset.style.firstColor.color, preset.style.secondColor.color], startPoint: .topLeading, endPoint: .bottomTrailing))
                                    .frame(height: 48)
                                    .overlay {
                                        VStack(spacing: 0) {
                                            if preset.style.windowFrame {
                                                HStack(spacing: 1.5) { ForEach([Color.red, .yellow, .green], id: \.self) { $0.frame(width: 2, height: 2).clipShape(Circle()) }; Spacer(minLength: 0) }
                                                    .padding(.leading, 3).frame(height: 6).background(preset.style.windowAppearance == .dark ? Color(white: 0.2) : Color(white: 0.9))
                                            }
                                            Color(red: 0.99, green: 0.98, blue: 0.97)
                                        }.frame(width: 32, height: 20).clipShape(RoundedRectangle(cornerRadius: 3)).shadow(color: .black.opacity(0.16), radius: 3, y: 3)
                                    }
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(CaptureTheme.accent, lineWidth: current ? 2 : 0).padding(-3))
                                Text(preset.name).font(.system(size: 11)).foregroundStyle(current ? CaptureTheme.accentText : .secondary)
                            }
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel(preset.name)
                            .accessibilityAddTraits(current ? .isSelected : [])
                            .help(app.canFollowPreset(in: document) ? "应用并在下次截图沿用；右键仅应用到此图" : "应用到此图")
                            .contextMenu {
                                Button("仅本图应用") { app.applyPreset(preset, to: document, thisImageOnly: true) }
                                Button("设为截图默认") { store.setDefaultPreset(preset.id) }
                            }
                    }
                }
            }
            Divider()
            CaptureSegments("背景类型", selection: styleBinding(\.background), options: BackgroundKind.allCases.map { ($0, $0.label) })
            if document.style.background != .transparent {
                VStack(alignment: .leading, spacing: 8) {
                    smallLabel("颜色")
                    HStack(spacing: 4) {
                        colorField(\.firstColor)
                        if (document.style.background == .gradient || document.style.background == .aurora) {
                            Button {
                                var style = document.style
                                swap(&style.firstColor, &style.secondColor)
                                document.setStyle(style)
                            } label: { Image(systemName: "arrow.left.arrow.right").font(.system(size: 12)).frame(width: 32, height: 32).contentShape(Rectangle()) }.buttonStyle(.plain).foregroundStyle(.secondary).help("交换颜色").accessibilityLabel("交换颜色")
                            colorField(\.secondColor)
                        }
                    }
                }
                if (document.style.background == .gradient || document.style.background == .aurora) { parameter("渐变角度", \.angle, range: 0...360, step: 5, unit: "°") }
            }
            Button { document.suggestBackground() } label: {
                StudioLabel("从截图生成配色", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
            }
            effectToggle("细腻颗粒", detail: "为背景增加轻微质感", key: \.grain)
                .disabled(document.style.background == .transparent)
        }
    }
    private var layoutPanel: some View {
        Group {
            VStack(alignment: .leading, spacing: 8) {
                smallLabel("画幅比例")
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(CanvasRatio.allCases, id: \.self) { ratio in
                        Button { var style = document.style; style.ratio = ratio; document.setStyle(style) } label: {
                            HStack(spacing: 8) {
                                ratioIcon(ratio)
                                Text(ratio.label).monospacedDigit()
                                    .frame(width: 40, alignment: .leading)
                            }
                            .font(.system(size: 12)).frame(maxWidth: .infinity).frame(height: 36)
                            .foregroundStyle(document.style.ratio == ratio ? CaptureTheme.accentText : .primary)
                            .background(document.style.ratio == ratio ? CaptureTheme.accent.opacity(0.09) : CaptureTheme.chrome, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(document.style.ratio == ratio ? CaptureTheme.accent : CaptureTheme.border))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(ratio.label)
                            .accessibilityValue(document.style.ratio == ratio ? "已选中" : "")
                    }
                }
            }
            parameter("四周留白", \.padding, range: 0...240, step: 4, unit: "px")
            parameter("截图大小", \.imageScale, range: 60...100, step: 2, unit: "%")
            VStack(alignment: .leading, spacing: 8) {
                smallLabel("垂直位置")
                CaptureSegments("垂直位置", selection: styleBinding(\.position), options: VerticalPosition.allCases.map { ($0, $0.label) })
            }
            Text("固定画幅保留截图原比例，额外空间由背景填充。").font(.system(size: 11)).foregroundStyle(.secondary).lineSpacing(4)
        }
    }
    private func ratioIcon(_ ratio: CanvasRatio) -> some View {
        Group {
            if let aspect = ratio.value {
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(lineWidth: 1.25)
                    .frame(width: 16 * min(1, aspect), height: 16 / max(1, aspect))
            } else {
                Image(systemName: "viewfinder").font(.system(size: 14))
            }
        }.frame(width: 16, height: 16)
    }
    private var markupPanel: some View {
        Group {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    markupButton("选择", symbol: "cursorarrow", tool: .select)
                    markupButton("裁剪", symbol: "crop", tool: .crop)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach([AnnotationKind.arrow,.line,.rectangle,.ellipse,.pen,.counter,.text,.callout,.watermark], id: \.self) { kind in
                        // “textformat” localizes to “格式”, which reads like part of the title.
                        markupButton(kind.label, symbol: kind == .text ? "textbox" : kind.symbol, tool: .annotation(kind))
                    }
                }
                HStack(spacing: 8) {
                    markupButton("荧光笔", symbol: AnnotationKind.highlight.symbol, tool: .annotation(.highlight))
                    markupButton("聚光", symbol: AnnotationKind.spotlight.symbol, tool: .annotation(.spotlight))
                }
                HStack(spacing: 8) {
                    markupButton("实心", symbol: AnnotationKind.redact.symbol, tool: .annotation(.redact))
                    markupButton("马赛克", symbol: AnnotationKind.pixelate.symbol, tool: .annotation(.pixelate))
                    markupButton("模糊", symbol: AnnotationKind.blur.symbol, tool: .annotation(.blur))
                }
            }
            Text(markupHint).font(.system(size: 11)).foregroundStyle(.secondary).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if let kind = selectedKind, kind.isMask {
                maskEditor(kind)
            } else if let kind = selectedKind, kind != .spotlight {
                let object = document.edits.annotations.first { $0.id == selectedAnnotation }
                let scale = document.edits.captureScale ?? 1
                let width = object?.lineWidth ?? annotationWidth
                let display = (kind.isText ? max(16,width*5) : width) / scale
                HStack {
                    smallLabel(object == nil ? "下一笔颜色" : "所选颜色")
                    Spacer()
                    CaptureColorWell("标注颜色", selection: Binding(get: { (object?.color ?? annotationColor).color }, set: { value in
                        if object == nil { annotationColor = CaptureCore.RGBColor(value) }
                        else { editSelected { $0.color = CaptureCore.RGBColor(value) } }
                    })).padding(.horizontal, 2)
                }
                if kind != .highlight {
                    VStack(spacing: 8) {
                        HStack {
                            smallLabel(kind.isText ? "字号" : "粗细")
                            Spacer()
                            Text(display.formatted(.number.precision(.fractionLength(0...2))) + (document.edits.captureScale == nil ? " px" : " pt"))
                                .font(.system(size: 12)).monospacedDigit()
                        }
                        CaptureSlider(value: Binding(get: { width / scale }, set: { value in
                            let pixels = min(40,max(1,(value * 2).rounded() * scale / 2))
                            if object == nil { annotationWidth = pixels }
                            else { editSelected { $0.lineWidth = pixels } }
                        }), in: (1 / scale)...(40 / scale), onEditingChanged: { document.groupChanges($0) })
                            .controlSize(.small).accessibilityLabel(kind.isText ? "字号" : "粗细")
                    }
                }
                if kind.isText {
                    TextField("文字内容", text: Binding(get: { object?.text ?? annotationText }, set: { value in
                        if object == nil { annotationText = String(value.prefix(2000)) } else { editSelected { $0.text = String(value.prefix(2000)) } }
                    }), axis: .vertical).textFieldStyle(CaptureFieldStyle()).lineLimit(2...5)
                }
                if kind == .watermark {
                    smallLabel("不透明度")
                    CaptureSegments("不透明度", selection: Binding(get: { object?.effectiveOpacity ?? watermarkOpacity }, set: { value in
                        if object == nil { watermarkOpacity = value } else { editSelected { $0.opacity = value } }
                    }), options: [(0.25,"25%"), (0.45,"45%"), (0.75,"75%")])
                }
                if kind == .callout, object != nil {
                    Button {
                        editSelected {
                            if !$0.flipCallout(in: document.edits.crop) { document.message = "另一侧空间不足，请先把标签移向中间" }
                        }
                    } label: { StudioLabel("翻转标签方向",systemImage:"arrow.left.arrow.right").frame(maxWidth:.infinity) }
                }
            }
            if let id = selectedAnnotation {
                Button(role: .destructive) { document.deleteAnnotation(id); selectedAnnotation = nil } label: {
                    StudioLabel("删除选中标注", systemImage: "trash").frame(maxWidth: .infinity)
                }
            }
            Divider()
            HStack(spacing: 8) {
                Button { document.rotate(); selectedAnnotation = nil } label: {
                    StudioLabel("旋转", systemImage: "rotate.right").frame(maxWidth: .infinity)
                }
                Button { document.flip(); selectedAnnotation = nil } label: {
                    StudioLabel("镜像", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right").frame(maxWidth: .infinity)
                }
                Button { document.removeEdits(); selectedAnnotation = nil } label: {
                    Text("重置编辑").lineLimit(1).frame(maxWidth: .infinity)
                }.disabled(document.edits.isEmpty).help("重置裁剪、旋转和标注，可按 ⌘Z 撤销")
            }
            Button { document.showingRecognition = true } label: {
                StudioLabel("提取文字与智能遮挡", systemImage: "text.viewfinder").frame(maxWidth: .infinity)
            }
        }
    }
    @ViewBuilder private func maskEditor(_ kind: AnnotationKind) -> some View {
        let object = document.edits.annotations.first { $0.id == selectedAnnotation }
        let scale = document.edits.captureScale ?? 1
        if object == nil {
            CaptureSegments("遮挡方式", selection: $brush, options: [(false, "框选"), (true, "涂抹")])
        }
        if object?.isBrush ?? brush {
            smallLabel("涂抹宽度")
            CaptureSegments("涂抹宽度", selection: Binding(get: { object.map { $0.lineWidth / scale } ?? brushDiameter }, set: { value in
                if object == nil { brushDiameter = value } else { editSelected { $0.lineWidth = value * scale } }
            }), options: [(10.0,"细"), (20.0,"中"), (36.0,"粗")])
        }
        if kind == .blur {
            smallLabel("模糊强度")
            CaptureSegments("模糊强度", selection: Binding(get: { object?.effectiveBlur ?? blurRadius }, set: { value in
                if object == nil { blurRadius = value } else { editSelected { $0.blurRadius = value } }
            }), options: [(6.0,"弱"), (12.0,"中"), (24.0,"强")])
        }
        if object != nil && kind != .redact {
            Button("改为实心遮挡") { editSelected { $0.kind = .redact; $0.blurRadius = nil } }
        }
    }
    private var markupHint: String {
        switch markupTool {
        case .select: return "点击标注后拖动调整位置，也可删除选中标注。"
        case .crop: return "拖出要保留的范围，松手完成裁剪；⌘Z 可撤销。"
        case .annotation(.text), .annotation(.watermark): return "先输入文字，再点击或拖动放置文字框。"
        case .annotation(.callout): return "输入说明后拖动放置标签，选中后可翻向。"
        case .annotation(.spotlight): return "拖动框出重点，周边自动变暗。"
        case .annotation(.blur): return "模糊仅作视觉处理。隐私信息请使用实心遮挡。"
        case .annotation(.counter): return "点击放置序号，编号会自动递增。"
        case .annotation(.redact): return "拖动遮挡敏感信息，导出后为实色覆盖。"
        case .annotation(.pixelate): return "拖动添加马赛克。敏感内容建议使用实色遮挡。"
        default: return "拖动绘制。切到「选择」可移动或修改标注。"
        }
    }
    private var selectedKind: AnnotationKind? {
        if let item = document.edits.annotations.first(where: { $0.id == selectedAnnotation }) { return item.kind }
        if case .annotation(let kind) = markupTool { return kind }
        return nil
    }
    private func markupButton(_ title: String, symbol: String, tool: MarkupTool) -> some View {
        Button { markupTool = tool; selectedAnnotation = nil; document.showOriginal = false } label: {
            StudioLabel(title, systemImage: symbol)
                .font(.system(size: 12, weight: markupTool == tool ? .semibold : .regular))
                .frame(maxWidth: .infinity).frame(height: 32)
                .foregroundStyle(markupTool == tool ? CaptureTheme.accentText : .primary)
                .background(markupTool == tool ? CaptureTheme.accent.opacity(0.09) : CaptureTheme.chrome, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(markupTool == tool ? CaptureTheme.accent : CaptureTheme.border))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
            .accessibilityValue(markupTool == tool ? "已选中" : "")
    }
    private func editSelected(_ change: (inout Annotation) -> Void) {
        guard let id = selectedAnnotation, let index = document.edits.annotations.firstIndex(where: { $0.id == id }) else { return }
        var edits = document.edits; change(&edits.annotations[index]); document.setEdits(edits)
    }
    private var effectsPanel: some View {
        Group {
            parameter("截图圆角", \.radius, range: 0...48, step: 1, unit: "px")
            parameter("阴影强度", \.shadow, range: 0...100, step: 1, unit: "%")
            parameter("阴影柔和度", \.softness, range: 0...100, step: 1, unit: "%")
            Divider()
            effectToggle("细描边", detail: "让截图与浅色背景自然分离", key: \.border)
            effectToggle("macOS 窗口", detail: "交通灯按钮、立体顶栏与细边框", key: \.windowFrame)
            if document.style.windowFrame {
                CaptureSegments("窗口配色", selection: styleBinding(\.windowAppearance), options: WindowAppearance.allCases.map { ($0, $0.label) })
                VStack(alignment: .leading, spacing: 8) {
                    smallLabel("窗口标题（可选）")
                    TextField("不显示标题", text: Binding(get: { document.style.windowTitle }, set: { value in
                        var style = document.style; style.windowTitle = String(value.prefix(120)); document.setStyle(style)
                    })).textFieldStyle(CaptureFieldStyle())
                }
                Text("截图已有顶栏时，关闭窗口装饰可避免重复。").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
    private func presetMenuItem(_ preset: StylePreset) -> some View {
        Button { app.applyPreset(preset, to: document) } label: {
            let name = preset.name + (preset.id == store.preferences.nextPresetID && store.preferences.automaticStyle ? " · 下次截图" : "")
            if document.useStyle && activePreset?.id == preset.id { Label(name, systemImage: "checkmark") }
            else { Text(name) }
        }
    }
    private var exportPanel: some View {
        Group {
            VStack(alignment: .leading, spacing: 8) {
                smallLabel("文件名称")
                TextField("截图名称", text: Binding(get: { document.filename }, set: { document.filename = String($0.prefix(200)) }))
                    .textFieldStyle(CaptureFieldStyle())
            }
            VStack(alignment: .leading, spacing: 8) {
                smallLabel("保存格式")
                CaptureSegments("图片格式", selection: $document.outputFormat, options: ImageFormat.allCases.map { ($0, $0.rawValue) })
                if document.outputFormat == .jpeg {
                    HStack {
                        smallLabel("JPEG 画质")
                        Spacer()
                        Text("\(Int(document.jpegQuality * 100))%").font(.system(size: 12)).monospacedDigit()
                    }
                    CaptureSlider(value: $document.jpegQuality, in: 0.4...1).controlSize(.small).accessibilityLabel("JPEG 画质")
                }
                Text(document.outputFormat == .png ? "无损保存，支持透明背景。" : "透明区域填充白色。复制仍为无损图片。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                smallLabel("输出倍率")
                CaptureChoice("输出倍率", selection: $document.outputScale, options: [(0.5,"0.5× · 缩小"),(1.0,"1× · 原始像素"),(2.0,"2× · 放大"),(3.0,"3× · 放大")])
                Text("复制与保存使用相同倍率。放大不会增加细节。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            VStack(spacing: 12) {
                HStack {
                    Text(document.exportLabel).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                    Spacer()
                    Text(document.outputFormat.rawValue).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Button { app.save(document) } label: {
                    StudioLabel("保存到文件…", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
                }.buttonStyle(CaptureActionStyle(primary: true)).disabled(app.saving)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                smallLabel("稍后继续编辑")
                Text("项目包含未遮挡的原图。\n对外分享请用 PNG 或 JPEG。")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button { app.saveProject(document) } label: {
                    StudioLabel("保存可编辑项目…", systemImage: "doc.richtext").frame(maxWidth: .infinity)
                }.disabled(app.saving)
            }
        }
    }
    private func smallLabel(_ value: String) -> some View { Text(value).font(.system(size: 12, weight: .medium)) }
    private func styleBinding<T>(_ key: WritableKeyPath<CaptureStyle, T>) -> Binding<T> {
        Binding(get: { document.style[keyPath: key] }, set: { value in var style = document.style; style[keyPath: key] = value; document.setStyle(style) })
    }
    private func parameter(_ title: String, _ key: WritableKeyPath<CaptureStyle, Double>, range: ClosedRange<Double>, step: Double, unit: String) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                smallLabel(title); Spacer()
                TextField(title,value:Binding(get:{ document.style[keyPath:key] },set:{ value in
                    guard value.isFinite else { return }; var style = document.style
                    style[keyPath:key] = min(range.upperBound,max(range.lowerBound,(value / step).rounded() * step)); document.setStyle(style)
                }),format:.number.precision(.fractionLength(0))).textFieldStyle(CaptureFieldStyle()).frame(width:52).multilineTextAlignment(.trailing).accessibilityLabel(title)
                Text(unit).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16, alignment: .leading)
            }
            CaptureSlider(value: Binding(get: { document.style[keyPath: key] }, set: { value in
                var style = document.style
                style[keyPath: key] = min(range.upperBound, max(range.lowerBound, (value / step).rounded() * step))
                document.setStyle(style)
            }), in: range, onEditingChanged: { document.groupChanges($0) }).controlSize(.small).accessibilityLabel(title)
        }
    }
    private func colorField(_ key: WritableKeyPath<CaptureStyle, CaptureCore.RGBColor>) -> some View {
        HStack(spacing: 5) {
            CaptureColorWell(key == \.firstColor ? "起始颜色" : "结束颜色", selection: Binding(get: { document.style[keyPath: key].color }, set: { value in
                var style = document.style; style[keyPath: key] = CaptureCore.RGBColor(value); document.setStyle(style)
            })).fixedSize()
            Text(document.style[keyPath: key].hex).font(.system(size: 11)).monospaced().foregroundStyle(.secondary)
        }.padding(6).frame(maxWidth: .infinity).background(CaptureTheme.chrome, in: RoundedRectangle(cornerRadius: 7))
    }
    private func effectToggle(_ title: String, detail: String, key: WritableKeyPath<CaptureStyle, Bool>) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                smallLabel(title)
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: styleBinding(key)).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let cell = 10.0
            for y in stride(from: 0.0, to: size.height, by: cell) {
                for x in stride(from: 0.0, to: size.width, by: cell) {
                    context.fill(Path(CGRect(x: x, y: y, width: cell, height: cell)),
                                 with: .color((Int(x / cell) + Int(y / cell)) % 2 == 0 ? .gray.opacity(0.13) : .gray.opacity(0.04)))
                }
            }
        }
    }
}
