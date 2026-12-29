import SwiftUI
import AppKit
import UniformTypeIdentifiers

private enum DeviceSheet: Identifiable {
    case newFolder
    case rename(MTPEntry)
    case move(Set<UInt32>)
    case copy(Set<UInt32>)
    case info(MTPEntry)

    var id: String {
        switch self {
        case .newFolder:
            return "newFolder"
        case .rename(let entry):
            return "rename-\(entry.id)"
        case .move(let ids):
            return "move-\(ids.sorted().map { String($0) }.joined(separator: ","))"
        case .copy(let ids):
            return "copy-\(ids.sorted().map { String($0) }.joined(separator: ","))"
        case .info(let entry):
            return "info-\(entry.id)"
        }
    }
}

struct DevicePaneView: View {
    @ObservedObject var pane: PaneState
    @ObservedObject var store: MTPStore
    let downloadDirectory: () -> URL
    @State private var selection: Set<UInt32> = []
    @State private var filterText = ""
    @State private var sheet: DeviceSheet?
    @State private var sheetText = ""
    @State private var destinationFolderId: UInt32? = 0
    @State private var showDeleteConfirm = false
    @State private var infoText = ""
    @State private var devicePathText = ""
    @State private var isDropTargeted = false
    @FocusState private var pathFieldFocused: Bool

    private var filteredEntries: [MTPEntry] {
        let entries = store.entries(folderId: pane.deviceFolderId)
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            return entries
        }
        return entries.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var currentDevicePath: String {
        return store.pathNodes(folderId: pane.deviceFolderId).map { $0.name }.joined(separator: "/")
    }

    var body: some View {
        Group {
            if store.deviceInfo == nil {
                disconnectedContent
            } else {
                VStack(spacing: 0) {
                    header
                    Divider()
                    columnHeader
                    Divider()
                    listContent
                }
            }
        }
        .onAppear {
            devicePathText = currentDevicePath
        }
        .onChange(of: filterText) { _, _ in selection.removeAll() }
        .onChange(of: pane.deviceFolderId) { _, _ in
            selection.removeAll()
            if !pathFieldFocused {
                devicePathText = currentDevicePath
            }
        }
        .onChange(of: pathFieldFocused) { _, focused in
            if !focused {
                devicePathText = currentDevicePath
            }
        }
        .onChange(of: store.rootName) { _, _ in
            if !pathFieldFocused {
                devicePathText = currentDevicePath
            }
        }
        .onChange(of: store.deviceInfo != nil) { _, connected in
            if connected && !pathFieldFocused {
                devicePathText = currentDevicePath
            }
        }
        .onChange(of: store.deviceInfo) { _, _ in
            if pane.deviceFolderId != 0 && store.folderNode(id: pane.deviceFolderId) == nil {
                pane.resetDeviceNavigation()
            }
        }
        .confirmationDialog("删除所选项目", isPresented: $showDeleteConfirm) {
            Button("删除", role: .destructive) {
                store.delete(ids: selection)
                selection.removeAll()
            }
            Button("取消", role: .cancel) {
            }
        } message: {
            Text("删除后无法恢复，确定继续吗？")
        }
        .sheet(item: $sheet) { item in
            sheetContent(item)
        }
    }

