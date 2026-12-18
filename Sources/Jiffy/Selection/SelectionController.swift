import AppKit
import SwiftUI
import JiffyCapture

struct SelectionResult {
    var target: RecordingTarget
    /// 全局点坐标（左上角原点），用于画录制边框。
    var rect: CGRect
    var mode: SelectionMode
}

/// 选区流程：每块屏幕一个覆盖窗口 + 底部玻璃工具栏，对标 ⌘⇧5。
@MainActor
final class SelectionController {
    let state = SelectionState()
    private var overlays: [OverlayWindow] = []
    private var toolbar: NSPanel?
    private var windows: [WindowCandidate] = []
    private var completion: ((SelectionResult?) -> Void)?
    private var keyMonitor: Any?

    func begin(mode: SelectionMode, initialRect: CGRect?, completion: @escaping (SelectionResult?) -> Void) {
        self.completion = completion
        state.mode = mode
        state.rect = initialRect
        windows = WindowList.onScreen()

        for screen in NSScreen.screens {
            let w = OverlayWindow(screen: screen, controller: self)
            overlays.append(w)
            w.orderFrontRegardless()
        }
        NSApp.activate()
        let mouse = NSEvent.mouseLocation
        (overlays.first { $0.screen?.frame.contains(mouse) == true } ?? overlays.first)?.makeKey()
        updateHover(at: mouse)
        showToolbar()
        NSCursor.crosshair.set()
    }

    // MARK: - 工具栏

