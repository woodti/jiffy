import AppKit
import Observation
import JiffyCapture

enum SelectionMode: String, CaseIterable, Identifiable {
    case region, window, display
    var id: String { rawValue }
    var title: String {
        switch self {
        case .region: "区域"
        case .window: "窗口"
        case .display: "全屏"
        }
    }
    var symbol: String {
        switch self {
        case .region: "rectangle.dashed"
        case .window: "macwindow"
        case .display: "display"
        }
    }
}

enum AspectRatio: String, CaseIterable, Identifiable {
    case free, square, fourThree, sixteenNine
    var id: String { rawValue }
    var title: String {
        switch self {
        case .free: "自由"
        case .square: "1:1"
        case .fourThree: "4:3"
        case .sixteenNine: "16:9"
        }
    }
    var ratio: CGFloat? {
        switch self {
        case .free: nil
        case .square: 1
        case .fourThree: 4.0 / 3
        case .sixteenNine: 16.0 / 9
        }
    }
}

struct WindowCandidate: Equatable {
    var id: CGWindowID
    /// 全局点坐标（左上角原点）
    var frame: CGRect
    var title: String
}

/// 选区界面的状态，覆盖层和工具栏共用。
@MainActor @Observable
final class SelectionState {
    var mode: SelectionMode = .region
    /// 区域选区，全局点坐标（左上角原点）。
    var rect: CGRect?
    var hoverWindow: WindowCandidate?
    var hoverDisplay: CGDirectDisplayID?
    var aspect: AspectRatio = .free
    var fps: Int = Prefs.d.integer(forKey: Prefs.exportFPS)
    var trackCursor: Bool = Prefs.d.bool(forKey: Prefs.trackCursor)
    var clicks: Bool = Prefs.d.bool(forKey: Prefs.clicks)
    var recordKeys: Bool = Prefs.d.bool(forKey: Prefs.recordKeys)
    var countdown: Bool = Prefs.d.bool(forKey: Prefs.countdown)

    var canConfirm: Bool {
        switch mode {
        case .region: (rect?.width ?? 0) >= 8 && (rect?.height ?? 0) >= 8
        case .window: hoverWindow != nil
        case .display: hoverDisplay != nil
        }
    }

    var sizeText: String {
        switch mode {
        case .region:
            guard let r = rect else { return "—" }
            return "\(Int(r.width)) × \(Int(r.height))"
        case .window:
            guard let w = hoverWindow else { return "—" }
            return "\(Int(w.frame.width)) × \(Int(w.frame.height))"
        case .display:
            guard let id = hoverDisplay, let s = NSScreen.screens.first(where: { $0.displayID == id }) else { return "—" }
            return "\(Int(s.frame.width)) × \(Int(s.frame.height))"
        }
    }

    func savePrefs() {
        Prefs.d.set(fps, forKey: Prefs.exportFPS)
        Prefs.d.set(trackCursor, forKey: Prefs.trackCursor)
        Prefs.d.set(clicks, forKey: Prefs.clicks)
        Prefs.d.set(recordKeys, forKey: Prefs.recordKeys)
        Prefs.d.set(countdown, forKey: Prefs.countdown)
    }

    /// 按比例调整当前选区（保持中心）。
    func applyAspect() {
        guard let ratio = aspect.ratio, var r = rect else { return }
        let center = CGPoint(x: r.midX, y: r.midY)
        if r.width / r.height > ratio { r.size.width = r.height * ratio } else { r.size.height = r.width / ratio }
        r.origin = CGPoint(x: center.x - r.width / 2, y: center.y - r.height / 2)
        rect = r.integral
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    static var primaryHeight: CGFloat { screens.first?.frame.height ?? 0 }

    /// 屏幕范围（全局点坐标，左上角原点）。
    var cgFrame: CGRect {
        CGRect(x: frame.minX, y: NSScreen.primaryHeight - frame.maxY, width: frame.width, height: frame.height)
    }

    /// 全局 CG 矩形 → AppKit 全局矩形。
    static func appKitRect(fromCG r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    static func containing(cgPoint p: CGPoint) -> NSScreen? {
        screens.first { $0.cgFrame.contains(p) } ?? screens.first
    }
}

enum WindowList {
    /// 屏幕上可录制的普通窗口，从前到后。
    static func onScreen() -> [WindowCandidate] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let me = getpid()
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != me,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let b = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: b as CFDictionary),
                  frame.width > 40, frame.height > 40 else { return nil }
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            let name = info[kCGWindowName as String] as? String ?? ""
            return WindowCandidate(id: id, frame: frame, title: name.isEmpty ? owner : "\(owner) · \(name)")
        }
    }
}
