import AppKit
import SwiftUI

/// 录制中的界面：选区外框 + 控制胶囊。本应用的窗口不会被录进画面。
@MainActor
final class RecordingHUD {
    private var border: NSPanel?
    private var controls: NSPanel?
    private var followTimer: Timer?

    func show(rect: CGRect, mode: SelectionMode, windowID: CGWindowID?, model: AppModel) {
        if mode != .display {
            let b = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            b.isOpaque = false
            b.backgroundColor = .clear
            b.hasShadow = false
            b.ignoresMouseEvents = true
            b.level = .floating
            b.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            b.contentView = BorderView()
            border = b
            place(border: b, around: rect)
            b.orderFrontRegardless()
        }

        let host = NSHostingView(rootView: RecordingControls(model: model))
        host.sizingOptions = [.preferredContentSize]
        let c = NSPanel(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        c.contentView = host
        c.isOpaque = false
        c.backgroundColor = .clear
        c.hasShadow = false
        c.level = .statusBar
        c.isMovableByWindowBackground = true
        c.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        c.becomesKeyOnlyIfNeeded = true
        controls = c
        place(controls: c, near: rect)
        c.orderFrontRegardless()

        // 录窗口时，外框跟着窗口走
        if let windowID {
            followTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let b = self.border,
                          let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
                          let bounds = list.first?[kCGWindowBounds as String] as? [String: Any],
                          let r = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return }
                    self.place(border: b, around: r)
                }
            }
        }
    }

    private func place(border b: NSPanel, around cgRect: CGRect) {
        let r = NSScreen.appKitRect(fromCG: cgRect).insetBy(dx: -4, dy: -4)
        if b.frame != r { b.setFrame(r, display: true) }
    }

    private func place(controls c: NSPanel, near cgRect: CGRect) {
        let r = NSScreen.appKitRect(fromCG: cgRect)
        let size = c.contentView?.fittingSize ?? c.frame.size
        let screen = NSScreen.containing(cgPoint: CGPoint(x: cgRect.midX, y: cgRect.midY)) ?? NSScreen.main!
        let vf = screen.visibleFrame
        var origin = CGPoint(x: r.maxX - size.width, y: r.minY - size.height - 12)
        if origin.y < vf.minY + 4 { origin = CGPoint(x: r.maxX - size.width - 12, y: r.minY + 12) } // 下面放不下就放到选区内
        if r.width >= vf.width - 2 && r.height >= vf.height - 2 { origin = CGPoint(x: vf.midX - size.width / 2, y: vf.minY + 24) }
        origin.x = min(max(vf.minX + 4, origin.x), vf.maxX - size.width - 4)
        origin.y = min(max(vf.minY + 4, origin.y), vf.maxY - size.height - 4)
        c.setFrame(CGRect(origin: origin, size: size), display: true)
    }

    func hide() {
        followTimer?.invalidate(); followTimer = nil
        border?.orderOut(nil); border = nil
        controls?.orderOut(nil); controls = nil
    }

    /// 选区中央的 3-2-1 倒计时。返回 false 表示被取消。
    static func countdown(in cgRect: CGRect, seconds: Int = 3, cancelled: @escaping () -> Bool) async -> Bool {
        let host = NSHostingView(rootView: CountdownView(value: seconds))
        let size = CGSize(width: 128, height: 128)
        let r = NSScreen.appKitRect(fromCG: cgRect)
        let panel = NSPanel(contentRect: CGRect(x: r.midX - size.width / 2, y: r.midY - size.height / 2, width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        for v in stride(from: seconds, to: 0, by: -1) {
            host.rootView = CountdownView(value: v)
            try? await Task.sleep(for: .milliseconds(900))
            if cancelled() { return false }
        }
        return true
    }
}

private final class BorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 3, yRadius: 3)
        path.lineWidth = 2
        NSColor.systemRed.withAlphaComponent(0.85).setStroke()
        path.setLineDash([8, 5], count: 2, phase: 0)
        path.stroke()
    }
}

private struct CountdownView: View {
    var value: Int
    var body: some View {
        Text("\(value)")
            .font(.system(size: 64, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .contentTransition(.numericText(countsDown: true))
            .frame(width: 112, height: 112)
            .glassEffect(.regular, in: .circle)
            .padding(8)
    }
}

/// 控制胶囊：计时、暂停、停止、放弃。
struct RecordingControls: View {
    var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(model.isPaused ? Color.orange : Color.red)
                .frame(width: 10, height: 10)
                .symbolEffect(.pulse, isActive: !model.isPaused)
            Text(model.elapsedText)
                .monospacedDigit()
                .font(.body.weight(.medium))
                .frame(minWidth: 44, alignment: .leading)
            Button(model.isPaused ? "继续" : "暂停", systemImage: model.isPaused ? "play.fill" : "pause.fill") {
                model.togglePause()
            }
            .help(model.isPaused ? "继续录制" : "暂停录制")
            Button("停止", systemImage: "stop.fill") {
                Task { await model.stopRecording() }
            }
            .foregroundStyle(.red)
            .help("停止并保存（\(Shortcut(storageValue: Prefs.d.integer(forKey: Prefs.hotKeyRecord))?.display ?? "")）")
            Button("放弃", systemImage: "trash") {
                Task { await model.discardRecording() }
            }
            .help("放弃这次录制")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .padding(6)
        .fixedSize()
    }
}
