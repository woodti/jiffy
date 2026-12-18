import Foundation

/// 一个调色板颜色。
public struct PaletteColor: Sendable, Equatable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8) { self.r = r; self.g = g; self.b = b }
}

/// 6 位/通道的颜色直方图（262144 格），每格记录次数和颜色总和，算出的格内均值是精确的。
public struct ColorHistogram: Sendable {
    public static let bins = 1 << 18
    var counts: [UInt32]
    var sumR: [UInt64]
    var sumG: [UInt64]
    var sumB: [UInt64]
    public private(set) var total: UInt64 = 0

    public init() {
        counts = [UInt32](repeating: 0, count: Self.bins)
        sumR = [UInt64](repeating: 0, count: Self.bins)
        sumG = [UInt64](repeating: 0, count: Self.bins)
        sumB = [UInt64](repeating: 0, count: Self.bins)
    }

    @inline(__always) static func bin(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Int {
        (Int(r >> 2) << 12) | (Int(g >> 2) << 6) | Int(b >> 2)
    }

    @inline(__always) public mutating func add(_ r: UInt8, _ g: UInt8, _ b: UInt8, weight: UInt32 = 1) {
        let i = Self.bin(r, g, b)
        counts[i] &+= weight
        sumR[i] &+= UInt64(r) * UInt64(weight)
        sumG[i] &+= UInt64(g) * UInt64(weight)
        sumB[i] &+= UInt64(b) * UInt64(weight)
        total &+= UInt64(weight)
    }

    public var isEmpty: Bool { total == 0 }
}

/// 中位切分 + k-means 细化的调色板生成；按人眼敏感度加权（绿 > 蓝 > 红）。
public enum Quantizer {
    struct Entry {
        var r: Float
        var g: Float
        var b: Float
        var w: Float
    }

    static let wr: Float = 2, wg: Float = 4, wb: Float = 3

    @inline(__always) static func distance(_ r: Float, _ g: Float, _ b: Float, _ c: PaletteColor) -> Float {
        let dr = r - Float(c.r), dg = g - Float(c.g), db = b - Float(c.b)
        return wr * dr * dr + wg * dg * dg + wb * db * db
    }

