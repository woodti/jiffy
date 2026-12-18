import Foundation

/// 把已有的视频（.mov / .mp4 / .m4v）变成一个工程，走同一套编辑和导出。
public enum Importer {
    public static let supportedExtensions = ["mov", "mp4", "m4v"]

    public static func importVideo(_ url: URL, into library: Library = Library()) async throws -> (ProjectBundle, Project) {
        let video = try await VideoSource.load(url)
        let id = UUID()
        let bundle = try library.newBundle(id: id)
        do {
            let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension.lowercased()
            try FileManager.default.copyItem(at: url, to: bundle.url.appendingPathComponent("capture.\(ext)"))
            let w = video.pixelWidth, h = video.pixelHeight
            var export = ExportSettings()
            // 视频素材：默认最长边不超过 720，帧率不超过原视频
            let longest = Double(max(w, h))
            export.sizeScale = longest > 720 ? 720 / longest : 1
            if video.nominalFrameRate > 0 { export.fps = min(export.fps, Int(video.nominalFrameRate.rounded())) }
            var edits = EditState()
            edits.idleTrim = false
            let project = Project(id: id, title: url.deletingPathExtension().lastPathComponent, duration: video.duration,
                                  pixelWidth: w, pixelHeight: h,
                                  source: CaptureSource(kind: .video, rect: Rect(x: 0, y: 0, width: Double(w), height: Double(h)),
                                                        scale: 1, originalFileName: url.lastPathComponent),
                                  hasCursorTrack: false, hasKeyTrack: false, edits: edits, export: export)
            try bundle.save(project)
            if let inputs = try? await Exporter.Inputs.load(bundle),
               let thumb = try? await Exporter.thumbnail(inputs, project: project) {
                try? bundle.saveThumbnail(thumb)
            }
            return (bundle, project)
        } catch {
            try? FileManager.default.removeItem(at: bundle.url)
            throw error
        }
    }
}
