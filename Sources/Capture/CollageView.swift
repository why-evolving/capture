import AppKit
import SwiftUI
import CaptureCore
import Combine

final class CollageWindow: NSWindow {
    var model: CollageModel?
}

struct CollageItem: Identifiable, Sendable {
    let id: UUID
    let image: CGImage
    let name: String
    init(id: UUID = UUID(), image: CGImage, name: String) { self.id = id; self.image = image; self.name = name }
}

/// Recipes are immutable snapshots. Replacing the editing document, or toggling its
/// original-image comparison while this window is open, cannot change these inputs.
private struct RecentTile: Sendable {
    let id: UUID
    let name: String
    let delivery: ImageDelivery

    static func prepare(_ inputs: [RecentTile], plain: Bool) throws -> [CollageItem] {
        guard (2...6).contains(inputs.count), Set(inputs.map(\.id)).count == inputs.count else { throw CaptureFailure.invalidImage }
        var budget = StyleCompositor.maximumPixels
        return try inputs.map { item in
            try Task.checkCancellation()
            let d = item.delivery
            let source = CGSize(width: d.image.width, height: d.image.height)
            let cropped = d.edits.displayedSize(source: source)
            let style = plain ? nil : d.style
            let canvas = try style.map { try RenderLayout.make(source: cropped, style: $0).canvasSize } ?? cropped
            guard d.scale.isFinite, d.scale > 0, d.scale <= 3 else { throw CaptureFailure.invalidImage }
            let width = max(1, Int((canvas.width * d.scale).rounded()))
            let height = max(1, Int((canvas.height * d.scale).rounded()))
            guard width <= 19500, height <= 19500, width <= budget / height else { throw CaptureFailure.imageTooLarge }
            budget -= width * height
            let image = try ImageDelivery(image: d.image, edits: d.edits, style: style, scale: d.scale).rendered()
            return CollageItem(id: item.id, image: image, name: item.name)
        }
    }
}

