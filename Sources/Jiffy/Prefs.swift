import Foundation
import JiffyCore

/// 偏好设置的键和默认值。界面里用 `@AppStorage(Prefs.xxx)`，逻辑里用 `Prefs.value`。
enum Prefs {
    static let exportFPS = "exportFPS"
    static let sizeScale = "sizeScale"
    static let quality = "quality"
    static let maxBytes = "maxBytes"
    static let countdown = "countdown"
    static let trackCursor = "trackCursor"
    static let clicks = "clicks"
    static let recordKeys = "recordKeys"
    static let excludeNotifications = "excludeNotifications"
    static let idleTrim = "idleTrim"
    static let afterRecord = "afterRecord"
    static let retentionDays = "retentionDays"
    static let saveFolder = "saveFolder"
    static let lastRegion = "lastRegion"
    static let hotKeyRecord = "hotKeyRecord"
    static let hotKeyRepeat = "hotKeyRepeat"
    static let defaultFormat = "defaultFormat"

    static var d: UserDefaults { .standard }

    static func registerDefaults() {
        d.register(defaults: [
            exportFPS: 15,
            sizeScale: 1.0,
            quality: 0.8,
            maxBytes: 0,
            countdown: true,
            trackCursor: true,
            clicks: true,
            recordKeys: false,
            excludeNotifications: true,
            idleTrim: true,
            afterRecord: AfterRecord.thumbnail.rawValue,
            retentionDays: 30,
            defaultFormat: ExportFormat.gif.rawValue,
            hotKeyRecord: Shortcut.defaultRecord.storageValue,
            hotKeyRepeat: Shortcut.defaultRepeat.storageValue,
        ])
    }

    /// 新录制的默认导出设置。
    static var defaultExport: ExportSettings {
        var e = ExportSettings()
        e.fps = d.integer(forKey: exportFPS)
        e.sizeScale = d.double(forKey: sizeScale)
        e.quality = d.double(forKey: quality)
        let max = d.integer(forKey: maxBytes)
        e.maxBytes = max > 0 ? max : nil
        e.format = ExportFormat(rawValue: d.string(forKey: defaultFormat) ?? "") ?? .gif
        return e
    }

    static var defaultEdits: EditState {
        var e = EditState()
        e.idleTrim = d.bool(forKey: idleTrim)
        e.cursor.clicks = d.bool(forKey: clicks)
        return e
    }

    static var saveFolderURL: URL {
        if let path = d.string(forKey: saveFolder), !path.isEmpty { return URL(fileURLWithPath: path) }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }
}

enum AfterRecord: String, CaseIterable, Identifiable {
    case thumbnail, editor, copy
    var id: String { rawValue }
    var title: String {
        switch self {
        case .thumbnail: "显示缩略图"
        case .editor: "打开编辑器"
        case .copy: "复制 GIF 并显示缩略图"
        }
    }
}

/// 目标大小预设。
enum SizeTarget: Int, CaseIterable, Identifiable {
    case none = 0
    case github = 10_000_000
    case mb5 = 5_000_000
    case mb2 = 2_000_000
    case mb1 = 1_000_000

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .none: "不限"
        case .github: "10 MB（GitHub）"
        case .mb5: "5 MB"
        case .mb2: "2 MB"
        case .mb1: "1 MB"
        }
    }
}
