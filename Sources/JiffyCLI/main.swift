import Foundation
import AppKit
import JiffyCore
import JiffyCapture

/// jiffy-cli：录制、视频转 GIF、导出、修改工程。和应用共用 JiffyCore。
let usage = """
用法：jiffy-cli <命令> [选项]

命令：
  convert <视频> [-o 输出]         视频转 GIF / MP4 / APNG
  record [--region x,y,w,h | --window 窗口号] [--duration 秒] [-o 输出]
                                   录制区域或窗口（都不给则录主屏），录完导出
  list                             列出所有录制
  info <id|工程路径>               打印工程 JSON
  edit <id|工程路径> [选项]        修改工程（与应用里的修改相同，可撤销的那一套）
  export <id|工程路径> [-o 输出]   按工程设置导出

导出选项（convert / record / edit / export 通用）：
  --format gif|mp4|apng   --fps N   --width 像素   --scale 倍数
  --quality 0-1   --max-size 10MB   --loop forward|reverse|pingpong
  --speed 倍数   --trim 起,止   --no-idle-trim   --no-cursor   --cursor-scale 倍数
  --patch '<JSON>'        直接给 EditPatch，例如 '{"speed":1.5,"loop":"pingpong"}'
"""

struct CLIError: Error, CustomStringConvertible {
    var description: String
    init(_ s: String) { description = s }
}

struct Args {
    var positional: [String] = []
    var options: [String: String] = [:]
    var flags: Set<String> = []

    init(_ argv: [String]) {
        var i = 0
        let valueless: Set<String> = ["no-idle-trim", "no-cursor", "json", "help"]
        while i < argv.count {
            let a = argv[i]
            if a == "-o" { options["o"] = i + 1 < argv.count ? argv[i + 1] : nil; i += 2; continue }
            if a.hasPrefix("--") {
                let key = String(a.dropFirst(2))
                if valueless.contains(key) { flags.insert(key); i += 1; continue }
                options[key] = i + 1 < argv.count ? argv[i + 1] : ""
                i += 2
                continue
            }
            positional.append(a)
            i += 1
        }
    }

    func double(_ k: String) throws -> Double? {
        guard let v = options[k] else { return nil }
        guard let d = Double(v) else { throw CLIError("--\(k) 需要数字，收到「\(v)」") }
        return d
    }
}

/// 把命令行选项变成 EditPatch。
func patch(from args: Args, project: Project) throws -> EditPatch {
    var p = EditPatch()
    if let json = args.options["patch"] {
        p = try JSONDecoder().decode(EditPatch.self, from: Data(json.utf8))
    }
    if let f = args.options["format"] {
        guard let v = ExportFormat(rawValue: f.lowercased()) else { throw CLIError("不支持的格式：\(f)") }
        p.format = v
    }
    if let v = try args.double("fps") { p.fps = Int(v) }
    if let v = try args.double("scale") { p.sizeScale = v }
    if let v = try args.double("width") { p.sizeScale = v / max(1, project.source.kind == .video ? Double(project.pixelWidth) : project.pointSize.width) }
    if let v = try args.double("quality") { p.quality = v }
    if let s = args.options["max-size"] {
        guard let v = parseByteSize(s) else { throw CLIError("无法识别的大小：\(s)") }
        p.maxBytes = v
    }
    if let l = args.options["loop"] {
        guard let v = LoopMode(rawValue: l) else { throw CLIError("--loop 只能是 forward / reverse / pingpong") }
        p.loop = v
    }
    if let v = try args.double("speed") { p.speed = v }
    if let t = args.options["trim"] {
        let parts = t.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let a = parts[0], let b = parts[1] else { throw CLIError("--trim 格式：起,止（秒）") }
        p.trimStart = a; p.trimEnd = b
    }
    if args.flags.contains("no-idle-trim") { p.idleTrim = false }
    if args.flags.contains("no-cursor") { p.cursorVisible = false }
    if let v = try args.double("cursor-scale") { p.cursorScale = v }
    return p
}

func resolveBundle(_ ref: String) throws -> ProjectBundle {
    let url = URL(fileURLWithPath: (ref as NSString).expandingTildeInPath)
    if FileManager.default.fileExists(atPath: url.appendingPathComponent("project.json").path) { return ProjectBundle(url: url) }
    let lib = Library()
    if let match = lib.list().first(where: { $0.project.id.uuidString.lowercased().hasPrefix(ref.lowercased()) }) { return match.bundle }
    throw CLIError("找不到录制：\(ref)")
}

func outputURL(_ args: Args, project: Project, defaultDir: URL) -> URL {
    if let o = args.options["o"] { return URL(fileURLWithPath: (o as NSString).expandingTildeInPath) }
    let name = project.title.replacingOccurrences(of: "/", with: "-")
    return defaultDir.appendingPathComponent("\(name).\(project.export.format.fileExtension)")
}

