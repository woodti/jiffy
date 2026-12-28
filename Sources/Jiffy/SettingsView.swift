import SwiftUI
import ServiceManagement
import JiffyCore
import JiffyCapture

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("通用", systemImage: "gearshape") { GeneralSettings() }
            Tab("录制", systemImage: "record.circle") { RecordingSettings() }
            Tab("导出", systemImage: "square.and.arrow.up") { ExportSettingsView() }
            Tab("快捷键", systemImage: "keyboard") { ShortcutSettings() }
        }
        .frame(width: 500)
    }
}

private struct GeneralSettings: View {
    @AppStorage(Prefs.afterRecord) private var afterRecord = AfterRecord.thumbnail.rawValue
    @AppStorage(Prefs.retentionDays) private var retentionDays = 30
    private let updater = AppUpdater.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section {
            Toggle("登录时打开", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch {
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }
            Picker("录完以后", selection: $afterRecord) {
                ForEach(AfterRecord.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker("录制保留", selection: $retentionDays) {
                Text("7 天").tag(7)
                Text("30 天").tag(30)
                Text("90 天").tag(90)
                Text("一直保留").tag(0)
            }
            } footer: {
                Text("收藏的录制不会被清理。所有录制只存在本机。")
            }
            if updater.isAvailable {
                Section {
                    LabeledContent("当前版本") {
                        HStack {
                            Text(updater.currentVersion).monospacedDigit()
                            CheckForUpdatesButton()
                        }
                    }
                    Toggle("自动检查更新", isOn: Binding(
                        get: { updater.checksAutomatically }, set: { updater.setChecksAutomatically($0) }))
                    Toggle("自动下载并安装", isOn: Binding(
                        get: { updater.downloadsAutomatically }, set: { updater.setDownloadsAutomatically($0) }))
                        .disabled(!updater.checksAutomatically)
                } header: {
                    Text("软件更新")
                } footer: {
                    Text("每天检查一次，有新版本时在菜单里提示，不会打断录制。自动下载的新版本会在你退出吉菲动图时装好。")
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct RecordingSettings: View {
    @AppStorage(Prefs.trackCursor) private var trackCursor = true
    @AppStorage(Prefs.clicks) private var clicks = true
    @AppStorage(Prefs.recordKeys) private var recordKeys = false
    @AppStorage(Prefs.countdown) private var countdown = true
    @AppStorage(Prefs.excludeNotifications) private var excludeNotifications = true
    @AppStorage(Prefs.idleTrim) private var idleTrim = true
    @State private var axTrusted = InputTracker.canRecordKeys

    var body: some View {
        Form {
            Section {
                Toggle("记录鼠标指针", isOn: $trackCursor)
                Toggle("显示点击效果", isOn: $clicks).disabled(!trackCursor)
                Toggle("显示快捷键", isOn: $recordKeys).disabled(!trackCursor)
                if recordKeys && !axTrusted {
                    LabeledContent("") {
                        Button("授予辅助功能权限…") { InputTracker.requestKeyPermission() }
                    }
                }
            } footer: {
                Text("指针和画面分开记录，录完还能隐藏、放大和平滑。快捷键只显示带 ⌘ ⌃ ⌥ 的组合和 ↩ ⎋ 方向键这类功能键，普通打字和密码框不会被记录。")
            }
            Section {
                Toggle("开始前倒计时 3 秒", isOn: $countdown)
                Toggle("不录进通知横幅", isOn: $excludeNotifications)
                Toggle("默认去掉等待片段", isOn: $idleTrim)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { axTrusted = InputTracker.canRecordKeys }
    }
}

private struct ExportSettingsView: View {
    @AppStorage(Prefs.defaultFormat) private var format = ExportFormat.gif.rawValue
    @AppStorage(Prefs.exportFPS) private var fps = 15
    @AppStorage(Prefs.sizeScale) private var sizeScale = 1.0
    @AppStorage(Prefs.quality) private var quality = 0.8
    @AppStorage(Prefs.maxBytes) private var maxBytes = 0
    @AppStorage(Prefs.saveFolder) private var saveFolder = ""

    var body: some View {
        Form {
            Picker("默认格式", selection: $format) {
                ForEach(ExportFormat.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
            }
            Picker("帧率", selection: $fps) {
                ForEach([10, 12, 15, 20, 24, 30], id: \.self) { Text("\($0) fps").tag($0) }
            }
            Picker("尺寸", selection: $sizeScale) {
                Text("0.5×").tag(0.5)
                Text("0.75×").tag(0.75)
                Text("1×（和屏幕上一样大）").tag(1.0)
                Text("2×（Retina 原始像素）").tag(2.0)
            }
            LabeledContent("画质") {
                HStack {
                    Slider(value: $quality, in: 0.3...1)
                    Text("\(Int(quality * 100))").monospacedDigit().frame(width: 32)
                }
            }
            Picker("目标大小", selection: $maxBytes) {
                ForEach(SizeTarget.allCases) { Text($0.title).tag($0.rawValue) }
            }
            LabeledContent("存储位置") {
                HStack {
                    Text(Prefs.saveFolderURL.path(percentEncoded: false)).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button("选择…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.directoryURL = Prefs.saveFolderURL
                        if panel.runModal() == .OK, let url = panel.url { saveFolder = url.path }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ShortcutSettings: View {
    @AppStorage(Prefs.hotKeyRecord) private var record = Shortcut.defaultRecord.storageValue
    @AppStorage(Prefs.hotKeyRepeat) private var repeatLast = Shortcut.defaultRepeat.storageValue

    var body: some View {
        Form {
            Section {
                LabeledContent("录制区域 / 停止录制") { ShortcutRecorder(storage: $record) }
                LabeledContent("重录上次区域") { ShortcutRecorder(storage: $repeatLast) }
            } footer: {
                Text("全局有效。选区时：拖动画框，空格切换窗口，方向键微调（⇧ 加大步长，⌥ 改大小），↩ 开始，Esc 取消。")
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: record) { AppModel.shared.registerHotKeys() }
        .onChange(of: repeatLast) { AppModel.shared.registerHotKeys() }
    }
}
