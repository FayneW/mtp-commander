import SwiftUI
import ImageCaptureCore

struct IOSPanel: View {
    let workspace: Workspace
    @StateObject private var media = IOSMedia()
    @AppStorage("ios.section") private var documents = 0
    @State private var selection = Set<ObjectIdentifier>()
    @State private var query = ""
    @State private var documentBusy = false

    private var visibleFiles: [ICCameraFile] {
        guard !query.isEmpty else { return media.files }
        return media.files.filter { $0.name?.localizedCaseInsensitiveContains(query) == true }
    }
    private var busy: Bool { media.importing || documentBusy }

    var body: some View {
        WorkPanel(title: WorkTool.ios.rawValue, icon: "iphone", busy: busy) {
            Picker("类型", selection: $documents) {
                Text("照片与视频").tag(0)
                Text("文件共享").tag(1)
                Text("开发应用").tag(2)
            }.pickerStyle(.segmented).disabled(busy).labelsHidden()
            if documents != 0 {
                DocumentsView(workspace: workspace, busy: $documentBusy, shared: documents == 1).id(documents)
            } else {
                HStack {
                    Picker("设备", selection: Binding(get: { media.camera.map(ObjectIdentifier.init) }, set: { id in
                        media.select(media.devices.first { ObjectIdentifier($0) == id })
                    })) {
                        if media.devices.isEmpty { Text("未连接").tag(ObjectIdentifier?.none) }
                        ForEach(media.devices, id: \.self) { device in
                            Text(device.name ?? "iOS").tag(Optional(ObjectIdentifier(device)))
                        }
                    }
                    Button("重新连接") { media.stop(); media.start() }
                    TextField("过滤文件名", text: $query).frame(width: 180)
                }.disabled(media.importing)
                List(visibleFiles, id: \.self, selection: $selection) { file in
                    HStack {
                        Image(systemName: "photo").foregroundStyle(Color.brand)
                        Text(file.name ?? "未命名").lineLimit(1)
                        Spacer()
                        if let date = file.creationDate { Text(date, style: .date).foregroundStyle(.secondary) }
                        Text(file.fileSize.storageText).monospacedDigit().frame(width: 92, alignment: .trailing)
                    }.tag(ObjectIdentifier(file))
                }
                .overlay {
                    if visibleFiles.isEmpty {
                        ContentUnavailableView(media.camera == nil ? "等待连接" : "暂无可见媒体", systemImage: "iphone")
                    }
                }
                .disabled(media.importing)
                HStack {
                    Text(media.message).lineLimit(2).foregroundStyle(.secondary)
                    Spacer()
                    Button("续传导入…") { queueMedia() }
                        .disabled(selection.isEmpty || media.importing)
                        .help("在本面板暂停或继续，关闭面板会中断媒体读取并保留进度")
                    Button("导入所选 \(selection.count) 项…") {
                        if let folder = chooseDirectory(workspace) { media.download(selection, into: folder) }
                    }.disabled(selection.isEmpty || media.importing).buttonStyle(.borderedProminent)
                }
                .onAppear { workspace.mediaSession = media; media.start() }
                .onDisappear {
                    for row in workspace.jobs.transfers.rows where row.record.mobileKind == .media { row.signal?.cancel() }
                    workspace.mediaSession = nil
                    media.stop()
                }
                .onChange(of: query) { selection = [] }
                .onChange(of: media.camera) { selection = [] }
            }
            PhoneQueue(center: workspace.jobs.transfers)
        }.interactiveDismissDisabled(busy)
    }

    private func queueMedia() {
        guard let device = media.camera, let folder = chooseDirectory(workspace) else { return }
        do {
            let files = try media.files.filter { selection.contains(ObjectIdentifier($0)) }
                .map { try CameraSource.item($0, on: device) }
            let center = workspace.jobs.transfers
            media.message = "续传导入期间请保持本面板打开。"
            DispatchQueue.global(qos: .utility).async {
                for item in files {
                    do { try center.prepare(.mobile(item), target: FileRules.child(item.name, in: folder)) }
                    catch { DispatchQueue.main.async { media.message = error.localizedDescription } }
                }
            }
        } catch { media.message = error.localizedDescription }
    }
}

private struct PhoneQueue: View {
    @ObservedObject var center: TransferCenter
    var body: some View {
        let rows = center.rows.filter { $0.record.mobileKind == .media || $0.record.mobileKind == .documents }
        if !rows.isEmpty {
            ScrollView {
                ForEach(rows) { row in
                    HStack {
                        Text(row.record.title + " · " + row.record.target.lastPathComponent)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if let error = row.error { Text(error).foregroundStyle(.orange).lineLimit(1).help(error) }
                        ProgressView(value: Double(row.done), total: Double(max(row.record.size, 1))).frame(width: 100)
                        if let signal = row.signal {
                            Button("暂停") { signal.cancel() }
                        } else { Button("继续") { center.resume(row.id) } }
                    }.font(.caption)
                }
            }.frame(height: min(CGFloat(rows.count) * 30, 72))
        }
    }
}

private func chooseDirectory(_ workspace: Workspace) -> URL? {
    let panel = NSOpenPanel()
    panel.directoryURL = workspace.visibleLocal.first?.currentDirectory
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.prompt = "导入"
    return panel.runModal() == .OK ? panel.url : nil
}

