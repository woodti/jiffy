import Foundation

/// 按顺序提供 RGBA 帧（非预乘，alpha 忽略）。编码器会读两遍。
public protocol FrameProvider: Sendable {
    var width: Int { get }
    var height: Int { get }
    var count: Int { get }
    func duration(at index: Int) -> Double
    func rgba(at index: Int) throws -> [UInt8]
}

/// 内存里的帧，测试和小素材用。
public struct MemoryFrames: FrameProvider {
    public let width: Int
    public let height: Int
    public let frames: [[UInt8]]
    public let durations: [Double]

    public init(width: Int, height: Int, frames: [[UInt8]], durations: [Double]) {
        self.width = width; self.height = height; self.frames = frames; self.durations = durations
    }

    public var count: Int { frames.count }
    public func duration(at index: Int) -> Double { durations[index] }
    public func rgba(at index: Int) throws -> [UInt8] { frames[index] }
}

public struct GIFOptions: Sendable, Equatable {
    /// 0–1。影响抖动强度、颜色数和「算没变」的容差。
    public var quality: Double
    /// 0 = 无限循环。
    public var loopCount: Int
    /// true：所有帧共用一个调色板（屏幕录制更稳、不闪）；false：每帧单独调色板（视频素材更好看）。
    public var globalPalette: Bool

    public init(quality: Double = 0.8, loopCount: Int = 0, globalPalette: Bool = true) {
        self.quality = quality; self.loopCount = loopCount; self.globalPalette = globalPalette
    }

    var tolerance: Int { quality >= 0.95 ? 0 : Int(((1 - quality) * 10).rounded()) }
    var ditherStrength: Float { quality < 0.35 ? 0 : Float(0.45 + (quality - 0.35) * 0.75) }
    var maxColors: Int { quality >= 0.6 ? 255 : max(32, Int(64 + quality * 300)) }
}

public enum GIFError: Error, LocalizedError {
    case noFrames
    case badFrame(Int)

    public var errorDescription: String? {
        switch self {
        case .noFrames: "没有可导出的画面"
        case .badFrame(let i): "第 \(i + 1) 帧数据不完整"
        }
    }
}

/// 自研 GIF 编码器：帧间差分 + 去重 + 感知加权量化 + 平坦区不抖动 + 并行 LZW。
public enum GIFEncoder {
    struct Plan {
        var index: Int
        var rect: (x: Int, y: Int, w: Int, h: Int)
        var duration: Double
    }

    struct Patch: Sendable {
        var x: Int, y: Int, w: Int, h: Int
        var rgb: [UInt8]
        var changed: [Bool]
        var hasUnchanged: Bool
    }

    struct EncodedFrame: Sendable {
        var x: Int, y: Int, w: Int, h: Int
        var localPalette: [PaletteColor]?
        var transparentIndex: Int?
        var minCodeSize: Int
        var data: [UInt8]
    }

