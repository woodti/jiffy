import SwiftUI
import JiffyCore

struct EditorView: View {
    @Bindable var model: EditorModel
    @State private var showInspector = true

    var body: some View {
        VStack(spacing: 0) {
            preview
            Divider()
            transport
            TrimStrip(model: model)
                .frame(height: 56)
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .inspector(isPresented: $showInspector) {
            InspectorView(model: model)
                .inspectorColumnWidth(min: 270, ideal: 290, max: 360)
        }
        .toolbar {
            ToolbarItem(placement: .status) { sizeStatus }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("复制 GIF", systemImage: "doc.on.doc") { model.copyGIF() }
                    .help("复制 GIF（⌘C）")
                Button {
                    model.export()
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .keyboardShortcut("e", modifiers: .command)
                .help("导出 \(model.project.export.format.title)（⌘E）")
                Button("检查器", systemImage: "sidebar.right") { showInspector.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }
        .alert("出了点问题", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("好") { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }

    private var preview: some View {
        ZStack {
            if model.frames.indices.contains(model.index) {
                Image(decorative: model.frames[model.index].image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 6))
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                    .onDrag {
                        let url = model.cacheURL(.gif)
                        if model.readyGIF != nil, FileManager.default.fileExists(atPath: url.path) {
                            return NSItemProvider(contentsOf: url) ?? NSItemProvider()
                        }
                        return NSItemProvider()
                    }
                    .help("拖出去就是 GIF 文件")
            } else {
                ProgressView()
            }
            if let p = model.previewProgress, model.frames.isEmpty {
                ProgressView(value: p).frame(width: 160).offset(y: 30)
            }
            if let p = model.exportProgress {
                VStack(spacing: 10) {
                    Text("正在导出…").font(.headline)
                    ProgressView(value: p).frame(width: 220)
                    Button("取消") { model.cancelExport() }
                }
                .padding(20)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private var transport: some View {
        HStack(spacing: 14) {
            Button("上一帧", systemImage: "backward.frame.fill") { model.step(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button(model.playing ? "暂停" : "播放", systemImage: model.playing ? "pause.fill" : "play.fill") { model.togglePlay() }
                .keyboardShortcut(.space, modifiers: [])
                .font(.title3)
            Button("下一帧", systemImage: "forward.frame.fill") { model.step(1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
            Text(frameText)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Spacer()
            Button("设为起点", systemImage: "arrow.right.to.line") {
                var p = EditPatch(); p.trimStart = model.currentSourceTime
                model.apply(p, "设为起点")
            }
            .keyboardShortcut("[", modifiers: .command)
            .help("把当前帧设为起点（⌘[）")
            Button("设为终点", systemImage: "arrow.left.to.line") {
                var p = EditPatch(); p.trimEnd = model.currentSourceTime + 0.001
                model.apply(p, "设为终点")
            }
            .keyboardShortcut("]", modifiers: .command)
            .help("把当前帧设为终点（⌘]）")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private var frameText: String {
        guard !model.frames.isEmpty else { return "—" }
        let total = model.frames.reduce(0) { $0 + $1.duration }
        let now = model.frames.prefix(model.index).reduce(0) { $0 + $1.duration }
        return "\(model.index + 1) / \(model.frames.count) 帧 · \(String(format: "%.1f", now)) / \(String(format: "%.1f", total)) 秒"
    }

    @ViewBuilder private var sizeStatus: some View {
        HStack(spacing: 6) {
            if let status = model.status {
                Label(status, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if model.project.export.format != .gif {
                Text("\(model.outputSize.width)×\(model.outputSize.height) · \(model.project.export.format.title)").foregroundStyle(.secondary)
            } else if model.estimating {
                ProgressView(value: model.estimateProgress).progressViewStyle(.circular).controlSize(.small)
                Text("计算大小…").foregroundStyle(.secondary)
            } else if let e = model.estimate {
                Text("\(e.width)×\(e.height) · \(e.frameCount) 帧 · \(formatByteSize(e.data.count))")
                    .monospacedDigit()
                    .foregroundStyle(e.exceedsTarget ? .orange : .secondary)
                    .help(e.exceedsTarget ? "压到最低仍超过目标大小，可以缩短片段或降低尺寸" : "导出的文件就是这么大")
            }
        }
        .font(.callout)
        .padding(.horizontal, 8)
    }
}

/// 胶片条 + 黄色裁剪柄（对标 QuickTime）+ 播放头。
struct TrimStrip: View {
    var model: EditorModel
    @State private var dragStart: Double?
    @State private var dragEnd: Double?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let duration = max(model.duration, 0.001)
            let start = dragStart ?? model.project.edits.trimStart
            let end = dragEnd ?? (model.project.edits.trimEnd ?? duration)
            let x0 = CGFloat(start / duration) * w, x1 = CGFloat(end / duration) * w

            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(Array(model.filmstrip.enumerated()), id: \.offset) { _, img in
                        Image(decorative: img, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: w / CGFloat(max(1, model.filmstrip.count)), height: h)
                            .clipped()
                    }
                }
                .frame(width: w, height: h)
                .background(.quaternary)
                .clipShape(.rect(cornerRadius: 6))
                .contentShape(.rect)
                .onTapGesture { loc in model.seek(sourceTime: Double(loc.x / w) * duration) }

                // 裁掉的部分压暗
                Rectangle().fill(.black.opacity(0.5)).frame(width: max(0, x0), height: h).allowsHitTesting(false)
                Rectangle().fill(.black.opacity(0.5)).frame(width: max(0, w - x1), height: h).offset(x: x1).allowsHitTesting(false)

                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.yellow, lineWidth: 3)
                    .frame(width: max(14, x1 - x0), height: h)
                    .offset(x: x0)
                    .allowsHitTesting(false)

                handle(h: h).offset(x: x0 - 1)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("strip")).onChanged { v in
                        dragStart = min(max(0, Double(v.location.x / w) * duration), end - 0.1)
                    }.onEnded { _ in
                        var p = EditPatch(); p.trimStart = dragStart
                        dragStart = nil
                        model.apply(p, "调整起点")
                    })
                handle(h: h).offset(x: x1 - 11)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("strip")).onChanged { v in
                        dragEnd = max(min(duration, Double(v.location.x / w) * duration), start + 0.1)
                    }.onEnded { _ in
                        var p = EditPatch()
                        if let e = dragEnd, e >= duration - 0.01 { p.clearTrimEnd = true } else { p.trimEnd = dragEnd }
                        dragEnd = nil
                        model.apply(p, "调整终点")
                    })

                Rectangle()
                    .fill(.white)
                    .frame(width: 2, height: h + 8)
                    .shadow(radius: 1)
                    .offset(x: CGFloat(model.currentSourceTime / duration) * w - 1)
                    .allowsHitTesting(false)
            }
            .coordinateSpace(.named("strip"))
        }
    }

    private func handle(h: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color.yellow)
            .frame(width: 12, height: h)
            .overlay(Capsule().fill(.black.opacity(0.45)).frame(width: 2, height: h * 0.4))
            .contentShape(.rect.inset(by: -6))
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
    }
}
