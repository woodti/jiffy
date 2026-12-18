import Foundation
import CoreGraphics

/// 以「点」为单位、左上角为原点的矩形（与 ScreenCaptureKit / CoreGraphics 全局坐标一致）。
public struct Rect: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public init(_ r: CGRect) {
        self.init(x: r.origin.x, y: r.origin.y, width: r.size.width, height: r.size.height)
    }

    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// 录制来源。
public struct CaptureSource: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case region, window, display, video }

    public var kind: Kind
    /// 录制区域，全局点坐标（左上角原点）。视频导入时为 0,0,宽,高。
    public var rect: Rect
    /// 每点对应的像素数（Retina 为 2）。
    public var scale: Double
    public var displayID: UInt32?
    public var windowTitle: String?
    public var appName: String?
    public var originalFileName: String?

    public init(kind: Kind, rect: Rect, scale: Double, displayID: UInt32? = nil,
                windowTitle: String? = nil, appName: String? = nil, originalFileName: String? = nil) {
        self.kind = kind; self.rect = rect; self.scale = scale; self.displayID = displayID
        self.windowTitle = windowTitle; self.appName = appName; self.originalFileName = originalFileName
    }
}

public enum LoopMode: String, Codable, Sendable, CaseIterable {
    case forward, reverse, pingpong

    public var title: String {
        switch self {
        case .forward: "正放"
        case .reverse: "倒放"
        case .pingpong: "来回"
        }
    }
}

public struct CursorStyle: Codable, Sendable, Equatable {
    public var visible: Bool = true
    /// 指针放大倍数，1–3。
    public var scale: Double = 1
    /// 轨迹平滑强度，0–1。
    public var smoothing: Double = 0.3
    /// 点击时显示扩散圆圈。
    public var clicks: Bool = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        visible = try c.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1
        smoothing = try c.decodeIfPresent(Double.self, forKey: .smoothing) ?? 0.3
        clicks = try c.decodeIfPresent(Bool.self, forKey: .clicks) ?? true
    }
}

/// 非破坏性编辑状态。所有修改都通过 `EditPatch` 应用，界面、命令行共用。
public struct EditState: Codable, Sendable, Equatable {
    public var trimStart: Double = 0
    /// nil 表示到结尾。
    public var trimEnd: Double? = nil
    public var speed: Double = 1
    public var loop: LoopMode = .forward
    /// 压缩画面和指针都不动的片段。
    public var idleTrim: Bool = true
    /// 超过多少秒算「等待」。
    public var idleThreshold: Double = 1.0
    /// 等待片段压缩后保留的时长。
    public var idleKeep: Double = 0.4
    public var cursor = CursorStyle()
    /// 显示按键条（需要录制时记录了按键）。
    public var keys: Bool = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = EditState()
        trimStart = try c.decodeIfPresent(Double.self, forKey: .trimStart) ?? d.trimStart
        trimEnd = try c.decodeIfPresent(Double.self, forKey: .trimEnd)
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? d.speed
        loop = try c.decodeIfPresent(LoopMode.self, forKey: .loop) ?? d.loop
        idleTrim = try c.decodeIfPresent(Bool.self, forKey: .idleTrim) ?? d.idleTrim
        idleThreshold = try c.decodeIfPresent(Double.self, forKey: .idleThreshold) ?? d.idleThreshold
        idleKeep = try c.decodeIfPresent(Double.self, forKey: .idleKeep) ?? d.idleKeep
        cursor = try c.decodeIfPresent(CursorStyle.self, forKey: .cursor) ?? d.cursor
        keys = try c.decodeIfPresent(Bool.self, forKey: .keys) ?? d.keys
    }
}

public enum ExportFormat: String, Codable, Sendable, CaseIterable {
    case gif, mp4, apng

    public var fileExtension: String {
        switch self {
        case .gif: "gif"
        case .mp4: "mp4"
        case .apng: "png"
        }
    }

    public var title: String {
        switch self {
        case .gif: "GIF"
        case .mp4: "MP4"
        case .apng: "APNG"
        }
    }
}

