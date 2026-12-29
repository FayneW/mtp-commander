import SwiftUI

struct FileSheet: View {
    let workspace: Workspace
    let dialog: FileDialog

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var target: URL?
    @AppStorage("archive.format") private var format = ArchiveFormat.zip
    @AppStorage("transfer.keepBoth") private var keepBoth = false
    @AppStorage("transfer.preferClone") private var preferClone = true
    @State private var plan = RenamePlan()
    @State private var error = ""
    @State private var folderSize = ""
    @State private var sizeTask: Task<Void, Never>?
    @State private var differences: [String] = []
    @State private var comparing = false

    private var items: [LocalEntry] { dialog.entries }
    private var urls: [URL] { items.map(\.url) }
    private var valid: Bool {
        switch dialog.action {
        case .info, .compare: return true
        case .server, .save: return !name.trimmingCharacters(in: .whitespaces).isEmpty
        case .copy, .move: return target != nil
        case .batch: return !plan.find.isEmpty || !plan.prefix.isEmpty || plan.number
        default: return FileRules.validName(name)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(dialog.action.rawValue).font(.title3.weight(.semibold))
            content
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                if dialog.action != .info && dialog.action != .compare {
                    Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                Button(confirmation) { confirm() }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(24).frame(width: 455)
        .onAppear {
            switch dialog.action {
            case .rename: name = items.first?.name ?? ""
            case .save: name = "工作区 \(workspace.saved.count + 1)"
            case .compress:
                name = items.count == 1 ? (items[0].isDirectory ? items[0].name :
                        items[0].url.deletingPathExtension().lastPathComponent) : "归档"
            case .move, .copy, .compare: target = dialog.destinations.first
            default: break
            }
        }
        .onDisappear { sizeTask?.cancel() }
    }

    private var confirmation: String {
        switch dialog.action {
        case .info, .compare: return "关闭"
        case .copy: return "复制"
        case .move: return "移动"
        case .server: return "连接"
        case .save: return "保存"
        case .newFolder, .newFile: return "创建"
        default: return dialog.action.rawValue
        }
    }

    @ViewBuilder private var content: some View {
        switch dialog.action {
        case .save:
            Text("保存各栏的路径、标签页、排序和视图方式。").foregroundStyle(.secondary)
            TextField("工作区名称", text: $name)
        case .server:
            TextField("smb://服务器/共享文件夹", text: $name)
            Text("支持 SMB、AFP 和 WebDAV（以 dav:// 或 davs:// 开头）。由系统处理登录，挂载后可从侧边栏打开。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .info:
            if let first = items.first {
                Text(workspace.local.infoText(for: first)).textSelection(.enabled)
                if first.isDirectory || first.isPackage {
                    if folderSize.isEmpty {
                        Button("计算文件夹大小") {
                            folderSize = "计算中…"
                            sizeTask = Task.detached(priority: .utility) {
                                let result = DirectoryReader.folderSize(first.url) { Task.isCancelled }
                                if Task.isCancelled { return }
                                await MainActor.run {
                                    folderSize = "大小  " + MTPStore.formatSize(result.bytes) +
                                        (result.skipped > 0 ? "（跳过 \(result.skipped) 项）" : "")
                                }
                            }
                        }
                    } else { Text(folderSize) }
                }
            }
        case .move, .copy, .compare:
            destinationPicker
        case .batch:
            TextField("添加前缀", text: $plan.prefix)
            HStack {
                TextField("查找", text: $plan.find)
                TextField("替换为", text: $plan.replacement)
            }
            Toggle("在扩展名前添加序号（-001、-002…）", isOn: $plan.number)
            Text("预览 · 共 \(items.count) 项").foregroundStyle(.secondary)
            ForEach(Array(items.prefix(5).enumerated()), id: \.offset) { i, item in
                HStack {
                    Text(item.name)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text((try? plan.target(item, index: i).lastPathComponent) ?? "无效名称")
                }.lineLimit(1).truncationMode(.middle)
            }
        case .compress:
            Picker("格式", selection: $format) {
                ForEach(ArchiveFormat.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            HStack { TextField("压缩包名称", text: $name); Text("." + format.fileExtension) }
        default:
            Text(dialog.directory.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            TextField("名称", text: $name)
        }
    }

    @ViewBuilder private var destinationPicker: some View {
        if dialog.action == .compare {
            Text("按名称、大小和修改时间比较当前层级，不包含隐藏项目。")
                .font(.callout).foregroundStyle(.secondary)
            Text(dialog.directory.path).lineLimit(1).truncationMode(.middle)
        } else {
            Text("已选 \(items.count) 项").foregroundStyle(.secondary)
        }
        VStack(alignment: .leading) {
            ForEach(dialog.destinations, id: \.path) { url in
                Button { target = url } label: {
                    HStack {
                        Image(systemName: url == target ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.brand)
                        Text(url.path).lineLimit(1).truncationMode(.middle)
                    }
                }.buttonStyle(.plain)
            }
            if let target, !dialog.destinations.contains(target) {
                Text(target.path).lineLimit(1).truncationMode(.middle)
            }
        }
        Button("选择其他文件夹…") {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            if panel.runModal() == .OK { target = panel.url }
        }
        if dialog.action == .compare {
            if comparing { ProgressView().controlSize(.small) }
            else {
                List(differences, id: \.self) { Text($0).lineLimit(1).truncationMode(.middle) }
                    .frame(height: 160)
            }
            Color.clear.frame(height: 0).task(id: target) { await compare() }
        } else {
            if dialog.action == .copy && items.contains(where: { !$0.isDirectory && $0.size >= UInt64(TransferCenter.minimum) }) {
                Toggle("同卷优先快速克隆，节省读写", isOn: $preferClone)
                Text("未克隆的 32 MiB 及以上单文件支持在任务队列中暂停和续传。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("同名时自动编号，保留两个文件", isOn: $keepBoth)
            if !keepBoth { Text("同名项目会跳过，并在完成时提示。").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func compare() async {
        guard let target else { return }
        comparing = true
        let source = dialog.directory
        let hidden = workspace.local.showHiddenFiles
        let result = await Task.detached(priority: .utility) {
            do {
                let a = try DirectoryReader.read(source, hidden: hidden).entries
                let b = try DirectoryReader.read(target, hidden: hidden).entries
                let src = Dictionary(a.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
                let dst = Dictionary(b.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
                var rows: [String] = []
                for name in Set(src.keys).union(dst.keys).sorted() {
                    guard let x = src[name] else { rows.append("仅目标有    " + name); continue }
                    guard let y = dst[name] else { rows.append("仅当前有    " + name); continue }
                    if x.size != y.size || x.isDirectory != y.isDirectory || x.modificationDate != y.modificationDate {
                        rows.append("属性不同    " + name)
                    }
                }
                return rows.isEmpty ? ["未发现属性差异"] : rows
            } catch { return [error.localizedDescription] }
        }.value
        guard !Task.isCancelled else { return }
        differences = result
        comparing = false
    }

    private func confirm() {
        do {
            let jobs = workspace.jobs
            switch dialog.action {
            case .newFile, .newFolder: jobs.create(name, in: dialog.directory, file: dialog.action == .newFile)
            case .rename:
                if let item = items.first {
                    jobs.rename([(item.url, try FileRules.child(name, in: item.url.deletingLastPathComponent()))])
                }
            case .batch:
                let pairs = try items.enumerated().map { ($1.url, try plan.target($1, index: $0)) }
                guard Set(pairs.map(\.1)).count == pairs.count else {
                    throw FileProblem.message("新名称有重复，请调整命名规则。")
                }
                jobs.rename(pairs)
            case .save: workspace.save(name)
            case .server:
                guard let url = URL(string: name), let scheme = url.scheme?.lowercased(),
                      ["smb", "afp", "dav", "davs"].contains(scheme), url.host != nil,
                      url.password == nil, NSWorkspace.shared.open(url) else {
                    throw FileProblem.message("无法打开此地址。请检查协议和地址，密码请在系统登录框中输入。")
                }
            case .compress: jobs.compress(urls, in: dialog.directory, name: name, format: format)
            case .copy, .move:
                if let target { jobs.transfer(urls, to: target, move: dialog.action == .move, keepBoth: keepBoth, preferClone: preferClone) }
            case .info, .compare: break
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
