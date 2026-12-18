import AppKit
import SwiftUI
import CaptureCore

private typealias LibraryState<Value> = SwiftUI.State<Value>
struct PinnedImageView: View {
    let image: CGImage
    let copy: () async -> Bool
    let close: () -> Void
    var clickThrough: () -> Void = {}
    var zoom: (CGFloat) -> Void = { _ in }
    @LibraryState private var opacity = 1.0
    private enum CopyPhase { case idle, working, copied, interrupted }
    @LibraryState private var phase: CopyPhase = .idle
    @LibraryState private var copying: Task<Void, Never>?
    private func copyImage() {
        guard phase != .working else { return }
        copying?.cancel()
        phase = .working
        copying = Task {
            let success = await copy()
            guard !Task.isCancelled else { return }
            phase = success ? .copied : .interrupted
            try? await Task.sleep(for: .milliseconds(1400))
            if !Task.isCancelled { phase = .idle }
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height)))
                .resizable().interpolation(.high).scaledToFit().opacity(opacity).frame(maxWidth: .infinity, maxHeight: .infinity)
                .help("滚轮缩放 · 右键还原尺寸")
                .accessibilityLabel("置顶截图").accessibilityAdjustableAction { direction in
                    zoom(direction == .increment ? 1.2 : 1 / 1.2)
                }
                .contextMenu {
                    Button("放大") { zoom(1.2) }
                    Button("缩小") { zoom(1 / 1.2) }
                    Button("还原尺寸") { zoom(0) }
                }
            HStack(spacing: 4) {
                Image(systemName: "circle.lefthalf.filled").frame(width: 16).help("图片透明度")
                CaptureSlider(value: $opacity, in: 0.2...1)
                    .frame(minWidth: 44, maxWidth: 120).accessibilityLabel("图片透明度")
                Spacer(minLength: 0)
                Button(action: copyImage) {
                    Group {
                        if phase == .working { ProgressView().controlSize(.mini) }
                        else { Image(systemName: phase == .copied ? "checkmark" : phase == .interrupted ? "arrow.clockwise" : "doc.on.doc") }
                    }.frame(width: 28, height: 32).contentShape(Rectangle())
                }.disabled(phase == .working)
                    .help(phase == .interrupted ? "未覆盖新的剪贴板内容，点按重试" : "复制置顶的这张图片")
                    .accessibilityLabel("复制置顶图片")
                    .accessibilityValue(phase == .copied ? "已复制" : phase == .interrupted ? "未完成，请重新复制" : "")
                Button(action: clickThrough) {
                    Image(systemName: "cursorarrow.rays").frame(width: 28, height: 32).contentShape(Rectangle())
                }.help("鼠标穿透；菜单栏 → 置顶图片 → 恢复全部交互").accessibilityLabel("启用鼠标穿透")
                Button(action: close) {
                    Image(systemName: "xmark").frame(width: 28, height: 32).contentShape(Rectangle())
                }.help("关闭置顶").accessibilityLabel("关闭置顶图片")
            }.font(.system(size: 12)).buttonStyle(.plain).padding(.horizontal, 8)
                .frame(height: ReferencePanel.footer).background(.regularMaterial)
        }.onDisappear { copying?.cancel(); copying = nil; phase = .idle }
    }
}

/// Shared heading grid for the screenshot library, preset browser and collage workspace.
struct WorkspaceHeader<Actions: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let actions: () -> Actions
    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 20, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            actions()
        }.padding(.horizontal, 20).frame(height: 80)
    }
}

struct RecentCapturesView: View {
    @ObservedObject var app: AppController
    var body: some View { CaptureLibraryView(app: app) }
}

