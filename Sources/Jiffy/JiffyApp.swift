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
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        AppModel.shared.launch()
    }

    /// 把视频拖到程序坞图标上：转成 GIF。
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where Importer.supportedExtensions.contains(url.pathExtension.lowercased()) {
            AppModel.shared.importVideo(url)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct MenuContent: View {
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
        Button("检查更新…") { Task { await UpdateChecker.check(userInitiated: true) } }
        Button("反馈问题…") { NSWorkspace.shared.open(UpdateChecker.issuesURL) }
        Divider()
        Button("退出吉菲动图") { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }
}
