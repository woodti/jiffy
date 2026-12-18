import AppKit
import JiffyCore

enum Clipboard {
    static let gifType = NSPasteboard.PasteboardType("com.compuserve.gif")

    /// 同时放文件和 GIF 数据：粘贴到访达是文件，粘贴到聊天 / 网页是动图。
    @MainActor
    static func copyGIF(url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        if let data = try? Data(contentsOf: url) { item.setData(data, forType: gifType) }
        pb.writeObjects([item])
    }

    @MainActor
    static func copyFile(url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
    }
}

enum ExportNaming {
    /// 文件名：标题去掉不能用的字符。
    static func baseName(_ project: Project) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = project.title.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Jiffy" : cleaned
    }

    static func cacheURL(bundle: ProjectBundle, project: Project, format: ExportFormat) -> URL {
        bundle.exportsURL.appendingPathComponent("\(baseName(project)).\(format.fileExtension)")
    }

    static func uniqueURL(in folder: URL, project: Project, format: ExportFormat) -> URL {
        let base = baseName(project)
        var url = folder.appendingPathComponent("\(base).\(format.fileExtension)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n).\(format.fileExtension)")
            n += 1
        }
        return url
    }
}
