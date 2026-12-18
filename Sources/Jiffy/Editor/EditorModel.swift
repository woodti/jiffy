import AppKit
import AVFoundation
import JiffyCore

struct PreviewFrame {
    var image: CGImage
    var duration: Double
    var sourceTime: Double
}

/// 编辑器状态：所有修改走 `EditPatch`，撤销 / 重做用窗口的撤销管理器（⌘Z / ⇧⌘Z）。
@MainActor @Observable
final class EditorModel {
    let bundle: ProjectBundle
    private(set) var project: Project
    var frames: [PreviewFrame] = []
    var index = 0
    var playing = true
    var filmstrip: [CGImage] = []
    var previewProgress: Double?
    /// 最近一次完整编码的结果（就是实际导出的文件），设置不变时导出直接用它。
    var estimate: GIFResult?
    var estimating = false
    var estimateProgress = 0.0
    var exportProgress: Double?
    var status: String?
    var error: String?

    @ObservationIgnored let undoManager = UndoManager()
    @ObservationIgnored private(set) var inputs: Exporter.Inputs?
    @ObservationIgnored private var estimateFor: Project?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var estimateTask: Task<Void, Never>?
    @ObservationIgnored private var playTask: Task<Void, Never>?
    @ObservationIgnored private var exportTask: Task<Void, Never>?

    init?(bundle: ProjectBundle) {
        guard let p = try? bundle.loadProject() else { return nil }
        self.bundle = bundle
        self.project = p
        Task { await load() }
    }

    private func load() async {
        do {
            inputs = try await Exporter.Inputs.load(bundle)
            Task { await makeFilmstrip() }
            refresh(preview: true)
            startPlayback()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func shutdown() {
        previewTask?.cancel(); estimateTask?.cancel(); playTask?.cancel(); exportTask?.cancel()
    }

    // MARK: - 修改

    var outputSize: (width: Int, height: Int) { project.outputSize(for: project.export) }

    func apply(_ patch: EditPatch, _ actionName: String) {
        let old = project
        let new = patch.apply(to: project)
        guard new != old else { return }
        set(new, undoFrom: old, actionName: actionName)
    }

    private func set(_ new: Project, undoFrom old: Project, actionName: String) {
        project = new
        try? bundle.save(new)
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.set(old, undoFrom: new, actionName: actionName) }
        }
        undoManager.setActionName(actionName)
        let previewChanged = old.edits != new.edits || old.export.fps != new.export.fps
        refresh(preview: previewChanged)
        AppModel.shared.refreshRecent()
    }

