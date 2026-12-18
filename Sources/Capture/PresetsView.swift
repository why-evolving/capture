import AppKit
import SwiftUI
import CaptureCore

private typealias PresetState<Value> = SwiftUI.State<Value>

struct PresetsView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var app: AppController
    let source: CGImage
    var document: CaptureDocument? = nil
    @PresetState private var search = ""
    @PresetState private var selectedID: String
    @PresetState private var preview: NSImage?
    @PresetState private var message = ""
    @PresetState private var pendingDelete: StylePreset?
    @PresetState private var showingDelete = false
    @PresetState private var pendingUpdate: StylePreset?
    @PresetState private var showingUpdate = false
    @PresetState private var previewError: String?
    init(store: AppStore, app: AppController, source: CGImage, document: CaptureDocument? = nil) {
        self.store = store; self.app = app; self.source = source; self.document = document
        _selectedID = PresetState(initialValue: store.preferences.nextPresetID ?? StylePreset.builtIns[0].id)
    }
    private var selected: StylePreset { store.presets.first { $0.id == selectedID } ?? store.presets[0] }
    var body: some View {
        VStack(spacing: 0) {
            WorkspaceHeader(title: "样式预设", detail: document == nil
                ? "点选预览。可基于选中的样式新建预设。"
                : "使用当前截图预览，点选预设不会修改图片。") {
                Button { app.importPresets() } label: {
                    StudioLabel("导入…", systemImage: "square.and.arrow.down")
                }
                Menu {
                    Button("当前预设…") { app.exportPresets([selected]) }
                    Button("全部自定义预设…") { app.exportPresets(store.preferences.customPresets) }
                        .disabled(store.preferences.customPresets.isEmpty)
                } label: {
                    HStack(spacing: 6) {
                        StudioLabel("导出", systemImage: "square.and.arrow.up")
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                }.menuIndicator(.hidden).fixedSize()
                if document != nil { newPresetButton }
            }
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    TextField("搜索预设", text: $search)
                        .textFieldStyle(CaptureFieldStyle())
                        .accessibilityIdentifier("preset-search")
                        .padding(16)
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                if !search.isEmpty && !store.presets.contains(where: { $0.name.localizedCaseInsensitiveContains(search) }) {
                                    Text("没有匹配的预设").font(.caption).foregroundStyle(.secondary)
                                    Button("清除搜索") { search = "" }
                                }
                                if !store.preferences.customPresets.isEmpty { section("我的预设", presets: store.preferences.customPresets) }
                                section("内置预设", presets: StylePreset.builtIns)
                            }.padding(.horizontal, 12).padding(.bottom, 16)
                        }.onAppear {
                            if store.presets.first?.id != selectedID {
                                proxy.scrollTo(selectedID, anchor: .center)
                            }
                        }
                        .onChange(of: selectedID) { _, id in proxy.scrollTo(id) }
                    }
                }.frame(width: 248)
                Divider()
                VStack(spacing: 16) {
                    HStack {
                        Text(selected.name).font(.system(size: 16, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(selected.name)
                        if selected.id == store.preferences.nextPresetID {
                            StudioLabel(store.preferences.followsPresets ? "沿用" : "固定", systemImage: store.preferences.followsPresets ? "arrow.clockwise" : "star.fill").font(.system(size: 11, weight: .medium))
                                .foregroundStyle(CaptureTheme.accentText).fixedSize()
                        }
                        Spacer()
                        Menu {
                            if let document, app.canFollowPreset(in: document) {
                                Button("仅本图应用") {
                                    app.applyPreset(selected, to: document, thisImageOnly: true)
                                    message = "仅应用到当前图片"
                                }
                            }
                            Button("复制为新预设…") { namePreset(selected, duplicate: true) }
                            if !selected.isBuiltIn {
                                Button("重命名…") { namePreset(selected, duplicate: false) }
                                if document != nil { Button("用当前图片的样式更新…") { pendingUpdate = selected; showingUpdate = true } }
                                Button("删除…", role: .destructive) { pendingDelete = selected; showingDelete = true }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text("管理")
                                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                            }
                        }.menuIndicator(.hidden).fixedSize()
                    }
                    ZStack {
                        if let preview { Image(nsImage: preview).resizable().scaledToFit().padding(16) }
                        else if let previewError { Label(previewError, systemImage: "exclamationmark.triangle").font(.system(size: 12)).padding() }
                        else { ProgressView("生成预览…") }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background { if selected.style.background == .transparent { Checkerboard() } else { CaptureTheme.canvas } }.clipShape(RoundedRectangle(cornerRadius: 9))
                    HStack(spacing: 8) {
                        if store.preferences.followsPresets || selected.id != store.preferences.defaultPresetID {
                            Button {
                                store.setDefaultPreset(selected.id)
                                message = "已设为默认：\(selected.name)"
                            } label: {
                                StudioLabel("设为截图默认", systemImage: "star")
                            }.help("仅用于之后的截图")
                        }
                        Spacer(minLength: 0)
                        if let document {
                            Button("应用到当前图片") {
                                let remembered = app.applyPreset(selected, to: document)
                                message = remembered ? "已应用，下次截图沿用「\(selected.name)」" : "已应用到当前图片"
                            }.buttonStyle(CaptureActionStyle(primary: true))
                        } else { newPresetButton.buttonStyle(CaptureActionStyle(primary: true)) }
                    }
                }.padding(20).background(CaptureTheme.surface)
            }
            Divider()
            HStack(spacing: 12) {
                Toggle("新截图自动美化", isOn: Binding(get: { store.preferences.automaticStyle }, set: { value in store.update { $0.automaticStyle = value }; message = "" }))
                    .toggleStyle(.switch).controlSize(.small).font(.system(size: 12)).fixedSize()
                Spacer()
                Text(store.saveWarning ?? store.errorMessage ?? (message.isEmpty ? store.nextStyleLabel : message))
                    .font(.system(size: 11)).foregroundStyle(store.saveWarning == nil && store.errorMessage == nil ? .secondary : Color.orange)
                    .lineLimit(2).multilineTextAlignment(.trailing)
            }.padding(.horizontal, 20).frame(height: 56)
        }.frame(minWidth: 820, minHeight: 570).background(CaptureTheme.chrome).buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
        .task(id: selected.style) {
            preview = nil; previewError = nil
            let style = selected.style
            do {
                let rendered = try await Task.detached(priority: .userInitiated) { try StyleCompositor.render(source, style: style, previewLimit: 2200) }.value
                guard !Task.isCancelled else { return }
                preview = NSImage(cgImage: rendered, size: CGSize(width: rendered.width, height: rendered.height))
            } catch { if !Task.isCancelled { previewError = error.localizedDescription; message = error.localizedDescription } }
        }
        .onChange(of: store.presets.map(\.id)) { _, ids in if !ids.contains(selectedID) { selectedID = store.preferences.nextPresetID ?? StylePreset.builtIns[0].id } }
        .confirmationDialog("删除预设？", isPresented: $showingDelete, titleVisibility: .visible, presenting: pendingDelete) { preset in
            Button("删除「\(preset.name)」", role: .destructive) { store.deletePreset(preset.id); pendingDelete = nil; message = "已删除「\(preset.name)」" }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: { preset in
            let fixed = store.presets.first { $0.id == store.preferences.defaultPresetID && $0.id != preset.id }
            Text(store.preferences.nextPresetID == preset.id
                 ? "之后将使用「\(fixed?.name ?? "暮光")」。当前图片不会改变。" : "已应用到图片的样式不会改变。")
        }
        .confirmationDialog("更新预设？", isPresented: $showingUpdate, titleVisibility: .visible, presenting: pendingUpdate) { preset in
            Button("更新「\(preset.name)」") { if let document { store.updatePreset(preset.id, style: document.style); message = "已更新「\(preset.name)」" }; pendingUpdate = nil }
            Button("取消", role: .cancel) { pendingUpdate = nil }
        } message: { preset in Text("将替换「\(preset.name)」保存的外观。若它是截图默认，后续截图也会使用新外观。") }
    }
    private var newPresetButton: some View {
        Button { app.showStyleEditor(style: selected.style) } label: {
            StudioLabel("新建预设…", systemImage: "plus")
        }.help("从选中样式开始调整，然后点「存为预设」")
    }

    @ViewBuilder
    private func section(_ title: String, presets: [StylePreset]) -> some View {
        let visible = presets.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        if !visible.isEmpty {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .padding(.leading, 8).padding(.top, 4)
        }
        ForEach(visible) { preset in
            Button { selectedID = preset.id; message = "" } label: {
                HStack(spacing: 12) {
                    PresetThumbnail(source: source, style: preset.style)
                        .frame(width: 64, height: 44).clipShape(RoundedRectangle(cornerRadius: 6))
                    Text(preset.name).font(.system(size: 12, weight: .medium))
                        .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if preset.id == store.preferences.nextPresetID {
                        Image(systemName: store.preferences.followsPresets ? "arrow.clockwise" : "star.fill").font(.system(size: 12)).foregroundStyle(CaptureTheme.accentText)
                            .accessibilityLabel(store.preferences.followsPresets ? "沿用预设" : "固定预设").help(store.nextStyleLabel)
                    }
                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(selectedID == preset.id ? CaptureTheme.accent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).id(preset.id).help(preset.name)
                .accessibilityValue(selectedID == preset.id ? "已选中" : "")
                .contextMenu {
                    Button("设为截图默认") { store.setDefaultPreset(preset.id) }
                    Button("复制为新预设…") { namePreset(preset, duplicate: true) }
                    if !preset.isBuiltIn {
                        Button("重命名…") { namePreset(preset, duplicate: false) }
                        if document != nil { Button("用当前图片的样式更新…") { pendingUpdate = preset; showingUpdate = true } }
                        Divider()
                        Button("删除…", role: .destructive) { pendingDelete = preset; showingDelete = true }
                    }
                }
        }
    }
    private func namePreset(_ preset: StylePreset, duplicate: Bool) {
        let alert = NSAlert(); alert.messageText = duplicate ? "复制预设" : "重命名预设"
        alert.addButton(withTitle: "保存"); alert.addButton(withTitle: "取消")
        var suggestion = preset.name
        if duplicate {
            let base = String(preset.name.prefix(30)) + " 副本"
            suggestion = base; var number = 2
            while store.presets.contains(where: { $0.name.localizedCaseInsensitiveCompare(suggestion) == .orderedSame }) { suggestion = base + " \(number)"; number += 1 }
        }
        let field = CapturePanelField(input: suggestion); field.frame = CGRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field; alert.window.initialFirstResponder = field
        while alert.runModal() == .alertFirstButtonReturn {
            if duplicate {
                if let id = store.savePreset(name: field.stringValue, style: preset.style) { search = ""; selectedID = id; return }
            } else {
                store.renamePreset(preset.id, name: field.stringValue)
                if store.errorMessage == nil { return }
            }
            alert.alertStyle = .warning; alert.informativeText = store.errorMessage ?? "请检查预设名称。"
        }
    }
}

private struct PresetThumbnail: View {
    let source: CGImage
    let style: CaptureStyle
    @PresetState private var image: NSImage?
    var body: some View {
        ZStack {
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            else { Color.gray.opacity(0.08) }
        }.task(id: style) {
            if let rendered = try? await Task.detached(priority: .utility, operation: { try StyleCompositor.render(source, style: style, previewLimit: 200) }).value, !Task.isCancelled {
                image = NSImage(cgImage: rendered, size: CGSize(width: rendered.width, height: rendered.height))
            }
        }
    }
}
