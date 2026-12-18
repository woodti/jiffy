import Foundation
import CoreGraphics
import CoreText

/// 输出画面的规格。
public struct RenderSpec: Sendable, Equatable {
    public var width: Int
    public var height: Int
    /// 源画面的点尺寸，用来把指针坐标换算到输出像素。
    public var pointSize: CGSize
    public var cursor: CursorStyle
    public var showKeys: Bool

    public init(width: Int, height: Int, pointSize: CGSize, cursor: CursorStyle, showKeys: Bool) {
        self.width = width; self.height = height; self.pointSize = pointSize; self.cursor = cursor; self.showKeys = showKeys
    }
}

/// 把源画面、指针、点击涟漪、按键条合成为一帧。
public final class Compositor: @unchecked Sendable {
    public let spec: RenderSpec
    let samples: [CursorSample]
    let tracks: InputTracks?
    let shapes: [String: CursorShape]
    let cursorImages: [String: CGImage]
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    public init(spec: RenderSpec, tracks: InputTracks?, cursorImages: [String: CGImage]) {
        self.spec = spec
        self.tracks = tracks
        self.samples = tracks?.smoothedCursor(strength: spec.cursor.smoothing) ?? []
        self.shapes = Dictionary((tracks?.shapes ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.cursorImages = cursorImages
    }

    var k: CGFloat { CGFloat(spec.width) / max(spec.pointSize.width, 1) }

    /// 合成为 RGBA 字节（非预乘；画面不透明所以等价）。
    public func renderRGBA(source: CGImage?, time: Double) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: spec.width * spec.height * 4)
        buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: spec.width, height: spec.height, bitsPerComponent: 8,
                                      bytesPerRow: spec.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            draw(into: ctx, source: source, time: time)
        }
        return buf
    }

    /// 合成为 CGImage（预览用）。
    public func renderImage(source: CGImage?, time: Double) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: spec.width, height: spec.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(into: ctx, source: source, time: time)
        return ctx.makeImage()
    }

    func draw(into ctx: CGContext, source: CGImage?, time t: Double) {
        let W = CGFloat(spec.width), H = CGFloat(spec.height)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.interpolationQuality = .high
        if let source { ctx.draw(source, in: CGRect(x: 0, y: 0, width: W, height: H)) }

        if spec.cursor.visible, !samples.isEmpty {
            if spec.cursor.clicks { drawClicks(ctx, t: t, H: H) }
            if let s = InputTracks.sample(samples, at: t) { drawCursor(ctx, sample: s, H: H) }
        }
        if spec.showKeys, let keys = tracks?.keys, !keys.isEmpty { drawKeys(ctx, keys: keys, t: t, W: W, H: H) }
    }

    func drawClicks(_ ctx: CGContext, t: Double, H: CGFloat) {
        guard let clicks = tracks?.clicks else { return }
        let life = 0.5
        for c in clicks where t >= c.t && t - c.t < life {
            let p = CGFloat((t - c.t) / life)
            let pos = InputTracks.sample(samples, at: c.t) ?? CursorSample(t: c.t, x: c.x, y: c.y)
            let center = CGPoint(x: pos.x * k, y: H - pos.y * k)
            let r = (6 + 20 * p) * k * CGFloat(max(1, spec.cursor.scale * 0.8))
            // 左键系统蓝，右键系统橙
            let (cr, cg, cb): (CGFloat, CGFloat, CGFloat) = c.button == 1 ? (1, 0.58, 0) : (0, 0.48, 1)
            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(CGColor(srgbRed: cr, green: cg, blue: cb, alpha: 0.28 * (1 - p)))
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(CGColor(srgbRed: cr, green: cg, blue: cb, alpha: 0.9 * (1 - p)))
            ctx.setLineWidth(max(1, 2 * k))
            ctx.strokeEllipse(in: rect)
        }
    }

    func drawCursor(_ ctx: CGContext, sample s: CursorSample, H: CGFloat) {
        let scale = CGFloat(spec.cursor.scale)
        let px = s.x * k, py = s.y * k
        if s.b != 0 {
            // 按住时在指针下面画一个小圆，表示正在拖动
            let r = 9 * k * max(1, scale * 0.8)
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 0.25))
            ctx.fillEllipse(in: CGRect(x: px - r, y: H - py - r, width: r * 2, height: r * 2))
        }
        if let id = s.c, let shape = shapes[id], let img = cursorImages[id] {
            let w = shape.width * k * scale, h = shape.height * k * scale
            let x = px - shape.hotX * k * scale
            let top = py - shape.hotY * k * scale
            ctx.draw(img, in: CGRect(x: x, y: H - top - h, width: w, height: h))
        } else {
            drawFallbackArrow(ctx, tip: CGPoint(x: px, y: H - py), size: 18 * k * scale)
        }
    }

    /// 拿不到系统指针图像时画一个标准箭头。
    func drawFallbackArrow(_ ctx: CGContext, tip: CGPoint, size s: CGFloat) {
        let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, -0.98), (0.26, -0.74), (0.43, -1.1), (0.58, -1.03), (0.42, -0.68), (0.74, -0.68)]
        let path = CGMutablePath()
        path.addLines(between: pts.map { CGPoint(x: tip.x + $0.0 * s, y: tip.y + $0.1 * s) })
        path.closeSubpath()
        ctx.addPath(path)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.setLineWidth(max(1, s * 0.07))
        ctx.drawPath(using: .fillStroke)
    }

    func drawKeys(_ ctx: CGContext, keys: [KeyEvent], t: Double, W: CGFloat, H: CGFloat) {
        let hold = 1.2
        guard let e = keys.last(where: { $0.t <= t && t - $0.t < hold }) else { return }
        let fade = t - e.t > hold - 0.2 ? CGFloat((hold - (t - e.t)) / 0.2) : 1
        let fontSize = max(12, min(W, H) * 0.06)
        let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil) ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: fade),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: e.text, attributes: attrs))
        let bounds = CTLineGetBoundsWithOptions(line, [])
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        let padX = fontSize * 0.7, padY = fontSize * 0.35
        let box = CGRect(x: (W - bounds.width) / 2 - padX, y: H * 0.06,
                         width: bounds.width + padX * 2, height: ascent + descent + padY * 2)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.72 * fade))
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: box.height * 0.3, cornerHeight: box.height * 0.3, transform: nil))
        ctx.fillPath()
        ctx.textPosition = CGPoint(x: box.minX + padX - bounds.minX, y: box.minY + padY + descent)
        CTLineDraw(line, ctx)
    }
}
