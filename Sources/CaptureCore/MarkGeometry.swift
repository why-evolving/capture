import CoreGraphics

extension Annotation {
    public var handles: [UnitPoint] {
        if isBrush { return [] }
        switch kind {
        case .arrow,.line: return [start,end]
        case .rectangle,.ellipse,.pixelate,.redact,.blur,.highlight,.spotlight:
            return [start,UnitPoint(end.x,start.y),end,UnitPoint(start.x,end.y)]
        default: return []
        }
    }
    public mutating func resize(handle: Int, to p: UnitPoint) {
        if kind == .arrow || kind == .line {
            if handle == 0 { start=p } else { end=p }
        } else {
            if handle == 0 || handle == 3 { start.x=p.x } else { end.x=p.x }
            if handle < 2 { start.y=p.y } else { end.y=p.y }
        }
    }
    /// Use view points for picking, including on rotated and cropped editor canvases.
    public func hits(_ p: CGPoint, size: CGSize, pixelsToPoints factor: Double, edits: ImageEdits = ImageEdits()) -> Bool {
        func point(_ unit:UnitPoint)->CGPoint {
            let d=edits.displayPoint(unit)
            return CGPoint(x:d.x*size.width,y:d.y*size.height)
        }
        let a=point(start), b=point(end), tolerance=max(5,lineWidth*factor/2+2)
        func near(_ s:CGPoint,_ t:CGPoint)->Bool {
            let dx=t.x-s.x,dy=t.y-s.y
            let dot=(p.x-s.x)*dx+(p.y-s.y)*dy
            let f=max(0,min(1,dot/max(0.0001,dx*dx+dy*dy)))
            return hypot(p.x-s.x-f*dx,p.y-s.y-f*dy)<=tolerance
        }
        let r=CGRect(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(a.x-b.x),height:abs(a.y-b.y))
        if isBrush, let points, let first = points.first {
            if points.count == 1 { return near(point(first), point(first)) }
            return zip(points, points.dropFirst()).contains { near(point($0.0), point($0.1)) }
        }
        switch kind {
        case .arrow,.line:
            if near(a,b) { return true }
            guard kind == .arrow else {return false}
            let angle=Double(atan2(b.y-a.y,b.x-a.x)), length=max(14,lineWidth*3.6)*factor
            return [angle - .pi/6,angle + .pi/6].contains { theta in
                near(b,CGPoint(x:b.x-cos(theta)*length,y:b.y-sin(theta)*length))
            }
        case .pen:
            guard let points else {return false}
            return zip(points,points.dropFirst()).contains {near(point($0.0),point($0.1))}
        case .counter: return hypot(a.x-p.x,a.y-p.y)<=max(16,lineWidth*4)*factor+3
        case .ellipse:
            return CGPath(ellipseIn:r,transform:nil).copy(strokingWithWidth:2*tolerance,lineCap:.round,lineJoin:.round,miterLimit:1).contains(p)
        case .rectangle:
            return r.insetBy(dx:-tolerance,dy:-tolerance).contains(p) && (min(r.width,r.height)<=2*tolerance || !r.insetBy(dx:tolerance,dy:tolerance).contains(p))
        default: return r.insetBy(dx:-4,dy:-4).contains(p)
        }
    }
}

extension ImageEdits {
    public var containsMasks:Bool { annotations.contains { $0.kind.isMask } }
    public var recognitionEdits:ImageEdits {
        var copy=self
        for i in copy.annotations.indices where copy.annotations[i].kind.isMask {
            copy.annotations[i].kind = .redact
            copy.annotations[i].blurRadius = nil
        }
        return copy
    }
}
