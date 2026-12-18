import Foundation

/// 结构化修改：只写要改的字段。界面、命令行、以后的 MCP / 快捷指令都用它改工程，
/// 撤销就是回到修改前的状态。
public struct EditPatch: Codable, Sendable, Equatable {
    public var trimStart: Double?
    public var trimEnd: Double?
    public var clearTrimEnd: Bool?
    public var speed: Double?
    public var loop: LoopMode?
    public var idleTrim: Bool?
    public var idleThreshold: Double?
    public var cursorVisible: Bool?
    public var cursorScale: Double?
    public var cursorSmoothing: Double?
    public var clicks: Bool?
    public var keys: Bool?
    public var format: ExportFormat?
    public var fps: Int?
    public var sizeScale: Double?
    public var quality: Double?
    public var maxBytes: Int?
    public var clearMaxBytes: Bool?
    public var loopCount: Int?
    public var title: String?
    public var starred: Bool?

    public init() {}

    public var isEmpty: Bool { self == EditPatch() }

    /// 应用到工程，数值会被夹到合法范围。
    public func apply(to project: Project) -> Project {
        var p = project
        var e = p.edits
        var x = p.export
        if let v = trimStart { e.trimStart = max(0, min(v, p.duration)) }
        if let v = trimEnd { e.trimEnd = max(0, min(v, p.duration)) }
        if clearTrimEnd == true { e.trimEnd = nil }
        if let end = e.trimEnd, end < e.trimStart { e.trimEnd = e.trimStart }
        if let v = speed { e.speed = max(0.25, min(v, 4)) }
        if let v = loop { e.loop = v }
        if let v = idleTrim { e.idleTrim = v }
        if let v = idleThreshold { e.idleThreshold = max(0.3, min(v, 10)) }
        if let v = cursorVisible { e.cursor.visible = v }
        if let v = cursorScale { e.cursor.scale = max(0.5, min(v, 3)) }
        if let v = cursorSmoothing { e.cursor.smoothing = max(0, min(v, 1)) }
        if let v = clicks { e.cursor.clicks = v }
        if let v = keys { e.keys = v }
        if let v = format { x.format = v }
        if let v = fps { x.fps = max(1, min(v, 60)) }
        if let v = sizeScale { x.sizeScale = max(0.1, min(v, 4)) }
        if let v = quality { x.quality = max(0, min(v, 1)) }
        if let v = maxBytes { x.maxBytes = max(10_000, v) }
        if clearMaxBytes == true { x.maxBytes = nil }
        if let v = loopCount { x.loopCount = max(0, min(v, 65535)) }
        if let v = title { p.title = v }
        if let v = starred { p.starred = v }
        p.edits = e
        p.export = x
        return p
    }
}

/// 解析「10MB」「500KB」「2.5 mb」「123456」这样的大小写法。
public func parseByteSize(_ text: String) -> Int? {
    let s = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "")
    let units: [(String, Double)] = [("gb", 1_000_000_000), ("mb", 1_000_000), ("kb", 1_000), ("g", 1_000_000_000), ("m", 1_000_000), ("k", 1_000), ("b", 1)]
    for (suffix, mul) in units where s.hasSuffix(suffix) {
        guard let v = Double(s.dropLast(suffix.count)) else { return nil }
        return Int(v * mul)
    }
    return Int(s)
}

/// 「2.4 MB」这样的显示。
public func formatByteSize(_ bytes: Int) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .decimal
    f.allowedUnits = [.useKB, .useMB, .useGB]
    return f.string(fromByteCount: Int64(bytes))
}
