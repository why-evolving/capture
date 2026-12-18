import AppKit
import SwiftUI
import CaptureCore

@MainActor
final class ScrollTrimDraft: ObservableObject {
    let source: CGImage
    @Published var range: ScrollTrim
    @Published var applying = false
    @Published var error: String?
    init(source: CGImage) {
        self.source = source
        range = ScrollTrim(height: source.height)
    }
    func change(_ edge: ScrollTrim.Edge, _ rows: Int) {
        guard !applying else { return }
        error = nil
        range.set(edge, rows: rows)
    }
    func reset() {
        guard !applying else { return }
        error = nil
        range = ScrollTrim(height: source.height)
    }
}

struct ScrollTrimView: View {
    static let height: CGFloat = 420
    @ObservedObject var controller: ScrollingCaptureController
    @ObservedObject var edit: ScrollTrimDraft
    @Environment(\.displayScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                StudioLabel("裁头尾", systemImage: "crop").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(verbatim: "\(edit.source.width) × \(edit.range.remaining) px")
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
            }
            edge(.top)
            edge(.bottom)
            Text(edit.error ?? "保留区域的首尾 · 原像素预览，可横向滚动查看")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(spacing: 8) {
                Button("返回", action: controller.cancelTrim).keyboardShortcut(.cancelAction)
                Button("还原", action: edit.reset).disabled(!edit.range.changed || edit.applying)
                Spacer()
                Button(edit.applying ? "正在处理…" : edit.range.changed ? "裁剪并复制" : "结束并复制",
                       action: controller.finish)
                    .keyboardShortcut(.defaultAction).buttonStyle(CaptureActionStyle(primary: true))
                    .disabled(edit.applying)
            }
        }.padding(16).frame(width: 396, height: Self.height).background(CaptureTheme.chrome)
            .buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
    }

    private func edge(_ side: ScrollTrim.Edge) -> some View {
        let top = side == .top
        let title = top ? "顶部" : "底部"
        let count = top ? edit.range.top : edit.range.bottom
        let maxRows = edit.range.maximum(side)
        let height: CGFloat = 96
        // Keep the cut-line marker and rounded preview corners off the retained pixels.
        let preview = try? edit.range.image(edit.source, edge: side, rows: Int((height - 6) * scale))
        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text(verbatim: "\(title)  −\(count) px")
                    .font(.system(size: 12).monospacedDigit()).frame(width: 104, alignment: .leading)
                CaptureSlider(value: Binding(get: { Double(count) }, set: { edit.change(side, Int($0.rounded())) }),
                              in: 0...Double(max(1, maxRows)))
                    .disabled(maxRows == 0).accessibilityLabel("裁去\(title)像素行")
                Button { edit.change(side, count - 1) } label: { Image(systemName: "minus").frame(width: 12) }
                    .accessibilityLabel("\(title)少裁一行").disabled(count == 0)
                Button { edit.change(side, count + 1) } label: { Image(systemName: "plus").frame(width: 12) }
                    .accessibilityLabel("\(title)多裁一行").disabled(count >= maxRows)
            }.disabled(edit.applying)
            ZStack(alignment: top ? .top : .bottom) {
                Color.secondary.opacity(0.08)
                if let preview {
                    ScrollView(.horizontal) {
                        Image(decorative: preview, scale: scale).interpolation(.none)
                    }.frame(height: CGFloat(preview.height) / scale)
                        .padding(.vertical, 3).padding(.horizontal, 4)
                    CaptureTheme.accent.frame(height: 2)
                } else { Text("预览不可用").foregroundStyle(.secondary) }
            }.frame(height: height).clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(CaptureTheme.border))
                .accessibilityElement(children: .ignore).accessibilityLabel("保留的\(title)原像素")
        }
    }
}
