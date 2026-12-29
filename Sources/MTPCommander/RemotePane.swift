import SwiftUI

struct RemotePane: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var pane: PaneState
    @ObservedObject var jobs: FileJobs
    @State private var profiles: [RemotePath] = []
    @State private var files: [RemoteItem] = []
    @State private var selection = Set<String>()
    @State private var filter = ""
    @State private var error = ""
    @State private var loading = false
    @State private var revision = UUID()
    @State private var newFolder = false
    @State private var name = ""
    @State private var waitingForUpload = false

    var client = Rclone()
    var closeVault: (() -> Void)?
    private var path: RemotePath? { pane.remote }
    private var results: [RemoteItem] {
        filter.isEmpty ? files : files.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                ToolButton(icon: "chevron.left", title: "上一级") { navigate(path?.parent) }.disabled(path == nil || (client.vault != nil && path?.parent == nil))
                Image(systemName: "cloud").foregroundStyle(Color.brand)
                Text(client.vault.map { $0.profile.title + " / " + (path?.components.joined(separator: "/") ?? "") } ?? path?.path ?? "云盘与远程连接").fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Spacer()
                ToolButton(icon: "arrow.clockwise", title: "刷新") { revision = UUID() }
                if let closeVault { Button("锁定") { closeVault() } }
                else { Button("返回本地") { pane.kind = .local } }
            }.padding(.horizontal, 10).frame(height: 39).background(Color.rail)
            Rule()
            if let path {
                HStack {
                    TextField("筛选", text: $filter).textFieldStyle(.roundedBorder)
                    ToolButton(icon: "folder.badge.plus", title: "新建远程文件夹") { name = ""; newFolder = true }
                    if client.vault == nil {
                        Menu {
                            Button("普通上传…") { chooseUpload(path) }
                            Button("分块上传 · 可暂停续传…") { chooseUpload(path, chunked: true) }
                        } label: { Label("上传", systemImage: "arrow.up.to.line") }
                            .menuStyle(.borderlessButton).fixedSize()
                    } else {
                        ToolButton(icon: "arrow.up.to.line", title: "上传本地文件…") { chooseUpload(path) }
                    }
                    ToolButton(icon: "arrow.down.to.line", title: "下载所选项目到…") { chooseDownload(path) }
                        .disabled(selection.isEmpty)
                }.padding(.horizontal, 12).frame(height: 40)
                Rule()
            }
            if loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !error.isEmpty {
                Text(error).foregroundStyle(.secondary).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if path == nil {
                List(profiles, id: \.name) { profile in
                    Button { navigate(profile) } label: {
                        HStack {
                            Image(systemName: "externaldrive.connected.to.line.below").foregroundStyle(Color.brand)
                            Text(profile.name)
                            Spacer()
                            Image(systemName: "chevron.right")
                        }.padding(.vertical, 4).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.overlay {
                    if profiles.isEmpty { Text("没有连接。请先使用 rclone config 添加。").foregroundStyle(.secondary) }
                }
                Text("使用已有的 rclone 配置，选择连接后才会请求远程目录。")
                    .font(.caption).foregroundStyle(.secondary).padding(10)
            } else {
                let visible = results
                FileTable(preferences: pane.columns, fields: [.name, .size], order: pane.remoteOrder,
                          sort: { field in
                    pane.remoteOrder.choose(field)
                    files.sort(by: pane.remoteOrder.remotePrecedes)
                }, sample: { _ in visible.prefix(400).map(\.columnSize) }) { columns in
                    List(visible, selection: $selection) { item in
                        FileCells(columns: columns, value: { _ in item.columnSize }) {
                            HStack(spacing: 8) {
                                Image(systemName: item.directory ? "folder.fill" : "doc").foregroundStyle(Color.folder)
                                Text(item.name).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        .frame(minHeight: 30).contentShape(Rectangle()).help(item.name)
                        .listRowInsets(FileColumns.rowInsets).tag(item.id)
                    }
                    .listStyle(.inset)
                    .contextMenu(forSelectionType: String.self) { ids in
                        Button("下载到…") { selection = ids; if let path { chooseDownload(path) } }.disabled(ids.isEmpty)
                    } primaryAction: { ids in
                        guard let path, let item = visible.first(where: { ids.contains($0.id) }) else { return }
                        if item.directory { navigate(try? path.child(item.name)) }
                        else { selection = ids; chooseDownload(path) }
                    }
                    .overlay { if visible.isEmpty { Text(filter.isEmpty ? "空文件夹" : "无匹配结果").foregroundStyle(.secondary) } }
                }
                Rule()
                Text("\(visible.count) 项 · 已选 \(selection.count) 项").foregroundStyle(.secondary).font(.caption).frame(height: 28)
            }
        }
        .task(id: revision) { await load() }
        .onReceive(jobs.transfers.$revision.dropFirst()) { _ in
            if path != nil, client.vault == nil { revision = UUID() }
        }
        .onChange(of: filter) { _, _ in selection.removeAll() }
        .onChange(of: jobs.jobs.isEmpty) { _, empty in
            if empty && waitingForUpload { waitingForUpload = false; revision = UUID() }
        }
        .alert("新建远程文件夹", isPresented: $newFolder) {
            TextField("名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("创建") {
                guard let path else { return }
                let folder = name
                waitingForUpload = true
                jobs.submit("新建远程文件夹", items: [URL(fileURLWithPath: folder)], changed: []) { _ in
                    try client.createFolder(folder, in: path)
                }
            }.disabled(!FileRules.validName(name))
        }
    }

    private func navigate(_ location: RemotePath?) {
        pane.remote = location
        filter = ""
        selection.removeAll()
        revision = UUID()
    }

    private func load() async {
        loading = true
        error = ""
        selection.removeAll()
        let client = self.client
        let location = path
        do {
            if let location {
                let items = try await Task.detached(priority: .utility) { try client.list(location) }.value
                try Task.checkCancellation()
                files = pane.remoteOrder == SortOrder() ? items : items.sorted(by: pane.remoteOrder.remotePrecedes)
            } else {
                let names = try await Task.detached(priority: .utility) { try client.connections() }.value
                try Task.checkCancellation()
                profiles = names
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func chooseUpload(_ target: RemotePath, chunked: Bool = false) {
        let panel = NSOpenPanel()
        let place = client.vault?.profile.title ?? target.path
        panel.message = "上传至 \(place) · 包含所选文件夹内的隐藏文件，跳过同名项目"
        if chunked { panel.message = "分块上传至 \(place) · 可暂停续传。其他客户端须使用 rclone chunker 读取。仅限大于 8 MiB 的普通文件。" }
        panel.prompt = chunked ? "分块上传" : "上传"
        panel.canChooseDirectories = !chunked
        panel.allowsMultipleSelection = true
        panel.directoryURL = workspace.visibleLocal.first?.currentDirectory
        guard panel.runModal() == .OK else { return }
        if chunked {
            let center = jobs.transfers
            jobs.submit("准备分块上传", items: panel.urls, changed: []) { url in
                guard try FileStamp(url).bytes > CloudChunks.block else {
                    throw FileProblem.message("8 MiB 及以下请使用普通上传。")
                }
                try center.upload(url, to: .remote(target))
            }
            workspace.showQueue = true
            return
        }
        waitingForUpload = true
        jobs.submit("上传至 \(target.name)", items: panel.urls, changed: []) {
            try client.upload($0, into: target)
        }
    }

    private func chooseDownload(_ source: RemotePath) {
        let items = results.filter { selection.contains($0.id) }
        guard !items.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.message = "下载 \(items.count) 项到本地文件夹" + (client.vault == nil
            ? " · 32 MiB 及以上的单文件可在队列中暂停续传" : " · 解密为明文，不支持暂停")
        panel.prompt = "下载"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = workspace.visibleLocal.first?.currentDirectory
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let center = jobs.transfers
        let client = self.client
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })
        jobs.submit("下载自 \(source.name)", items: items.map { folder.appendingPathComponent($0.name) },
                    changed: [folder.path]) { url in
            guard let item = byName[url.lastPathComponent] else { throw FileProblem.message("无法识别远程文件名") }
            if client.vault == nil, !item.directory, item.size >= TransferCenter.minimum {
                let path = try source.child(item.name)
                let stamp = try RemoteStamp.read(path, client: client)
                try center.prepare(.remote(path, stamp), target: url)
            } else {
                try client.download(item, from: source, into: folder)
            }
        }
    }
}

private extension RemoteItem {
    var columnSize: String {
        size >= 0 && !directory ? MTPStore.formatSize(UInt64(size)) : "—"
    }
}

extension SortOrder {
    func remotePrecedes(_ a: RemoteItem, _ b: RemoteItem) -> Bool {
        if a.directory != b.directory { return a.directory }
        let (x, y) = ascending ? (a, b) : (b, a)
        if field == .size, !x.directory, x.size != y.size { return x.size < y.size }
        return x.name.localizedStandardCompare(y.name) == .orderedAscending
    }
}