enum LibraryTab: String, CaseIterable {
    case session = "最近截图", saved = "本地历史", video = "视频", gif = "GIF"
    var isMedia: Bool { self == .video || self == .gif }
    var detail: String {
        switch self {
        case .session: return "本次运行最多保留 12 张，重要图片请另存。"
        case .saved: return "本地项目含原图；已核对的历史仅保留核对后的图像。"
        case .video, .gif: return "录制文件保留在本机，不受截图历史清理影响。"
        }
    }
    func media(_ records: [RecordingEntry], search: String, favorites: Set<UUID>?) -> [RecordingEntry] {
        records.filter {
            isMedia && ($0.options.isGIF == (self == .gif)) &&
            (favorites?.contains($0.id) ?? true) &&
            (search.isEmpty || $0.suggestedName.localizedCaseInsensitiveContains(search)
                || $0.title.localizedCaseInsensitiveContains(search) || $0.detail.localizedCaseInsensitiveContains(search))
        }
    }
}

struct CaptureLibraryView: View {
    @ObservedObject var app: AppController
    @ObservedObject var library: LibraryStore
    @ObservedObject var recording: RecordingController
    @LibraryState private var confirmingClear = false
    @LibraryState private var tab: LibraryTab
    @LibraryState private var selection: [UUID]
    @LibraryState private var search = ""
    @LibraryState private var favoritesOnly = false
    init(app: AppController, tab: LibraryTab = .session, selection: Set<UUID> = []) {
        self.app = app; library = app.library; recording = app.recording
        _tab = LibraryState(initialValue: tab)
        let ids = tab == .saved ? app.library.entries.map(\.id) : app.recentDocuments.map(\.id)
        _selection = LibraryState(initialValue: ids.filter(selection.contains))
    }
    private var saved: Bool { tab == .saved }
    private var recent: [CaptureDocument] { app.recentDocuments.filter { matches($0.filename,$0.favorite) } }
    private var persisted: [LibraryEntry] { library.entries.filter { matches($0.name,$0.favorite) } }
    private var media: [RecordingEntry] {
        tab.media(recording.recent, search: search, favorites: favoritesOnly ? library.mediaFavorites : nil)
    }
    private func matches(_ name:String,_ favorite:Bool) -> Bool { (!favoritesOnly || favorite) && (search.isEmpty || name.localizedCaseInsensitiveContains(search)) }
    private var visibleIDs: [UUID] { saved ? persisted.map(\.id) : recent.map(\.id) }
    private func selectedBatch() -> [LibraryDragItem] {
        if saved { return library.savedDrag(persisted.filter { selection.contains($0.id) }) }
        return LibraryDragItem.batch(orderedDocuments)
    }
    private var orderedDocuments: [CaptureDocument] {
        let visible = recent
        return selection.compactMap { id in visible.first { $0.id == id } }
    }
    private var selectionHint: String {
        guard tab == .session, !selection.isEmpty else { return tab.detail }
        if selection.count > 6 { return "拼图最多选 6 张；可批量拖出全部图片。" }
        if selection.count == 1 { return "再选一张即可并排对照，也可多选拼图。" }
        return "按点选顺序拼接，可在工作台重排和统一美化。"
    }
    private func selected(_ id: UUID) -> Binding<Bool> {
        Binding(get: { selection.contains(id) }, set: { isSelected in
            if isSelected {
                if !selection.contains(id) { selection.append(id) }
            } else { selection.removeAll { $0 == id } }
        })
    }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            WorkspaceHeader(title: "截图库", detail: selectionHint) {
                if tab.isMedia {
                    Button("管理录屏") { app.showRecordingSettings(recent: true) }.disabled(!app.canStartCapture)
                } else if !selection.isEmpty {
                    if tab == .session && (2...6).contains(selection.count) {
                        Button { app.joinRecent(orderedDocuments) } label: {
                            StudioLabel(selection.count == 2 ? "并排对照" : "拼图", systemImage: "rectangle.split.2x1")
                        }
                        .buttonStyle(CaptureActionStyle(primary: true))
                        .disabled(app.busy || app.saving || app.choosingFiles)
                        .help("按点选顺序送入拼图工作台，不改变原图")
                    }
                    StudioLabel("拖出 \(selection.count) 张 PNG", systemImage:"square.and.arrow.up")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(CaptureTheme.accentText)
                        .padding(.horizontal, 10).frame(height: StudioMetrics.height)
                        .background(CaptureTheme.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                        .overlay { LibraryDragSurface(content: selectedBatch) }
                        .help("拖到访达，导出选中图片的当前成品")
                    Button("取消选择") { selection.removeAll() }
                } else {
                    Button("清空…") { confirmingClear = true }
                        .disabled(saved ? library.entries.isEmpty || library.working : app.recentDocuments.isEmpty)
                }
            }
            HStack(spacing: 10) {
                CaptureSegments("来源", selection: $tab, options: LibraryTab.allCases.map { ($0, $0.rawValue) })
                    .frame(width: 306)
                TextField(tab.isMedia ? "搜索日期或画质" : "搜索名称", text: $search).textFieldStyle(CaptureFieldStyle())
                Toggle(isOn: $favoritesOnly) {
                    StudioLabel("收藏", systemImage: favoritesOnly ? "star.fill" : "star")
                        .foregroundStyle(favoritesOnly ? CaptureTheme.accentText : .primary)
                        .frame(width: 60)
                }.toggleStyle(.button).help("只显示收藏").accessibilityLabel("只显示收藏")
            }.padding(.horizontal, 20).padding(.bottom, 16)
            Divider()
            if let error = library.error ?? (tab.isMedia ? recording.error : nil) {
                Text(error).font(.caption).foregroundStyle(.orange).padding(12)
            }
            if tab.isMedia ? media.isEmpty : visibleIDs.isEmpty {
                empty
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        switch tab {
                        case .video, .gif:
                            ForEach(media) { entry in
                                LibraryRecordingRow(entry: entry, app: app, library: library)
                            }
                        case .saved:
                            ForEach(persisted) { entry in
                                SavedCaptureRow(entry:entry, app:app, library:library, selected: selected(entry.id), drag: selectedBatch)
                            }
                        case .session:
                            ForEach(recent) { document in
                                RecentCaptureRow(document: document, app: app, selected: selected(document.id),
                                                 order: selection.firstIndex(of: document.id).map { $0 + 1 }, drag: selectedBatch)
                            }
                        }
                    }.padding(20)
                }.id(tab)
            }
        }.frame(minWidth:660,minHeight:420).background(CaptureTheme.chrome).buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
        .onChange(of: tab) { _, _ in selection.removeAll(); search = "" }
        .onChange(of: visibleIDs) { _, ids in selection.removeAll { !ids.contains($0) } }
        .onExitCommand { selection.removeAll() }
        .task(id: tab.isMedia) {
            if tab.isMedia {
                recording.refreshRecent()
                await library.loadFavorites()
            }
        }
        .confirmationDialog(saved ? "清空本地历史？" : "清空本次运行的最近截图？",isPresented:$confirmingClear,titleVisibility:.visible) {
            Button("确认清空",role:.destructive) { if saved { library.clear() } else { app.clearRecent() } }
            Button("取消",role:.cancel) {}
        } message: { Text(saved ? "删除本机历史中的项目。已导出的文件和打开的编辑器保留。" : "未保存且未打开的图片将无法从此处找回。") }
    }

    private var empty: some View {
        VStack(spacing:12) {
            Image(systemName: tab.isMedia ? "film.stack" : "photo.stack").font(.system(size:38,weight:.light)).foregroundStyle(CaptureTheme.accentText)
            let noun = tab.isMedia ? tab.rawValue : "截图"
            Text(search.isEmpty && !favoritesOnly ? "还没有"+noun : "没有匹配的"+noun).font(.headline)
            if !search.isEmpty || favoritesOnly { Button("清除筛选") { search = ""; favoritesOnly = false } }
            else if tab.isMedia { Button("录屏设置") { app.showRecordingSettings() }.disabled(!app.canStartCapture) }
            else if saved && app.store.preferences.localHistory?.enabled != true {
                Text("开启本地历史后，新截图会自动保存。").font(.system(size: 12)).foregroundStyle(.secondary)
                Button("打开设置") { app.showSettings() }
            }
            else { Button("区域截图") { app.beginCapture() }.buttonStyle(CaptureActionStyle(primary: true)).disabled(!app.canStartCapture) }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}

private struct LibraryRecordingRow: View {
    let entry: RecordingEntry
    @ObservedObject var app: AppController
    @ObservedObject var library: LibraryStore
    var body: some View {
        CaptureRow(name: entry.suggestedName, date: entry.created, dimensions: entry.detail,
                   favorite: library.mediaFavorites.contains(entry.id)) {
            Task { await library.toggleFavorite(entry.id, among: app.recording.recent) }
        } preview: {
            Image(systemName: entry.completed ? (entry.options.isGIF ? "repeat" : "play.rectangle") : "arrow.clockwise.circle")
                .font(.system(size: 22,weight:.medium)).foregroundStyle(entry.completed ? CaptureTheme.accentText : Color.orange)
        } actions: {
            Button(entry.completed ? "预览" : "重试导出") {
                Task { await app.recording.showResult(entry) }
            }.disabled(!app.canStartCapture)
        }
    }
}
private struct CaptureRow<Preview: View, Actions: View>: View {
    let name: String
    let date: Date
    var dimensions: String? = nil
    let favorite: Bool
    var selected: Binding<Bool>? = nil
    var order: Int? = nil
    let toggleFavorite: () -> Void
    @ViewBuilder let preview: () -> Preview
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 8) {
            if let selected {
                Toggle(isOn: selected) {
                    Group {
                        if let order {
                            Text(String(order)).font(.system(size: 11.5, weight: .bold)).monospacedDigit()
                                .foregroundStyle(.white).frame(width: 20, height: 20).background(CaptureTheme.accent, in: Circle())
                        } else {
                            Image(systemName: selected.wrappedValue ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 17))
                                .foregroundStyle(selected.wrappedValue ? CaptureTheme.accent : .secondary)
                        }
                    }.frame(width: 28, height: 32).contentShape(Rectangle())
                }.toggleStyle(.button).buttonStyle(.plain)
                    .accessibilityLabel("选择" + name)
                    .accessibilityValue(order.map { "已选第 \($0) 张" } ?? (selected.wrappedValue ? "已选中" : "未选中"))
                    .help("多选可拖出 PNG，最近截图支持按顺序拼图")
            }
            preview().frame(width: 100, height: 68)
                .background(CaptureTheme.canvas)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding(.trailing, 4)
            VStack(alignment: .leading, spacing: 6) {
                Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    .truncationMode(.middle).help(name)
                HStack(spacing: 6) {
                    Text(date, format: .dateTime.month().day().hour().minute())
                    if let dimensions { Text("·"); Text(dimensions) }
                }.font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(action: toggleFavorite) {
                Image(systemName: favorite ? "star.fill" : "star")
                    .font(.system(size: 14)).foregroundStyle(favorite ? Color.orange : .secondary)
                    .frame(width: 32, height: 32).contentShape(Rectangle())
            }.buttonStyle(.plain).help(favorite ? "取消收藏" : "收藏").accessibilityLabel(favorite ? "取消收藏" : "收藏")
            actions()
        }.padding(12).background(CaptureTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected?.wrappedValue == true ? CaptureTheme.accent : CaptureTheme.border).allowsHitTesting(false))
    }
}

