import AppKit
import SwiftUI
import UniformTypeIdentifiers
import JiffyCore
import JiffyCapture

struct RecentItem: Identifiable {
    var bundle: ProjectBundle
    var project: Project
    var id: UUID { project.id }
}

/// 应用的中枢：录制流程、最近列表、窗口。
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    enum Phase { case idle, selecting, countdown, recording, finishing }

    var phase: Phase = .idle
    var elapsed: Double = 0
    var isPaused = false
    var recent: [RecentItem] = []

    @ObservationIgnored let library = Library()
    @ObservationIgnored private var session: RecordingSession?
    @ObservationIgnored private var selection: SelectionController?
    @ObservationIgnored private let hud = RecordingHUD()
    @ObservationIgnored private let thumbnail = ThumbnailPanelController()
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var currentRect: CGRect = .zero
    @ObservationIgnored private var countdownCancelled = false

    var isRecording: Bool { phase == .recording }

    var elapsedText: String {
        let s = Int(elapsed)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    var lastRegion: CGRect? {
        guard let s = Prefs.d.string(forKey: Prefs.lastRegion) else { return nil }
        let r = NSRectFromString(s)
        return r.width >= 8 ? r : nil
    }

    // MARK: - 启动

    func launch() {
        Prefs.registerDefaults()
        registerHotKeys()
        library.cleanup(olderThanDays: Prefs.d.integer(forKey: Prefs.retentionDays))
        refreshRecent()
    }

    func registerHotKeys() {
        HotKeyCenter.shared.register(id: 1, shortcut: Shortcut(storageValue: Prefs.d.integer(forKey: Prefs.hotKeyRecord))) { [weak self] in
            self?.primaryHotKey()
        }
        HotKeyCenter.shared.register(id: 2, shortcut: Shortcut(storageValue: Prefs.d.integer(forKey: Prefs.hotKeyRepeat))) { [weak self] in
            self?.recordLastRegion()
        }
    }

    func refreshRecent() {
        recent = library.list().map { RecentItem(bundle: $0.bundle, project: $0.project) }
    }

    // MARK: - 录制流程

    /// 主快捷键：空闲时开始选区，录制中则停止。
    func primaryHotKey() {
        switch phase {
        case .idle: startSelection(.region)
        case .recording: Task { await stopRecording() }
        case .countdown: countdownCancelled = true
        case .selecting: selection?.confirm()
        case .finishing: break
        }
    }

    func startSelection(_ mode: SelectionMode) {
        guard phase == .idle else { return }
        guard ensureScreenPermission() else { return }
        thumbnail.close()
        phase = .selecting
        let c = SelectionController()
        selection = c
        c.begin(mode: mode, initialRect: mode == .region ? lastRegion : nil) { [weak self] result in
            guard let self else { return }
            let state = c.state
            self.selection = nil
            guard let result else { self.phase = .idle; return }
            var options = RecordingOptions()
            options.trackCursor = state.trackCursor
            options.recordKeys = state.trackCursor && state.recordKeys
            options.excludeNotifications = Prefs.d.bool(forKey: Prefs.excludeNotifications)
            options.fps = state.fps > 30 ? 60 : 30
            Task { await self.begin(result, options: options, countdown: state.countdown) }
        }
    }

    func recordLastRegion() {
        guard phase == .idle else { return }
        guard let r = lastRegion, ensureScreenPermission() else {
            startSelection(.region)
            return
        }
        guard let screen = NSScreen.containing(cgPoint: CGPoint(x: r.midX, y: r.midY)) else { return }
        var options = RecordingOptions()
        options.trackCursor = Prefs.d.bool(forKey: Prefs.trackCursor)
        options.recordKeys = options.trackCursor && Prefs.d.bool(forKey: Prefs.recordKeys)
        options.excludeNotifications = Prefs.d.bool(forKey: Prefs.excludeNotifications)
        phase = .selecting
        Task {
            await begin(SelectionResult(target: .region(displayID: screen.displayID, rect: r), rect: r, mode: .region),
                        options: options, countdown: Prefs.d.bool(forKey: Prefs.countdown))
        }
    }

    private func begin(_ result: SelectionResult, options: RecordingOptions, countdown: Bool) async {
        var options = options
        if options.recordKeys && !InputTracker.canRecordKeys {
            InputTracker.requestKeyPermission()
            options.recordKeys = false
        }
        if countdown {
            phase = .countdown
            countdownCancelled = false
            let ok = await RecordingHUD.countdown(in: result.rect) { [weak self] in self?.countdownCancelled ?? true }
            guard ok else { phase = .idle; return }
        }
        do {
            let s = try RecordingSession(target: result.target, options: options, library: library)
            s.onStreamError = { [weak self] error in
                Task { await self?.stopRecording(reason: error.localizedDescription) }
            }
            session = s
            currentRect = result.rect
            try await s.start()
            phase = .recording
            elapsed = 0
            isPaused = false
            var windowID: CGWindowID?
            if case .window(let id) = result.target { windowID = id }
            hud.show(rect: result.rect, mode: result.mode, windowID: windowID, model: self)
            ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let s = self.session else { return }
                    self.elapsed = s.elapsed
                }
            }
        } catch {
            session = nil
            phase = .idle
            showError(error)
        }
    }

    func togglePause() {
        guard let session, phase == .recording else { return }
        if session.isPaused { session.resume() } else { session.pause() }
        isPaused = session.isPaused
    }

    func stopRecording(reason: String? = nil) async {
        guard phase == .recording, let session else { return }
        phase = .finishing
        ticker?.invalidate(); ticker = nil
        hud.hide()
        defer { self.session = nil; self.phase = .idle }
        do {
            let project = try await session.stop(defaultExport: Prefs.defaultExport, defaultEdits: Prefs.defaultEdits)
            refreshRecent()
            let after = AfterRecord(rawValue: Prefs.d.string(forKey: Prefs.afterRecord) ?? "") ?? .thumbnail
            if after == .editor {
                openEditor(session.bundle)
            } else {
                thumbnail.show(bundle: session.bundle, project: project, screenRect: currentRect, copyWhenReady: after == .copy)
            }
            if let reason { showMessage("录制意外中止，已保存录到的部分。", detail: reason) }
        } catch {
            showError(error)
        }
    }

    func discardRecording() async {
        guard phase == .recording, let session else { return }
        ticker?.invalidate(); ticker = nil
        hud.hide()
        await session.cancel()
        self.session = nil
        phase = .idle
    }

    // MARK: - 视频转 GIF

    func importVideo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = false
        panel.message = "选择一个视频，转换成 GIF"
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importVideo(url)
    }

    func importVideo(_ url: URL) {
        Task {
            do {
                let (bundle, _) = try await Importer.importVideo(url, into: library)
                refreshRecent()
                openEditor(bundle)
            } catch {
                showError(error)
            }
        }
    }

    // MARK: - 窗口

    func openEditor(_ bundle: ProjectBundle) {
        WindowManager.shared.openEditor(bundle)
    }

    func openLibrary() {
        WindowManager.shared.openLibrary()
    }

    func delete(_ item: RecentItem) {
        WindowManager.shared.closeEditor(for: item.bundle)
        try? library.trash(item.bundle)
        refreshRecent()
    }

    func toggleStar(_ item: RecentItem) {
        var p = item.project
        p.starred.toggle()
        try? item.bundle.save(p)
        refreshRecent()
    }

    // MARK: - 权限与提示

    private func ensureScreenPermission() -> Bool {
        if ScreenRecorder.hasPermission { return true }
        ScreenRecorder.requestPermission()
        if ScreenRecorder.hasPermission { return true }
        let alert = NSAlert()
        alert.messageText = "需要屏幕录制权限"
        alert.informativeText = "请在「系统设置 › 隐私与安全性 › 屏幕与系统录音」里打开吉菲动图，然后重新打开应用。录到的画面只保存在本机。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
        return false
    }

    func showError(_ error: Error) {
        showMessage("出了点问题", detail: error.localizedDescription)
    }

    func showMessage(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate()
        alert.runModal()
    }
}
