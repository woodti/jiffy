import XCTest
import ImageIO
import CoreGraphics
@testable import JiffyCore

/// 用 ImageIO 解码我们写的 GIF，逐像素对比。
func decodeGIF(_ data: Data) throws -> (frames: [[UInt8]], delays: [Double], width: Int, height: Int, loop: Int?) {
    let src = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    var frames: [[UInt8]] = []
    var delays: [Double] = []
    var w = 0, h = 0
    for i in 0..<CGImageSourceGetCount(src) {
        let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, i, nil))
        w = img.width; h = img.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        frames.append(buf)
        let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
        let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        delays.append((gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? 0)
    }
    let fileProps = CGImageSourceCopyProperties(src, nil) as? [CFString: Any]
    let loop = (fileProps?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFLoopCount] as? Int
    return (frames, delays, w, h, loop)
}

func solidFrame(_ w: Int, _ h: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) -> [UInt8] {
    var f = [UInt8](repeating: 255, count: w * h * 4)
    for i in 0..<(w * h) { f[i * 4] = r; f[i * 4 + 1] = g; f[i * 4 + 2] = b }
    return f
}

final class GIFEncoderTests: XCTestCase {
    func testLZWRoundTripWithNoiseForcesDictionaryResets() async throws {
        // 随机噪声会让字典很快填满，覆盖「清码重置」路径；颜色 ≤ 255 时应完全无损
        let w = 300, h = 200
        var rng = SystemRandomNumberGenerator()
        var palette: [(UInt8, UInt8, UInt8)] = []
        for i in 0..<200 { palette.append((UInt8(i), UInt8(255 - i), UInt8((i * 37) % 256))) }
        var frame = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            let c = palette[Int.random(in: 0..<palette.count, using: &rng)]
            frame[i * 4] = c.0; frame[i * 4 + 1] = c.1; frame[i * 4 + 2] = c.2
        }
        let data = try await GIFEncoder.encode(MemoryFrames(width: w, height: h, frames: [frame], durations: [0.1]),
                                               options: GIFOptions(quality: 1, globalPalette: true))
        let decoded = try decodeGIF(data)
        XCTAssertEqual(decoded.width, w)
        XCTAssertEqual(decoded.frames.count, 1)
        var mismatches = 0
        for i in 0..<(w * h) where decoded.frames[0][i * 4] != frame[i * 4] || decoded.frames[0][i * 4 + 1] != frame[i * 4 + 1] {
            mismatches += 1
        }
        XCTAssertEqual(mismatches, 0)
    }

    func testFrameDiffAndDuplicateMerge() async throws {
        let w = 64, h = 48
        let white = solidFrame(w, h, 255, 255, 255)
        var withBox = white
        for y in 10..<20 { for x in 5..<15 { let i = (y * w + x) * 4; withBox[i] = 0; withBox[i + 1] = 0; withBox[i + 2] = 0 } }
        // 白、白（重复）、带黑块、带黑块（重复）
        let frames = MemoryFrames(width: w, height: h, frames: [white, white, withBox, withBox], durations: [0.1, 0.1, 0.1, 0.2])
        let data = try await GIFEncoder.encode(frames, options: GIFOptions(quality: 1))
        let decoded = try decodeGIF(data)
        XCTAssertEqual(decoded.frames.count, 2, "重复帧应合并")
        XCTAssertEqual(decoded.delays[0], 0.2, accuracy: 0.001)
        XCTAssertEqual(decoded.delays[1], 0.3, accuracy: 0.001)
        XCTAssertEqual(decoded.loop, 0)
        // 第二帧解码后：黑块是黑的，其他地方保持白（透明像素正确叠加）
        let f = decoded.frames[1]
        XCTAssertEqual(f[(15 * w + 10) * 4], 0)
        XCTAssertEqual(f[(30 * w + 40) * 4], 255)
        XCTAssertEqual(f[(0 * w + 0) * 4 + 1], 255)
    }

    func testGradientQualityIsCloseToSource() async throws {
        let w = 256, h = 64
        var frame = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4
            frame[i] = UInt8(x); frame[i + 1] = UInt8((x + y * 2) % 256); frame[i + 2] = UInt8(255 - x)
        } }
        for global in [true, false] {
            let data = try await GIFEncoder.encode(MemoryFrames(width: w, height: h, frames: [frame], durations: [0.1]),
                                                   options: GIFOptions(quality: 0.9, globalPalette: global))
            let d = try decodeGIF(data).frames[0]
            var total = 0.0
            for i in 0..<(w * h) {
                for c in 0..<3 { total += abs(Double(d[i * 4 + c]) - Double(frame[i * 4 + c])) }
            }
            let mean = total / Double(w * h * 3)
            XCTAssertLessThan(mean, 6, "平均每通道误差应很小（global=\(global)）")
        }
    }

    func testFlatColorsStayExact() async throws {
        // 白底黑字这类纯色区域不能被抖动成噪点
        let w = 120, h = 40
        var frame = solidFrame(w, h, 255, 255, 255)
        for y in 10..<30 { for x in 10..<110 where (x / 3) % 2 == 0 {
            let i = (y * w + x) * 4; frame[i] = 28; frame[i + 1] = 28; frame[i + 2] = 30
        } }
        // 加一段渐变让调色板必须取舍
        for y in 0..<5 { for x in 0..<w { let i = (y * w + x) * 4; frame[i] = UInt8(x * 2); frame[i + 1] = 100; frame[i + 2] = UInt8(200 - x) } }
        let data = try await GIFEncoder.encode(MemoryFrames(width: w, height: h, frames: [frame], durations: [0.1]),
                                               options: GIFOptions(quality: 0.8))
        let d = try decodeGIF(data).frames[0]
        XCTAssertEqual(d[(35 * w + 60) * 4], 255)
        XCTAssertEqual(d[(20 * w + 12) * 4], 28)
        XCTAssertEqual(d[(20 * w + 15) * 4], 255)
    }

    func testDelayRoundingDoesNotDrift() async throws {
        let w = 8, h = 8
        var frames: [[UInt8]] = []
        for i in 0..<30 { frames.append(solidFrame(w, h, UInt8(i * 8), 0, 0)) }
        let data = try await GIFEncoder.encode(MemoryFrames(width: w, height: h, frames: frames, durations: Array(repeating: 1.0 / 15, count: 30)))
        let decoded = try decodeGIF(data)
        XCTAssertEqual(decoded.delays.reduce(0, +), 2.0, accuracy: 0.011)
    }

    func testSmallerThanImageIOOnScreenLikeContent() async throws {
        // 模拟屏幕录制：大面积静止，只有一小块在动
        let w = 320, h = 200
        var base = solidFrame(w, h, 246, 246, 246)
        for y in 0..<24 { for x in 0..<w { let i = (y * w + x) * 4; base[i] = 220; base[i + 1] = 222; base[i + 2] = 226 } }
        var frames: [[UInt8]] = []
        for k in 0..<20 {
            var f = base
            for y in 80..<100 { for x in (20 + k * 10)..<(40 + k * 10) { let i = (y * w + x) * 4; f[i] = 0; f[i + 1] = 122; f[i + 2] = 255 } }
            frames.append(f)
        }
        let durations = Array(repeating: 0.1, count: frames.count)
        let ours = try await GIFEncoder.encode(MemoryFrames(width: w, height: h, frames: frames, durations: durations))

        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, "com.compuserve.gif" as CFString, frames.count, nil)!
        for f in frames {
            var buf = f
            let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        XCTAssertLessThanOrEqual(ours.count, out.length, "不应比 ImageIO 大（ours=\(ours.count) imageio=\(out.length)）")
    }
}
