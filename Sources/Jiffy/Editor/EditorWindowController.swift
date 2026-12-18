import AppKit
import SwiftUI
import JiffyCore

final class EditorWindowController: NSWindowController, NSMenuItemValidation {
    let model: EditorModel

    init?(bundle: ProjectBundle) {
        guard let model = EditorModel(bundle: bundle) else { return nil }
        self.model = model
        let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1040, height: 700),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = model.project.title
        w.subtitle = Self.subtitle(model.project)
        w.minSize = CGSize(width: 720, height: 480)
        w.isReleasedWhenClosed = false
        w.toolbarStyle = .unified
        w.contentViewController = NSHostingController(rootView: EditorView(model: model))
        w.setContentSize(CGSize(width: 1040, height: 700))
        w.center()
        super.init(window: w)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func subtitle(_ p: Project) -> String {
        let pts = p.pointSize
        return "\(Int(pts.width))×\(Int(pts.height)) · \(String(format: "%.1f", p.duration)) 秒"
    }

    // 「编辑 › 拷贝」(⌘C) 复制 GIF
    @objc func copy(_ sender: Any?) { model.copyGIF() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copy(_:)) { return model.inputs != nil }
        return true
    }
}