    /// 重新生成预览（防抖）和体积估算（防抖，较慢）。
    func refresh(preview: Bool) {
        status = nil
        if preview {
            previewTask?.cancel()
            previewTask = Task {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, let inputs else { return }
                previewProgress = 0
                let project = self.project
                do {
                    let made = try await Exporter.previewFrames(inputs, project: project, maxDimension: 640) { p in
                        Task { @MainActor in if self.previewProgress != nil { self.previewProgress = p } }
                    }
                    guard !Task.isCancelled else { return }
                    let currentSource = frames.indices.contains(index) ? frames[index].sourceTime : 0
                    frames = made.map { PreviewFrame(image: $0.image, duration: $0.duration, sourceTime: $0.sourceTime) }
                    index = frames.firstIndex { $0.sourceTime >= currentSource } ?? 0
                    previewProgress = nil
                } catch is CancellationError {
                } catch {
                    previewProgress = nil
                    self.error = error.localizedDescription
                }
            }
        }
        estimateTask?.cancel()
        estimate = nil
        guard project.export.format == .gif else { estimating = false; return }
        estimating = true
        estimateProgress = 0
        estimateTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let inputs else { return }
            let project = self.project
            do {
                let r = try await Exporter.gif(inputs, project: project) { p in
                    Task { @MainActor in self.estimateProgress = p }
                }
                guard !Task.isCancelled else { return }
                estimate = r
                estimateFor = project
                estimating = false
                let url = cacheURL(.gif)
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? r.data.write(to: url, options: .atomic)
            } catch is CancellationError {
            } catch {
                estimating = false
                self.error = error.localizedDescription
            }
        }
    }

    // MARK: - 播放

    func startPlayback() {
        playTask?.cancel()
        playTask = Task {
            while !Task.isCancelled {
                guard playing, !frames.isEmpty else {
                    try? await Task.sleep(for: .milliseconds(50)); continue
                }
                if index >= frames.count { index = 0 }
                let d = max(0.02, frames[index].duration)
                try? await Task.sleep(for: .seconds(d))
                guard playing, !frames.isEmpty else { continue }
                index = (index + 1) % frames.count
            }
        }
    }

    func togglePlay() { playing.toggle() }

    func step(_ delta: Int) {
        guard !frames.isEmpty else { return }
        playing = false
        index = (index + delta + frames.count) % frames.count
    }

    func seek(sourceTime t: Double) {
        guard !frames.isEmpty else { return }
        index = frames.indices.min { abs(frames[$0].sourceTime - t) < abs(frames[$1].sourceTime - t) } ?? 0
    }

    var currentSourceTime: Double { frames.indices.contains(index) ? frames[index].sourceTime : project.edits.trimStart }

    var duration: Double { inputs?.video.duration ?? project.duration }

    // MARK: - 胶片条

    private func makeFilmstrip() async {
        let asset = AVURLAsset(url: bundle.videoURL)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.maximumSize = CGSize(width: 200, height: 120)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .positiveInfinity
        gen.requestedTimeToleranceAfter = .positiveInfinity
        let n = 14
        var out: [CGImage] = []
        for i in 0..<n {
            let t = duration * (Double(i) + 0.5) / Double(n)
            if let img = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image { out.append(img) }
        }
        filmstrip = out
    }

    // MARK: - 导出

    func cacheURL(_ format: ExportFormat) -> URL { ExportNaming.cacheURL(bundle: bundle, project: project, format: format) }

    /// 当前设置下的 GIF 是否已经编码好了。
    var readyGIF: GIFResult? { estimateFor == project ? estimate : nil }

    func export() {
        let format = project.export.format
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .gif ? .gif : (format == .mp4 ? .mpeg4Movie : .png)]
        panel.directoryURL = Prefs.saveFolderURL
        panel.nameFieldStringValue = "\(ExportNaming.baseName(project)).\(format.fileExtension)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Prefs.d.set(url.deletingLastPathComponent().path, forKey: Prefs.saveFolder)
        if format == .gif, let ready = readyGIF {
            do {
                try ready.data.write(to: url, options: .atomic)
                status = "已导出到「\(url.deletingLastPathComponent().lastPathComponent)」"
            } catch { self.error = error.localizedDescription }
            return
        }
        run(to: url) { [weak self] in self?.status = "已导出到「\(url.deletingLastPathComponent().lastPathComponent)」" }
    }

    func copyGIF() {
        if readyGIF != nil, FileManager.default.fileExists(atPath: cacheURL(.gif).path) {
            Clipboard.copyGIF(url: cacheURL(.gif))
            status = "GIF 已复制"
            return
        }
        var gifProject = project
        gifProject.export.format = .gif
        let url = cacheURL(.gif)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        run(to: url, project: gifProject) { [weak self] in
            Clipboard.copyGIF(url: url)
            self?.status = "GIF 已复制"
        }
    }

    private func run(to url: URL, project: Project? = nil, then done: @escaping () -> Void) {
        guard let inputs else { return }
        let p = project ?? self.project
        exportTask?.cancel()
        exportProgress = 0
        exportTask = Task {
            do {
                try await Exporter.export(inputs, project: p, to: url) { v in
                    Task { @MainActor in if self.exportProgress != nil { self.exportProgress = v } }
                }
                exportProgress = nil
                done()
            } catch is CancellationError {
                exportProgress = nil
            } catch {
                exportProgress = nil
                self.error = error.localizedDescription
            }
        }
    }

    func cancelExport() {
        exportTask?.cancel()
        exportProgress = nil
    }

    func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([bundle.url])
    }
}
