import SwiftUI
import JiffyCore

/// 编辑器右侧检查器。改动即生效，⌘Z 撤销。
struct InspectorView: View {
    var model: EditorModel

    private var p: Project { model.project }

    var body: some View {
        Form {
            Section("导出") {
                Picker("格式", selection: binding(\.export.format, "更改格式") { v in var x = EditPatch(); x.format = v; return x }) {
                    ForEach(ExportFormat.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)

                Picker("尺寸", selection: binding(\.export.sizeScale, "更改尺寸") { v in var x = EditPatch(); x.sizeScale = v; return x }) {
                    ForEach(sizeOptions, id: \.self) { s in
                        let size = p.outputSize(for: { var e = p.export; e.sizeScale = s; return e }())
                        Text("\(scaleTitle(s)) · \(size.width)×\(size.height)").tag(s)
                    }
                }

                Picker("帧率", selection: binding(\.export.fps, "更改帧率") { v in var x = EditPatch(); x.fps = v; return x }) {
                    ForEach(fpsOptions, id: \.self) { Text("\($0) fps").tag($0) }
                }

                if p.export.format == .gif {
                    CommitSlider(title: "画质", value: p.export.quality, range: 0.3...1, format: { "\(Int($0 * 100))" }) { v in
                        var x = EditPatch(); x.quality = v; model.apply(x, "调整画质")
                    }
                    Picker("目标大小", selection: Binding(
                        get: { SizeTarget(rawValue: p.export.maxBytes ?? 0) ?? .none },
                        set: { t in
                            var x = EditPatch()
                            if t == .none { x.clearMaxBytes = true } else { x.maxBytes = t.rawValue }
                            model.apply(x, "目标大小")
                        })) {
                        ForEach(SizeTarget.allCases) { Text($0.title).tag($0) }
                    }
                    .help("超过时自动降低帧率、尺寸和画质")
                }
            }

            Section("播放") {
                Picker("循环", selection: binding(\.edits.loop, "循环方式") { v in var x = EditPatch(); x.loop = v; return x }) {
                    ForEach(LoopMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)

                Picker("速度", selection: binding(\.edits.speed, "调整速度") { v in var x = EditPatch(); x.speed = v; return x }) {
                    ForEach([0.5, 0.75, 1, 1.25, 1.5, 2, 3], id: \.self) { Text(speedTitle($0)).tag($0) }
                }

                Toggle("去掉等待", isOn: binding(\.edits.idleTrim, "去掉等待") { v in var x = EditPatch(); x.idleTrim = v; return x })
                    .help("画面和指针都不动的片段压缩成一瞬间")
                if p.edits.idleTrim {
                    CommitSlider(title: "静止超过", value: p.edits.idleThreshold, range: 0.5...5, format: { String(format: "%.1f 秒", $0) }) { v in
                        var x = EditPatch(); x.idleThreshold = v; model.apply(x, "等待阈值")
                    }
                }
            }

            Section("剪辑") {
                LabeledContent("范围") {
                    Text("\(String(format: "%.1f", p.edits.trimStart)) – \(String(format: "%.1f", p.edits.trimEnd ?? model.duration)) 秒")
                        .monospacedDigit()
                }
                if p.edits.trimStart > 0 || p.edits.trimEnd != nil {
                    Button("恢复完整片段") {
                        var x = EditPatch(); x.trimStart = 0; x.clearTrimEnd = true
                        model.apply(x, "恢复完整片段")
                    }
                }
            }

            if p.hasCursorTrack {
                Section("指针") {
                    Toggle("显示指针", isOn: binding(\.edits.cursor.visible, "显示指针") { v in var x = EditPatch(); x.cursorVisible = v; return x })
                    if p.edits.cursor.visible {
                        CommitSlider(title: "大小", value: p.edits.cursor.scale, range: 1...3, format: { String(format: "%.1f×", $0) }) { v in
                            var x = EditPatch(); x.cursorScale = v; model.apply(x, "指针大小")
                        }
                        CommitSlider(title: "平滑", value: p.edits.cursor.smoothing, range: 0...1, format: { "\(Int($0 * 100))" }) { v in
                            var x = EditPatch(); x.cursorSmoothing = v; model.apply(x, "指针平滑")
                        }
                        Toggle("点击效果", isOn: binding(\.edits.cursor.clicks, "点击效果") { v in var x = EditPatch(); x.clicks = v; return x })
                    }
                }
            }

            if p.hasKeyTrack {
                Section("按键") {
                    Toggle("显示快捷键", isOn: binding(\.edits.keys, "显示快捷键") { v in var x = EditPatch(); x.keys = v; return x })
                }
            }

            Section("信息") {
                LabeledContent("来源", value: sourceText)
                LabeledContent("原始尺寸", value: "\(p.pixelWidth)×\(p.pixelHeight) 像素")
                LabeledContent("时长", value: String(format: "%.1f 秒", p.duration))
                LabeledContent("录制时间", value: p.createdAt.formatted(date: .abbreviated, time: .shortened))
                Button("在访达中显示工程") { model.revealInFinder() }
            }
        }
        .formStyle(.grouped)
    }

    private var sourceText: String {
        switch p.source.kind {
        case .region: "屏幕区域"
        case .window: p.source.appName ?? "窗口"
        case .display: "全屏"
        case .video: p.source.originalFileName ?? "视频"
        }
    }

    private var sizeOptions: [Double] {
        let maxScale = p.source.kind == .video ? 1 : p.source.scale
        var opts = [0.25, 0.5, 0.75, 1, 1.5, 2].filter { $0 <= maxScale + 0.001 }
        if !opts.contains(p.export.sizeScale) { opts.append(p.export.sizeScale); opts.sort() }
        return opts
    }

    private var fpsOptions: [Int] {
        var opts = [8, 10, 12, 15, 20, 24, 30]
        if !opts.contains(p.export.fps) { opts.append(p.export.fps); opts.sort() }
        return opts
    }

    private func scaleTitle(_ s: Double) -> String {
        if p.source.kind == .video { return "\(Int((s * 100).rounded()))%" }
        return s == 1 ? "1×（屏幕大小）" : (s == p.source.scale && s > 1 ? "\(s.formatted())×（原始像素）" : "\(s.formatted())×")
    }

    private func speedTitle(_ s: Double) -> String { s == 1 ? "原速" : "\(s.formatted())×" }

    private func binding<T: Equatable>(_ path: KeyPath<Project, T>, _ name: String, _ patch: @escaping (T) -> EditPatch) -> Binding<T> {
        Binding(get: { model.project[keyPath: path] }, set: { model.apply(patch($0), name) })
    }
}

/// 拖动时只改显示，松手才提交（一次撤销、一次重新生成）。
struct CommitSlider: View {
    var title: String
    var value: Double
    var range: ClosedRange<Double>
    var format: (Double) -> String
    var commit: (Double) -> Void
    @State private var live: Double?

    var body: some View {
        LabeledContent {
            HStack {
                Slider(value: Binding(get: { live ?? value }, set: { live = $0 }), in: range) { editing in
                    if !editing, let v = live { commit(v); live = nil }
                }
                Text(format(live ?? value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)
            }
        } label: {
            Text(title)
        }
    }
}
