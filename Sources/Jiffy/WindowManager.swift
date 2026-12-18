import AppKit
import SwiftUI
import JiffyCore

/// 编辑器、录制库窗口。打开窗口时显示在程序坞和 ⌘Tab 里，全部关闭后回到只在菜单栏。
@MainActor
final class WindowManager: NSObject, NSWindowDelegate {
    static let shared = WindowManager()
    private var editors: [ProjectBundle: EditorWindowController] = [:]
    private var library: NSWindow?

    func openEditor(_ bundle: ProjectBundle) {
        if let existing = editors[bundle] {
            show(existing.window)
            return
        }
        guard let controller = EditorWindowController(bundle: bundle) else {
            AppModel.shared.showMessage("打不开这个录制", detail: "工程文件可能已损坏或被删除。")
            AppModel.shared.refreshRecent()
            return
        }
        controller.window?.delegate = self
        editors[bundle] = controller
        show(controller.window)
    }

    func closeEditor(for bundle: ProjectBundle) {
        editors[bundle]?.close()
    }

    func openLibrary() {
        if let library { show(library); return }
        let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 520),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "所有录制"
        w.contentViewController = NSHostingController(rootView: LibraryView(model: AppModel.shared))
        w.setContentSize(CGSize(width: 760, height: 520))
        w.minSize = CGSize(width: 480, height: 320)
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName("JiffyLibrary")
        w.center()
        w.delegate = self
        library = w
        show(w)
    }

    private func show(_ window: NSWindow?) {
        guard let window else { return }
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow else { return }
        if w === library { library = nil }
        if let key = editors.first(where: { $0.value.window === w })?.key {
            editors[key]?.model.shutdown()
            editors[key] = nil
        }
        if editors.isEmpty && library == nil {
            DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
        }
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        editors.values.first { $0.window === window }?.model.undoManager
    }
}