@MainActor final class CollageModel: ObservableObject {
    enum Variant: Equatable { case current, plain }
    private let inputs: [RecentTile]
    var fromRecent: Bool { !inputs.isEmpty }
    @Published private(set) var variant: Variant = .current
    @Published private(set) var preparing = false
    @Published private(set) var inputError: String?
    @Published var applyStyle = true
    var unify: Bool { fromRecent && variant == .plain && applyStyle }
    @Published private(set) var removed: [(item: CollageItem, index: Int)] = []
    @Published private(set) var items: [CollageItem]
    @Published var options = CollageOptions()
    @Published var preview: NSImage?
    @Published var error: String?
    @Published var rendering = false
    @Published var generating = false
    private var task: Task<Void, Never>?
    private var generation = 0
    init(images: [CGImage], names: [String]) {
        inputs = []
        items = zip(images,names).map { CollageItem(image: $0.0, name: $0.1) }
    }
    init(recent: [CaptureDocument]) {
        inputs = recent.map { RecentTile(id: $0.id, name: $0.filename, delivery: $0.delivery()) }
        items = []
        options.direction = recent.count == 2 ? .horizontal : .vertical
    }
    var canGenerate: Bool {
        (2...12).contains(items.count) && !preparing && !rendering && !generating && preview != nil && inputError == nil && error == nil
    }
    func start() {
        if fromRecent && items.isEmpty { load(.current) } else { refresh() }
    }
    func load(_ next: Variant) {
        guard fromRecent, !generating else { return }
        generation += 1; let token = generation
        task?.cancel()
        preparing = true; rendering = false; error = nil; inputError = nil; preview = nil
        variant = next
        let sources = inputs
        task = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { try RecentTile.prepare(sources, plain: next == .plain) }
            do {
                let tiles = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard let self, !Task.isCancelled, self.generation == token else { return }
                let indexed = Dictionary(uniqueKeysWithValues: tiles.map { ($0.id, $0) })
                if self.items.isEmpty && self.removed.isEmpty { self.items = tiles }
                else {
                    self.items = self.items.compactMap { indexed[$0.id] }
                    self.removed = self.removed.compactMap { old in indexed[old.item.id].map { ($0, old.index) } }
                }
                self.preparing = false; self.refresh()
            } catch {
                guard let self, !Task.isCancelled, self.generation == token else { return }
                self.preparing = false
                self.inputError = "无法载入这组图片。请切换版本或减少张数后重试。"
            }
        }
    }
    func move(_ id: UUID, offset: Int) {
        guard !preparing, !generating, let i = items.firstIndex(where: { $0.id == id }),
              items.indices.contains(i+offset) else { return }
        items.swapAt(i,i+offset); refresh()
    }
    func remove(_ id: UUID) {
        guard !preparing, !generating, let i = items.firstIndex(where: { $0.id == id }) else { return }
        removed.append((items.remove(at: i), i)); refresh()
    }
    func undoRemoval() {
        guard !preparing, !generating, let entry = removed.popLast() else { return }
        items.insert(entry.item, at: min(entry.index, items.count)); refresh()
    }
    func refresh() {
        guard !preparing, !generating, inputError == nil else { return }
        generation += 1; let token = generation
        task?.cancel(); error = nil
        guard items.count >= 2 else { preview = nil; rendering = false; return }
        let images = items.map(\.image), options = options
        rendering = true
        task = Task {
            do {
                try await Task.sleep(for: .milliseconds(80))
                let worker = Task.detached(priority: .userInitiated) { try CollageLayout.render(images, options: options, previewLimit: 1800) }
                let image = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard !Task.isCancelled, generation == token else { return }
                preview = NSImage(cgImage: image, size: CGSize(width: image.width,height: image.height)); rendering = false
            } catch { if !Task.isCancelled && generation == token { self.error = error.localizedDescription; rendering = false } }
        }
    }
    func generate(_ completion: @escaping (CGImage) -> Void) {
        guard canGenerate else { return }; generating = true; rendering = false; task?.cancel(); generation += 1
        let images = items.map(\.image), options = options
        task = Task {
            defer { generating = false }
            do {
                let worker = Task.detached(priority: .userInitiated) { try CollageLayout.render(images, options: options) }
                let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard !Task.isCancelled else { return }; completion(result)
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    func cancel() { generation += 1; task?.cancel(); rendering = false; preparing = false }
}

struct CollageView: View {
    @ObservedObject var model: CollageModel
    let onCreate: (CGImage) -> Void

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceHeader(title: "拼接图片", detail: model.fromRecent ? "按点选顺序加入，生成新图不改变原有截图。" : "按列表顺序拼接，保留原始像素。") {
                if model.inputError == nil, !model.preparing, let layout = try? CollageLayout.make(
                    sizes: model.items.map { CGSize(width: $0.image.width, height: $0.image.height) },
                    options: model.options
                ) {
                    Text("拼图 \(String(Int(layout.size.width))) × \(String(Int(layout.size.height))) px")
                        .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit().padding(.trailing, 4)
                }
                Button(model.generating ? "生成中…" : model.unify ? "生成并美化" : "生成并编辑") { model.generate(onCreate) }
                    .buttonStyle(CaptureActionStyle(primary: true)).disabled(!model.canGenerate)
            }
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 16) {
                        if model.fromRecent {
                            CaptureSegments("图片版本", selection: Binding(get: { model.variant }, set: { model.load($0) }),
                                            options: [(.current, "当前成品"), (.plain, "无美化版")])
                                .help("无美化版只移除外观，保留标注、遮挡与输出倍率")
                            if model.variant == .plain {
                                Toggle("生成后统一美化", isOn: $model.applyStyle).toggleStyle(.checkbox)
                                    .help("只对拼好的整图应用一次截图样式，在编辑器中仍可调整")
                            }
                        }
                        CaptureSegments("排列", selection: $model.options.direction,
                                        options: CollageDirection.allCases.map { ($0, $0.label) })
                        VStack(spacing: 8) {
                            HStack {
                                Text("图片间距")
                                Spacer()
                                Text("\(model.options.gap) px").foregroundStyle(.secondary).monospacedDigit()
                            }
                            CaptureSlider(value: Binding(
                                get: { Double(model.options.gap) },
                                set: { model.options.gap = Int($0) }
                            ), in: 0...80).accessibilityLabel("拼图间距")
                        }
                        HStack(spacing: 8) {
                            Text("背景颜色")
                            Spacer()
                            Text(model.options.background.hex).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                            CaptureColorWell("背景颜色", selection: Binding(
                                get: { model.options.background.color },
                                set: { model.options.background = RGBColor($0) }
                            )).fixedSize().padding(.horizontal, 2)
                        }
                        Divider()
                    }.padding([.horizontal, .top], 20)
                    HStack {
                        Text("图片顺序 · \(model.items.count)").fontWeight(.medium)
                        Spacer()
                        if !model.removed.isEmpty {
                            Button { model.undoRemoval() } label: {
                                Text("撤销移除").frame(height: 32).contentShape(Rectangle())
                            }.buttonStyle(.plain).foregroundStyle(CaptureTheme.accentText)
                        }
                    }.padding(.horizontal, 20).frame(height: 48).disabled(model.preparing || model.inputError != nil)
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                                itemRow(item, index: index)
                            }
                        }.padding(.horizontal, 12).padding(.bottom, 12)
                    }.disabled(model.preparing || model.inputError != nil)
                }.frame(width: 300).font(.system(size: 12)).background(CaptureTheme.surface)
                    .disabled(model.generating)
                Divider()
                ZStack {
                    CaptureTheme.canvas
                    if let preview = model.preview {
                        Image(nsImage: preview).resizable().scaledToFit().padding(28)
                    }
                    if let error = model.inputError ?? model.error {
                        Text(error).foregroundStyle(.orange).padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                    if model.items.count < 2 && !model.preparing && model.inputError == nil {
                        Text("至少需要两张图片。请在左侧撤销移除。").foregroundStyle(.secondary)
                    }
                    if model.rendering || model.generating || model.preparing {
                        ProgressView().padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }.background(CaptureTheme.chrome).buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
            .onAppear { model.start() }.onChange(of: model.options) { _, _ in model.refresh() }
            .onDisappear { model.cancel() }
    }

    private func itemRow(_ item: CollageItem, index: Int) -> some View {
        HStack(spacing: 4) {
            Text("\(index + 1)").foregroundStyle(.secondary).monospacedDigit().frame(width: 16)
            Image(nsImage: NSImage(cgImage: item.image, size: CGSize(width: item.image.width, height: item.image.height)))
                .resizable().scaledToFit().frame(width: 44, height: 36).clipShape(RoundedRectangle(cornerRadius: 4))
            Text(item.name).lineLimit(2).truncationMode(.middle).help(item.name)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 4)
            Button { model.move(item.id, offset: -1) } label: { rowIcon("chevron.up") }
                .disabled(index == 0).accessibilityLabel("上移 \(item.name)").help("上移")
            Button { model.move(item.id, offset: 1) } label: { rowIcon("chevron.down") }
                .disabled(index == model.items.count - 1).accessibilityLabel("下移 \(item.name)").help("下移")
            Button { model.remove(item.id) } label: { rowIcon("xmark") }
                .accessibilityLabel("移除 \(item.name)").help("移除")
        }.buttonStyle(.plain).padding(8).background(CaptureTheme.chrome, in: RoundedRectangle(cornerRadius: 8))
    }

    private func rowIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 11, weight: .medium))
            .frame(width: 28, height: 32).contentShape(Rectangle())
    }
}
