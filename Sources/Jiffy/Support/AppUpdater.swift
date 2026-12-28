import Observation
import Sparkle
import SwiftUI

/// 应用内更新。检查、下载、校验、替换和重新打开都交给 Sparkle，界面用它自带的系统样式窗口。
/// 更新包要同时通过更新密钥和开发者签名两道校验才会安装。
@MainActor @Observable
final class AppUpdater: NSObject {
    static let shared = AppUpdater()

    /// 没有更新地址或公钥时（`swift run`、自己编译的版本）为 nil
    private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []

    private(set) var canCheck = false
    private(set) var checksAutomatically = false
    private(set) var downloadsAutomatically = false
    /// 自动检查发现的新版本，等用户有空时在菜单里点
    private(set) var pendingVersion: String?

    var isAvailable: Bool { controller != nil }
    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    func start() {
        let info = Bundle.main.infoDictionary ?? [:]
        guard controller == nil, info["SUFeedURL"] != nil,
              let key = info["SUPublicEDKey"] as? String, !key.isEmpty else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
        self.controller = controller
        observers = [
            observe(controller.updater, \.canCheckForUpdates) { $0.canCheck = $1 },
            observe(controller.updater, \.automaticallyChecksForUpdates) { $0.checksAutomatically = $1 },
            observe(controller.updater, \.automaticallyDownloadsUpdates) { $0.downloadsAutomatically = $1 },
        ]
    }

    func checkForUpdates() {
        NSApp.activate()
        controller?.updater.checkForUpdates()
    }

    /// 开关存在 Sparkle 自己的偏好里，这里只转发
    func setChecksAutomatically(_ on: Bool) { controller?.updater.automaticallyChecksForUpdates = on }
    func setDownloadsAutomatically(_ on: Bool) { controller?.updater.automaticallyDownloadsUpdates = on }

    private func observe(
        _ updater: SPUUpdater, _ key: KeyPath<SPUUpdater, Bool>,
        _ apply: @escaping @MainActor @Sendable (AppUpdater, Bool) -> Void
    ) -> NSKeyValueObservation {
        updater.observe(key, options: [.initial, .new]) { [weak self] _, change in
            guard let value = change.newValue else { return }
            // Sparkle 只在主线程改这些属性
            MainActor.assumeIsolated {
                guard let self else { return }
                apply(self, value)
            }
        }
    }
}

/// 自动检查到新版本时只在菜单里提示，不弹窗：用户可能正在录屏，窗口会被录进去。
extension AppUpdater: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool { false }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        if !handleShowingUpdate { pendingVersion = update.displayVersionString }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { pendingVersion = nil }
    func standardUserDriverWillFinishUpdateSession() { pendingVersion = nil }
}

struct CheckForUpdatesButton: View {
    var updater = AppUpdater.shared
    var isRecording = false

    var body: some View {
        Button(updater.pendingVersion.map { "更新到 \($0)…" } ?? "检查更新…") { updater.checkForUpdates() }
            .disabled(!updater.canCheck || isRecording)
    }
}
