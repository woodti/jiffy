import AppKit
import JiffyCore

/// 一次完整录制：画面 + 输入轨道 → 工程包。
@MainActor
public final class RecordingSession {
    public let bundle: ProjectBundle
    public let target: RecordingTarget
    public let options: RecordingOptions
    public let clock = RecordingClock()
    private let recorder: ScreenRecorder
    private var tracker: InputTracker?
    private var startedAt = Date()
    public var onStreamError: ((Error) -> Void)?

    public init(target: RecordingTarget, options: RecordingOptions, library: Library = Library()) throws {
        self.target = target
        self.options = options
        self.bundle = try library.newBundle()
        self.recorder = ScreenRecorder(clock: clock)
        recorder.onStreamError = { [weak self] error in
            Task { @MainActor in self?.onStreamError?(error) }
        }
    }

    public var info: CaptureInfo? { recorder.info }
    public var elapsed: Double { clock.now() }
    public var isPaused: Bool { clock.isPaused }

    public func start() async throws {
        startedAt = Date()
        do {
            try await recorder.start(target: target, options: options, outputURL: bundle.captureURL)
        } catch {
            try? FileManager.default.removeItem(at: bundle.url)
            throw error
        }
        guard options.trackCursor, let info = recorder.info else { return }
        let fixedRect = info.rect
        let windowID = info.windowID
        let tracker = InputTracker(clock: clock, recordKeys: options.recordKeys) {
            guard let windowID else { return fixedRect }
            return Self.windowFrame(windowID) ?? fixedRect
        }
        tracker.start()
        self.tracker = tracker
    }

    public func pause() { clock.pause() }
    public func resume() { clock.resume() }

    /// 停止并保存工程。
    public func stop(defaultExport: ExportSettings = ExportSettings(), defaultEdits: EditState = EditState()) async throws -> Project {
        let input = tracker?.stop()
        tracker = nil
        let duration: Double
        do {
            duration = try await recorder.stop()
        } catch {
            try? FileManager.default.removeItem(at: bundle.url)
            throw error
        }
        guard let info = recorder.info else { throw RecorderError.noFrames }

        if let input {
            try bundle.save(input.tracks)
            for (id, png) in input.cursorPNGs { try bundle.saveCursorImage(id: id, png: png) }
        }
        let title: String
        let stamp = startedAt.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
        switch info.kind {
        case .window: title = [info.appName, info.windowTitle].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
        case .display: title = "全屏 \(stamp)"
        default: title = "区域 \(stamp)"
        }
        let project = Project(id: UUID(uuidString: bundle.url.deletingPathExtension().lastPathComponent) ?? UUID(),
                              title: title.isEmpty ? "录制 \(stamp)" : title, createdAt: startedAt, duration: duration,
                              pixelWidth: info.pixelWidth, pixelHeight: info.pixelHeight,
                              source: CaptureSource(kind: info.kind, rect: Rect(info.rect), scale: info.scale,
                                                    displayID: info.displayID, windowTitle: info.windowTitle, appName: info.appName),
                              hasCursorTrack: input != nil,
                              hasKeyTrack: !(input?.tracks.keys.isEmpty ?? true),
                              edits: defaultEdits, export: defaultExport)
        try bundle.save(project)
        if let inputs = try? await Exporter.Inputs.load(bundle),
           let thumb = try? await Exporter.thumbnail(inputs, project: project) {
            try? bundle.saveThumbnail(thumb)
        }
        return project
    }

    public func cancel() async {
        _ = tracker?.stop()
        tracker = nil
        await recorder.cancel()
        try? FileManager.default.removeItem(at: bundle.url)
    }

    /// 窗口当前位置（全局点坐标，左上角原点）。
    static func windowFrame(_ id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let bounds = list.first?[kCGWindowBounds as String] as? [String: Any],
              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
        return rect
    }
}
