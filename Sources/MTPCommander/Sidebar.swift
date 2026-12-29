import SwiftUI

private struct Place: Identifiable {
    let title: String
    let icon: String
    let url: URL
    var id: String { url.path }

    init(_ title: String, _ icon: String, _ directory: FileManager.SearchPathDirectory) {
        self.title = title
        self.icon = icon
        self.url = FileManager.default.urls(for: directory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
    }

    init(_ title: String, _ icon: String, url: URL) {
        self.title = title
        self.icon = icon
        self.url = url
    }
}

struct Sidebar: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var pane: PaneState
    @ObservedObject var mtp: MTPStore
    @AppStorage("showTree") private var showTree = false

    private static let places: [Place] = [
        Place("个人文件夹", "house", url: FileManager.default.homeDirectoryForCurrentUser),
        Place("桌面", "menubar.dock.rectangle", .desktopDirectory),
        Place("下载", "arrow.down.circle", .downloadsDirectory),
        Place("文稿", "doc.text", .documentDirectory),
        Place("图片", "photo", .picturesDirectory),
        Place("音乐", "music.note", .musicDirectory),
        Place("影片", "film", .moviesDirectory),
        Place("应用程序", "square.grid.2x2", url: URL(fileURLWithPath: "/Applications"))
    ]

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    heading("常用位置")
                    ForEach(Self.places) { place in link(place) }
                    if !workspace.favorites.isEmpty {
                        heading("收藏夹")
                        ForEach(workspace.favorites, id: \.self) { path in
                            let url = URL(fileURLWithPath: path, isDirectory: true)
                            link(Place(url.folderLabel, "star", url: url), favorite: true)
                        }
                    }
                    if showTree {
                        heading("目录树")
                        DirectoryTree(workspace: workspace, directory: URL(fileURLWithPath: "/")).padding(.horizontal, 6)
                        DirectoryTree(workspace: workspace, directory: FileManager.default.homeDirectoryForCurrentUser)
                            .padding(.horizontal, 6)
                    }
                    heading("存储与设备")
                    link(Place("Macintosh HD", "internaldrive", url: URL(fileURLWithPath: "/")))
                    ForEach(workspace.mounted, id: \.path) { url in
                        link(Place(url.lastPathComponent, "externaldrive", url: url))
                    }
                    if let info = mtp.deviceInfo {
                        SideButton(icon: "cable.connector", title: info.friendlyName, selected: pane.kind == .device) {
                            pane.kind = .device
                        }
                        .contextMenu {
                            Button("刷新") { mtp.refresh() }
                            Button("断开设备") { mtp.disconnect() }.disabled(mtp.transfer != nil)
                        }
                        if let root = mtp.folderNode(id: 0) {
                            OutlineGroup([root], children: \.children) { node in
                                Button(node.name) { pane.kind = .device; pane.navigateDevice(to: node.id) }
                                    .buttonStyle(.plain).lineLimit(1)
                            }.font(.caption).padding(.leading, 10)
                        }
                        Text(info.partialWrite ? "支持双向续传 · 32 MiB 起" : (info.partialRead ? "支持下载续传 · 32 MiB 起" : "标准传输"))
                            .font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 10)
                        Text(mtp.storageSummary).font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 10)
                    } else {
                        SideButton(icon: "cable.connector", title: mtp.isConnecting ? "正在连接…" : "连接 MTP 设备") {
                            mtp.connect(manual: true)
                        }.disabled(mtp.isConnecting)
                    }
                    SideButton(icon: "iphone", title: WorkTool.ios.rawValue) { workspace.tool = .ios }
                    SideButton(icon: "cloud", title: "云盘与远程", selected: pane.kind == .remote) {
                        pane.remote = nil
                        pane.kind = .remote
                    }
                    SideButton(icon: "network", title: "连接服务器…") { workspace.present(.server) }
                    HStack {
                        Text("工作区").font(.system(size: 11, weight: .semibold))
                        Spacer()
                        ToolButton(icon: "plus", title: "保存当前工作区", size: 22) { workspace.present(.save) }
                    }.padding(.top, 14).padding(.horizontal, 10).foregroundStyle(Color.secondaryInk)
                    ForEach(workspace.saved) { saved in
                        SideButton(icon: "square.grid.2x2", title: saved.name) { workspace.restore(saved) }
                            .contextMenu {
                                Button("移除工作区", role: .destructive) { workspace.saved.removeAll { $0.id == saved.id } }
                            }
                    }
                    if workspace.saved.isEmpty {
                        SideButton(icon: "rectangle.stack.badge.plus", title: "保存当前布局…") { workspace.present(.save) }
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 12)
            }
            if pane.kind == .local {
                Button { workspace.tool = .disk } label: { CapacityView(store: pane.localStore) }
                    .buttonStyle(.plain).help("分析磁盘占用与清理文件")
            }
        }
        .background(Color.rail)
    }

    private func link(_ place: Place, favorite: Bool = false) -> some View {
        PlaceButton(workspace: workspace, store: pane.localStore, isLocal: pane.kind == .local, place: place)
            .contextMenu {
                Button("在新标签页中打开") { pane.addTab(place.url) }
                Button("在 Finder 中打开") { NSWorkspace.shared.open(place.url) }
                if favorite { Button("取消收藏") { workspace.toggleFavorite(place.url) } }
            }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.secondaryInk)
            .padding(.leading, 10).padding(.top, 17).padding(.bottom, 5)
    }
}

private struct PlaceButton: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var store: LocalStore
    let isLocal: Bool
    let place: Place

    var body: some View {
        SideButton(icon: place.icon, title: place.title, selected: isLocal && store.currentDirectory.path == place.id) {
            workspace.open(place.url)
        }.help(place.id)
    }
}

private struct SideButton: View {
    let icon: String
    let title: String
    var selected = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 17).foregroundStyle(selected ? Color.brand : .secondaryInk)
                Text(title).lineLimit(1).font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 31).contentShape(Rectangle())
            .foregroundStyle(selected ? Color.brand : .primary)
            .background(selected ? Color.brand.opacity(0.12) : .primary.opacity(hover ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}

private struct CapacityView: View {
    @ObservedObject var store: LocalStore

    var body: some View {
        if let capacity = store.capacity, capacity.total > 0 {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Image(systemName: "internaldrive")
                    Text("当前磁盘").font(.caption.weight(.medium))
                    Spacer()
                    Text("\(Int(100 - Double(capacity.free) / Double(capacity.total) * 100))%").font(.caption.monospacedDigit())
                }
                ProgressView(value: Double(capacity.total - capacity.free), total: Double(capacity.total))
                    .progressViewStyle(.linear).controlSize(.small)
                Text("\(ByteCountFormatter.string(fromByteCount: capacity.free, countStyle: .file)) 可用，共 \(ByteCountFormatter.string(fromByteCount: capacity.total, countStyle: .file))")
                    .font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.8)
            }.padding(17).foregroundStyle(Color.secondaryInk)
        }
    }
}
