import SwiftUI

struct DiskPanel: View {
    enum Category: String, CaseIterable {
        case tree = "目录占用", large = "大文件", stale = "一年未改", caches = "缓存与临时文件", copies = "重复副本", selected = "待清理"
    }
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var root: URL?
    @AppStorage("disk.hidden") private var hidden = false
    @AppStorage("disk.findDuplicates") private var findDuplicates = false
    @AppStorage("disk.category") private var lastCategory = Category.tree
    @State private var category = Category.tree
    @State private var path = ""
    @State private var result: DiskUsage?
    @State private var selection = Set<String>()
    @State private var scanning: Task<Void, Never>?
    @State private var message = "选择文件夹或磁盘，按需分析实际占用。扫描不会更改文件。"
    @State private var confirm = false
    @State private var count = 0

    var body: some View {
        WorkPanel(title: WorkTool.disk.rawValue, icon: "chart.pie") {
            HStack {
                FolderChoice(title: "扫描位置", folder: $root).disabled(scanning != nil)
                Toggle("含隐藏项", isOn: $hidden).disabled(scanning != nil)
                Toggle("查找重复", isOn: $findDuplicates).disabled(scanning != nil)
                    .help("会读取同大小文件的内容，可能触发云盘下载")
                Button(scanning == nil ? "开始分析" : "停止") { if scanning == nil { start() } else { stop() } }
                    .disabled(root == nil)
            }
            if let result {
                usage(result)
                Picker("分类", selection: $category) {
                    ForEach(Category.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                rows(result)
                HStack {
                    let size = selection.reduce(Int64(0)) { $0 + (result.snapshot.files[$1]?.stamp.allocated ?? 0) }
                    Text("已选 \(selection.count) 项 · 占用约 \(size.storageText)").lineLimit(1)
                    Spacer()
                    Button("清空选择") { selection = [] }.disabled(selection.isEmpty)
                    Button("移到废纸篓…") { confirm = true }.disabled(selection.isEmpty)
                }
            } else {
                Spacer()
                if scanning != nil { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
                Text(scanning == nil ? message : "正在扫描 · 已检查 \(count) 项")
                    .frame(maxWidth: .infinity).foregroundStyle(.secondary)
                Spacer()
            }
            Text("清理只处理勾选的普通文件。应用包内部、硬链接和保留的重复原件不可选。腾出空间还需手动清空废纸篓。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            category = lastCategory
            root = workspace.local.currentDirectory
        }
        .onChange(of: root) { clear() }.onChange(of: hidden) { clear() }.onChange(of: findDuplicates) { clear() }
        .onChange(of: category) { _, value in
            if value != .selected { lastCategory = value }
            path = ""
        }
        .onDisappear { stop() }
        .alert("将 \(selection.count) 项移到废纸篓？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("移到废纸篓", role: .destructive) { trash() }
        } message: {
            Text(selection.sorted().prefix(6).joined(separator: "\n") +
                 (selection.count > 6 ? "\n另有 \(selection.count - 6) 项" : "") + "\n扫描后有变化的文件会跳过。")
        }
    }

    private func usage(_ report: DiskUsage) -> some View {
        let items = report.children[path] ?? []
        let total = items.reduce(Int64(0)) { $0 + $1.bytes }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                if category == .tree {
                    Button { path = (path as NSString).deletingLastPathComponent } label: { Image(systemName: "arrow.up") }
                        .disabled(path.isEmpty)
                }
                Text(path.isEmpty ? report.snapshot.root.url.folderLabel : path).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(total.storageText).bold()
                Text("· \(items.count) 项 · 全部跳过 \(report.snapshot.skipped) 项").foregroundStyle(.secondary)
            }
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(Array(items.prefix(7).enumerated()), id: \.element.id) { i, item in
                        color(i).frame(width: proxy.size.width * CGFloat(item.bytes) / CGFloat(max(total, 1)))
                            .help("\(item.entry.name)   \(item.bytes.storageText)")
                    }
                    Spacer(minLength: 0)
                }.background(Color.rule).clipShape(Capsule())
            }.frame(height: 10)
        }
    }

