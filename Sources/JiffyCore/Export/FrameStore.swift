import Foundation
import CoreGraphics

/// 合成好的帧存在临时文件里（原始 RGBA），按任意顺序读取，内存占用恒定。
/// 倒放、来回循环都靠 `order` 重排，不用重复解码视频。
public final class FrameStore: FrameProvider, @unchecked Sendable {
    public let width: Int
    public let height: Int
    /// 输出顺序：第 i 帧取存储里的第 order[i] 帧。
    public let order: [Int]
    public let durations: [Double]
    let fileURL: URL
    let handle: FileHandle
    let lock = NSLock()
    var frameBytes: Int { width * height * 4 }

    init(width: Int, height: Int, fileURL: URL, order: [Int], durations: [Double]) throws {
        self.width = width; self.height = height; self.fileURL = fileURL
        self.order = order; self.durations = durations
        self.handle = try FileHandle(forReadingFrom: fileURL)
    }

    deinit {
        try? handle.close()
        try? FileManager.default.removeItem(at: fileURL)
    }

    public var count: Int { order.count }
    public var totalDuration: Double { durations.reduce(0, +) }
    public func duration(at index: Int) -> Double { durations[index] }

    public func rgba(at index: Int) throws -> [UInt8] {
        lock.lock(); defer { lock.unlock() }
        try handle.seek(toOffset: UInt64(order[index]) * UInt64(frameBytes))
        guard let data = try handle.read(upToCount: frameBytes), data.count == frameBytes else { throw GIFError.badFrame(index) }
        return [UInt8](data)
    }

    public func image(at index: Int) throws -> CGImage? {
        let bytes = try rgba(at: index)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// 顺序写入器。
    final class Writer {
        let url: URL
        let handle: FileHandle
        var count = 0

        init() throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("jiffy-frames-\(UUID().uuidString).raw")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            handle = try FileHandle(forWritingTo: url)
        }

        func append(_ bytes: [UInt8]) throws {
            try bytes.withUnsafeBytes { try handle.write(contentsOf: $0) }
            count += 1
        }

        func close() throws { try handle.close() }
    }
}