    private func showToolbar() {
        let view = SelectionToolbar(state: state,
                                    onConfirm: { [weak self] in self?.confirm() },
                                    onCancel: { [weak self] in self?.finish(nil) },
                                    onChanged: { [weak self] in
                                        guard let self else { return }
                                        self.updateHover(at: NSEvent.mouseLocation)
                                        self.redraw()
                                        self.positionToolbar()
                                    })
        let host = NSHostingView(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .init(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.becomesKeyOnlyIfNeeded = true
        toolbar = panel
        positionToolbar()
        panel.orderFrontRegardless()
    }

    func positionToolbar() {
        guard let toolbar else { return }
        let anchorCG: CGPoint
        if state.mode == .region, let r = state.rect { anchorCG = CGPoint(x: r.midX, y: r.midY) }
        else {
            let m = NSEvent.mouseLocation
            anchorCG = CGPoint(x: m.x, y: NSScreen.primaryHeight - m.y)
        }
        guard let screen = NSScreen.containing(cgPoint: anchorCG) else { return }
        let size = toolbar.contentView?.fittingSize ?? toolbar.frame.size
        let vf = screen.visibleFrame
        toolbar.setFrame(CGRect(x: vf.midX - size.width / 2, y: vf.minY + 28, width: size.width, height: size.height), display: true)
    }

    // MARK: - 状态更新（覆盖层调用）

    func updateHover(at appKitPoint: NSPoint) {
        let p = CGPoint(x: appKitPoint.x, y: NSScreen.primaryHeight - appKitPoint.y)
        switch state.mode {
        case .window:
            let hit = windows.first { $0.frame.contains(p) }
            if hit != state.hoverWindow { state.hoverWindow = hit; redraw() }
        case .display:
            let id = NSScreen.containing(cgPoint: p)?.displayID
            if id != state.hoverDisplay { state.hoverDisplay = id; redraw(); positionToolbar() }
        case .region:
            break
        }
    }

    func setRect(_ r: CGRect?) {
        state.rect = r
        redraw()
    }

    func toggleWindowMode() {
        state.mode = state.mode == .window ? .region : .window
        updateHover(at: NSEvent.mouseLocation)
        redraw()
        positionToolbar()
    }

    func redraw() {
        for o in overlays { o.contentView?.needsDisplay = true }
    }

    // MARK: - 结束

    func confirm() {
        guard state.canConfirm else { NSSound.beep(); return }
        state.savePrefs()
        switch state.mode {
        case .region:
            guard let r = state.rect, let screen = NSScreen.containing(cgPoint: CGPoint(x: r.midX, y: r.midY)) else { return }
            let clipped = r.intersection(screen.cgFrame).integral
            Prefs.d.set(NSStringFromRect(clipped), forKey: Prefs.lastRegion)
            finish(SelectionResult(target: .region(displayID: screen.displayID, rect: clipped), rect: clipped, mode: .region))
        case .window:
            guard let w = state.hoverWindow else { return }
            finish(SelectionResult(target: .window(windowID: w.id), rect: w.frame, mode: .window))
        case .display:
            guard let id = state.hoverDisplay, let s = NSScreen.screens.first(where: { $0.displayID == id }) else { return }
            finish(SelectionResult(target: .display(displayID: id), rect: s.cgFrame, mode: .display))
        }
    }

    func finish(_ result: SelectionResult?) {
        for o in overlays { o.orderOut(nil) }
        overlays.removeAll()
        toolbar?.orderOut(nil)
        toolbar = nil
        NSCursor.arrow.set()
        let c = completion
        completion = nil
        c?(result)
    }
}

// MARK: - 覆盖窗口

final class OverlayWindow: NSWindow {
    init(screen: NSScreen, controller: SelectionController) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        contentView = OverlayView(controller: controller, screenFrame: screen.frame)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class OverlayView: NSView {
    weak var controller: SelectionController?
    let screenFrame: CGRect

    private enum Drag { case none, create(CGPoint), move(CGPoint, CGRect), resize(Handle, CGRect) }
    private enum Handle: CaseIterable { case n, s, e, w, ne, nw, se, sw }
    private var drag: Drag = .none
    private var tracking: NSTrackingArea?

    init(controller: SelectionController, screenFrame: CGRect) {
        self.controller = controller
        self.screenFrame = screenFrame
        super.init(frame: CGRect(origin: .zero, size: screenFrame.size))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseMoved, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    // 坐标换算：视图（左下角原点）↔ 全局 CG（左上角原点）
    private func toCG(_ p: CGPoint) -> CGPoint {
        CGPoint(x: screenFrame.minX + p.x, y: NSScreen.primaryHeight - (screenFrame.minY + p.y))
    }

    private func toView(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX - screenFrame.minX, y: (NSScreen.primaryHeight - r.maxY) - screenFrame.minY, width: r.width, height: r.height)
    }

    private var state: SelectionState? { controller?.state }

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let state else { return }
        let dim = NSColor.black.withAlphaComponent(0.38)
        var hole: CGRect?
        switch state.mode {
        case .region: hole = state.rect.map(toView)
        case .window: hole = state.hoverWindow.map { toView($0.frame) }
        case .display:
            if state.hoverDisplay == (window?.screen?.displayID ?? 0) { hole = bounds }
        }
        let path = NSBezierPath(rect: bounds)
        if let hole, hole.intersects(bounds) {
            path.append(NSBezierPath(rect: hole))
            path.windingRule = .evenOdd
        }
        dim.setFill()
        path.fill()

        guard let hole, hole.intersects(bounds) else {
            if state.mode == .region { drawHint("拖动选择要录制的区域 · 空格切换到窗口 · Esc 取消") }
            return
        }
        let accent = NSColor.controlAccentColor
        switch state.mode {
        case .region:
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: hole.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1
            border.stroke()
            for h in Handle.allCases {
                let c = handleCenter(h, in: hole)
                let dot = NSBezierPath(ovalIn: CGRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9))
                NSColor.white.setFill(); dot.fill()
                accent.setStroke(); dot.lineWidth = 1.5; dot.stroke()
            }
            drawLabel(state.sizeText, near: hole)
        case .window:
            accent.withAlphaComponent(0.14).setFill()
            NSBezierPath(rect: hole).fill()
            accent.setStroke()
            let b = NSBezierPath(rect: hole.insetBy(dx: 1.5, dy: 1.5)); b.lineWidth = 3; b.stroke()
            if let t = state.hoverWindow?.title { drawLabel(t, near: hole) }
        case .display:
            accent.withAlphaComponent(0.10).setFill()
            NSBezierPath(rect: hole).fill()
            drawHint("点击录制这块屏幕 · Esc 取消")
        }
    }

    private func drawLabel(_ text: String, near r: CGRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let s = NSAttributedString(string: text, attributes: attrs)
        let size = s.size()
        var box = CGRect(x: r.minX, y: r.maxY + 8, width: size.width + 16, height: size.height + 8)
        if box.maxY > bounds.maxY - 4 { box.origin.y = r.maxY - box.height - 8; box.origin.x = r.minX + 8 }
        box.origin.x = min(max(4, box.origin.x), bounds.maxX - box.width - 4)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
        s.draw(at: CGPoint(x: box.minX + 8, y: box.minY + 4))
    }

    private func drawHint(_ text: String) {
        guard window?.screen?.frame.contains(NSEvent.mouseLocation) == true else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor.white]
        let s = NSAttributedString(string: text, attributes: attrs)
        let size = s.size()
        let box = CGRect(x: bounds.midX - size.width / 2 - 18, y: bounds.midY - size.height / 2 - 10, width: size.width + 36, height: size.height + 20)
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
        s.draw(at: CGPoint(x: box.minX + 18, y: box.minY + 10))
    }

    private func handleCenter(_ h: Handle, in r: CGRect) -> CGPoint {
        switch h {
        case .n: CGPoint(x: r.midX, y: r.maxY)
        case .s: CGPoint(x: r.midX, y: r.minY)
        case .e: CGPoint(x: r.maxX, y: r.midY)
        case .w: CGPoint(x: r.minX, y: r.midY)
        case .ne: CGPoint(x: r.maxX, y: r.maxY)
        case .nw: CGPoint(x: r.minX, y: r.maxY)
        case .se: CGPoint(x: r.maxX, y: r.minY)
        case .sw: CGPoint(x: r.minX, y: r.minY)
        }
    }

