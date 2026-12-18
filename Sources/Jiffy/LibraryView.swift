import SwiftUI
import JiffyCore

/// 所有录制：缩略图网格，双击打开。
struct LibraryView: View {
    var model: AppModel
    @State private var selection: UUID?
    @State private var search = ""

    private var items: [RecentItem] {
        guard !search.isEmpty else { return model.recent }
        return model.recent.filter { $0.project.title.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        Group {
            if model.recent.isEmpty {
                ContentUnavailableView {
                    Label("还没有录制", systemImage: "record.circle")
                } description: {
                    Text("按 \(Shortcut(storageValue: Prefs.d.integer(forKey: Prefs.hotKeyRecord))?.display ?? "菜单栏图标") 框选一块屏幕开始录制，或者把视频拖到这里转成 GIF。")
                } actions: {
                    Button("录制区域") { model.startSelection(.region) }.buttonStyle(.borderedProminent)
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 260), spacing: 16)], spacing: 18) {
                        ForEach(items) { item in
                            LibraryCard(item: item, selected: selection == item.id)
                                .onTapGesture(count: 2) { model.openEditor(item.bundle) }
                                .simultaneousGesture(TapGesture().onEnded { selection = item.id })
                                .contextMenu { menu(for: item) }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "搜索")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("从视频创建", systemImage: "film") { model.importVideo() }
                Button("录制区域", systemImage: "record.circle") { model.startSelection(.region) }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let videos = urls.filter { Importer.supportedExtensions.contains($0.pathExtension.lowercased()) }
            videos.forEach { model.importVideo($0) }
            return !videos.isEmpty
        }
        .onAppear { model.refreshRecent() }
        .onDeleteCommand {
            if let id = selection, let item = model.recent.first(where: { $0.id == id }) { model.delete(item) }
        }
    }

    @ViewBuilder private func menu(for item: RecentItem) -> some View {
        Button("打开") { model.openEditor(item.bundle) }
        Button(item.project.starred ? "取消收藏" : "收藏（不自动清理）") { model.toggleStar(item) }
        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([item.bundle.url]) }
        Divider()
        Button("移到废纸篓", role: .destructive) { model.delete(item) }
    }
}

private struct LibraryCard: View {
    var item: RecentItem
    var selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let img = NSImage(contentsOf: item.bundle.thumbnailURL) {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: "photo").font(.largeTitle).foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 120, maxHeight: 150)
                .background(Color(nsColor: .underPageBackgroundColor))
                .clipShape(.rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 3))
                if item.project.starred {
                    Image(systemName: "star.fill").foregroundStyle(.yellow).padding(6)
                }
            }
            Text(item.project.title).lineLimit(1).font(.callout.weight(.medium))
            Text("\(item.project.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(String(format: "%.1f", item.project.duration)) 秒")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .contentShape(.rect)
    }
}
