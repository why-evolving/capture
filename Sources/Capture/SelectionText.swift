import AppKit
import CaptureCore

/// Let the input method handle composing text before treating Return as a commit.
final class SelectionText: NSTextView {
    var submit: ((Bool) -> Void)?
    var anchor = CGPoint.zero
    override func insertNewline(_ sender:Any?) {
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
            super.insertNewline(sender)
        } else { submit?(true) }
    }
    override func cancelOperation(_ sender:Any?) { submit?(false) }
    override func keyDown(with event:NSEvent) {
        if !hasMarkedText(), event.keyCode == 53 { submit?(false);return }
        if !hasMarkedText(), [36,76].contains(event.keyCode) {
            if event.modifierFlags.contains(.shift) { super.insertNewline(nil) } else { submit?(true) }
            return
        }
        super.keyDown(with:event)
    }
}

extension SelectionView {
    func beginText(at location: CGPoint) {
        guard let scale=frozenFrame?.scale else { return }
        let font=max(16/scale,ink.weight*5)
        let w=min(rectangle.width, max(220,font*5)), h=min(rectangle.height,max(66,font*2.8))
        guard w>=font*3 && h>=font*1.5 else { outputError="请扩大选区或减小字号"; return }
        let editor=SelectionText(frame:CGRect(x:min(location.x,rectangle.maxX-w),y:min(location.y,rectangle.maxY-h),width:w,height:h))
        editor.anchor=location
        editor.font = .systemFont(ofSize:font,weight:.semibold)
        editor.isRichText=false;editor.allowsUndo=true
        editor.textContainerInset = CGSize(width:4,height:4)
        editor.isVerticallyResizable=false
        editor.wantsLayer=true;editor.layer?.cornerRadius=7;editor.layer?.borderWidth=1
        editor.layer?.borderColor=CaptureTheme.accentNS.cgColor
        editor.setAccessibilityLabel("输入" + ink.textKind.label + "，回车完成，Shift 回车换行")
        editor.submit = { [weak self] save in _ = self?.finishText(save:save) }
        draft=editor;addSubview(editor);window?.makeFirstResponder(editor)
    }
    @discardableResult func finishText(save:Bool=true) -> Bool {
        guard let editor=draft,let scale=frozenFrame?.scale else { return true }
        if save && editor.hasMarkedText() { return false }
        let text=editor.string.trimmingCharacters(in:.whitespacesAndNewlines)
        if save && !text.isEmpty {
            guard ink.marks.count<500,text.count<=2000 else { outputError="最多 500 个标记，每段最多 2000 字";needsDisplay=true;return false }
            let font=editor.font!
            let kind = ink.textKind
            let gutter = kind == .callout ? font.pointSize * 2.65 : 0
            let size=(text as NSString).boundingRect(with:CGSize(width:max(1, rectangle.width-gutter-4),height:100000),
                options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:font]).size
            let w=ceil(max(font.pointSize*3,size.width+4)+gutter)
            let h=ceil(max(font.pointSize*1.5,size.height+6)+(kind == .callout ? font.pointSize * 0.4 : 0))
            guard w<=rectangle.width && h<=rectangle.height else { outputError="文字超出选区，请缩短内容";needsDisplay=true;return false }
            let left = kind == .callout && editor.anchor.x+w > rectangle.maxX && editor.anchor.x-w >= rectangle.minX
            let x = min(editor.anchor.x - (left ? w : 0),rectangle.maxX-w)
            let y = max(rectangle.minY,min(editor.anchor.y - (kind == .callout ? h/2 : 0),rectangle.maxY-h))
            ink.before=inkState
            var mark = Annotation(kind:kind,start:.init(x/bounds.width,y/bounds.height),
                end:.init((x+w)/bounds.width,(y+h)/bounds.height),color:ink.color,lineWidth:ink.weight*scale,text:text)
            if kind == .callout { mark.labelOnLeft = left }
            if kind == .watermark { mark.opacity = ink.opacity }
            ink.marks.append(mark)
            if kind != .text { ink.selected = ink.marks.count - 1 }
            recordInkStep()
        }
        draft=nil;editor.removeFromSuperview();window?.makeFirstResponder(self)
        outputError=nil;refresh()
        return true
    }
}