private struct SavedCaptureRow: View {
    let entry: LibraryEntry
    @ObservedObject var app: AppController
    @ObservedObject var library: LibraryStore
    @Binding var selected: Bool
    let drag: () -> [LibraryDragItem]
    @LibraryState private var preview: NSImage?
    var body: some View {
        CaptureRow(name: entry.name, date: entry.modifiedAt, favorite: entry.favorite, selected: $selected) {
            if let document = app.recentDocuments.first(where: { $0.id == entry.id }) { document.favorite = !entry.favorite }
            library.update(entry.id, favorite: !entry.favorite)
        } preview: {
            if let preview {
                Image(nsImage: preview).resizable().scaledToFit().overlay {
                    LibraryDragSurface { selected ? drag() : library.savedDrag([entry]) }
                }
            }
            else { Image(systemName: "doc.richtext").font(.system(size: 24)).foregroundStyle(CaptureTheme.accentText) }
        } actions: {
            Button(app.existingDocument(entry.id)?.privacyReviewed == true ? "编辑副本" : "继续编辑") { app.openLibrary(entry.id) }
            Menu {
                Button("重命名…") {
                    let alert = NSAlert(); alert.messageText = "重命名历史项目"; alert.addButton(withTitle:"保存"); alert.addButton(withTitle:"取消")
                    let field = CapturePanelField(input:entry.name); field.frame = CGRect(x:0,y:0,width:280,height:24); alert.accessoryView = field; alert.window.initialFirstResponder = field
                    while alert.runModal() == .alertFirstButtonReturn {
                        let name = field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
                        if !name.isEmpty && name.count <= 200 {
                            app.recentDocuments.first(where:{ $0.id == entry.id })?.filename = name
                            library.update(entry.id,name:name); break
                        }; alert.informativeText = "请输入 1–200 个字符。"
                    }
                }
                Button("从历史移除",role:.destructive) { library.remove(entry.id) }
            } label: { Image(systemName: "ellipsis").frame(width: 12) }.menuIndicator(.hidden).fixedSize().accessibilityLabel("历史项目操作").help("更多操作")
        }
        .task(id:entry.modifiedAt) {
            preview = nil
            let thumbnail = await library.thumbnail(entry.id)
            if !Task.isCancelled { preview = thumbnail }
        }
    }
}

