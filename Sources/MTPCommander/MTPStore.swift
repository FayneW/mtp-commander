import Foundation
import SwiftUI

final class MTPStore: ObservableObject {
    @Published var deviceInfo: DeviceInfo?
    @Published var folderTree: [FolderNode] = []
    @Published var files: [FileItem] = []
    @Published var isConnecting = false
    @Published var isRefreshing = false
    @Published var transfer: TransferState?
    @Published var alertMessage: AlertMessage?
    private let defaults: UserDefaults
    @Published private(set) var autoReconnectEnabled: Bool {
        didSet {
            if oldValue != autoReconnectEnabled { defaults.set(autoReconnectEnabled, forKey: "mtp.autoReconnect") }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        autoReconnectEnabled = defaults.object(forKey: "mtp.autoReconnect") as? Bool ?? true
    }

    let client = MTPClient()
    weak var resumable: TransferCenter?
    private func folder(for id: UInt32, storage: UInt32) -> MobileFolder? {
        guard let info = deviceInfo, !info.transferID.isEmpty, storage != 0 else { return nil }
        let nodes = pathNodes(folderId: id)
        guard nodes.last?.id == id, id == 0 || nodes.dropFirst().first?.parentId == 0 else { return nil }
        return MobileFolder(kind: .mtp, device: info.transferID, storage: storage, path: nodes.dropFirst().map(\.name))
    }
    var partialActive: Bool {
        resumable?.rows.contains { $0.record.mobileKind == .mtp && $0.signal != nil } == true
    }
    private let workQueue = DispatchQueue(label: "com.mtpcommander.work")
    private var monitor: USBMonitor?
    private var pendingConnection: DispatchWorkItem?
    private struct ListingKey: Hashable {
        let folder: UInt32
        let field: SortField
        let ascending: Bool
    }
    private var listingCache: [ListingKey: [MTPEntry]] = [:]

    func releaseCache() { listingCache.removeAll() }

    func startMonitoring() {
        guard monitor == nil else { return }
        let monitor = USBMonitor()
        self.monitor = monitor
        monitor.onAttach = { [weak self] in self?.scheduleConnection() }
        monitor.onRemove = { [weak self] vendor, product in
            guard let self, let info = self.deviceInfo, info.vendorID == vendor, info.productID == product else { return }
            self.clearConnection()
            self.workQueue.async { self.client.disconnect() }
            self.scheduleConnection()
        }
        autoConnectIfNeeded()
    }

    private func scheduleConnection() {
        pendingConnection?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.autoConnectIfNeeded() }
        pendingConnection = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    var isConnected: Bool {
        deviceInfo != nil
    }

    var rootName: String {
        guard let storage = deviceInfo?.storages.first else {
            return "Internal Storage"
        }
        if storage.description.isEmpty {
            return "Internal Storage"
        }
        return storage.description
    }

    var storageSummary: String {
        guard let storage = deviceInfo?.storages.first else {
            return ""
        }
        return "可用 \(MTPStore.formatSize(storage.freeSpace)) / 共 \(MTPStore.formatSize(storage.maxCapacity))"
    }

    func pathNodes(folderId: UInt32) -> [FolderNode] {
        let root = FolderNode(id: 0, parentId: 0, storageId: 0, name: rootName, children: nil)
        guard folderId != 0 else {
            return [root]
        }
        var chain: [FolderNode] = []
        var currentId = folderId
        var guardCount = 0
        while currentId != 0 && guardCount < 256 {
            guard let node = findNode(id: currentId, in: folderTree) else {
                break
            }
            chain.insert(node, at: 0)
            currentId = node.parentId
            guardCount += 1
        }
        return [root] + chain
    }

    func entries(folderId: UInt32, order: SortOrder = SortOrder()) -> [MTPEntry] {
        let key = ListingKey(folder: folderId, field: order.field, ascending: order.ascending)
        if let listing = listingCache[key] { return listing }
        let folders = childFolders(of: folderId).sorted {
            let (x, y) = order.ascending ? ($0, $1) : ($1, $0)
            return x.name.localizedStandardCompare(y.name) == .orderedAscending
        }
        let currentFiles = files.filter { $0.parentId == folderId }.sorted {
            let (x, y) = order.ascending ? ($0, $1) : ($1, $0)
            if order.field == .size, x.size != y.size { return x.size < y.size }
            if order.field == .modified, x.modificationDate != y.modificationDate { return x.modificationDate < y.modificationDate }
            return x.name.localizedStandardCompare(y.name) == .orderedAscending
        }
        let listing = folders.map(MTPEntry.folder) + currentFiles.map(MTPEntry.file)
        if listingCache.count >= 4 || listingCache.values.reduce(0, { $0 + $1.count }) + listing.count > 4096 {
            listingCache.removeAll(keepingCapacity: true)
        }
        if listing.count <= 4096 { listingCache[key] = listing }
        return listing
    }

    static func formatSize(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    func storageId(for folderId: UInt32) -> UInt32 {
        if folderId != 0, let node = findNode(id: folderId, in: folderTree) {
            return node.storageId
        }
        return deviceInfo?.storages.first?.id ?? 0
    }

    func folderNode(id: UInt32) -> FolderNode? {
        if id == 0 {
            return FolderNode(id: 0, parentId: 0, storageId: 0, name: rootName, children: folderTree.isEmpty ? nil : folderTree)
        }
        return findNode(id: id, in: folderTree)
    }

    func resolveFolderPath(_ text: String) -> UInt32? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return nil
        }
        var components: [String] = []
        for part in trimmed.split(separator: "/") {
            if !part.isEmpty {
                components.append(String(part))
            }
        }
        if let first = components.first, first.caseInsensitiveCompare(rootName) == .orderedSame {
            components.removeFirst()
        }
        var currentId: UInt32 = 0
        for component in components {
            var matched: FolderNode?
            for child in childFolders(of: currentId) {
                if child.name.caseInsensitiveCompare(component) == .orderedSame {
                    matched = child
                    break
                }
            }
            guard let node = matched else {
                return nil
            }
            currentId = node.id
        }
        return currentId
    }