    public static func encode(_ provider: FrameProvider, options: GIFOptions = GIFOptions(),
                              progress: (@Sendable (Double) -> Void)? = nil) async throws -> Data {
        let w = provider.width, h = provider.height
        guard provider.count > 0, w > 0, h > 0 else { throw GIFError.noFrames }
        let tol = options.tolerance

        // 第一遍：找出每帧变化区域、合并重复帧、统计颜色
        var ref = [UInt8](repeating: 0, count: w * h * 3)
        var histogram = ColorHistogram()
        var plans: [Plan] = []
        for i in 0..<provider.count {
            try Task.checkCancellation()
            let frame = try provider.rgba(at: i)
            guard frame.count >= w * h * 4 else { throw GIFError.badFrame(i) }
            let d = provider.duration(at: i)
            let first = plans.isEmpty
            let changedRect: (x: Int, y: Int, w: Int, h: Int)?
            if options.globalPalette {
                changedRect = withUnsafeMutablePointer(to: &histogram) { hp in
                    diff(frame: frame, ref: &ref, width: w, height: h, tolerance: tol, first: first, histogram: hp)
                }
            } else {
                changedRect = diff(frame: frame, ref: &ref, width: w, height: h, tolerance: tol, first: first, histogram: nil)
            }
            if let r = changedRect {
                plans.append(Plan(index: i, rect: r, duration: d))
            } else if !plans.isEmpty {
                plans[plans.count - 1].duration += d
            }
            progress?(Double(i + 1) / Double(provider.count) * 0.35)
        }

        let globalPalette: [PaletteColor]? = options.globalPalette
            ? Quantizer.palette(from: histogram, maxColors: options.maxColors) : nil

        // 第二遍：重放差分得到补丁，分批并行量化 + LZW
        ref = [UInt8](repeating: 0, count: w * h * 3)
        var encoded: [EncodedFrame] = []
        encoded.reserveCapacity(plans.count)
        let batchSize = max(2, ProcessInfo.processInfo.activeProcessorCount * 2)
        var planCursor = 0
        while planCursor < plans.count {
            try Task.checkCancellation()
            let batchPlans = plans[planCursor..<min(plans.count, planCursor + batchSize)]
            var patches: [Patch] = []
            for (k, plan) in batchPlans.enumerated() {
                let frame = try provider.rgba(at: plan.index)
                patches.append(makePatch(frame: frame, ref: &ref, width: w, rect: plan.rect, tolerance: tol,
                                         first: planCursor + k == 0))
            }
            let results = try await withThrowingTaskGroup(of: (Int, EncodedFrame).self) { group in
                for (k, patch) in patches.enumerated() {
                    group.addTask {
                        (k, encodePatch(patch, globalPalette: globalPalette, options: options))
                    }
                }
                var out = [EncodedFrame?](repeating: nil, count: patches.count)
                for try await (k, e) in group { out[k] = e }
                return out.compactMap { $0 }
            }
            encoded.append(contentsOf: results)
            planCursor += batchPlans.count
            progress?(0.35 + Double(planCursor) / Double(plans.count) * 0.65)
        }

        return write(width: w, height: h, frames: encoded, durations: plans.map(\.duration),
                     globalPalette: globalPalette, loopCount: options.loopCount)
    }

    // MARK: - 差分

    /// 比较当前帧和参考画面，返回变化区域；更新参考画面，并把变化像素计入直方图。第一帧整帧。
    static func diff(frame: [UInt8], ref: inout [UInt8], width w: Int, height h: Int, tolerance: Int, first: Bool,
                     histogram: UnsafeMutablePointer<ColorHistogram>?) -> (x: Int, y: Int, w: Int, h: Int)? {
        var minX = w, minY = h, maxX = -1, maxY = -1
        // 画面大时稀疏采样颜色，统计结果按权重补回
        let stride = w * h > 600_000 ? 4 : (w * h > 150_000 ? 2 : 1)
        var n = 0
        frame.withUnsafeBufferPointer { f in
            ref.withUnsafeMutableBufferPointer { r in
                for y in 0..<h {
                    var row = y * w
                    for x in 0..<w {
                        let fi = row * 4, ri = row * 3
                        let fr = f[fi], fg = f[fi + 1], fb = f[fi + 2]
                        let changed: Bool
                        if first {
                            changed = true
                        } else {
                            let dr = abs(Int(fr) - Int(r[ri])), dg = abs(Int(fg) - Int(r[ri + 1])), db = abs(Int(fb) - Int(r[ri + 2]))
                            changed = max(dr, dg, db) > tolerance
                        }
                        if changed {
                            r[ri] = fr; r[ri + 1] = fg; r[ri + 2] = fb
                            if x < minX { minX = x }
                            if x > maxX { maxX = x }
                            if y < minY { minY = y }
                            if y > maxY { maxY = y }
                            if let histogram {
                                n += 1
                                if n % stride == 0 { histogram.pointee.add(fr, fg, fb, weight: UInt32(stride)) }
                            }
                        }
                        row += 1
                    }
                }
            }
        }
        guard maxX >= 0 else { return nil }
        return (minX, minY, maxX - minX + 1, maxY - minY + 1)
    }

