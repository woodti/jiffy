import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 一次录制的工程包：`<id>.jiffy/`。
///
/// ```
/// project.json   工程（编辑、导出设置）
/// capture.mov    近无损 HEVC，可变帧率（导入视频时保留原扩展名）
/// input.json     指针、点击、按键轨道
/// cursors/       指针形状 PNG
/// thumb.png      缩略图
/// ```
public struct ProjectBundle: Sendable, Hashable {
    public static let fileExtension = "jiffy"
    public let url: URL

    public init(url: URL) { self.url = url }

    public var projectURL: URL { url.appendingPathComponent("project.json") }
    public var inputURL: URL { url.appendingPathComponent("input.json") }
    public var cursorsURL: URL { url.appendingPathComponent("cursors", isDirectory: true) }
    public var thumbnailURL: URL { url.appendingPathComponent("thumb.png") }
    public var exportsURL: URL { url.appendingPathComponent("exports", isDirectory: true) }

    /// 录制时写入的视频位置。
    public var captureURL: URL { url.appendingPathComponent("capture.mov") }

    /// 实际的视频文件（录制为 capture.mov，导入的视频保留原扩展名）。
    public var videoURL: URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: captureURL.path) { return captureURL }
        if let names = try? fm.contentsOfDirectory(atPath: url.path),
           let name = names.first(where: { $0.hasPrefix("capture.") }) {
            return url.appendingPathComponent(name)
        }
        return captureURL
    }

    public func createDirectories() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cursorsURL, withIntermediateDirectories: true)
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let text = try c.decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "无法识别的日期：\(text)")
        }
        return d
    }()

    public func loadProject() throws -> Project {
        try Self.decoder.decode(Project.self, from: Data(contentsOf: projectURL))
    }

    /// 原子写入。
    public func save(_ project: Project) throws {
        try Self.encoder.encode(project).write(to: projectURL, options: .atomic)
    }

    public func loadTracks() -> InputTracks? {
        guard let data = try? Data(contentsOf: inputURL) else { return nil }
        return try? Self.decoder.decode(InputTracks.self, from: data)
    }

    public func save(_ tracks: InputTracks) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        try e.encode(tracks).write(to: inputURL, options: .atomic)
    }

    public func saveCursorImage(id: String, png: Data) throws {
        try FileManager.default.createDirectory(at: cursorsURL, withIntermediateDirectories: true)
        try png.write(to: cursorsURL.appendingPathComponent("\(id).png"), options: .atomic)
    }

    public func loadCursorImages() -> [String: CGImage] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: cursorsURL.path) else { return [:] }
        var out: [String: CGImage] = [:]
        for name in names where name.hasSuffix(".png") {
            let url = cursorsURL.appendingPathComponent(name)
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            out[String(name.dropLast(4))] = img
        }
        return out
    }

    public func saveThumbnail(_ image: CGImage) throws {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        try (data as Data).write(to: thumbnailURL, options: .atomic)
    }
}

/// 所有录制的存放处：`~/Library/Application Support/Jiffy/Recordings`。
public struct Library: Sendable {
    public let root: URL

    public init(root: URL = Library.defaultRoot) { self.root = root }

    public static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Jiffy/Recordings", isDirectory: true)
    }

    public func newBundle(id: UUID = UUID()) throws -> ProjectBundle {
        let b = ProjectBundle(url: root.appendingPathComponent("\(id.uuidString).\(ProjectBundle.fileExtension)", isDirectory: true))
        try b.createDirectories()
        return b
    }

    public func bundle(for id: UUID) -> ProjectBundle {
        ProjectBundle(url: root.appendingPathComponent("\(id.uuidString).\(ProjectBundle.fileExtension)", isDirectory: true))
    }

    /// 按时间倒序列出。读不了的包跳过。
    public func list() -> [(bundle: ProjectBundle, project: Project)] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return [] }
        return names.filter { $0.hasSuffix(".\(ProjectBundle.fileExtension)") }.compactMap { name in
            let b = ProjectBundle(url: root.appendingPathComponent(name, isDirectory: true))
            guard let p = try? b.loadProject() else { return nil }
            return (b, p)
        }.sorted { $0.project.createdAt > $1.project.createdAt }
    }

    /// 移到废纸篓（可恢复）。
    public func trash(_ bundle: ProjectBundle) throws {
        try FileManager.default.trashItem(at: bundle.url, resultingItemURL: nil)
    }

    /// 清理超过天数、未收藏的录制，返回清理数量。
    @discardableResult
    public func cleanup(olderThanDays days: Int, now: Date = Date()) -> Int {
        guard days > 0 else { return 0 }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        var n = 0
        for item in list() where !item.project.starred && item.project.createdAt < cutoff {
            if (try? trash(item.bundle)) != nil { n += 1 }
        }
        return n
    }
}
