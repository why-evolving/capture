import Testing
import CoreGraphics
@testable import CaptureCore

@Test func pinsFillNegativeOriginDesktopBeforeOverlapping() {
    let screen = CGRect(x: -1480, y: -280, width: 1480, height: 874)
    var occupied: [CGRect] = []
    for _ in 1...8 {
        let frame = PinPlacement.next(CGSize(width: 340, height: 256), on: screen, avoiding: occupied)
        #expect(screen.contains(frame))
        #expect(!occupied.contains(where: { $0.intersects(frame) }))
        occupied.append(frame)
    }
    let crowded = CGRect(x: -200, y: 15, width: 900, height: 748)
    let first = PinPlacement.next(CGSize(width: 580, height: 578), on: crowded, avoiding: [])
    let second = PinPlacement.next(first.size, on: crowded, avoiding: [first])
    #expect(first.origin != second.origin && crowded.contains(second))
}

@Test func pinsZoomAroundPointerAndStayReachable() {
    let screen = CGRect(x: -1480, y: -280, width: 1480, height: 874)
    let frame = CGRect(x: -920, y: 30, width: 400, height: 288)
    let pivot = CGPoint(x: 100, y: 55)
    let minSize = CGSize(width: 180, height: 166)
    let larger = PinPlacement.zoom(frame, factor: 1.2, pivot: pivot, chrome: 68, minimum: minSize, screen: screen)
    #expect(larger == CGRect(x: -940, y: 19, width: 480, height: 332))
    for delta: Double in [0.0001, .infinity, 1.2, 8] {
        let next = PinPlacement.zoom(frame, factor: delta, pivot: pivot, chrome: 68, minimum: minSize, screen: screen)
        #expect(screen.contains(next) && next.width >= minSize.width && next.height >= minSize.height)
    }
}