/// 导出并打印结果。
func runExport(bundle: ProjectBundle, project: Project, to url: URL) async throws {
    let inputs = try await Exporter.Inputs.load(bundle)
    let start = Date()
    let printer = ProgressPrinter()
    let used = try await Exporter.export(inputs, project: project, to: url) { p in printer.show(p) }
    FileHandle.standardError.write(Data("\r".utf8))
    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    var line = "✓ \(url.path)  \(formatByteSize(size))  \(String(format: "%.1f", Date().timeIntervalSince(start))) 秒"
    if used != project.export { line += "  （为满足目标大小：\(used.fps) fps，\(String(format: "%.2f", used.sizeScale))×，画质 \(Int(used.quality * 100))）" }
    print(line)
    if let max = project.export.maxBytes, size > max { print("⚠️ 压到最低仍超过目标大小 \(formatByteSize(max))") }
}

/// 每 10% 打印一次进度。
final class ProgressPrinter: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1

    func show(_ p: Double) {
        lock.lock(); defer { lock.unlock() }
        let pct = Int(p * 100)
        guard pct / 10 != last / 10 else { return }
        last = pct
        FileHandle.standardError.write(Data("\r导出中 \(pct)%".utf8))
    }
}

@MainActor
func run() async throws {
    let args = Args(Array(CommandLine.arguments.dropFirst()))
    guard let command = args.positional.first, !args.flags.contains("help") else { print(usage); return }
    let rest = Array(args.positional.dropFirst())
    let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)

    switch command {
    case "convert":
        guard let path = rest.first else { throw CLIError("请给出视频路径") }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let (bundle, base) = try await Importer.importVideo(url)
        defer { try? FileManager.default.removeItem(at: bundle.url) } // 只是转换，不留在录制库
        let project = try patch(from: args, project: base).apply(to: base)
        try await runExport(bundle: bundle, project: project, to: outputURL(args, project: project, defaultDir: url.deletingLastPathComponent()))

    case "record":
        _ = NSApplication.shared
        guard ScreenRecorder.hasPermission || ScreenRecorder.requestPermission() else {
            throw CLIError("没有屏幕录制权限：请在「系统设置 › 隐私与安全性 › 屏幕与系统录音」里允许当前终端")
        }
        let duration = try args.double("duration") ?? 5
        let target: RecordingTarget
        if let r = args.options["region"] {
            let v = r.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard v.count == 4 else { throw CLIError("--region 格式：x,y,宽,高（点，左上角为原点）") }
            let rect = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
            let display = NSScreen.screens.first { s in
                let f = CGRect(x: s.frame.minX, y: (NSScreen.screens.first?.frame.height ?? 0) - s.frame.maxY, width: s.frame.width, height: s.frame.height)
                return f.contains(CGPoint(x: rect.midX, y: rect.midY))
            }
            let id = (display?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
            target = .region(displayID: id, rect: rect)
        } else if let w = args.options["window"] {
            guard let id = UInt32(w) else { throw CLIError("--window 需要窗口号") }
            target = .window(windowID: id)
        } else {
            target = .display(displayID: CGMainDisplayID())
        }
        var options = RecordingOptions()
        options.trackCursor = !args.flags.contains("no-cursor")
        let session = try RecordingSession(target: target, options: options)
        try await session.start()
        FileHandle.standardError.write(Data("● 录制 \(String(format: "%.0f", duration)) 秒…\n".utf8))
        try await Task.sleep(for: .seconds(duration))
        let base = try await session.stop()
        let project = try patch(from: args, project: base).apply(to: base)
        try session.bundle.save(project)
        print("工程：\(project.id.uuidString)")
        try await runExport(bundle: session.bundle, project: project, to: outputURL(args, project: project, defaultDir: cwd))

    case "list":
        for item in Library().list() {
            let p = item.project
            print("\(p.id.uuidString.prefix(8))  \(p.createdAt.formatted(date: .numeric, time: .shortened))  \(String(format: "%5.1f", p.duration)) 秒  \(p.starred ? "★ " : "")\(p.title)")
        }

    case "info":
        guard let ref = rest.first else { throw CLIError("请给出录制 id 或工程路径") }
        let b = try resolveBundle(ref)
        print(String(decoding: try Data(contentsOf: b.projectURL), as: UTF8.self))

    case "edit":
        guard let ref = rest.first else { throw CLIError("请给出录制 id 或工程路径") }
        let b = try resolveBundle(ref)
        let old = try b.loadProject()
        let p = try patch(from: args, project: old)
        guard !p.isEmpty else { throw CLIError("没有要修改的内容") }
        try b.save(p.apply(to: old))
        print("✓ 已修改 \(old.title)")

    case "export":
        guard let ref = rest.first else { throw CLIError("请给出录制 id 或工程路径") }
        let b = try resolveBundle(ref)
        let base = try b.loadProject()
        let project = try patch(from: args, project: base).apply(to: base)
        try await runExport(bundle: b, project: project, to: outputURL(args, project: project, defaultDir: cwd))

    default:
        throw CLIError("未知命令：\(command)\n\n\(usage)")
    }
}

do {
    try await run()
} catch {
    FileHandle.standardError.write(Data("错误：\((error as? LocalizedError)?.errorDescription ?? "\(error)")\n".utf8))
    exit(1)
}
