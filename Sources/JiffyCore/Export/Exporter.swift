import Foundation
import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public typealias ProgressHandler = @Sendable (Double) -> Void

/// GIF 导出结果：实际用到的设置（目标大小可能把尺寸、帧率调低了）。
public struct GIFResult: Sendable {
    public var data: Data
    public var settings: ExportSettings
    public var width: Int
    public var height: Int
    public var frameCount: Int
    /// 有目标大小但没能压到上限以内。
    public var exceedsTarget: Bool
}

/// 导出管线：读视频 → 按时间线取帧 → 合成指针 / 点击 / 按键 → 编码。
public enum Exporter {
    /// 渲染所需的输入（加载一次，可多次导出）。
    public struct Inputs: Sendable {
        public let bundle: ProjectBundle
        public let video: VideoSource
        public let tracks: InputTracks?
        public let cursorImages: [String: CGImage]

        public static func load(_ bundle: ProjectBundle) async throws -> Inputs {
            let video = try await VideoSource.load(bundle.videoURL)
            return Inputs(bundle: bundle, video: video, tracks: bundle.loadTracks(), cursorImages: bundle.loadCursorImages())
        }
    }

    /// 按工程的编辑和导出设置生成输出帧列表。
    public static func outputFrames(_ inputs: Inputs, project: Project, export: ExportSettings) -> [OutputFrame] {
        Timeline.frames(duration: inputs.video.duration, frameTimes: inputs.video.frameTimes,
                        activityTimes: inputs.tracks?.activityTimes ?? [], edits: project.edits, fps: export.fps)
    }

    /// 合成所有帧到临时存储。
    public static func render(_ inputs: Inputs, project: Project, export: ExportSettings,
                              size: (width: Int, height: Int)? = nil, progress: ProgressHandler? = nil) async throws -> FrameStore {
        let frames = outputFrames(inputs, project: project, export: export)
        guard !frames.isEmpty else { throw GIFError.noFrames }
        let out = size ?? project.outputSize(for: export)
        var pointSize = project.pointSize
        if project.source.kind == .video { pointSize = CGSize(width: inputs.video.pixelWidth, height: inputs.video.pixelHeight) }
        let spec = RenderSpec(width: out.width, height: out.height, pointSize: pointSize,
                              cursor: project.edits.cursor, showKeys: project.edits.keys && project.hasKeyTrack)
        let compositor = Compositor(spec: spec, tracks: project.hasCursorTrack ? inputs.tracks : nil, cursorImages: inputs.cursorImages)

        // 每个不同的源时刻只渲染一次，按时间递增顺序读视频
        let uniqueTimes = Array(Set(frames.map(\.sourceTime))).sorted()
        var slot: [Double: Int] = [:]
        for (i, t) in uniqueTimes.enumerated() { slot[t] = i }

        let writer = try FrameStore.Writer()
        let reader = try inputs.video.makeReader()
        for (i, t) in uniqueTimes.enumerated() {
            try Task.checkCancellation()
            let img = reader.image(at: t)
            try writer.append(compositor.renderRGBA(source: img, time: t))
            progress?(Double(i + 1) / Double(uniqueTimes.count))
        }
        try writer.close()
        return try FrameStore(width: out.width, height: out.height, fileURL: writer.url,
                              order: frames.map { slot[$0.sourceTime]! }, durations: frames.map(\.duration))
    }

    // MARK: - GIF

    /// 导出 GIF；设了目标大小时自动降帧率 / 尺寸 / 画质直到不超上限。
    public static func gif(_ inputs: Inputs, project: Project, export: ExportSettings? = nil,
                           progress: ProgressHandler? = nil) async throws -> GIFResult {
        var settings = export ?? project.export
        let globalPalette = project.source.kind != .video
        var best: GIFResult?
        let maxAttempts = settings.maxBytes == nil ? 1 : 7
        for attempt in 0..<maxAttempts {
            try Task.checkCancellation()
            let base = Double(attempt) / Double(maxAttempts)
            let span = 1.0 / Double(maxAttempts)
            let store = try await render(inputs, project: project, export: settings) { p in progress?(base + p * span * 0.4) }
            let data = try await GIFEncoder.encode(store, options: GIFOptions(quality: settings.quality, loopCount: settings.loopCount,
                                                                              globalPalette: globalPalette)) { p in
                progress?(base + span * (0.4 + p * 0.6))
            }
            let result = GIFResult(data: data, settings: settings, width: store.width, height: store.height,
                                   frameCount: store.count, exceedsTarget: false)
            guard let maxBytes = settings.maxBytes, data.count > maxBytes else { progress?(1); return result }
            best = result
            // 先降帧率，再按面积比例缩小尺寸，最后降画质
            let ratio = Double(maxBytes) / Double(data.count)
            if settings.fps > 12 {
                settings.fps = max(10, Int((Double(settings.fps) * max(0.6, ratio + 0.1)).rounded()))
                if ratio > 0.75 { continue }
            }
            settings.sizeScale *= max(0.35, ratio.squareRoot() * 0.93)
            if settings.quality > 0.5 { settings.quality = max(0.5, settings.quality - 0.1) }
        }
        progress?(1)
        var r = best!
        r.exceedsTarget = true
        return r
    }

    // MARK: - MP4

