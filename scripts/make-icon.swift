#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

/// 程序化生成 吉菲动图 · Jiffy 图标：系统红橙底 + 取景框四角 + 循环箭头（录一段、循环播放）。
let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let resourcesDir = root.appendingPathComponent("Resources", isDirectory: true)
let iconsetDir = FileManager.default.temporaryDirectory.appendingPathComponent("Jiffy-\(UUID().uuidString).iconset", isDirectory: true)
let outputICNS = resourcesDir.appendingPathComponent("AppIcon.icns")
try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconsetDir) }

func renderIcon(pixels: Int) -> CGImage {
    let size = CGFloat(pixels)
    let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let inset = size * 0.088
    let card = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cardPath = CGPath(roundedRect: card, cornerWidth: card.width * 0.2237, cornerHeight: card.width * 0.2237, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.015), blur: size * 0.03, color: CGColor(gray: 0, alpha: 0.24))
    ctx.setFillColor(CGColor(colorSpace: space, components: [1, 0.30, 0.25, 1])!)
    ctx.addPath(cardPath); ctx.fillPath(); ctx.restoreGState()

    ctx.saveGState(); ctx.addPath(cardPath); ctx.clip()
    let grad = CGGradient(colorsSpace: space, colors: [
        CGColor(colorSpace: space, components: [1.0, 0.45, 0.25, 1])!,
        CGColor(colorSpace: space, components: [0.98, 0.20, 0.32, 1])!,
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: card.midX, y: card.maxY), end: CGPoint(x: card.midX, y: card.minY), options: [])
    ctx.addPath(cardPath); ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.25)); ctx.setLineWidth(max(1, size * 0.009)); ctx.strokePath()
    ctx.restoreGState()

    // 取景框四角
    let frame = card.insetBy(dx: card.width * 0.17, dy: card.width * 0.17)
    let leg = frame.width * 0.22
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9)); ctx.setLineWidth(max(1.5, card.width * 0.05))
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    for (a, b, c) in [
        (CGPoint(x: frame.minX, y: frame.minY + leg), CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.minX + leg, y: frame.minY)),
        (CGPoint(x: frame.maxX - leg, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY + leg)),
        (CGPoint(x: frame.maxX, y: frame.maxY - leg), CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: frame.maxX - leg, y: frame.maxY)),
        (CGPoint(x: frame.minX + leg, y: frame.maxY), CGPoint(x: frame.minX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.maxY - leg)),
    ] { ctx.move(to: a); ctx.addLine(to: b); ctx.addLine(to: c) }
    ctx.strokePath()

    // 循环箭头（SF Symbol）
    let c = CGPoint(x: card.midX, y: card.midY)
    let symbolSize = card.width * 0.46
    let config = NSImage.SymbolConfiguration(pointSize: symbolSize, weight: .bold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    if let sym = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        let s = sym.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        sym.draw(in: CGRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height))
        NSGraphicsContext.restoreGraphicsState()
    }
    ctx.restoreGState()
    return ctx.makeImage()!
}

for (name, px) in [("icon_16x16.png", 16), ("icon_16x16@2x.png", 32), ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
                   ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256), ("icon_256x256.png", 256),
                   ("icon_256x256@2x.png", 512), ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)] {
    try NSBitmapImageRep(cgImage: renderIcon(pixels: px)).representation(using: .png, properties: [:])!
        .write(to: iconsetDir.appendingPathComponent(name), options: .atomic)
}
let docsIcon = root.appendingPathComponent("docs/icon.png")
try NSBitmapImageRep(cgImage: renderIcon(pixels: 512)).representation(using: .png, properties: [:])!.write(to: docsIcon, options: .atomic)
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS.path]
try p.run(); p.waitUntilExit()
guard p.terminationStatus == 0 else { exit(p.terminationStatus) }
print("Generated \(outputICNS.path)")