    /// 重放差分，取出变化区域内的像素和「是否变化」掩码。
    static func makePatch(frame: [UInt8], ref: inout [UInt8], width w: Int,
                          rect: (x: Int, y: Int, w: Int, h: Int), tolerance: Int, first: Bool) -> Patch {
        var rgb = [UInt8](repeating: 0, count: rect.w * rect.h * 3)
        var changed = [Bool](repeating: false, count: rect.w * rect.h)
        var hasUnchanged = false
        for yy in 0..<rect.h {
            for xx in 0..<rect.w {
                let i = (rect.y + yy) * w + (rect.x + xx)
                let fi = i * 4, ri = i * 3, pi = yy * rect.w + xx
                let fr = frame[fi], fg = frame[fi + 1], fb = frame[fi + 2]
                let isChanged = first || max(abs(Int(fr) - Int(ref[ri])), abs(Int(fg) - Int(ref[ri + 1])), abs(Int(fb) - Int(ref[ri + 2]))) > tolerance
                if isChanged {
                    ref[ri] = fr; ref[ri + 1] = fg; ref[ri + 2] = fb
                    changed[pi] = true
                    rgb[pi * 3] = fr; rgb[pi * 3 + 1] = fg; rgb[pi * 3 + 2] = fb
                } else {
                    hasUnchanged = true
                }
            }
        }
        return Patch(x: rect.x, y: rect.y, w: rect.w, h: rect.h, rgb: rgb, changed: changed, hasUnchanged: hasUnchanged)
    }

    // MARK: - 量化 + 抖动 + LZW

    /// 小型直接映射缓存：精确颜色 → (索引, 误差)。屏幕内容颜色少，命中率很高。
    struct ExactCache {
        var keys = [UInt32](repeating: .max, count: 8192)
        var indices = [Int16](repeating: 0, count: 8192)
        var dists = [Float](repeating: 0, count: 8192)
    }

    static func encodePatch(_ patch: Patch, globalPalette: [PaletteColor]?, options: GIFOptions) -> EncodedFrame {
        let palette: [PaletteColor]
        if let globalPalette {
            palette = globalPalette
        } else {
            var hist = ColorHistogram()
            for i in 0..<patch.changed.count where patch.changed[i] {
                hist.add(patch.rgb[i * 3], patch.rgb[i * 3 + 1], patch.rgb[i * 3 + 2])
            }
            palette = Quantizer.palette(from: hist, maxColors: options.maxColors)
        }
        let transparentIndex = palette.count // 调色板最多 255 色，透明用下一个索引
        var mapper = PaletteMapper(palette: palette)
        var exact = ExactCache()
        let strength = options.ditherStrength
        // 纯色阈值：和调色板颜色足够接近就直接用，不抖动（加权平方距离）
        let flatThreshold: Float = options.quality >= 0.9 ? 30 : 80

        let w = patch.w, h = patch.h
        var indices = [UInt8](repeating: UInt8(transparentIndex), count: w * h)
        var errCur = [Float](repeating: 0, count: (w + 2) * 3)
        var errNext = [Float](repeating: 0, count: (w + 2) * 3)

        for y in 0..<h {
            for i in 0..<errNext.count { errNext[i] = 0 }
            for x in 0..<w {
                let pi = y * w + x
                guard patch.changed[pi] else { continue }
                let r = patch.rgb[pi * 3], g = patch.rgb[pi * 3 + 1], b = patch.rgb[pi * 3 + 2]
                let key = (UInt32(r) << 16) | (UInt32(g) << 8) | UInt32(b)
                let slot = Int((key &* 2654435761) >> 19) & 8191
                let exactIndex: Int, exactDist: Float
                if exact.keys[slot] == key {
                    exactIndex = Int(exact.indices[slot]); exactDist = exact.dists[slot]
                } else {
                    (exactIndex, exactDist) = mapper.exactNearest(r, g, b)
                    exact.keys[slot] = key; exact.indices[slot] = Int16(exactIndex); exact.dists[slot] = exactDist
                }
                if strength == 0 || exactDist <= flatThreshold {
                    indices[pi] = UInt8(exactIndex)
                    continue
                }
                let e = (x + 1) * 3
                let vr = Float(r) + errCur[e] * strength
                let vg = Float(g) + errCur[e + 1] * strength
                let vb = Float(b) + errCur[e + 2] * strength
                let idx = mapper.nearest(vr, vg, vb)
                indices[pi] = UInt8(idx)
                let c = palette[idx]
                // 误差限幅，避免拖尾
                let er = max(-48, min(48, vr - Float(c.r)))
                let eg = max(-48, min(48, vg - Float(c.g)))
                let eb = max(-48, min(48, vb - Float(c.b)))
                errCur[e + 3] += er * 7 / 16; errCur[e + 4] += eg * 7 / 16; errCur[e + 5] += eb * 7 / 16
                errNext[e - 3] += er * 3 / 16; errNext[e - 2] += eg * 3 / 16; errNext[e - 1] += eb * 3 / 16
                errNext[e] += er * 5 / 16; errNext[e + 1] += eg * 5 / 16; errNext[e + 2] += eb * 5 / 16
                errNext[e + 3] += er / 16; errNext[e + 4] += eg / 16; errNext[e + 5] += eb / 16
            }
            swap(&errCur, &errNext)
        }

        var bits = 1
        while (1 << bits) < palette.count + 1 { bits += 1 }
        let minCodeSize = max(2, bits)
        let data = LZW.encode(indices, minCodeSize: minCodeSize)
        return EncodedFrame(x: patch.x, y: patch.y, w: w, h: h,
                            localPalette: globalPalette == nil ? palette : nil,
                            transparentIndex: patch.hasUnchanged || globalPalette != nil ? transparentIndex : nil,
                            minCodeSize: minCodeSize, data: data)
    }

