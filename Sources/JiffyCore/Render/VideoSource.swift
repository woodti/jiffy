import Foundation
import AVFoundation
import CoreGraphics
import CoreVideo

public enum VideoError: Error, LocalizedError {
    case noVideoTrack
    case readerFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noVideoTrack: "文件里没有视频画面"
        case .readerFailed(let s): "读取视频失败：\(s)"
        }
    }
}

/// 源视频：时长、每帧时间戳、像素尺寸，以及顺序读取器。
public final class VideoSource: @unchecked Sendable {
    public let url: URL
    public let duration: Double
    /// 每个真实画面帧的时间（秒，从 0 起）。录屏是可变帧率，画面不变时没有帧。
    public let frameTimes: [Double]
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let nominalFrameRate: Double
    let asset: AVURLAsset
    let track: AVAssetTrack

    init(url: URL, asset: AVURLAsset, track: AVAssetTrack, duration: Double, frameTimes: [Double],
         pixelWidth: Int, pixelHeight: Int, nominalFrameRate: Double) {
        self.url = url; self.asset = asset; self.track = track; self.duration = duration
        self.frameTimes = frameTimes; self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
        self.nominalFrameRate = nominalFrameRate
    }

    public static func load(_ url: URL) async throws -> VideoSource {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw VideoError.noVideoTrack }
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let rotated = size.applying(transform)
        let duration = try await asset.load(.duration).seconds
        let fps = Double(try await track.load(.nominalFrameRate))

        let segments = try await track.load(.segments).filter { !$0.isEmpty }.map(\.timeMapping)

        // 不解码，只读时间戳
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw VideoError.readerFailed(reader.error?.localizedDescription ?? "") }
        var times: [Double] = []
        while let sb = output.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(sb) > 0 {
                // 不解码时拿到的是媒体时间，按编辑列表换算成播放时间
                let pts = CMSampleBufferGetPresentationTimeStamp(sb).seconds
                if segments.isEmpty { times.append(pts); continue }
                for m in segments {
                    let s0 = m.source.start.seconds, sd = m.source.duration.seconds
                    guard pts >= s0 - 0.0005, pts < s0 + sd else { continue }
                    let rate = sd > 0 ? m.target.duration.seconds / sd : 1
                    times.append(m.target.start.seconds + max(0, pts - s0) * rate)
                }
            }
        }
        times.sort()
        return VideoSource(url: url, asset: asset, track: track,
                           duration: duration.isFinite && duration > 0 ? duration : (times.last ?? 0),
                           frameTimes: times, pixelWidth: Int(abs(rotated.width).rounded()),
                           pixelHeight: Int(abs(rotated.height).rounded()), nominalFrameRate: fps)
    }

    public func makeReader() throws -> FrameReader {
        try FrameReader(asset: asset, track: track, firstFrameTime: frameTimes.first ?? 0)
    }
}

/// 按时间递增顺序取画面：返回不晚于 t 的最近一帧。
public final class FrameReader: @unchecked Sendable {
    let reader: AVAssetReader
    let output: AVAssetReaderTrackOutput
    var current: (t: Double, image: CGImage)?
    var next: (t: Double, image: CGImage)?
    var finished = false
    let firstFrameTime: Double

    init(asset: AVAsset, track: AVAssetTrack, firstFrameTime: Double) throws {
        self.firstFrameTime = firstFrameTime
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw VideoError.readerFailed(reader.error?.localizedDescription ?? "") }
        next = readOne()
    }

    func readOne() -> (Double, CGImage)? {
        while !finished {
            guard let sb = output.copyNextSampleBuffer() else { finished = true; return nil }
            let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
            // 第一个真实画面之前的是系统补的黑帧，跳过
            guard t >= firstFrameTime - 0.002 else { continue }
            guard let pb = CMSampleBufferGetImageBuffer(sb), let img = Self.image(from: pb) else { continue }
            return (t, img)
        }
        return nil
    }

    public func image(at t: Double) -> CGImage? {
        while let n = next, n.t <= t + 0.0005 {
            current = n
            next = readOne()
        }
        return current?.image ?? next?.image
    }

    static func image(from pb: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        let data = Data(bytes: base, count: bpr * h)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        // 按视频标注的色彩空间解释，否则暗部会偏亮
        let attachments = CVBufferCopyAttachments(pb, .shouldPropagate)
        let space = CVImageBufferGetColorSpace(pb)?.takeUnretainedValue()
            ?? attachments.flatMap { CVImageBufferCreateColorSpaceFromAttachments($0)?.takeRetainedValue() }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bpr, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