private struct DocumentsView: View {
    typealias Endpoint = IOSDocuments.Endpoint
    typealias Location = IOSDocuments.Location
    let workspace: Workspace
    @Binding var busy: Bool
    let shared: Bool
    @State private var devices: [Endpoint] = []
    @State private var apps: [Endpoint] = []
    @State private var device: Endpoint?
    @State private var app: Endpoint?
    @State private var location: Location?
    @State private var files: [IOSDocuments.Item] = []
    @State private var selection: String?
    @State private var message = "需要 Xcode 和设备授权。仅能管理获准访问的开发应用文档。"

    var body: some View {
        HStack {
            Picker("设备", selection: $device) {
                Text("选择设备").tag(Endpoint?.none)
                ForEach(devices) { Text($0.name).tag(Optional($0)) }
            }
            Picker("应用", selection: $app) {
                Text("选择应用").tag(Endpoint?.none)
                ForEach(apps) { Text($0.name).tag(Optional($0)).help($0.id) }
            }.disabled(apps.isEmpty)
            Button("查找设备") { refresh() }
        }.disabled(busy)
        .onChange(of: device) {
            apps = []; app = nil; reset()
            if let device {
                perform({ try shared ? SharedDocuments.apps(device.id) : IOSDocuments.applications(device) }) { result in
                    apps = result
                    message = result.isEmpty ? (shared ? "没有启用文件共享的应用。" : "没有可浏览的开发应用。请检查设备授权。") : "选择应用浏览其 Documents 文件夹"
                }
            }
        }
        .onChange(of: app) {
            reset()
            if let device, let app { list(Location(device: device, application: app, shared: shared)) }
        }
        if let location {
            HStack {
                Button {
                    var parent = location
                    parent.folders.removeLast()
                    list(parent)
                } label: { Image(systemName: "chevron.left") }.disabled(location.folders.isEmpty)
                Text(location.path).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("刷新") { list(location) }
                Button("上传文件…") { upload(location) }
                Button("下载所选…") { download(location) }.disabled(!files.contains { $0.name == selection && !$0.directory })
            }.disabled(busy)
        }
        List(files, selection: $selection) { item in
            HStack {
                Image(systemName: item.directory ? "folder.fill" : "doc").foregroundStyle(Color.brand)
                Text(item.name)
                Spacer()
                if item.directory { Image(systemName: "chevron.right") }
                else if let size = item.size { Text(size.storageText) }
            }.contentShape(Rectangle()).tag(item.id)
        }.disabled(busy)
        .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { chosen in
            guard var location, let item = files.first(where: { chosen.contains($0.name) }) else { return }
            if item.directory { location.folders.append(item.name); list(location) }
            else { selection = item.name; download(location) }
        }
        .overlay {
            if busy { ProgressView().controlSize(.small) }
            else if files.isEmpty {
                ContentUnavailableView(location == nil ? "选择设备和应用" : "文件夹为空", systemImage: "folder")
            }
        }
        Text(message).foregroundStyle(.secondary).lineLimit(2)
            .onAppear {
                if shared { message = "连接并解锁设备后点“查找设备”。已开启文件共享的应用支持上传和下载续传。" }
            }
            .onReceive(workspace.jobs.transfers.$documentRevision.dropFirst()) { _ in
                if shared, let location, !busy { list(location) }
            }
    }

    private func reset() { location = nil; selection = nil; files = [] }
    private func refresh() {
        reset(); device = nil; app = nil; apps = []; devices = []
        perform({ try shared ? SharedDocuments.devices() : IOSDocuments.devices() }) { result in
            devices = result
            message = result.isEmpty ? "未发现设备。请连接、解锁并信任此电脑后重试。" : "请选择已授权的设备。"
        }
    }
    private func list(_ next: Location) {
        perform({ try next.list() }) { result in
            files = result
            selection = nil
            location = next
            message = "\(result.count) 项 · 双击文件夹打开，双击文件下载"
        }
    }
    private func upload(_ target: Location) {
        let picker = NSOpenPanel()
        picker.message = "上传到 \(target.device.name) 的 \(target.application.name) / \(target.path)"
        picker.prompt = "上传"
        picker.directoryURL = workspace.visibleLocal.first?.currentDirectory
        guard picker.runModal() == .OK, let file = picker.url else { return }
        if shared {
            let center = workspace.jobs.transfers
            perform({ try center.upload(file, to: .mobile(target.mobile)) }) { message = "已加入上传队列" }
        } else { perform({ try target.upload(file) }) { list(target) } }
    }
    private func download(_ source: Location) {
        guard let item = files.first(where: { $0.name == selection }), let folder = chooseDirectory(workspace) else { return }
        if shared {
            let center = workspace.jobs.transfers
            perform({
                let phone = try SharedDocuments(source.mobile)
                guard let file = try phone.stat(item.name) else { throw FileProblem.message("文档已移走。") }
                try center.prepare(.mobile(file), target: FileRules.child(file.name, in: folder))
            }) { message = "已加入下载队列" }
            return
        }
        perform({ try source.download(item, into: folder) }) {
            message = "已下载到 \(folder.path)"
            workspace.jobs.onChange?([folder.path])
        }
    }
    private func perform<T>(_ action: @escaping () throws -> T, done: @escaping (T) -> Void) {
        busy = true
        message = "正在访问设备…"
        Task { @MainActor in
            do {
                let value = try await Task.detached(priority: .utility, operation: action).value
                busy = false
                done(value)
            } catch { busy = false; message = error.localizedDescription }
        }
    }
}
