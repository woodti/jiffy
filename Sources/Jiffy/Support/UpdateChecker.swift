import AppKit

/// 从 GitHub Release 检查新版本（不引入第三方依赖）。
enum UpdateChecker {
    static let repo = "woodti/jiffy"
    static let releasesURL = URL(string: "https://github.com/\(repo)/releases/latest")!
    static let issuesURL = URL(string: "https://github.com/\(repo)/issues/new")!

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    @MainActor
    static func check(userInitiated: Bool) async {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 10
        let latest: String?
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String else { throw URLError(.badServerResponse) }
            latest = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        } catch {
            latest = nil
        }
        let alert = NSAlert()
        if let latest, latest.compare(currentVersion, options: .numeric) == .orderedDescending {
            alert.messageText = "有新版本 \(latest)"
            alert.informativeText = "当前版本 \(currentVersion)。用 Homebrew 安装的可以运行 brew upgrade --cask jiffy。"
            alert.addButton(withTitle: "前往下载")
            alert.addButton(withTitle: "以后再说")
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(releasesURL) }
        } else if userInitiated {
            alert.messageText = latest == nil ? "暂时无法检查更新" : "已是最新版本"
            alert.informativeText = latest == nil ? "可以稍后再试，或直接访问发布页。" : "当前版本 \(currentVersion)。"
            NSApp.activate()
            alert.runModal()
        }
    }
}
