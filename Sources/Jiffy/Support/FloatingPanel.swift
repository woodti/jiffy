import AppKit
import SwiftUI

/// 装 SwiftUI 内容的无边框浮动面板：大小跟着内容走，大小一变就重新算位置。
/// （内容第一次布局前量不到真实大小，只在创建时定位会偏。）
final class FloatingPanel: NSPanel {
    /// 给定面板大小，返回左下角位置（AppKit 坐标）。
    private var origin: ((CGSize) -> CGPoint)?

    init(level: NSWindow.Level, content: some View, origin: @escaping (CGSize) -> CGPoint) {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = [.preferredContentSize]
        contentView = host
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        self.origin = origin
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        if size.width > 0 { setContentSize(size) }
        reposition()
    }

    func reposition() {
        guard let origin else { return }
        let p = origin(frame.size)
        setFrameOrigin(CGPoint(x: p.x.rounded(), y: p.y.rounded()))
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        let resized = frameRect.size != frame.size
        super.setFrame(frameRect, display: flag)
        if resized { reposition() }
    }
}
