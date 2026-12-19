import Foundation
import AVFoundation
import ScreenCaptureKit
import CoreGraphics
import JiffyCore

public enum RecordingTarget: Sendable, Equatable {
    /// 显示器上的一块区域；rect 为全局点坐标（左上角原点）。
    case region(displayID: CGDirectDisplayID, rect: CGRect)
    case window(windowID: CGWindowID)
    case display(displayID: CGDirectDisplayID)
}

public struct RecordingOptions: Sendable, Equatable {
    /// 采集帧率；导出时可以再降。
    public var fps: Int = 30
    /// 记录指针轨道（画面里不画指针，导出时再合成）。
    public var trackCursor: Bool = true
    public var recordKeys: Bool = false
    /// 不录进通知横幅。
    public var excludeNotifications: Bool = true

    public init() {}
}

/// 录制到的画面信息。
public struct CaptureInfo: Sendable {
    public var kind: CaptureSource.Kind
    /// 全局点坐标（左上角原点）。
    public var rect: CGRect
    public var scale: Double
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var displayID: CGDirectDisplayID?
    public var windowID: CGWindowID?
    public var windowTitle: String?
    public var appName: String?
}

public enum RecorderError: Error, LocalizedError {
    case permissionDenied
    case targetNotFound
    case noFrames
    case writer(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied: "没有屏幕录制权限。请在「系统设置 › 隐私与安全性 › 屏幕与系统录音」里允许吉菲动图。"
        case .targetNotFound: "找不到要录制的屏幕或窗口，它可能已经关闭。"
        case .noFrames: "没有录到画面。"
        case .writer(let s): "写入视频失败：\(s)"
        }
    }
}

/// ScreenCaptureKit → 近无损 HEVC（可变帧率：画面不变就不写帧）。
public final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public let clock: RecordingClock
    public private(set) var info: CaptureInfo?
    public var onStreamError: (@Sendable (Error) -> Void)?

    private let queue = DispatchQueue(label: "app.jiffy.capture", qos: .userInteractive)
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var lastPTS: Double = -1
    private var framesWritten = 0
    private var stopping = false

    public init(clock: RecordingClock) { self.clock = clock }

    public static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    public static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    public func start(target: RecordingTarget, options: RecordingOptions, outputURL: URL) async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw RecorderError.permissionDenied
        }
        let me = getpid()
        var excludedApps = content.applications.filter { $0.processID == me }
        if options.excludeNotifications {
            excludedApps += content.applications.filter { $0.bundleIdentifier == "com.apple.notificationcenterui" }
        }

        let config = SCStreamConfiguration()
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, options.fps)))
        config.showsCursor = !options.trackCursor
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.queueDepth = 6

        let filter: SCContentFilter
        var info: CaptureInfo
        var displayTarget: (id: CGDirectDisplayID, region: CGRect?)?
        switch target {
        case .region(let id, let rect): displayTarget = (id, rect)
        case .display(let id): displayTarget = (id, nil)
        case .window: displayTarget = nil
        }

        if let displayTarget {
            guard let display = content.displays.first(where: { $0.displayID == displayTarget.id }) else { throw RecorderError.targetNotFound }
            filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
            let scale = Double(filter.pointPixelScale)
            let r = (displayTarget.region?.intersection(display.frame) ?? display.frame).integral
            if displayTarget.region != nil {
                config.sourceRect = CGRect(x: r.minX - display.frame.minX, y: r.minY - display.frame.minY, width: r.width, height: r.height)
            }
            let pw = Int((r.width * scale).rounded()) & ~1, ph = Int((r.height * scale).rounded()) & ~1
            config.width = pw; config.height = ph
            info = CaptureInfo(kind: displayTarget.region == nil ? .display : .region,
                               rect: r, scale: scale, pixelWidth: pw, pixelHeight: ph, displayID: displayTarget.id)
        } else if case .window(let windowID) = target {
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else { throw RecorderError.targetNotFound }
            filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = Double(filter.pointPixelScale)
            let pw = Int((window.frame.width * scale).rounded()) & ~1, ph = Int((window.frame.height * scale).rounded()) & ~1
            config.width = pw; config.height = ph
            config.ignoreShadowsSingleWindow = true
            info = CaptureInfo(kind: .window, rect: window.frame, scale: scale, pixelWidth: pw, pixelHeight: ph,
                               windowID: windowID, windowTitle: window.title, appName: window.owningApplication?.applicationName)
        } else {
            throw RecorderError.targetNotFound
        }
        guard info.pixelWidth >= 2, info.pixelHeight >= 2 else { throw RecorderError.targetNotFound }
        self.info = info

        try setupWriter(url: outputURL, width: info.pixelWidth, height: info.pixelHeight, fps: options.fps)

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        self.stream = stream
        clock.begin()
        try await stream.startCapture()
    }

    private func setupWriter(url: URL, width: Int, height: Int, fps: Int) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        func makeInput(_ codec: AVVideoCodecType, _ props: [String: Any]) -> AVAssetWriterInput {
            let i = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: codec,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
                AVVideoCompressionPropertiesKey: props,
            ])
            i.expectsMediaDataInRealTime = true
            return i
        }
        // 近无损 HEVC；不支持时退回高码率 H.264
        var input = makeInput(.hevc, [
            AVVideoQualityKey: 0.95,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoAllowFrameReorderingKey: false,
        ])
        if !writer.canAdd(input) {
            input = makeInput(.h264, [AVVideoAverageBitRateKey: width * height * 12, AVVideoAllowFrameReorderingKey: false])
        }
        guard writer.canAdd(input) else { throw RecorderError.writer("不支持的视频尺寸 \(width)×\(height)") }
        writer.add(input)
        guard writer.startWriting() else { throw RecorderError.writer(writer.error?.localizedDescription ?? "") }
        writer.startSession(atSourceTime: .zero)
        self.writer = writer
        self.input = input
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !stopping, sb.isValid, let input, input.isReadyForMoreMediaData else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        let host = CMSampleBufferGetPresentationTimeStamp(sb).seconds
        guard var t = clock.convert(hostSeconds: host), t > lastPTS + 0.0005 else { return }
        // 第一帧钉在 0：否则开头的空档会被 AVFoundation 补成黑帧
        if framesWritten == 0 { t = 0 }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMTime(seconds: t, preferredTimescale: 600_000),
                                        decodeTimeStamp: .invalid)
        var retimed: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: 1,
                                              sampleTimingArray: &timing, sampleBufferOut: &retimed)
        guard let retimed, input.append(retimed) else { return }
        lastPTS = t
        framesWritten += 1
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStreamError?(error)
    }

    /// 停止并写完文件，返回时长。
    public func stop() async throws -> Double {
        if let stream { try? await stream.stopCapture() }
        stream = nil
        let end = clock.now()
        let (count, input, writer): (Int, AVAssetWriterInput?, AVAssetWriter?) = queue.sync {
            stopping = true
            return (framesWritten, self.input, self.writer)
        }
        guard let writer, let input else { throw RecorderError.noFrames }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: max(end, lastPTS + 0.001), preferredTimescale: 600_000))
        await writer.finishWriting()
        guard count > 0 else { throw RecorderError.noFrames }
        if writer.status != .completed { throw RecorderError.writer(writer.error?.localizedDescription ?? "") }
        return max(end, lastPTS)
    }

    /// 放弃录制（不写完文件）。
    public func cancel() async {
        if let stream { try? await stream.stopCapture() }
        stream = nil
        queue.sync { stopping = true }
        writer?.cancelWriting()
    }
}
