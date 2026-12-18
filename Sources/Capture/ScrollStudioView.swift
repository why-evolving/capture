import AppKit
import CaptureCore
import SwiftUI

struct ScrollingCaptureView: View {
    @ObservedObject var controller: ScrollingCaptureController

    private var heading: (String, String) {
        switch controller.phase {
        case .automatic: return ("自动下滚中", "arrow.down.circle")
        case .paused: return ("采集已暂停", "pause.circle")
        case .missing, .correcting: return ("需要校接", "rectangle.split.1x2")
        case .preparing, .manual:
            switch controller.side {
            case .above: return ("已补上方", "arrow.up")
            case .below: return ("已接下方", "arrow.down")
            case nil: return ("滚动拼接", "arrow.up.and.down")
            }
        }
    }

    private var action: (String, String) {
        switch controller.phase {
        case .preparing, .manual: return ("自动下滚", "arrow.down")
        case .automatic: return ("停止自动", "stop.fill")
        case .paused: return (controller.frames == 0 ? "重试" : "继续采集", "play.fill")
        case .missing, .correcting: return ("调整接缝", "slider.horizontal.3")
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(Color.secondary.opacity(0.09))
                if let preview = controller.preview {
                    Image(decorative: preview, scale: 1).resizable().scaledToFit().padding(5)
                } else {
                    Image(systemName: "scroll").foregroundStyle(.secondary)
                }
            }.frame(width: 76, height: 138)
                .accessibilityElement(children: .ignore).accessibilityLabel("拼接预览")
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    StudioLabel(heading.0, systemImage: heading.1).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if controller.frames > 0 {
                        Text(verbatim: "\(Int(controller.pixelSize.width)) × \(Int(controller.pixelSize.height)) px")
                            .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                    }
                }.frame(height: 18)
                Text(controller.status).font(.system(size: 12)).foregroundStyle(.secondary)
                    .lineLimit(2).frame(height: 32, alignment: .topLeading)
                HStack(spacing: 8) {
                    Button(action: controller.performAction) {
                        StudioLabel(action.0, systemImage: action.1).frame(width: 80)
                    }.disabled(controller.phase == .preparing || controller.phase == .correcting)
                        .accessibilityLabel(action.0 == "自动下滚" ? "自动向下滚动" : action.0)
                    Spacer()
                    Button { controller.moveInHistory(backward: true) } label: {
                        Image(systemName: "arrow.uturn.backward").frame(width: 12)
                    }.disabled(!controller.canUndo).help("撤销上一段").accessibilityLabel("撤销上一段")
                    Button { controller.moveInHistory(backward: false) } label: {
                        Image(systemName: "arrow.uturn.forward").frame(width: 12)
                    }.disabled(!controller.canRedo).help("恢复上一段").accessibilityLabel("恢复上一段")
                }
                HStack {
                    Button("取消", action: controller.cancel)
                    Button("裁头尾", action: controller.beginTrim).disabled(!controller.canTrim)
                        .help("暂停采集，预览并裁掉顶部、底部多余的内容")
                    Spacer()
                    Button(action: controller.finish) {
                        Text(controller.frames > 1 ? "结束并复制" : "复制首帧").frame(width: 80)
                    }.buttonStyle(CaptureActionStyle(primary: true)).disabled(controller.frames == 0)
                }
            }.frame(width: 280)
        }.padding(14).frame(width: 396, height: 166).background(CaptureTheme.chrome)
            .buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
    }
}

/// Uses the exact same integer seam as the final join. A stale preview must
/// never enable Apply while the user is dragging the slider.
@MainActor final class ScrollCorrection: ObservableObject {
    let junction: ScrollJunction
    @Published var side: ScrollSide { didSet { if side != oldValue { refresh() } } }
    @Published private(set) var rows: Int
    @Published private(set) var preview: CGImage?
    @Published private(set) var pending = false
    @Published var applying = false
    @Published var error: String?
    var canApply: Bool { !applying && !pending && preview != nil }
    private var job: Task<Void, Never>?

    init(junction: ScrollJunction, side: ScrollSide) {
        self.junction = junction
        self.side = side
        rows = max(1, junction.maximumRows / 2)
        refresh()
    }

    func change(to value: Int) {
        guard !applying, value != rows, (1...junction.maximumRows).contains(value) else { return }
        rows = value
        refresh()
    }

    func cancel() { job?.cancel() }

    private func refresh() {
        job?.cancel()
        pending = true
        error = nil
        job = Task { [junction, side, rows] in
            do {
                try await Task.sleep(for: .milliseconds(16))
                let image = try await Task.detached(priority: .userInitiated) {
                    try junction.seamPreview(side, rows: rows)
                }.value
                try Task.checkCancellation()
                preview = image
            } catch {
                guard !Task.isCancelled else { return }
                preview = nil
                self.error = "无法生成接缝预览，请调整新增行数。"
            }
            pending = false
        }
    }
}

struct ScrollSeamView: View {
    static let height: CGFloat = 322
    @ObservedObject var controller: ScrollingCaptureController
    @ObservedObject var edit: ScrollCorrection

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                StudioLabel("调整接缝", systemImage: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                CaptureSegments("拼接方向", selection: $edit.side, options: [(.above, "接上方"), (.below, "接下方")])
                    .frame(width: 156).disabled(edit.applying)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(Color.secondary.opacity(0.09))
                if let preview = edit.preview {
                    Image(decorative: preview, scale: 1).resizable().scaledToFit().padding(4)
                }
                HStack {
                    Image(systemName: "arrowtriangle.right.fill")
                    Spacer()
                    Image(systemName: "arrowtriangle.left.fill")
                }.font(.system(size: 10)).foregroundStyle(CaptureTheme.accentText).padding(.horizontal, 4)
            }.frame(height: 138)
                .accessibilityElement(children: .ignore).accessibilityLabel("接缝局部预览")
            HStack(spacing: 8) {
                Text(verbatim: "新增 \(edit.rows) px").font(.system(size: 12).monospacedDigit())
                    .frame(width: 96, alignment: .leading)
                CaptureSlider(value: Binding(get: { Double(edit.rows) }, set: { edit.change(to: Int($0.rounded())) }),
                              in: 1...Double(max(2, edit.junction.maximumRows)))
                    .disabled(edit.junction.maximumRows < 2).accessibilityLabel("新增像素行")
                Button { edit.change(to: edit.rows - 1) } label: {
                    Image(systemName: "minus").frame(width: 12)
                }.disabled(edit.rows == 1).accessibilityLabel("减少一行")
                Button { edit.change(to: edit.rows + 1) } label: {
                    Image(systemName: "plus").frame(width: 12)
                }.disabled(edit.rows == edit.junction.maximumRows).accessibilityLabel("增加一行")
            }.disabled(edit.applying)
            Text(edit.error ?? "两侧箭头指向接缝，请核对是否重行或漏行。")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
            HStack {
                Button("取消", action: controller.cancelCorrection).keyboardShortcut(.cancelAction)
                Spacer()
                Button(action: controller.applyCorrection) {
                    Text(edit.applying ? "正在拼接…" : "应用接缝").frame(width: 80)
                }.buttonStyle(CaptureActionStyle(primary: true)).disabled(!edit.canApply)
            }
        }.padding(16).frame(width: 396, height: Self.height).background(CaptureTheme.chrome)
            .buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
    }
}