    public static func mp4(_ inputs: Inputs, project: Project, export: ExportSettings? = nil, to url: URL,
                           progress: ProgressHandler? = nil) async throws {
        let settings = export ?? project.export
        var size = project.outputSize(for: settings)
        size = (size.width & ~1, size.height & ~1) // H.264 要求偶数
        let store = try await render(inputs, project: project, export: settings, size: size) { p in progress?(p * 0.5) }
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(1_000_000, size.width * size.height * 8),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width,
            kCVPixelBufferHeightKey as String: size.height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw VideoError.readerFailed(writer.error?.localizedDescription ?? "写入失败") }
        writer.startSession(atSourceTime: .zero)
        var t = 0.0
        for i in 0..<store.count {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard let pool = adaptor.pixelBufferPool else { break }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let pb else { continue }
            let rgba = try store.rgba(at: i)
            CVPixelBufferLockBaseAddress(pb, [])
            let dst = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
            let bpr = CVPixelBufferGetBytesPerRow(pb)
            for y in 0..<size.height {
                for x in 0..<size.width {
                    let s = (y * size.width + x) * 4, d = y * bpr + x * 4
                    dst[d] = rgba[s + 2]; dst[d + 1] = rgba[s + 1]; dst[d + 2] = rgba[s]; dst[d + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(seconds: t, preferredTimescale: 6000))
            t += store.duration(at: i)
            progress?(0.5 + Double(i + 1) / Double(store.count) * 0.5)
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: t, preferredTimescale: 6000))
        await writer.finishWriting()
        if writer.status != .completed { throw VideoError.readerFailed(writer.error?.localizedDescription ?? "写入失败") }
    }

    // MARK: - APNG

    public static func apng(_ inputs: Inputs, project: Project, export: ExportSettings? = nil, to url: URL,
                            progress: ProgressHandler? = nil) async throws {
        let settings = export ?? project.export
        let store = try await render(inputs, project: project, export: settings) { p in progress?(p * 0.6) }
        try? FileManager.default.removeItem(at: url)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, store.count, nil) else {
            throw VideoError.readerFailed("无法创建 APNG")
        }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: settings.loopCount]] as CFDictionary)
        for i in 0..<store.count {
            try Task.checkCancellation()
            guard let img = try store.image(at: i) else { continue }
            CGImageDestinationAddImage(dest, img, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: store.duration(at: i)]] as CFDictionary)
            progress?(0.6 + Double(i + 1) / Double(store.count) * 0.4)
        }
        guard CGImageDestinationFinalize(dest) else { throw VideoError.readerFailed("APNG 写入失败") }
    }

    // MARK: - 统一入口

    /// 按格式导出到文件，返回实际用到的设置（GIF 可能因目标大小而调整）。
    @discardableResult
    public static func export(_ inputs: Inputs, project: Project, export: ExportSettings? = nil, to url: URL,
                              progress: ProgressHandler? = nil) async throws -> ExportSettings {
        let settings = export ?? project.export
        switch settings.format {
        case .gif:
            let r = try await gif(inputs, project: project, export: settings, progress: progress)
            try r.data.write(to: url, options: .atomic)
            return r.settings
        case .mp4:
            try await mp4(inputs, project: project, export: settings, to: url, progress: progress)
        case .apng:
            try await apng(inputs, project: project, export: settings, to: url, progress: progress)
        }
        return settings
    }

    /// 预览帧：按输出效果合成，限制最长边，供编辑器循环播放。
    public static func previewFrames(_ inputs: Inputs, project: Project, maxDimension: Int = 720,
                                     progress: ProgressHandler? = nil) async throws -> [(image: CGImage, duration: Double, sourceTime: Double)] {
        var export = project.export
        let full = project.outputSize(for: export)
        let longest = max(full.width, full.height)
        if longest > maxDimension { export.sizeScale *= Double(maxDimension) / Double(longest) }
        let frames = outputFrames(inputs, project: project, export: export)
        let store = try await render(inputs, project: project, export: export, progress: progress)
        var cache: [Int: CGImage] = [:]
        var out: [(CGImage, Double, Double)] = []
        for i in 0..<store.count {
            let slotIndex = store.order[i]
            let img: CGImage
            if let c = cache[slotIndex] { img = c } else {
                guard let made = try store.image(at: i) else { continue }
                cache[slotIndex] = made
                img = made
            }
            out.append((img, store.duration(at: i), frames[i].sourceTime))
        }
        return out
    }

    /// 生成缩略图（取中间一帧）。
    public static func thumbnail(_ inputs: Inputs, project: Project, maxDimension: Int = 480) async throws -> CGImage? {
        var export = project.export
        let full = project.outputSize(for: export)
        let longest = max(full.width, full.height)
        if longest > maxDimension { export.sizeScale *= Double(maxDimension) / Double(longest) }
        let size = project.outputSize(for: export)
        var pointSize = project.pointSize
        if project.source.kind == .video { pointSize = CGSize(width: inputs.video.pixelWidth, height: inputs.video.pixelHeight) }
        let compositor = Compositor(spec: RenderSpec(width: size.width, height: size.height, pointSize: pointSize,
                                                     cursor: project.edits.cursor, showKeys: false),
                                    tracks: project.hasCursorTrack ? inputs.tracks : nil, cursorImages: inputs.cursorImages)
        let t = inputs.video.duration / 2
        let reader = try inputs.video.makeReader()
        return compositor.renderImage(source: reader.image(at: t), time: t)
    }
}
