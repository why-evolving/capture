import SwiftUI
import AppKit
import CaptureCore

enum MarkupTool: Equatable {
    case select, crop, annotation(AnnotationKind)
}
private typealias CanvasState<Value> = SwiftUI.State<Value>

struct AnnotationCanvas: View {
    @ObservedObject var document: CaptureDocument
    @Binding var tool: MarkupTool
    @CanvasState private var handle: Int?
    let color: CaptureCore.RGBColor
    let lineWidth: Double
    let text: String
    let brush: Bool
    let brushWidth: Double
    let blurRadius: Double
    let watermarkOpacity: Double
    @Binding var selected: UUID?
    @CanvasState private var start: CaptureCore.UnitPoint?
    @CanvasState private var end: CaptureCore.UnitPoint?
    @CanvasState private var pathPoints: [CaptureCore.UnitPoint] = []
    var body: some View {
        GeometryReader { geometry in
            if let image = document.contentPreview {
                let imageSize = image.size
                let factor = min(geometry.size.width / imageSize.width, geometry.size.height / imageSize.height)
                let size = CGSize(width: imageSize.width * factor, height: imageSize.height * factor)
                ZStack {
                    Image(nsImage: image).resizable().interpolation(.high).frame(width: size.width, height: size.height)
                    Canvas { context, canvasSize in
                        if let id = selected, let item = document.edits.annotations.first(where: { $0.id == id }) {
                            for location in item.handles {
                                let p = document.edits.displayPoint(location)
                                let dot = Path(ellipseIn: CGRect(x:p.x*canvasSize.width-4,y:p.y*canvasSize.height-4,width:8,height:8))
                                context.fill(dot, with:.color(.white))
                                context.stroke(dot, with:.color(CaptureTheme.accent),lineWidth:1.5)
                            }
                            let first = document.edits.displayPoint(CaptureCore.UnitPoint(item.bounds.x, item.bounds.y)), last = document.edits.displayPoint(CaptureCore.UnitPoint(item.bounds.x + item.bounds.width, item.bounds.y + item.bounds.height))
                            let rect = pixelRect(first, last, in: canvasSize).insetBy(dx: -5, dy: -5)
                            context.stroke(Path(rect), with: .color(CaptureTheme.accent), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                        }
                        if let start, let end {
                            let rect = pixelRect(start, end, in: canvasSize)
                            let stroke = StrokeStyle(lineWidth: 2, dash: tool == .crop ? [6, 4] : [])
                            switch tool {
                            case .select: break
                            case .crop:
                                var shade = Path(CGRect(origin: .zero, size: canvasSize)); shade.addRect(rect)
                                context.fill(shade, with: .color(.black.opacity(0.35)), style: FillStyle(eoFill: true))
                                context.stroke(Path(rect), with: .color(.white), style: stroke)
                            case .annotation(let kind) where kind == .pen || (kind.isMask && brush):
                                var path = Path()
                                for (index, p) in pathPoints.enumerated() { let point = CGPoint(x: p.x * canvasSize.width, y: p.y * canvasSize.height); if index == 0 { path.move(to: point) } else { path.addLine(to: point) } }
                                let source = CGSize(width:document.original.width,height:document.original.height)
                                let scale = canvasSize.width / document.edits.displayedSize(source:source).width
                                context.stroke(path, with: .color(kind.isMask ? .black : color.color), style: StrokeStyle(lineWidth: max(1, (kind.isMask ? brushWidth : lineWidth) * scale), lineCap: .round, lineJoin: .round))
                            case .annotation(.arrow), .annotation(.line):
                                var path = Path(); path.move(to: CGPoint(x: start.x * canvasSize.width, y: start.y * canvasSize.height)); path.addLine(to: CGPoint(x: end.x * canvasSize.width, y: end.y * canvasSize.height))
                                context.stroke(path, with: .color(color.color), lineWidth: 2)
                            case .annotation(let kind):
                                if kind == .ellipse { context.stroke(Path(ellipseIn: rect), with: .color(color.color), lineWidth: 2) }
                                else if kind.isMask { context.fill(Path(rect), with: .color(.black)) }
                                else { context.stroke(Path(rect), with: .color(color.color), style: stroke) }
                            }
                        }
                    }.allowsHitTesting(false)
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                            if start == nil {
                                start = point(value.startLocation, size)
                                if tool == .select {
                                    handle = document.edits.annotations.first { $0.id == selected }?.handles.firstIndex {
                                        let p = document.edits.displayPoint($0)
                                        return hypot(p.x*size.width-value.startLocation.x,p.y*size.height-value.startLocation.y)<7
                                    }
                                    if handle == nil { selected = hit(value.startLocation,size) }
                                }
                            }
                            end = point(value.location, size)
                            if case .annotation(let kind) = tool, kind == .pen || (kind.isMask && brush) {
                                if pathPoints.isEmpty, let start { pathPoints.append(start) }
                                if pathPoints.count < 4096, let end, pathPoints.last != end { pathPoints.append(end) }
                            }
                        }.onEnded { value in finish(value,size) })
                }.frame(width: size.width, height: size.height)
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }.padding(28)
        .onChange(of: tool) { _, _ in start = nil; end = nil; pathPoints = []; handle = nil; if tool != .select { selected = nil } }
        .onChange(of: document.edits) { _, _ in
            if let selected, !document.edits.annotations.contains(where: { $0.id == selected }) { self.selected = nil }
        }
    }
    private func point(_ value: CGPoint, _ size: CGSize) -> CaptureCore.UnitPoint { CaptureCore.UnitPoint(value.x / max(1, size.width), value.y / max(1, size.height)).clamped }
    private func pixelRect(_ first: CaptureCore.UnitPoint, _ last: CaptureCore.UnitPoint, in size: CGSize) -> CGRect { UnitRect(first, last).pixels(in: size) }
    private func hit(_ p: CGPoint, _ size: CGSize) -> UUID? {
        let source = CGSize(width:document.original.width,height:document.original.height)
        let factor = size.width/document.edits.displayedSize(source:source).width
        return document.edits.annotations.reversed().first {
            $0.hits(p,size:size,pixelsToPoints:factor,edits:document.edits)
        }?.id
    }
    private func finish(_ event:DragGesture.Value,_ size:CGSize) {
        defer { start = nil; end = nil; pathPoints = []; handle = nil }
        let first = point(event.startLocation,size), last = point(event.location,size)
        let distance = hypot(event.translation.width,event.translation.height)
        if case .annotation(let kind) = tool, !kind.isMask, distance < 3, let id = hit(event.startLocation,size) {
            tool = .select; selected = id; return
        }
        switch tool {
        case .select:
            guard distance >= 3, let selected, let index = document.edits.annotations.firstIndex(where: { $0.id == selected }) else { return }
            var edits = document.edits
            let origin = edits.originalPoint(first), destination = edits.originalPoint(last)
            var item = edits.annotations[index]
            if let handle { item.resize(handle:handle,to:destination) }
            else { item.move(dx: destination.x - origin.x, dy: destination.y - origin.y) }
            edits.annotations[index] = item; document.setEdits(edits)
        case .crop:
            guard distance >= 3 else { return }
            var edits = document.edits; edits.crop(to: UnitRect(first, last)); document.setEdits(edits)
        case .annotation(let kind):
            let isBrush = kind.isMask && brush
            guard kind == .counter || isBrush || (kind.isText && !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty) ||
                (!kind.isText && distance >= 3 && (kind != .pen || pathPoints.count >= 2)) else { return }
            let last = kind.isText && distance < 3 ? CaptureCore.UnitPoint(min(1, first.x + 0.35), min(1, first.y + 0.12)) : last
            let count = (document.edits.annotations.filter { $0.kind == .counter }.compactMap { Int($0.text) }.max() ?? 0) + 1
            var item = Annotation(kind: kind, start: document.edits.originalPoint(first), end: document.edits.originalPoint(kind == .counter ? first : last), color: color, lineWidth: isBrush ? brushWidth : lineWidth, text: kind == .counter ? String(count) : (kind.isText ? String(text.prefix(2000)) : ""))
            if kind == .pen || isBrush {
                if pathPoints.isEmpty { pathPoints.append(first) }
                if pathPoints.last != last, pathPoints.count < 4096 { pathPoints.append(last) }
                item.points = pathPoints.map { document.edits.originalPoint($0).clamped }
            }
            if kind == .blur { item.blurRadius = blurRadius }
            if kind == .watermark { item.opacity = watermarkOpacity }
            item.textQuarterTurns = document.edits.quarterTurns
            item.textFlipHorizontal = document.edits.flipHorizontal; item.textFlipVertical = document.edits.flipVertical
            _ = document.addAnnotation(item)
        }
    }
}
