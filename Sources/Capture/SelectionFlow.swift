import AppKit
import CaptureCore

extension SelectionView {
    func appendFlowCommands(to menu: NSMenu) {
        let actions: [(String, String, Selector)] = [
            ("尺寸与比例…", "aspectratio", #selector(editSize)),
            ("录制此区域…", "record.circle", #selector(recordArea)),
            ("录制此区域为 GIF…", "film", #selector(recordGIF))
        ]
        for (label, symbol, action) in actions {
            let item = NSMenuItem(title: label, action: action, keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        if toolbar.inspect.isHidden {
            let inspect = NSMenuItem(title:"提取文字…", action:#selector(readText), keyEquivalent:"")
            inspect.target = self
            menu.addItem(inspect)
        }
    }

    @objc func inspectPrivacy() { performIntent(.privacy) }
    @objc func recordArea() { transfer(.recordArea) }
    @objc func recordGIF() { transfer(.recordGIF) }
    private func transfer(_ intent: SelectionAction) {
        guard ink.marks.isEmpty else {
            outputError = "录制会显示实时原画，请先移除标记或重新框选"
            needsDisplay = true
            return
        }
        performIntent(intent)
    }
}
