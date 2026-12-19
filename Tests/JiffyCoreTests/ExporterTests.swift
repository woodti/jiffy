import XCTest
import AVFoundation
import CoreGraphics
@testable import JiffyCore

/// 合成一段测试视频：浅灰背景，一个蓝色方块从左往右移动；中间 2 秒完全静止。
func makeTestVideo(at url: URL, width: Int = 320, height: Int = 200, seconds: Double = 4, fps: Int = 30, startAt: Double = 0) async throws {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    let n = Int(seconds * Double(fps))
    for i in 0..<n {
        let t = Double(i) / Double(fps)
        // 1–3 秒静止：可变帧率录屏不会有新帧，这里同样跳过
        if t > 1 && t < 3 { continue }
        if t < startAt { continue }
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
        CVPixelBufferLockBaseAddress(pb!, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb!), width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(pb!), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
        ctx.setFillColor(CGColor(gray: 0.95, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let x = CGFloat(t / seconds) * CGFloat(width - 40)
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 1)); ctx.fill(CGRect(x: x, y: 80, width: 40, height: 40))
        CVPixelBufferUnlockBaseAddress(pb!, [])
        adaptor.append(pb!, withPresentationTime: CMTime(seconds: t, preferredTimescale: 600))
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 600))
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed)
}

final class ExporterTests: XCTestCase {
    var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("jiffy-export-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    /// 模拟一次「录制」：区域 160×100 点，2 倍像素，带指针轨道。
    func makeRecording() async throws -> (ProjectBundle, Project) {
        let lib = Library(root: root)
        let b = try lib.newBundle()
        try await makeTestVideo(at: b.captureURL)
        var cursor: [CursorSample] = []
        for i in 0..<60 { cursor.append(CursorSample(t: Double(i) / 60, x: Double(i), y: 50)) }
        for i in 0..<60 { cursor.append(CursorSample(t: 3 + Double(i) / 60, x: 60 + Double(i), y: 50)) }
        try b.save(InputTracks(cursor: cursor, clicks: [ClickEvent(t: 0.5, x: 30, y: 50, button: 0)]))
        let p = Project(title: "测试录制", duration: 4, pixelWidth: 320, pixelHeight: 200,
                        source: CaptureSource(kind: .region, rect: Rect(x: 0, y: 0, width: 160, height: 100), scale: 2),
                        hasCursorTrack: true, hasKeyTrack: false)
        try b.save(p)
        return (b, p)
    }

    func testGIFExportWithIdleTrimAndCursor() async throws {
        let (b, p) = try await makeRecording()
        let inputs = try await Exporter.Inputs.load(b)
        XCTAssertEqual(inputs.video.duration, 4, accuracy: 0.05)
        XCTAssertLessThan(inputs.video.frameTimes.count, 120, "静止段不应有帧")

        let r = try await Exporter.gif(inputs, project: p)
        XCTAssertEqual(r.width, 160, "默认 1× 点尺寸")
        let decoded = try decodeGIF(r.data)
        XCTAssertEqual(decoded.width, 160)
        let total = decoded.delays.reduce(0, +)
        XCTAssertEqual(total, 1 + 0.4 + 1, accuracy: 0.15, "2 秒等待应压缩成 0.4 秒")

        var noIdle = p
        noIdle.edits.idleTrim = false
        let full = try decodeGIF(try await Exporter.gif(inputs, project: noIdle).data)
        XCTAssertEqual(full.delays.reduce(0, +), 4, accuracy: 0.1)
    }

    func testLateFirstFrameDoesNotProduceBlackFrame() async throws {
        let (b, p) = try await makeRecording()
        try await makeTestVideo(at: b.captureURL, startAt: 0.1)
        let inputs = try await Exporter.Inputs.load(b)
        XCTAssertGreaterThan(inputs.video.frameTimes.first ?? 0, 0.05)
        let first = try await Exporter.render(inputs, project: p, export: p.export).rgba(at: 0)
        XCTAssertGreaterThan(first[0], 200, "开头不应是黑帧")
    }

    func testTargetSizeIsRespected() async throws {
        let (b, p0) = try await makeRecording()
        var p = p0
        p.export.sizeScale = 2
        p.export.fps = 30
        p.edits.idleTrim = false
        let inputs = try await Exporter.Inputs.load(b)
        let big = try await Exporter.gif(inputs, project: p)
        p.export.maxBytes = big.data.count / 3
        let small = try await Exporter.gif(inputs, project: p)
        XCTAssertLessThanOrEqual(small.data.count, p.export.maxBytes!)
        XCTAssertFalse(small.exceedsTarget)
        XCTAssertTrue(small.settings.fps < 30 || small.settings.sizeScale < 2)
    }

    func testMP4AndAPNGExport() async throws {
        let (b, p) = try await makeRecording()
        let inputs = try await Exporter.Inputs.load(b)
        let mp4 = root.appendingPathComponent("out.mp4")
        try await Exporter.mp4(inputs, project: p, to: mp4)
        let asset = AVURLAsset(url: mp4)
        let d = try await asset.load(.duration).seconds
        XCTAssertGreaterThan(d, 2)
        let size = try await asset.loadTracks(withMediaType: .video).first!.load(.naturalSize)
        XCTAssertEqual(size.width, 160)

        let png = root.appendingPathComponent("out.png")
        try await Exporter.apng(inputs, project: p, to: png)
        let src = CGImageSourceCreateWithURL(png as CFURL, nil)!
        XCTAssertGreaterThan(CGImageSourceGetCount(src), 10)
    }

    func testReverseAndPingPongUseSameFrames() async throws {
        let (b, p0) = try await makeRecording()
        var p = p0
        p.edits.loop = .pingpong
        let inputs = try await Exporter.Inputs.load(b)
        let forward = try await Exporter.render(inputs, project: p0, export: p0.export)
        let ping = try await Exporter.render(inputs, project: p, export: p.export)
        XCTAssertEqual(ping.count, forward.count * 2 - 2)
        XCTAssertEqual(try ping.rgba(at: ping.count - 1), try forward.rgba(at: 1))
    }

    func testImportVideo() async throws {
        let src = root.appendingPathComponent("clip.mov")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try await makeTestVideo(at: src)
        let (bundle, project) = try await Importer.importVideo(src, into: Library(root: root.appendingPathComponent("lib")))
        XCTAssertEqual(project.source.kind, .video)
        XCTAssertFalse(project.edits.idleTrim)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.thumbnailURL.path))
        let inputs = try await Exporter.Inputs.load(bundle)
        let gif = try await Exporter.gif(inputs, project: project)
        XCTAssertEqual(try decodeGIF(gif.data).width, 320)
    }
}
