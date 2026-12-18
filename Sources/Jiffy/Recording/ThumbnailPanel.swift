import AppKit
import SwiftUI
import JiffyCore

/// 录完后右下角的浮动缩略图（对标系统截图）：拖出去就是 GIF 文件。
@MainActor @Observable
final class ThumbnailModel {
    let bundle: ProjectBundle
    var project: Project
    var thumbnail: NSImage?
    var progress: Double = 0
    var fileURL: URL?
    var bytes: Int?
    var error: String?
    var hovering = false
    var exportTask: Task<Void, Never>?

    init(bundle: ProjectBundle, project: Project) {
        self.bundle = bundle
        self.project = project
        thumbnail = NSImage(contentsOf: bundle.thumbnailURL)
    }
}

@MainActor
final class ThumbnailPanelController {
    private var panel: NSPanel?
    private var model: ThumbnailModel?
    private var dismissTask: Task<Void, Never>?

    func show(bundle: ProjectBundle, project: Project, screenRect: CGRect, copyWhenReady: Bool) {
        close()
        let m = ThumbnailModel(bundle: bundle, project: project)
        model = m
        let view = ThumbnailView(model: m,
                                 onOpen: { [weak self] in self?.close(); AppModel.shared.openEditor(bundle) },
                                 onCopy: { [weak self] in self?.copy() },
                                 onSave: { [weak self] in self?.save() },
                                 onClose: { [weak self] in self?.close() },
                                 onHover: { [weak self] h in self?.hoverChanged(h) })
        let host = NSHostingView(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        let size = host.fittingSize
        let screen = NSScreen.containing(cgPoint: CGPoint(x: screenRect.midX, y: screenRect.midY)) ?? NSScreen.main!
        let vf = screen.visibleFrame
        let p = NSPanel(contentRect: CGRect(x: vf.maxX - size.width - 16, y: vf.minY + 16, width: size.width, height: size.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentView = host
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.becomesKeyOnlyIfNeeded = true
        panel = p
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; p.animator().alphaValue = 1 }

        // 后台先导出 GIF，拖出、复制时就是现成的文件
        m.exportTask = Task {
            do {
                let inputs = try await Exporter.Inputs.load(bundle)
                let result = try await Exporter.gif(inputs, project: project) { p in
                    Task { @MainActor in m.progress = p }
                }
                let url = ExportNaming.cacheURL(bundle: bundle, project: project, format: .gif)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try result.data.write(to: url, options: .atomic)
                m.fileURL = url
                m.bytes = result.data.count
                m.progress = 1
                if copyWhenReady { Clipboard.copyGIF(url: url) }
                scheduleDismiss()
            } catch is CancellationError {
            } catch {
                m.error = error.localizedDescription
            }
        }
    }

    private func hoverChanged(_ h: Bool) {
        model?.hovering = h
        if h { dismissTask?.cancel() } else { scheduleDismiss() }
    }

    private func scheduleDismiss() {
        dismissTask?.cancel()
        guard model?.fileURL != nil else { return }
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, self?.model?.hovering == false else { return }
            self?.close()
        }
    }

    private func copy() {
        guard let url = model?.fileURL else { return }
        Clipboard.copyGIF(url: url)
        close()
    }

    private func save() {
        guard let m = model, let url = m.fileURL else { return }
        let dest = ExportNaming.uniqueURL(in: Prefs.saveFolderURL, project: m.project, format: .gif)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } catch {
            m.error = error.localizedDescription
            return
        }
        close()
    }

    func close() {
        dismissTask?.cancel()
        guard let p = panel else { return }
        panel = nil
        model = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; p.animator().alphaValue = 0 }, completionHandler: {
            MainActor.assumeIsolated { p.orderOut(nil) }
        })
    }
}

struct ThumbnailView: View {
    var model: ThumbnailModel
    var onOpen: () -> Void
    var onCopy: () -> Void
    var onSave: () -> Void
    var onClose: () -> Void
    var onHover: (Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                Group {
                    if let img = model.thumbnail {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Rectangle().fill(.quaternary).aspectRatio(4 / 3, contentMode: .fit)
                    }
                }
                .frame(maxWidth: 220, maxHeight: 150)
                .clipShape(.rect(cornerRadius: 10))
                .onTapGesture(perform: onOpen)
                .onDrag {
                    if let url = model.fileURL { return NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                    return NSItemProvider()
                }

                if model.hovering {
                    Button("关闭", systemImage: "xmark", action: onClose)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.small)
                        .padding(6)
                }
            }

            HStack(spacing: 8) {
                if let error = model.error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).lineLimit(1)
                } else if let bytes = model.bytes {
                    Text("GIF · \(formatByteSize(bytes))").foregroundStyle(.secondary).monospacedDigit()
                } else {
                    ProgressView(value: model.progress).progressViewStyle(.linear).frame(width: 80)
                    Text("生成中").foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button("复制", systemImage: "doc.on.doc", action: onCopy).disabled(model.fileURL == nil).help("复制 GIF")
                Button("存储", systemImage: "square.and.arrow.down", action: onSave).disabled(model.fileURL == nil).help("存到\(Prefs.saveFolderURL.lastPathComponent)")
                Button("编辑", systemImage: "slider.horizontal.3", action: onOpen).help("打开编辑器")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .font(.callout)
            .padding(.top, 8)
        }
        .padding(10)
        .frame(width: 240)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .padding(8)
        .onHover(perform: onHover)
    }
}
