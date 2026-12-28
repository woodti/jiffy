import SwiftUI
import JiffyCore

@main
struct JiffyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            if model.isRecording {
                Text("\(Image(systemName: model.isPaused ? "pause.circle.fill" : "stop.circle.fill")) \(model.elapsedText)")
                    .monospacedDigit()
            } else {
                Image(systemName: "record.circle")
            }
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView()
        }
        .commands {
            CommandGroup(after: .appInfo) { CheckForUpdatesButton(isRecording: model.isRecording) }
            CommandGroup(replacing: .undoRedo) {
                Button("撤销") { UndoRouter.perform(undo: true) }
                    .keyboardShortcut("z", modifiers: .command)
                Button("重做") { UndoRouter.perform(undo: false) }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandMenu("录制") { RecordingCommands(model: model) }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        AppModel.shared.launch()
        AppUpdater.shared.start()
    }

    /// 把视频拖到程序坞图标上：转成 GIF。
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where Importer.supportedExtensions.contains(url.pathExtension.lowercased()) {
            AppModel.shared.importVideo(url)
        }
    }

    /// 再次打开应用（聚焦、程序坞）时，没有窗口就显示所有录制。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { AppModel.shared.openLibrary() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// 录制相关的菜单项，菜单栏图标和「录制」菜单共用。
struct RecordingCommands: View {
    var model: AppModel

    private var recordShortcut: KeyboardShortcut? { Shortcut(storageValue: Prefs.d.integer(forKey: Prefs.hotKeyRecord))?.swiftUI }
    private var repeatShortcut: KeyboardShortcut? { Shortcut(storageValue: Prefs.d.integer(forKey: Prefs.hotKeyRepeat))?.swiftUI }

    var body: some View {
        if model.isRecording {
            Button("停止录制") { Task { await model.stopRecording() } }
                .keyboardShortcut(recordShortcut)
            Button(model.isPaused ? "继续录制" : "暂停录制") { model.togglePause() }
            Button("放弃录制") { Task { await model.discardRecording() } }
        } else {
            Button("录制区域") { model.startSelection(.region) }
                .keyboardShortcut(recordShortcut)
            Button("录制窗口") { model.startSelection(.window) }
            Button("录制全屏") { model.startSelection(.display) }
            Button("重录上次区域") { model.recordLastRegion() }
                .keyboardShortcut(repeatShortcut)
                .disabled(model.lastRegion == nil)
            Divider()
            Button("从视频创建…") { model.importVideo() }
        }
    }
}

struct MenuContent: View {
    var model: AppModel

    var body: some View {
        RecordingCommands(model: model)
        Divider()
        if !model.recent.isEmpty {
            Section("最近") {
                ForEach(model.recent.prefix(5)) { item in
                    Button(item.project.title) { model.openEditor(item.bundle) }
                }
            }
        }
        Button("所有录制…") { model.openLibrary() }
            .keyboardShortcut("l", modifiers: .command)
        Divider()
        SettingsLink { Text("设置…") }
            .keyboardShortcut(",", modifiers: .command)
        CheckForUpdatesButton(isRecording: model.isRecording)
        Button("反馈问题…") { NSWorkspace.shared.open(URL(string: "https://github.com/woodti/jiffy/issues/new")!) }
        Divider()
        Button("退出吉菲动图") { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }
}

/// 撤销 / 重做：正在输入文字时交给文本框，否则交给当前编辑器。
@MainActor
enum UndoRouter {
    static func perform(undo: Bool) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let manager: UndoManager?
        if let text = window.firstResponder as? NSTextView, text.isEditable {
            manager = text.undoManager
        } else {
            manager = (window.windowController as? EditorWindowController)?.model.undoManager
        }
        guard let manager, undo ? manager.canUndo : manager.canRedo else { NSSound.beep(); return }
        if undo { manager.undo() } else { manager.redo() }
    }
}
