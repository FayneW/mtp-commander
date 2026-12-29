import SwiftUI

struct ArchiveMember: Identifiable {
    var id: String { path }
    let path: String
    let directory: Bool
    var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    var canExtract: Bool {
        !path.contains(where: { "*?[\\]".contains($0) }) && !path.hasPrefix("/")
            && path.split(separator: "/").allSatisfy { FileRules.validName(String($0)) }
    }
}

enum ArchiveIndex {
    static func read(_ url: URL) throws -> [ArchiveMember] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        task.arguments = ["-tf", url.path]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw FileProblem.message("系统归档工具无法读取此压缩包，文件可能已加密或格式不受支持。")
        }
        var index: [String: ArchiveMember] = [:]
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            guard !line.hasPrefix("/") else { continue }
            let parts = line.split(separator: "/").filter { $0 != "." }
            guard parts.count <= 256, !parts.contains("..") else { continue }
            var path = ""
            for (i, part) in parts.enumerated() {
                path += (i == 0 ? "" : "/") + part
                index[path] = ArchiveMember(path: path, directory: i + 1 < parts.count || line.hasSuffix("/"))
            }
        }
        return index.values.sorted {
            if $0.directory != $1.directory { return $0.directory }
            return $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
    }
}

struct ArchiveBrowser: View {
    let url: URL
    let jobs: FileJobs
    @Environment(\.dismiss) private var dismiss
    @State private var members: [ArchiveMember] = []
    @State private var directory = ""
    @State private var query = ""
    @State private var error: String?
    @State private var loading = true
    @State private var stamp: FileStamp?
    @State private var editing: ArchiveMember?
    @State private var draft = ""
    @State private var pending: ArchiveChange?
    @State private var pendingName = ""
    @State private var backupName = ""
    @State private var failure: AlertMessage?
    private var writable: Bool { ArchiveEditing.format(url) != nil && stamp?.regular == true && stamp?.links == 1 }

    private var visible: [ArchiveMember] {
        members.filter {
            guard $0.path.hasPrefix(directory) else { return false }
            let relative = $0.path.dropFirst(directory.count)
            return query.isEmpty ? !relative.contains("/") : relative.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "archivebox").foregroundStyle(Color.brand)
                Text(url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                if editing == nil {
                    TextField("在压缩包内查找", text: $query).frame(width: 165)
                    if writable { Button("添加文件…") { selectFile(nil) } }
                }
            }
            if let editing {
                Text(editing.path).lineLimit(1).truncationMode(.middle)
                TextEditor(text: $draft).font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden).padding(8).background(Color.paper)
                HStack {
                    Text("UTF-8 · 保存时会备份原压缩包").font(.caption)
                    Spacer()
                    Button("取消编辑") { self.editing = nil }
                    Button("保存到压缩包") { write(.edit(draft), path: editing.path) }
                        .keyboardShortcut("s").buttonStyle(.borderedProminent)
                }
            } else {
                HStack {
                    Button {
                        let parent = directory.split(separator: "/").dropLast().joined(separator: "/")
                        directory = parent.isEmpty ? "" : parent + "/"
                        query = ""
                    } label: { Image(systemName: "arrow.up") }.disabled(directory.isEmpty)
                    Text("/" + directory).lineLimit(1).truncationMode(.head)
                }
                List(visible) { member in
                    HStack {
                        Image(systemName: member.directory ? "folder.fill" : "doc").foregroundStyle(Color.folder)
                        Text(query.isEmpty ? member.name : member.path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if member.directory {
                            Button("进入") { directory = member.path + "/"; query = "" }
                        }
                        if writable && !member.directory {
                            Button("编辑") { loadText(member) }
                            Menu {
                                Button("替换文件…") { selectFile(member) }
                                Button("从压缩包移除…", role: .destructive) { pendingName = member.path; pending = .remove }
                            } label: { Image(systemName: "ellipsis.circle") }
                                .menuStyle(.borderlessButton).fixedSize()
                        }
                        Button("提取") {
                            jobs.extract([url], subfolder: true, member: member)
                            dismiss()
                        }.disabled(!member.canExtract)
                    }.padding(.vertical, 3)
                }
                .overlay {
                    if loading { ProgressView().controlSize(.small) }
                    else if visible.isEmpty { Text(error ?? "没有项目").foregroundStyle(.secondary) }
                }
                HStack {
                    Text(backupName.isEmpty ? (writable ? "修改时在原目录保留 .bak 备份" : "只读浏览") : "已备份 · " + backupName)
                        .font(.caption).lineLimit(1).truncationMode(.middle).help(backupName).foregroundStyle(.secondary)
                    Spacer()
                    Button("全部解压") { jobs.extract([url], subfolder: true); dismiss() }.disabled(loading || error != nil)
                    Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20).frame(width: 680, height: 460)
        .disabled(loading)
        .overlay { if loading && (editing != nil || !members.isEmpty) { ProgressView() } }
        .interactiveDismissDisabled(loading || editing != nil)
        .alert("更新压缩包？", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { change in
            Button("取消", role: .cancel) {}
            Button("确认") { write(change, path: pendingName) }
        } message: { change in
            Text("\(change.operation == 3 ? "移除" : (change.operation == 2 ? "添加" : "替换"))「\(pendingName)」。原压缩包会保留为 .bak 文件。")
        }
        .alert(item: $failure) { Alert(title: Text("无法编辑归档"), message: Text($0.text)) }
        .task { await refresh() }
    }

    private func refresh() async {
        do {
            let result = try await Task.detached(priority: .utility) { (try FileStamp(url), try ArchiveIndex.read(url)) }.value
            (stamp, members) = result
        } catch { self.error = error.localizedDescription; stamp = nil }
        loading = false
    }

    private func selectFile(_ member: ArchiveMember?) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        guard picker.runModal() == .OK, let file = picker.url else { return }
        pendingName = member?.path ?? directory + file.lastPathComponent
        pending = member == nil ? .add(file) : .replace(file)
    }

    private func loadText(_ item: ArchiveMember) {
        loading = true
        Task {
            do {
                draft = try await Task.detached(priority: .utility) { try ArchiveEditing.text(in: url, path: item.path) }.value
                editing = item
            } catch { failure = AlertMessage(text: error.localizedDescription) }
            loading = false
        }
    }

    private func write(_ change: ArchiveChange, path: String) {
        guard let stamp else { return }
        loading = true
        Task {
            do {
                let backup = try await Task.detached(priority: .utility) {
                    try ArchiveEditing.update(url, expected: stamp, path: path, change: change)
                }.value
                backupName = backup.lastPathComponent
                editing = nil
                query = ""
                directory = ""
                await refresh()
            } catch {
                failure = AlertMessage(text: error.localizedDescription)
                loading = false
            }
        }
    }
}
