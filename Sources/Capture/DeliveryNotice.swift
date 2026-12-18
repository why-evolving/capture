import SwiftUI

struct AdditionalCopyActions: View {
    @ObservedObject var document: CaptureDocument
    @ObservedObject var app: AppController
    var body: some View {
        if document.useStyle {
            Button("复制无美化版") { Task { await app.copy(document, variant: .plain) } }
                .disabled(app.copying)
                .help("保留裁剪、标注、遮挡和输出倍率")
        }
        Button("复制并保存 PNG…") { app.requestCopyAndSave(document) }
            .disabled(app.saving || app.copying || app.recording.isBusy || app.recording.fileBusy)
    }
}

/// Never watch clipboard contents. Only its generation can invalidate a receipt.
struct DeliveryNotice: View {
    @ObservedObject var document: CaptureDocument
    @ObservedObject var app: AppController
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let state = document.copyState(on: app.clipboard)
            let copyText = document.showsCopyNotice ? document.copyNotice(for: state) : nil
            let saved = state == .modified || state == .replaced ? nil : document.savedMessage
            let problem = document.saveError ?? document.message
            if let text = problem ?? saved ?? copyText ?? document.savedMessage {
                let isReceipt = problem == nil && saved == nil && copyText != nil
                let warning = document.saveError != nil || (isReceipt && ((state == .modified && document.masksChanged) || state == .original))
                HStack(spacing: 8) {
                    if warning {
                        Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.orange)
                            .accessibilityHidden(true)
                    }
                    Text(text).font(.system(size: 12)).lineLimit(2).help(text)
                    Spacer(minLength: 2)
                    if isReceipt && (state == .plain || state == .original) {
                        Button("复制成品") { Task { await app.copy(document) } }
                            .buttonStyle(.plain).disabled(app.copying).fixedSize()
                            .foregroundStyle(CaptureTheme.accentText).font(.system(size: 12,weight:.medium))
                    }
                    Button {
                        if document.saveError != nil { document.saveError = nil }
                        else if document.message != nil { document.message = nil }
                        else if isReceipt { document.showsCopyNotice = false }
                        else { document.savedMessage = nil }
                    } label: {
                        Image(systemName:"xmark").font(.system(size:11)).frame(width:28,height:28).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("关闭提示")
                }.padding(.leading,12).padding(.trailing,4).padding(.vertical,4)
                    .background(CaptureTheme.surface, in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal,20).padding(.bottom,12)
            }
        }
    }
}