private struct RecentCaptureRow: View {
    @ObservedObject var document: CaptureDocument
    @ObservedObject var app: AppController
    @Binding var selected: Bool
    let order: Int?
    let drag: () -> [LibraryDragItem]
    var body: some View {
        CaptureRow(name: document.filename, date: document.createdAt, dimensions: document.exportLabel,
                   favorite: document.favorite, selected: $selected, order: order) {
            document.favorite.toggle()
        } preview: {
            if let image = document.sharingPreview {
                if selected {
                    Image(nsImage: image).resizable().scaledToFit().overlay { LibraryDragSurface(content: drag) }
                } else {
                    Image(nsImage: image).resizable().scaledToFit().onDrag { document.itemProvider() }
                }
            } else if document.rendering {
                ProgressView().controlSize(.small)
            } else { Image(systemName: "exclamationmark.triangle").help("预览不可用") }
        } actions: {
            Button("编辑") { app.showEditor(document) }
            Button { Task { await app.copy(document) } } label: { Image(systemName: "doc.on.doc").frame(width: 12) }.help("复制").disabled(app.copying).accessibilityLabel("复制这张截图")
            Menu {
                Button("置顶参考") { app.pin(document) }.disabled(app.pinning)
                Button("提取文字") { app.recognize(document) }
                Button("重命名…") { app.renameDocument(document) }
                Button("保存项目…") { app.saveProject(document) }
                Button("保存…") { app.save(document) }
                AdditionalCopyActions(document: document, app: app)
                Divider()
                Button("复制原始截图（不含编辑）") { Task { await app.copy(document, originalOnly: true) } }
                Divider()
                Button("移除", role: .destructive) { app.removeRecent(document) }
            } label: { Image(systemName: "ellipsis").frame(width: 12) }.menuIndicator(.hidden).fixedSize().accessibilityLabel("这张截图的更多操作").help("更多操作")
        }
    }
}