    // MARK: 鼠标

    override func cursorUpdate(with event: NSEvent) { updateCursor(at: convert(event.locationInWindow, from: nil)) }

    private func updateCursor(at p: CGPoint) {
        guard let state else { return }
        if state.mode != .region { NSCursor.pointingHand.set(); return }
        if let r = state.rect.map(toView) {
            if Handle.allCases.contains(where: { hypot(handleCenter($0, in: r).x - p.x, handleCenter($0, in: r).y - p.y) < 8 }) {
                NSCursor.crosshair.set(); return
            }
            if r.contains(p) { NSCursor.openHand.set(); return }
        }
        NSCursor.crosshair.set()
    }

    override func mouseMoved(with event: NSEvent) {
        controller?.updateHover(at: NSEvent.mouseLocation)
        updateCursor(at: convert(event.locationInWindow, from: nil))
        if state?.rect == nil { needsDisplay = true } // 提示跟随鼠标所在屏幕
    }

    override func mouseDown(with event: NSEvent) {
        guard let state, let controller else { return }
        window?.makeKey()
        let p = convert(event.locationInWindow, from: nil)
        switch state.mode {
        case .window, .display:
            controller.updateHover(at: NSEvent.mouseLocation)
            controller.confirm()
            return
        case .region:
            break
        }
        if event.clickCount == 2, let r = state.rect.map(toView), r.contains(p) { controller.confirm(); return }
        if let r = state.rect.map(toView) {
            if let h = Handle.allCases.first(where: { hypot(handleCenter($0, in: r).x - p.x, handleCenter($0, in: r).y - p.y) < 8 }) {
                drag = .resize(h, state.rect!); return
            }
            if r.contains(p) { drag = .move(toCG(p), state.rect!); NSCursor.closedHand.set(); return }
        }
        drag = .create(toCG(p))
        controller.setRect(nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let state, let controller else { return }
        let p = toCG(convert(event.locationInWindow, from: nil))
        switch drag {
        case .none: return
        case .create(let start):
            var r = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
            if event.modifierFlags.contains(.option) {
                r = CGRect(x: start.x - abs(p.x - start.x), y: start.y - abs(p.y - start.y), width: abs(p.x - start.x) * 2, height: abs(p.y - start.y) * 2)
            }
            if let ratio = state.aspect.ratio ?? (event.modifierFlags.contains(.shift) ? 1 : nil) {
                let h = r.width / ratio
                if p.y < start.y { r.origin.y = start.y - h }
                r.size.height = h
            }
            controller.setRect(r.integral)
        case .move(let start, let orig):
            controller.setRect(orig.offsetBy(dx: (p.x - start.x).rounded(), dy: (p.y - start.y).rounded()))
        case .resize(let h, let orig):
            var minX = orig.minX, maxX = orig.maxX, minY = orig.minY, maxY = orig.maxY
            // 注意 CG 坐标 y 向下：视图里的「上」(n) 对应 CG 的 minY
            switch h {
            case .n: minY = p.y
            case .s: maxY = p.y
            case .e: maxX = p.x
            case .w: minX = p.x
            case .ne: minY = p.y; maxX = p.x
            case .nw: minY = p.y; minX = p.x
            case .se: maxY = p.y; maxX = p.x
            case .sw: maxY = p.y; minX = p.x
            }
            var r = CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
            if let ratio = state.aspect.ratio {
                if [.n, .s].contains(h) { r.size.width = r.height * ratio } else { r.size.height = r.width / ratio }
            }
            controller.setRect(r.integral)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let state, let controller else { return }
        if case .create = drag, let r = state.rect, r.width < 8 || r.height < 8 { controller.setRect(nil) }
        drag = .none
        controller.positionToolbar()
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    // MARK: 键盘

    override func keyDown(with event: NSEvent) {
        guard let controller, let state else { return }
        let shift = event.modifierFlags.contains(.shift)
        let opt = event.modifierFlags.contains(.option)
        let step: CGFloat = shift ? 10 : 1
        switch Int(event.keyCode) {
        case 53: controller.finish(nil) // Esc
        case 36, 76: controller.confirm() // Return / Enter
        case 49: controller.toggleWindowMode() // 空格
        case 123, 124, 125, 126:
            guard state.mode == .region, var r = state.rect else { return }
            let dx: CGFloat = event.keyCode == 123 ? -step : (event.keyCode == 124 ? step : 0)
            let dy: CGFloat = event.keyCode == 126 ? -step : (event.keyCode == 125 ? step : 0)
            if opt { r.size.width = max(8, r.width + dx); r.size.height = max(8, r.height + dy) }
            else { r = r.offsetBy(dx: dx, dy: dy) }
            controller.setRect(r)
        default:
            super.keyDown(with: event)
        }
    }
}
