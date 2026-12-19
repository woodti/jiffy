import AppKit
import Carbon.HIToolbox
import JiffyCore

/// 和画面分开记录指针、点击、按键。坐标换算成录制画面内的点坐标（左上角原点）。
@MainActor
public final class InputTracker {
    private let clock: RecordingClock
    private let recordKeys: Bool
    /// 当前录制区域（全局点坐标，左上角原点）；窗口录制时会跟着窗口变。
    private let regionProvider: () -> CGRect

    private var timer: DispatchSourceTimer?
    private var monitors: [Any] = []
    private var region: CGRect = .zero
    private var tick = 0

    private var samples: [CursorSample] = []
    private var clicks: [ClickEvent] = []
    private var keys: [KeyEvent] = []
    private var shapes: [String: CursorShape] = [:]
    private var shapePNGs: [String: Data] = [:]
    private var currentShape: String?
    private var lastButtons = 0
    private var lastSignature: Int?

    public init(clock: RecordingClock, recordKeys: Bool, regionProvider: @escaping () -> CGRect) {
        self.clock = clock
        self.recordKeys = recordKeys
        self.regionProvider = regionProvider
    }

    /// 按键条需要辅助功能权限。
    public static var canRecordKeys: Bool { AXIsProcessTrusted() }

    public static func requestKeyPermission() {
        let key = "AXTrustedCheckOptionPrompt"
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    public func start() {
        region = regionProvider()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.sample() }
        }
        t.resume()
        timer = t

        let mouse: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mouse, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.click(e) }
        }) { monitors.append(m) }
        if recordKeys, Self.canRecordKeys,
           let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
               MainActor.assumeIsolated { self?.key(e) }
           }) { monitors.append(m) }
    }

    public func stop() -> (tracks: InputTracks, cursorPNGs: [String: Data]) {
        timer?.cancel(); timer = nil
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        // 去掉和按键变化推导出的重复点击（60 ms 内同一个键）
        var merged: [ClickEvent] = []
        for c in clicks.sorted(by: { $0.t < $1.t }) {
            if let last = merged.last, last.button == c.button, c.t - last.t < 0.06 { continue }
            merged.append(c)
        }
        return (InputTracks(cursor: samples, shapes: Array(shapes.values), clicks: merged, keys: keys), shapePNGs)
    }

    private func local(_ p: NSPoint) -> CGPoint {
        // AppKit 全局坐标（左下角原点，主屏为准）→ CoreGraphics 全局坐标（左上角原点）
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: p.x - region.minX, y: (primaryHeight - p.y) - region.minY)
    }

    private var isOverOwnWindow: Bool {
        let p = NSEvent.mouseLocation
        return NSApp?.windows.contains { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(p) && $0.level.rawValue > 0 } ?? false
    }

    private func sample() {
        guard !clock.isPaused else { return }
        tick += 1
        if tick % 6 == 0 { region = regionProvider() } // 窗口录制时约 10 次/秒跟踪窗口位置
        let t = clock.now()
        let p = local(NSEvent.mouseLocation)
        let buttons = NSEvent.pressedMouseButtons & 0b11
        if tick % 3 == 1 { updateShape() }

        // 按键状态变化推导点击（命令行没有事件监听时也能用）
        // 点在自己的控制条（停止、暂停）上不算
        let pressed = isOverOwnWindow ? 0 : buttons & ~lastButtons
        if pressed & 1 != 0 { clicks.append(ClickEvent(t: t, x: p.x, y: p.y, button: 0)) }
        if pressed & 2 != 0 { clicks.append(ClickEvent(t: t, x: p.x, y: p.y, button: 1)) }
        lastButtons = buttons

        if let last = samples.last, abs(last.x - p.x) < 0.1, abs(last.y - p.y) < 0.1, last.b == buttons, last.c == currentShape {
            return
        }
        samples.append(CursorSample(t: t, x: (p.x * 10).rounded() / 10, y: (p.y * 10).rounded() / 10, b: buttons, c: currentShape))
    }

    private func updateShape() {
        guard let cursor = NSCursor.currentSystem else { return }
        let image = cursor.image
        guard let tiff = image.tiffRepresentation else { return }
        var h = Hasher()
        h.combine(tiff)
        h.combine(cursor.hotSpot.x); h.combine(cursor.hotSpot.y)
        let sig = h.finalize()
        guard sig != lastSignature else { return }
        lastSignature = sig
        let id = String(UInt(bitPattern: sig), radix: 16)
        if shapes[id] == nil {
            var rect = CGRect(origin: .zero, size: image.size)
            if let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
               let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                shapes[id] = CursorShape(id: id, width: image.size.width, height: image.size.height,
                                         hotX: cursor.hotSpot.x, hotY: cursor.hotSpot.y)
                shapePNGs[id] = png
            }
        }
        if shapes[id] != nil { currentShape = id }
    }

    private func click(_ e: NSEvent) {
        guard !clock.isPaused else { return }
        let p = local(NSEvent.mouseLocation)
        clicks.append(ClickEvent(t: clock.now(), x: p.x, y: p.y, button: e.type == .rightMouseDown ? 1 : 0))
    }

    private func key(_ e: NSEvent) {
        guard !clock.isPaused, !IsSecureEventInputEnabled() else { return }
        guard let text = Self.describe(e) else { return }
        keys.append(KeyEvent(t: clock.now(), text: text))
    }

    /// 只显示带 ⌘ ⌃ ⌥ 的组合键和少数功能键；普通打字不记录。
    static func describe(_ e: NSEvent) -> String? {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let special: [UInt16: String] = [
            UInt16(kVK_Return): "↩", UInt16(kVK_Tab): "⇥", UInt16(kVK_Escape): "⎋", UInt16(kVK_Delete): "⌫",
            UInt16(kVK_ForwardDelete): "⌦", UInt16(kVK_LeftArrow): "←", UInt16(kVK_RightArrow): "→",
            UInt16(kVK_UpArrow): "↑", UInt16(kVK_DownArrow): "↓", UInt16(kVK_Space): "空格",
            UInt16(kVK_Home): "↖", UInt16(kVK_End): "↘", UInt16(kVK_PageUp): "⇞", UInt16(kVK_PageDown): "⇟",
        ]
        let hasCommandLike = flags.contains(.command) || flags.contains(.control) || flags.contains(.option)
        let specialName = special[e.keyCode]
        guard hasCommandLike || (specialName != nil && e.keyCode != UInt16(kVK_Space)) else { return nil }
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        if let specialName { return s + specialName }
        let ch = (e.charactersIgnoringModifiers ?? "").uppercased()
        guard !ch.isEmpty else { return nil }
        return s + ch
    }
}