    /// 从直方图生成至多 `maxColors` 个颜色。
    public static func palette(from histogram: ColorHistogram, maxColors: Int) -> [PaletteColor] {
        var entries: [Entry] = []
        entries.reserveCapacity(4096)
        for i in 0..<ColorHistogram.bins {
            let n = histogram.counts[i]
            guard n > 0 else { continue }
            let w = Float(n)
            entries.append(Entry(r: Float(histogram.sumR[i]) / w, g: Float(histogram.sumG[i]) / w, b: Float(histogram.sumB[i]) / w, w: w))
        }
        guard !entries.isEmpty else { return [PaletteColor(r: 0, g: 0, b: 0)] }
        let target = max(1, min(maxColors, 256))
        if entries.count <= target {
            return entries.map { PaletteColor(r: clamp8($0.r), g: clamp8($0.g), b: clamp8($0.b)) }
        }

        // 中位切分
        struct Box { var lo: Int; var hi: Int; var score: Float }
        func score(_ lo: Int, _ hi: Int) -> (Float, Int) {
            var minR = Float.greatestFiniteMagnitude, maxR = -minR
            var minG = minR, maxG = -minR, minB = minR, maxB = -minR
            var w: Float = 0
            for i in lo..<hi {
                let e = entries[i]
                minR = min(minR, e.r); maxR = max(maxR, e.r)
                minG = min(minG, e.g); maxG = max(maxG, e.g)
                minB = min(minB, e.b); maxB = max(maxB, e.b)
                w += e.w
            }
            let rr = (maxR - minR) * wr.squareRoot(), gg = (maxG - minG) * wg.squareRoot(), bb = (maxB - minB) * wb.squareRoot()
            let axis = rr >= gg && rr >= bb ? 0 : (gg >= bb ? 1 : 2)
            let span = max(rr, gg, bb)
            // 跨度 × 权重的平方根：兼顾大面积颜色和颜色差异
            return (hi - lo > 1 ? span * w.squareRoot() : 0, axis)
        }
        var boxes = [Box(lo: 0, hi: entries.count, score: score(0, entries.count).0)]
        while boxes.count < target {
            guard let idx = boxes.indices.max(by: { boxes[$0].score < boxes[$1].score }), boxes[idx].score > 0 else { break }
            let box = boxes[idx]
            let axis = score(box.lo, box.hi).1
            entries[box.lo..<box.hi].sort { a, b in
                switch axis {
                case 0: a.r < b.r
                case 1: a.g < b.g
                default: a.b < b.b
                }
            }
            var half: Float = 0
            for i in box.lo..<box.hi { half += entries[i].w }
            half /= 2
            var acc: Float = 0
            var cut = box.lo + 1
            for i in box.lo..<box.hi {
                acc += entries[i].w
                if acc >= half { cut = min(max(i + 1, box.lo + 1), box.hi - 1); break }
            }
            boxes[idx] = Box(lo: box.lo, hi: cut, score: score(box.lo, cut).0)
            boxes.append(Box(lo: cut, hi: box.hi, score: score(cut, box.hi).0))
        }
        var palette: [PaletteColor] = boxes.map { box in
            var r: Float = 0, g: Float = 0, b: Float = 0, w: Float = 0
            for i in box.lo..<box.hi { let e = entries[i]; r += e.r * e.w; g += e.g * e.w; b += e.b * e.w; w += e.w }
            return PaletteColor(r: clamp8(r / w), g: clamp8(g / w), b: clamp8(b / w))
        }

        // k-means 细化：颜色多时少迭代几轮
        let iterations = entries.count > 40_000 ? 1 : (entries.count > 10_000 ? 2 : 4)
        for _ in 0..<iterations {
            var sr = [Float](repeating: 0, count: palette.count)
            var sg = sr, sb = sr, sw = sr
            for e in entries {
                var best = 0
                var bestD = Float.greatestFiniteMagnitude
                for (j, c) in palette.enumerated() {
                    let d = distance(e.r, e.g, e.b, c)
                    if d < bestD { bestD = d; best = j }
                }
                sr[best] += e.r * e.w; sg[best] += e.g * e.w; sb[best] += e.b * e.w; sw[best] += e.w
            }
            for j in palette.indices where sw[j] > 0 {
                palette[j] = PaletteColor(r: clamp8(sr[j] / sw[j]), g: clamp8(sg[j] / sw[j]), b: clamp8(sb[j] / sw[j]))
            }
        }
        return palette
    }

    @inline(__always) static func clamp8(_ v: Float) -> UInt8 {
        UInt8(max(0, min(255, v.rounded())))
    }
}

/// 颜色 → 调色板索引的快速查找（6 位/通道缓存）。
struct PaletteMapper {
    let palette: [PaletteColor]
    private var cache: [Int16]

    init(palette: [PaletteColor]) {
        self.palette = palette
        self.cache = [Int16](repeating: -1, count: ColorHistogram.bins)
    }

    @inline(__always) mutating func nearest(_ r: Float, _ g: Float, _ b: Float) -> Int {
        let ri = UInt8(max(0, min(255, r))), gi = UInt8(max(0, min(255, g))), bi = UInt8(max(0, min(255, b)))
        let key = ColorHistogram.bin(ri, gi, bi)
        let cached = cache[key]
        if cached >= 0 {
            // 缓存按格中心算；格内精确颜色可能更接近邻近颜色，但误差 ≤ 2，交给抖动处理
            return Int(cached)
        }
        let cr = Float(ri & 0xFC) + 1.5, cg = Float(gi & 0xFC) + 1.5, cb = Float(bi & 0xFC) + 1.5
        var best = 0
        var bestD = Float.greatestFiniteMagnitude
        for (j, c) in palette.enumerated() {
            let d = Quantizer.distance(cr, cg, cb, c)
            if d < bestD { bestD = d; best = j }
        }
        cache[key] = Int16(best)
        return best
    }

    /// 精确查找（不走缓存），用于纯色像素，保证白底黑字这类颜色不偏。
    @inline(__always) func exactNearest(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> (Int, Float) {
        var best = 0
        var bestD = Float.greatestFiniteMagnitude
        let fr = Float(r), fg = Float(g), fb = Float(b)
        for (j, c) in palette.enumerated() {
            let d = Quantizer.distance(fr, fg, fb, c)
            if d < bestD { bestD = d; best = j; if d == 0 { break } }
        }
        return (best, bestD)
    }
}