    // MARK: - 写文件

    static func write(width: Int, height: Int, frames: [EncodedFrame], durations: [Double],
                      globalPalette: [PaletteColor]?, loopCount: Int) -> Data {
        var out = Data()
        out.reserveCapacity(frames.reduce(0) { $0 + $1.data.count + 64 } + 1024)
        func u16(_ v: Int) { out.append(UInt8(v & 0xFF)); out.append(UInt8((v >> 8) & 0xFF)) }
        func colorTable(_ palette: [PaletteColor]) -> (bits: Int, bytes: [UInt8]) {
            var bits = 1
            while (1 << bits) < palette.count + 1 { bits += 1 }
            var bytes = [UInt8](repeating: 0, count: (1 << bits) * 3)
            for (i, c) in palette.enumerated() { bytes[i * 3] = c.r; bytes[i * 3 + 1] = c.g; bytes[i * 3 + 2] = c.b }
            return (bits, bytes)
        }

        out.append(contentsOf: Array("GIF89a".utf8))
        u16(width); u16(height)
        if let globalPalette {
            let t = colorTable(globalPalette)
            out.append(0x80 | 0x70 | UInt8(t.bits - 1))
            out.append(0); out.append(0)
            out.append(contentsOf: t.bytes)
        } else {
            out.append(0x70); out.append(0); out.append(0)
        }
        // NETSCAPE2.0 循环扩展
        out.append(contentsOf: [0x21, 0xFF, 0x0B])
        out.append(contentsOf: Array("NETSCAPE2.0".utf8))
        out.append(contentsOf: [0x03, 0x01])
        u16(loopCount)
        out.append(0)

        // 时长按百分之一秒累计取整，避免长时间漂移；浏览器会把 < 2 的当成 10，所以至少 2
        var elapsed = 0.0
        var written = 0
        for (i, f) in frames.enumerated() {
            elapsed += durations[i]
            let target = Int((elapsed * 100).rounded())
            let delay = max(2, target - written)
            written += delay

            out.append(contentsOf: [0x21, 0xF9, 0x04])
            out.append(UInt8(1 << 2) | (f.transparentIndex != nil ? 1 : 0)) // 处置方式 1：保留
            u16(delay)
            out.append(UInt8(f.transparentIndex ?? 0))
            out.append(0)

            out.append(0x2C)
            u16(f.x); u16(f.y); u16(f.w); u16(f.h)
            if let local = f.localPalette {
                let t = colorTable(local)
                out.append(0x80 | UInt8(t.bits - 1))
                out.append(contentsOf: t.bytes)
            } else {
                out.append(0)
            }
            out.append(UInt8(f.minCodeSize))
            var p = 0
            while p < f.data.count {
                let n = min(255, f.data.count - p)
                out.append(UInt8(n))
                out.append(contentsOf: f.data[p..<(p + n)])
                p += n
            }
            out.append(0)
        }
        out.append(0x3B)
        return out
    }
}