    func connect(manual: Bool = false) {
        guard !isConnected, !isConnecting else { return }
        autoReconnectEnabled = true
        isConnecting = true
        workQueue.async { [weak self] in
            guard let self = self else {
                return
            }
            do {
                let result = try self.client.connect()
                DispatchQueue.main.async {
                    self.applyConnection(info: result.0, snapshot: result.1)
                }
            } catch {
                DispatchQueue.main.async {
                    self.failConnection()
                    if manual {
                        self.alertMessage = AlertMessage(text: error.localizedDescription)
                    }
                }
            }
        }
    }

    func disconnect() {
        autoReconnectEnabled = false
        pendingConnection?.cancel()
        workQueue.async { [weak self] in
            guard let self = self else {
                return
            }
            self.client.disconnect()
            DispatchQueue.main.async {
                self.clearConnection()
            }
        }
    }

    func refresh() {
        guard isConnected, !isRefreshing, transfer == nil else {
            return
        }
        isRefreshing = true
        workQueue.async { [weak self] in
            guard let self = self else {
                return
            }
            do {
                let snapshot = try self.client.loadSnapshot()
                DispatchQueue.main.async {
                    self.applySnapshot(snapshot)
                }
            } catch {
                DispatchQueue.main.async {
                    self.isRefreshing = false
                    self.alertMessage = AlertMessage(text: error.localizedDescription)
                }
            }
        }
    }

    private func canTransfer() -> Bool {
        guard isConnected else { return false }
        if isRefreshing || transfer != nil || partialActive {
            alertMessage = AlertMessage(text: "设备忙，请在当前操作完成后重试。")
            return false
        }
        return true
    }