    private var disconnectedContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Picker("来源", selection: $pane.kind) {
                    Text("本地").tag(PaneKind.local)
                    Text("设备").tag(PaneKind.device)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 110)
                Spacer()
            }
            .padding(10)
            Divider()
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: "externaldrive.badge.questionmark")
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                Text("未连接 MTP 设备")
                    .font(.title3.weight(.semibold))
                if store.isConnecting {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在扫描并连接 MTP 设备…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("连接并解锁设备后会自动识别")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Button("扫描并连接设备") {
                    store.connect(manual: true)
                }
                .disabled(store.isConnecting)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Picker("来源", selection: $pane.kind) {
                    Text("本地").tag(PaneKind.local)
                    Text("设备").tag(PaneKind.device)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 110)
                Spacer(minLength: 4)
                if store.isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                }
                Button {
                    store.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(store.isRefreshing || store.transfer != nil)
                .help("刷新设备内容")

                Button {
                    sheetText = ""
                    sheet = .newFolder
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .buttonStyle(.borderless)
                .disabled(store.transfer != nil)
                .help("在当前文件夹下新建文件夹")

                Button {
                    renameSelected()
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .disabled(selection.count != 1 || store.transfer != nil)
                .help("重命名")

                Button {
                    deleteSelected()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .disabled(selection.isEmpty || store.transfer != nil)
                .help("删除")

                Button {
                    downloadSelected()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .buttonStyle(.borderless)
                .disabled(selection.isEmpty || store.transfer != nil)
                .help("下载到本地当前文件夹")

                Menu {
                    Button("移动到…") {
                        moveSelected()
                    }
                    .disabled(selection.isEmpty || store.transfer != nil)
                    Button("复制到…") {
                        copySelected()
                    }
                    .disabled(selection.isEmpty || store.transfer != nil)
                    Divider()
                    Button("属性") {
                        infoSelected()
                    }
                    .disabled(selection.count != 1)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("更多操作")
            }
            HStack(spacing: 4) {
                Button {
                    pane.deviceGoBack()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.borderless)
                .disabled(!pane.canDeviceGoBack)
                .help("后退")

                Button {
                    pane.deviceGoForward()
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(.borderless)
                .disabled(!pane.canDeviceGoForward)
                .help("前进")

                Button {
                    goUp()
                } label: {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(.borderless)
                .disabled(pane.deviceFolderId == 0)
                .help("返回上一级")

                HStack(spacing: 4) {
                    Image(systemName: "folder")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("输入设备路径后按回车", text: $devicePathText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .focused($pathFieldFocused)
                        .onSubmit {
                            submitDevicePath()
                        }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
                )

                HStack(spacing: 3) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("过滤", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .frame(width: 68)
                }
            }
        }
        .padding(10)
    }

    private var columnHeader: some View {
        HStack(spacing: 12) {
            Text("名称")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 60)
            Text("大小")
                .frame(width: 80, alignment: .trailing)
            Text("修改时间")
                .frame(width: 130, alignment: .leading)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var listContent: some View {
        Group {
            if filteredEntries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "folder")
                        .font(.system(size: 36))
                        .foregroundStyle(.tertiary)
                    Text("空文件夹")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    ForEach(filteredEntries) { entry in
                        row(entry)
                            .tag(entry.id)
                            .contentShape(Rectangle())
                            .contextMenu {
                                contextMenu(entry)
                            }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .contextMenu(forSelectionType: UInt32.self) { _ in
                } primaryAction: { ids in
                    if let entry = filteredEntries.first(where: { ids.contains($0.id) }) { openEntry(entry) }
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .overlay {
            if isDropTargeted {
                Rectangle()
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
    }

    private func row(_ entry: MTPEntry) -> some View {
        HStack(spacing: 12) {
            DragHandleView(urls: [], deviceIds: dragIds(for: entry))
                .frame(width: 12, height: 16)
                .help("拖拽到本地栏下载")
            Image(systemName: entry.iconName)
                .foregroundStyle(entry.isFolder ? Color.folder : Color.accentColor)
                .frame(width: 20)
            Text(entry.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(entry.sizeText)
                .frame(width: 80, alignment: .trailing)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Text(entry.dateText)
                .frame(width: 130, alignment: .leading)
                .lineLimit(1)
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 12))
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func contextMenu(_ entry: MTPEntry) -> some View {
        switch entry {
        case .folder(let folder):
            Button("打开") {
                pane.navigateDevice(to: folder.id)
            }
            Button("下载到本地") {
                downloadEntries([entry])
            }
        case .file:
            Button("下载到本地") {
                downloadEntries([entry])
            }
        }
        Divider()
        Button("重命名…") {
            sheetText = entry.name
            sheet = .rename(entry)
        }
        Button("移动到…") {
            destinationFolderId = pane.deviceFolderId
            sheet = .move([entry.id])
        }
        Button("复制到…") {
            destinationFolderId = pane.deviceFolderId
            sheet = .copy([entry.id])
        }
        Button("删除", role: .destructive) {
            selection = [entry.id]
            showDeleteConfirm = true
        }
        Divider()
        Button("属性") {
            infoText = entry.infoText
            sheet = .info(entry)
        }
    }

    @ViewBuilder
    private func sheetContent(_ item: DeviceSheet) -> some View {
        switch item {
        case .newFolder:
            promptSheet(title: "新建文件夹", placeholder: "文件夹名称", confirmTitle: "创建") {
                store.createFolder(name: sheetText, to: pane.deviceFolderId)
            }
        case .rename:
            promptSheet(title: "重命名", placeholder: "新名称", confirmTitle: "重命名") {
                confirmRename()
            }
        case .move:
            folderPickerSheet(title: "移动到", confirmTitle: "移动") {
                confirmMove()
            }
        case .copy:
            folderPickerSheet(title: "复制到", confirmTitle: "复制") {
                confirmCopy()
            }
        case .info:
            infoSheet(title: "属性", text: infoText)
        }
    }

    private func promptSheet(title: String, placeholder: String, confirmTitle: String, onConfirm: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.headline)
            TextField(placeholder, text: $sheetText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .onSubmit {
                    guard FileRules.validName(sheetText.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
                    onConfirm()
                    sheet = nil
                }
            HStack {
                Spacer()
                Button("取消") {
                    sheet = nil
                }
                Button(confirmTitle) {
                    onConfirm()
                    sheet = nil
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!FileRules.validName(sheetText.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func folderPickerSheet(title: String, confirmTitle: String, onConfirm: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            FolderPickerView(root: rootFolderNode, selectedId: $destinationFolderId)
                .frame(width: 340, height: 320)
                .border(Color(nsColor: .separatorColor))
            HStack {
                Spacer()
                Button("取消") {
                    sheet = nil
                }
                Button(confirmTitle) {
                    onConfirm()
                    sheet = nil
                }
                .keyboardShortcut(.defaultAction)
                .disabled(destinationFolderId == nil)
            }
        }
        .padding(20)
    }

    private func infoSheet(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)
            Text(text)
                .font(.system(size: 12))
                .textSelection(.enabled)
                .frame(width: 360, alignment: .leading)
            HStack {
                Spacer()
                Button("关闭") {
                    sheet = nil
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    private var rootFolderNode: FolderNode {
        store.folderNode(id: 0) ?? FolderNode(id: 0, parentId: 0, storageId: 0, name: store.rootName, children: nil)
    }

    private func submitDevicePath() {
        if let folderId = store.resolveFolderPath(devicePathText) {
            pane.navigateDevice(to: folderId)
            devicePathText = currentDevicePath
        } else {
            store.alertMessage = AlertMessage(text: "设备上找不到路径：\(devicePathText)")
        }
        pathFieldFocused = false
    }

    private func goUp() {
        let nodes = store.pathNodes(folderId: pane.deviceFolderId)
        guard nodes.count >= 2 else {
            return
        }
        pane.navigateDevice(to: nodes[nodes.count - 2].id)
    }

    private func openEntry(_ entry: MTPEntry) {
        switch entry {
        case .folder(let folder):
            pane.navigateDevice(to: folder.id)
        case .file:
            downloadEntries([entry])
        }
    }

    private func selectedEntries() -> [MTPEntry] {
        var result: [MTPEntry] = []
        for entry in filteredEntries {
            if selection.contains(entry.id) {
                result.append(entry)
            }
        }
        return result
    }

    private func renameSelected() {
        let entries = selectedEntries()
        guard entries.count == 1, let entry = entries.first else {
            return
        }
        sheetText = entry.name
        sheet = .rename(entry)
    }

    private func confirmRename() {
        guard case .rename(let entry) = sheet else {
            return
        }
        store.rename(entry: entry, newName: sheetText)
    }

    private func deleteSelected() {
        guard !selection.isEmpty else {
            return
        }
        showDeleteConfirm = true
    }

    private func moveSelected() {
        guard !selection.isEmpty else {
            return
        }
        destinationFolderId = pane.deviceFolderId
        sheet = .move(selection)
    }

    private func copySelected() {
        guard !selection.isEmpty else {
            return
        }
        destinationFolderId = pane.deviceFolderId
        sheet = .copy(selection)
    }

    private func confirmMove() {
        guard case .move(let ids) = sheet else {
            return
        }
        store.move(ids: ids, to: destinationFolderId ?? 0)
    }

    private func confirmCopy() {
        guard case .copy(let ids) = sheet else {
            return
        }
        store.copy(ids: ids, to: destinationFolderId ?? 0)
    }

    private func downloadSelected() {
        let entries = selectedEntries()
        guard !entries.isEmpty else {
            return
        }
        downloadEntries(entries)
    }

    private func downloadEntries(_ entries: [MTPEntry]) {
        store.downloadEntries(ids: entries.map(\.id), to: downloadDirectory())
    }

    private func infoSelected() {
        let entries = selectedEntries()
        guard entries.count == 1, let entry = entries.first else {
            return
        }
        infoText = entry.infoText
        sheet = .info(entry)
    }

    private func dragIds(for entry: MTPEntry) -> [UInt32] {
        if selection.contains(entry.id) && !selection.isEmpty {
            return Array(selection)
        }
        return [entry.id]
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard store.transfer == nil else { return false }
        let target = pane.deviceFolderId
        return DropLoader.load(providers) { urls in
            store.upload(urls: urls, to: target)
        }
    }
}

private struct FolderPickerView: View {
    let root: FolderNode
    @Binding var selectedId: UInt32?

    var body: some View {
        List([root], children: \.children, selection: $selectedId) { node in
            HStack(spacing: 6) {
                Image(systemName: node.id == 0 ? "internaldrive" : "folder.fill")
                    .foregroundStyle(node.id == 0 ? Color.accentColor : Color.folder)
                Text(node.name)
                    .lineLimit(1)
            }
            .tag(node.id)
        }
        .listStyle(.sidebar)
    }
}
