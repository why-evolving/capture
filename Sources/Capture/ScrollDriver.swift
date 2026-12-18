import AppKit

/// The default/injected capture path has no event sender. Only live sessions
/// may construct this driver; a click is required before the first step.
@MainActor
struct ScrollDriver {
    enum Block: Error {
        case permission, target, locked, unsupported
        var message: String {
            switch self {
            case .permission: return "自动下滚需要辅助功能权限。仍可手动滚动。"
            case .target: return "请检查选区窗口，并把浮窗移开选区中心。"
            case .locked: return "屏幕已锁定。解锁后可继续采集。"
            case .unsupported: return "无法自动滚动这个区域，请手动上下滚动。"
            }
        }
    }

    let unavailable: () -> Block?
    private let step: () -> Bool

    init(unavailable: @escaping () -> Block?, step: @escaping () -> Bool) {
        self.unavailable = unavailable
        self.step = step
    }

    func advance() throws {
        try Task.checkCancellation()
        if let block = unavailable() { throw block }
        guard step() else { throw Block.unsupported }
    }

    static var unlocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool != true
            && session[kCGSessionOnConsoleKey as String] as? Bool == true
    }

    static func live(for selection: ScreenSelection, panelID: @escaping () -> CGWindowID?) -> Self {
        let display = selection.displayID
        let screen = CGDisplayBounds(display)
        let region = selection.rectangle.offsetBy(dx: screen.minX, dy: screen.minY)
        let center = CGPoint(x: region.midX, y: region.midY)
        let amount = Int32(-min(240, max(1, region.height / 3)))
        guard screen.contains(region), let original = Target.visible(in: region, expectedID: selection.windowID)
        else { return ScrollDriver(unavailable: { .unsupported }, step: { false }) }

        return ScrollDriver(unavailable: {
            guard Self.unlocked else { return .locked }
            guard CGPreflightPostEventAccess(), CGPreflightScreenCaptureAccess() else { return .permission }
            guard CGDisplayBounds(display) == screen,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == original.pid,
                  Target.visible(in: region, controlID: panelID()) == original else { return .target }
            return nil
        }, step: {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: amount, wheel2: 0, wheel3: 0) else { return false }
            event.location = center
            event.flags = []
            event.postToPid(original.pid)
            return true
        })
    }

    struct Target: Equatable {
        let windowID: CGWindowID
        let pid: pid_t
        let bounds: CGRect

        static func visible(in region: CGRect, expectedID: CGWindowID? = nil, controlID: CGWindowID? = nil) -> Self? {
            let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            guard let windows = info as? [[String: Any]] else { return nil }
            return visible(in: region, windows: windows, expectedID: expectedID, controlID: controlID)
        }

        static func visible(in region: CGRect, windows: [[String: Any]], expectedID: CGWindowID? = nil,
                            controlID: CGWindowID? = nil) -> Self? {
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let center = CGPoint(x: region.midX, y: region.midY)
            for item in windows {
                guard let data = item[kCGWindowBounds as String] as? NSDictionary,
                      let bounds = CGRect(dictionaryRepresentation: data) else { return nil }
                guard !bounds.intersection(region).isEmpty else { continue }
                let coversCenter = bounds.insetBy(dx: -1, dy: -1).contains(center)
                if (item[kCGWindowAlpha as String] as? NSNumber)?.doubleValue == 0 {
                    if coversCenter { return nil }
                    continue
                }
                guard let id = (item[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                      let pid = (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                      id != kCGNullWindowID, pid > 0
                else { return nil }
                // A large region can include every screen corner. Only our
                // own session control may overlap it, never the wheel point.
                if id == controlID && pid == ownPID && !coversCenter { continue }
                guard pid != ownPID, bounds.contains(region),
                      expectedID == nil || expectedID == id,
                      (item[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
                else { return nil }
                return Target(windowID: id, pid: pid, bounds: bounds)
            }
            return nil
        }
    }
}