    private func color(_ i: Int) -> Color {
        [Color.brand, .blue, .indigo, .orange, .cyan, .pink, .purple][i % 7]
    }

    private func rows(_ report: DiskUsage) -> some View {
        let items = filtered(report)
        return List {
            ForEach(items, id: \.id) { item in
                HStack(spacing: 9) {
                    Toggle("", isOn: membership(item.id, in: $selection)).labelsHidden().disabled(!report.mayTrash(item))
                    Image(systemName: item.directory ? "folder.fill" : "doc")
                        .foregroundStyle(item.directory ? Color.folder : .secondaryInk)
                    Button {
                        if item.directory { path = item.id }
                        else { workspace.local.reveal(item.id, under: report.snapshot.root.url) }
                    } label: {
                        Text(category == .tree ? item.entry.name : item.id).lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(.plain).help(item.id)
                    if let keep = report.originals[item.id] {
                        Button {
                            workspace.local.reveal(keep, under: report.snapshot.root.url)
                        } label: { Label("保留原件", systemImage: "shield.checkered") }
                            .buttonStyle(.plain).foregroundStyle(Color.brand).font(.caption)
                            .help("显示保留的文件 · " + keep)
                    }
                    Spacer()
                    if item.directory {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    GeometryReader { proxy in
                        Capsule().fill(Color.brand.opacity(0.65))
                            .frame(width: proxy.size.width * CGFloat(item.bytes) / CGFloat(max(items.first?.bytes ?? 0, 1)))
                    }.frame(width: 90, height: 6).background(Color.rule, in: Capsule())
                    Text(item.bytes.storageText).monospacedDigit().frame(width: 85, alignment: .trailing)
                }.padding(.vertical, 3)
            }
        }.overlay {
            if items.isEmpty {
                Text(category == .copies && !findDuplicates ? "勾选“查找重复”后重新分析。" : "没有匹配项")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func filtered(_ report: DiskUsage) -> [UsageItem] {
        let year = Date().addingTimeInterval(-365 * 86400)
        switch category {
        case .tree: return report.children[path] ?? []
        case .large: return report.entries.filter { !$0.directory && $0.bytes >= 100_000_000 }
        case .stale: return report.entries.filter { !$0.directory && $0.entry.stamp.modified < year }
        case .caches:
            return report.entries.filter {
                let name = $0.entry.name.lowercased()
                return !$0.directory && ($0.id.lowercased().split(separator: "/").contains("caches")
                    || [".tmp", ".log", ".cache", ".temp"].contains(where: name.hasSuffix))
            }
        case .copies: return report.entries.filter { report.originals[$0.id] != nil }
        case .selected: return report.entries.filter { selection.contains($0.id) }
        }
    }

    private func start() {
        guard let root else { return }
        clear()
        let include = hidden, compare = findDuplicates
        scanning = Task.detached(priority: .utility) {
            do {
                let analysis = try DiskUsage.analyze(root, hidden: include, compare: compare) { value in
                    DispatchQueue.main.async { count = value }
                }
                await MainActor.run { if !Task.isCancelled { result = analysis; scanning = nil } }
            } catch {
                await MainActor.run { if !Task.isCancelled { message = error.localizedDescription; scanning = nil } }
            }
        }
    }
    private func clear() {
        if category == .selected { category = lastCategory }
        path = ""
        count = 0
        selection = []
        result = nil
    }
    private func stop() {
        if scanning != nil { message = "分析已停止。" }
        scanning?.cancel()
        scanning = nil
    }
    private func trash() {
        guard let result else { return }
        let base = result.snapshot.root.url
        let urls = selection.map { base.appendingPathComponent($0) }
        workspace.jobs.submit("清理", items: urls, changed: Set(urls.map { $0.deletingLastPathComponent().path })) { url in
            let key = url.pathComponents.dropFirst(base.pathComponents.count).joined(separator: "/")
            try FileManager.default.trashItem(at: result.checkedForTrash(key), resultingItemURL: nil)
        }
        dismiss()
    }
}

private extension LocalStore {
    func reveal(_ path: String, under root: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(path)])
    }
}