public struct ExportSettings: Codable, Sendable, Equatable {
    public var format: ExportFormat = .gif
    public var fps: Int = 15
    /// 输出尺寸相对「点尺寸」的倍数：1 = 和屏幕上看到的一样大，2 = Retina 原始像素。
    public var sizeScale: Double = 1
    /// 画质，0–1。
    public var quality: Double = 0.8
    /// 目标大小上限（字节），nil 表示不限。
    public var maxBytes: Int? = nil
    /// 循环次数，0 = 无限。
    public var loopCount: Int = 0

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ExportSettings()
        format = try c.decodeIfPresent(ExportFormat.self, forKey: .format) ?? d.format
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? d.fps
        sizeScale = try c.decodeIfPresent(Double.self, forKey: .sizeScale) ?? d.sizeScale
        quality = try c.decodeIfPresent(Double.self, forKey: .quality) ?? d.quality
        maxBytes = try c.decodeIfPresent(Int.self, forKey: .maxBytes)
        loopCount = try c.decodeIfPresent(Int.self, forKey: .loopCount) ?? d.loopCount
    }
}

/// 一次录制。对应工程包里的 `project.json`。
public struct Project: Codable, Sendable, Equatable, Identifiable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var id: UUID
    public var title: String
    public var createdAt: Date
    /// 源视频时长（秒）。
    public var duration: Double
    /// 源视频像素尺寸。
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var source: CaptureSource
    public var hasCursorTrack: Bool
    public var hasKeyTrack: Bool
    public var edits: EditState
    public var export: ExportSettings
    public var starred: Bool
    public var metadata: [String: JSONValue]

    public init(id: UUID = UUID(), title: String, createdAt: Date = Date(), duration: Double,
                pixelWidth: Int, pixelHeight: Int, source: CaptureSource,
                hasCursorTrack: Bool, hasKeyTrack: Bool,
                edits: EditState = EditState(), export: ExportSettings = ExportSettings()) {
        self.schemaVersion = Project.currentSchemaVersion
        self.id = id; self.title = title; self.createdAt = createdAt; self.duration = duration
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.source = source
        self.hasCursorTrack = hasCursorTrack; self.hasKeyTrack = hasKeyTrack
        self.edits = edits; self.export = export; self.starred = false; self.metadata = [:]
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "录制"
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        duration = try c.decode(Double.self, forKey: .duration)
        pixelWidth = try c.decode(Int.self, forKey: .pixelWidth)
        pixelHeight = try c.decode(Int.self, forKey: .pixelHeight)
        source = try c.decode(CaptureSource.self, forKey: .source)
        hasCursorTrack = try c.decodeIfPresent(Bool.self, forKey: .hasCursorTrack) ?? false
        hasKeyTrack = try c.decodeIfPresent(Bool.self, forKey: .hasKeyTrack) ?? false
        edits = try c.decodeIfPresent(EditState.self, forKey: .edits) ?? EditState()
        export = try c.decodeIfPresent(ExportSettings.self, forKey: .export) ?? ExportSettings()
        starred = try c.decodeIfPresent(Bool.self, forKey: .starred) ?? false
        metadata = try c.decodeIfPresent([String: JSONValue].self, forKey: .metadata) ?? [:]
    }

    /// 屏幕上的点尺寸（用于把指针坐标映射到输出画面）。
    public var pointSize: CGSize {
        CGSize(width: Double(pixelWidth) / max(source.scale, 0.01), height: Double(pixelHeight) / max(source.scale, 0.01))
    }

    /// 按导出设置算出的输出像素尺寸（不超过源像素，至少 16）。
    public func outputSize(for export: ExportSettings) -> (width: Int, height: Int) {
        let pts = pointSize
        var w = pts.width * export.sizeScale
        var h = pts.height * export.sizeScale
        if w > Double(pixelWidth) || h > Double(pixelHeight) {
            w = Double(pixelWidth); h = Double(pixelHeight)
        }
        return (max(16, Int(w.rounded())), max(16, Int(h.rounded())))
    }
}