    func upload(urls: [URL], to parentId: UInt32) {
        guard canTransfer(), !urls.isEmpty else {
            return
        }
        let names = Set(entries(folderId: parentId).map { $0.name.lowercased() })
        var reserved = names
        for url in urls {
            guard reserved.insert(url.lastPathComponent.lowercased()).inserted else {
                alertMessage = AlertMessage(text: "「\(url.lastPathComponent)」与目标中的项目重名，本次未上传。")
                return
            }
        }
        let storageId = storageId(for: parentId)
        let reporter = ProgressReporter()
        reporter.onUpdate = { [weak self] progress in
            self?.updateTransferProgress(progress)
        }
        let mobile = deviceInfo?.partialWrite == true ? folder(for: parentId, storage: storageId) : nil
        let center = resumable
        transfer = TransferState(title: "准备上传", progress: nil)
        workQueue.async { [weak self] in
            guard let self = self else {
                return
            }
            var errors: [String] = []
            for url in urls {
                if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                    errors.append("跳过符号链接 \(url.lastPathComponent)")
                    continue
                }
                if let mobile, let center, let stamp = try? FileStamp(url), stamp.regular, stamp.bytes >= TransferCenter.minimum {
                    do { try center.upload(url, to: .mobile(mobile)) }
                    catch { errors.append(error.localizedDescription) }
                    continue
                }
                if self.isDirectory(url) {
                    self.uploadDirectory(url, parentId: parentId, storageId: storageId, reporter: reporter, errors: &errors)
                } else {
                    self.uploadSingleFile(url, parentId: parentId, storageId: storageId, reporter: reporter, errors: &errors)
                }
            }
            let snapshot = try? self.client.loadSnapshot()
            DispatchQueue.main.async {
                self.finishTransfer(snapshot: snapshot, errors: errors)
            }
        }
    }

    func downloadEntries(ids: [UInt32], to directory: URL) {
        guard canTransfer(), !ids.isEmpty else {
            return
        }
        let snapshotFiles = files
        var requests: [DownloadRequest] = []
        var partial: [(MobileFile, URL)] = []
        var folders: [FolderNode] = []
        for id in ids {
            if let file = snapshotFiles.first(where: { $0.id == id }) {
                guard FileRules.validName(file.name) else {
                    alertMessage = AlertMessage(text: "设备文件名无效")
                    return
                }
                let target = directory.appendingPathComponent(file.name)
                if resumable != nil, deviceInfo?.partialRead == true, file.size >= TransferCenter.minimum,
                   let original = folder(for: file.parentId, storage: file.storageId) {
                    partial.append((MobileFile(folder: original, name: file.name, size: Int64(clamping: file.size),
                                               modified: Int64(file.modificationDate.timeIntervalSince1970)), target))
                } else { requests.append(DownloadRequest(item: file, destination: target)) }
            } else if id != 0, let folder = folderNode(id: id) {
                folders.append(folder)
            }
        }
        if !partial.isEmpty, let center = resumable {
            let scheduled = partial
            workQueue.async {
                for (file, url) in scheduled {
                    do { try center.prepare(.mobile(file), target: url) }
                    catch { DispatchQueue.main.async { self.alertMessage = AlertMessage(text: error.localizedDescription) } }
                }
            }
        }
        if requests.isEmpty && folders.isEmpty {
            return
        }
        let reporter = ProgressReporter()
        reporter.onUpdate = { [weak self] progress in
            self?.updateTransferProgress(progress)
        }
        transfer = TransferState(title: "准备下载", progress: nil)
        workQueue.async { [weak self] in
            guard let self = self else {
                return
            }
            var errors: [String] = []
            self.performDownload(requests: requests, folders: folders, directory: directory, files: snapshotFiles, reporter: reporter, errors: &errors)
            DispatchQueue.main.async {
                self.finishTransfer(snapshot: nil, errors: errors)
            }
        }
    }

    private func performDownload(requests: [DownloadRequest], folders: [FolderNode], directory: URL, files: [FileItem], reporter: ProgressReporter, errors: inout [String]) {
        for request in requests {
            DispatchQueue.main.async {
                self.setTransferTitle("正在下载 \(request.item.name)")
            }
            do {
                try client.download(itemId: request.item.id, destination: request.destination, reporter: reporter)
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        for folder in folders {
            let target = directory.appendingPathComponent(folder.name)
            downloadFolderRecursive(folder: folder, to: target, files: files, reporter: reporter, errors: &errors)
        }
    }

    func delete(ids: Set<UInt32>) {
        guard canTransfer(), !ids.isEmpty else {
            return
        }
        transfer = TransferState(title: "正在删除", progress: nil)
        workQueue.async { [weak self] in
            guard let self = self else {
                return
            }
            var errors: [String] = []
            for id in ids {
                do {
                    try self.client.delete(itemId: id)
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
            let snapshot = try? self.client.loadSnapshot()
            DispatchQueue.main.async {
                self.finishTransfer(snapshot: snapshot, errors: errors)
            }
        }
    }

    func createFolder(name: String, to parentId: UInt32) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canTransfer(), FileRules.validName(trimmed) else {
            return
        }
        let storageId = storageId(for: parentId)
        transfer = TransferState(title: "正在新建文件夹", progress: nil)
        workQueue.async { [weak self] in
            guard let self = self else {
                return
            }
            var errors: [String] = []
            do {
                _ = try self.client.createFolder(name: trimmed, parentId: parentId, storageId: storageId)
            } catch {
                errors.append(error.localizedDescription)
            }
            let snapshot = try? self.client.loadSnapshot()
            DispatchQueue.main.async {
                self.finishTransfer(snapshot: snapshot, errors: errors)
            }
        }
    }

    func rename(entry: MTPEntry, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canTransfer(), FileRules.validName(trimmed) else {
            return
        }
        transfer = TransferState(title: "正在重命名", progress: nil)
        workQueue.async { [weak self] in
            guard let self = self else {
                return
            }
            var errors: [String] = []
            do {
                switch entry {
                case .file(let file):
                    try self.client.renameFile(itemId: file.id, newName: trimmed)
                case .folder(let folder):
                    try self.client.renameFolder(folderId: folder.id, currentName: folder.name, newName: trimmed)
                }
            } catch {
                errors.append(error.localizedDescription)
            }
            let snapshot = try? self.client.loadSnapshot()
            DispatchQueue.main.async {
                self.finishTransfer(snapshot: snapshot, errors: errors)
            }
        }
    }

    func move(ids: Set<UInt32>, to folderId: UInt32) {
        guard canTransfer(), !ids.isEmpty else {
            return
        }
        let destStorageId = storageId(for: folderId)
        transfer = TransferState(title: "正在移动", progress: nil)
        workQueue.async { [weak self] in
            guard let self = self else {
                return
            }
            var errors: [String] = []
            for id in ids {
                do {
                    try self.client.moveObject(itemId: id, destinationStorageId: destStorageId, destinationParentId: folderId)
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
            let snapshot = try? self.client.loadSnapshot()
            DispatchQueue.main.async {
                self.finishTransfer(snapshot: snapshot, errors: errors)
            }
        }
    }

    func copy(ids: Set<UInt32>, to folderId: UInt32) {
        guard canTransfer(), !ids.isEmpty else {
            return
        }
        let destStorageId = storageId(for: folderId)
        let filesSnapshot = files
        let reporter = ProgressReporter()
        reporter.onUpdate = { [weak self] progress in
            self?.updateTransferProgress(progress)
        }
        transfer = TransferState(title: "正在复制", progress: nil)
        workQueue.async { [weak self] in
            guard let self = self else {
                return
            }
            var errors: [String] = []
            for id in ids {
                if let file = filesSnapshot.first(where: { $0.id == id }) {
                    self.copyFile(file, to: folderId, storageId: destStorageId, reporter: reporter, errors: &errors)
                } else {
                    do {
                        try self.client.copyObject(itemId: id, destinationStorageId: destStorageId, destinationParentId: folderId)
                    } catch {
                        errors.append(error.localizedDescription)
                    }
                }
            }
            let snapshot = try? self.client.loadSnapshot()
            DispatchQueue.main.async {
                self.finishTransfer(snapshot: snapshot, errors: errors)
            }
        }
    }

    private func copyFile(_ file: FileItem, to folderId: UInt32, storageId: UInt32, reporter: ProgressReporter, errors: inout [String]) {
        do {
            try client.copyObject(itemId: file.id, destinationStorageId: storageId, destinationParentId: folderId)
            return
        } catch {
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mtp-copy-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }
            let tempFile = try FileRules.child(file.name, in: tempDir)
            DispatchQueue.main.async {
                self.setTransferTitle("正在复制 \(file.name)")
            }
            try client.download(itemId: file.id, destination: tempFile, reporter: reporter)
            try client.upload(localURL: tempFile, parentId: folderId, storageId: storageId, reporter: reporter)
        } catch {
            errors.append("复制 \(file.name) 失败：\(error.localizedDescription)")
        }
    }

    private func uploadSingleFile(_ url: URL, parentId: UInt32, storageId: UInt32, reporter: ProgressReporter, errors: inout [String]) {
        DispatchQueue.main.async {
            self.setTransferTitle("正在上传 \(url.lastPathComponent)")
        }
        do {
            try client.upload(localURL: url, parentId: parentId, storageId: storageId, reporter: reporter)
        } catch {
            errors.append(error.localizedDescription)
        }
    }

    private func uploadDirectory(_ dir: URL, parentId: UInt32, storageId: UInt32, reporter: ProgressReporter, errors: inout [String]) {
        DispatchQueue.main.async {
            self.setTransferTitle("正在创建文件夹 \(dir.lastPathComponent)")
        }
        let remoteParentId: UInt32
        do {
            remoteParentId = try client.createFolder(name: dir.lastPathComponent, parentId: parentId, storageId: storageId)
        } catch {
            errors.append("\(dir.lastPathComponent): \(error.localizedDescription)")
            return
        }
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            errors.append("无法读取 \(dir.lastPathComponent)")
            return
        }
        for item in items {
            if (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
            if isDirectory(item) {
                uploadDirectory(item, parentId: remoteParentId, storageId: storageId, reporter: reporter, errors: &errors)
            } else {
                uploadSingleFile(item, parentId: remoteParentId, storageId: storageId, reporter: reporter, errors: &errors)
            }
        }
    }

    private func downloadFolderRecursive(folder: FolderNode, to localDir: URL, files: [FileItem], reporter: ProgressReporter, errors: inout [String]) {
        do {
            guard FileRules.validName(folder.name) else { throw FileProblem.message("设备文件夹名无效") }
            try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: false)
        } catch {
            errors.append("\(folder.name): \(error.localizedDescription)")
            return
        }
        let childFiles = files.filter { $0.parentId == folder.id }
        for file in childFiles {
            DispatchQueue.main.async {
                self.setTransferTitle("正在下载 \(file.name)")
            }
            do {
                let destination = try FileRules.child(file.name, in: localDir)
                try client.download(itemId: file.id, destination: destination, reporter: reporter)
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        let childFolders = folder.children ?? []
        for child in childFolders {
            downloadFolderRecursive(folder: child, to: localDir.appendingPathComponent(child.name), files: files, reporter: reporter, errors: &errors)
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) {
            return directory.boolValue
        }
        return false
    }

    private func autoConnectIfNeeded() {
        guard autoReconnectEnabled, deviceInfo == nil, !isConnecting else {
            return
        }
        connect(manual: false)
    }

    private func applyConnection(info: DeviceInfo, snapshot: DeviceSnapshot) {
        var device = info
        device.storages = snapshot.storages
        deviceInfo = device
        listingCache.removeAll()
        folderTree = snapshot.folders
        files = snapshot.files
        isConnecting = false
        isRefreshing = false
    }

    private func failConnection() {
        isConnecting = false
        deviceInfo = nil
    }

    private func clearConnection() {
        deviceInfo = nil
        listingCache.removeAll()
        folderTree = []
        files = []
        transfer = nil
        isConnecting = false
        isRefreshing = false
    }

    private func applySnapshot(_ snapshot: DeviceSnapshot) {
        guard isConnected else { return }
        listingCache.removeAll()
        folderTree = snapshot.folders
        files = snapshot.files
        if var info = deviceInfo {
            info.storages = snapshot.storages
            deviceInfo = info
        }
        isRefreshing = false
    }

    private func setTransferTitle(_ title: String) {
        guard var state = transfer else {
            return
        }
        state.title = title
        state.progress = nil
        transfer = state
    }

    private func updateTransferProgress(_ progress: TransferProgress) {
        guard var state = transfer else {
            return
        }
        state.progress = progress
        transfer = state
    }

    private func finishTransfer(snapshot: DeviceSnapshot?, errors: [String]) {
        transfer = nil
        if let snapshot = snapshot {
            applySnapshot(snapshot)
        }
        if !errors.isEmpty {
            alertMessage = AlertMessage(text: errors.joined(separator: "\n"))
        }
    }

    private func findNode(id: UInt32, in nodes: [FolderNode]) -> FolderNode? {
        for node in nodes {
            if node.id == id {
                return node
            }
            if let children = node.children, let found = findNode(id: id, in: children) {
                return found
            }
        }
        return nil
    }

    private func childFolders(of folderId: UInt32) -> [FolderNode] {
        if folderId == 0 {
            return folderTree
        }
        guard let node = findNode(id: folderId, in: folderTree) else {
            return []
        }
        return node.children ?? []
    }
}
