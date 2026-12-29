import Foundation
import CLibmtp

struct DeviceSnapshot {
    let folders: [FolderNode]
    let files: [FileItem]
    let storages: [StorageInfo]
}

final class ProgressReporter {
    private let lock = NSLock()
    private var cancelled = false
    private var lastUpdate: TimeInterval = 0
    var onUpdate: ((TransferProgress) -> Void)?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func report(sent: UInt64, total: UInt64) {
        let now = Date().timeIntervalSinceReferenceDate
        if now - lastUpdate < 0.12 && sent != total { return }
        lastUpdate = now
        let progress = TransferProgress(sent: sent, total: total)
        DispatchQueue.main.async { [weak self] in
            self?.onUpdate?(progress)
        }
    }
}

func mtpProgressCallback(_ sent: UInt64, _ total: UInt64, _ data: UnsafeRawPointer?) -> Int32 {
    guard let data = data else {
        return 0
    }
    let reporter = Unmanaged<ProgressReporter>.fromOpaque(data).takeUnretainedValue()
    reporter.report(sent: sent, total: total)
    return reporter.isCancelled ? 1 : 0
}

final class MTPClient: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.mtpcommander.client")
    private var session = UUID()
    private var transferID = ""
    private var vendorID: UInt16 = 0
    private var productID: UInt16 = 0
    private var device: UnsafeMutablePointer<LIBMTP_mtpdevice_t>?

    deinit {
        if let device = device {
            LIBMTP_Release_Device(device)
        }
    }

    func connect() throws -> (DeviceInfo, DeviceSnapshot) {
        try queue.sync {
            if let existing = device {
                LIBMTP_Release_Device(existing)
                device = nil
            }
            let opened = try openDeviceLocked()
            device = opened
            do {
                let info = readDeviceInfo(device: opened)
                session = UUID()
                transferID = info.transferID
                let snapshot = try loadSnapshotLocked()
                return (info, snapshot)
            } catch {
                LIBMTP_Release_Device(opened)
                device = nil
                throw error
            }
        }
    }

    func loadSnapshot() throws -> DeviceSnapshot {
        try queue.sync {
            try loadSnapshotLocked()
        }
    }

    func upload(localURL: URL, parentId: UInt32, storageId: UInt32, reporter: ProgressReporter) throws {
        try queue.sync {
            guard let device = device else {
                throw MTPError.notConnected
            }
            LIBMTP_Clear_Errorstack(device)
            let attributes = try FileManager.default.attributesOfItem(atPath: localURL.path)
            let fileSize = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
            guard let file = LIBMTP_new_file_t() else {
                throw MTPError.operation("上传失败", "内存分配失败")
            }
            defer {
                LIBMTP_destroy_file_t(file)
            }
            file.pointee.filename = strdup(localURL.lastPathComponent)
            file.pointee.filesize = fileSize
            file.pointee.filetype = fileTypeForExtension(localURL.pathExtension)
            file.pointee.parent_id = parentId
            file.pointee.storage_id = storageId
            let context = Unmanaged.passUnretained(reporter).toOpaque()
            let result = LIBMTP_Send_File_From_File(
                device,
                localURL.path,
                file,
                mtpProgressCallback,
                UnsafeRawPointer(context)
            )
            if result != 0 {
                throw MTPError.operation("上传 \(localURL.lastPathComponent) 失败", drainErrorStack(device: device))
            }
        }
    }

    func download(itemId: UInt32, destination: URL, reporter: ProgressReporter) throws {
        try queue.sync {
            guard let device = device else {
                throw MTPError.notConnected
            }
            LIBMTP_Clear_Errorstack(device)
            let context = Unmanaged.passUnretained(reporter).toOpaque()
            try FileRules.requireAvailable(destination)
            let temporary = destination.deletingLastPathComponent().appendingPathComponent(".mtp-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temporary) }
            let result = LIBMTP_Get_File_To_File(
                device,
                itemId,
                temporary.path,
                mtpProgressCallback,
                UnsafeRawPointer(context)
            )
            if result != 0 {
                throw MTPError.operation("下载失败", drainErrorStack(device: device))
            }
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }

    func delete(itemId: UInt32) throws {
        try queue.sync {
            guard let device = device else {
                throw MTPError.notConnected
            }
            LIBMTP_Clear_Errorstack(device)
            let result = LIBMTP_Delete_Object(device, itemId)
            if result != 0 {
                throw MTPError.operation("删除失败", drainErrorStack(device: device))
            }
        }
    }

    func createFolder(name: String, parentId: UInt32, storageId: UInt32) throws -> UInt32 {
        try queue.sync {
            guard let device = device else {
                throw MTPError.notConnected
            }
            LIBMTP_Clear_Errorstack(device)
            guard let mutableName = strdup(name) else {
                throw MTPError.operation("新建文件夹失败", "内存分配失败")
            }
            defer {
                free(mutableName)
            }
            let folderId = LIBMTP_Create_Folder(device, mutableName, parentId, storageId)
            if folderId == 0 {
                throw MTPError.operation("新建文件夹失败", drainErrorStack(device: device))
            }
            return folderId
        }
    }

    func renameFile(itemId: UInt32, newName: String) throws {
        try queue.sync {
            guard let device = device else {
                throw MTPError.notConnected
            }
            LIBMTP_Clear_Errorstack(device)
            guard let file = LIBMTP_Get_Filemetadata(device, itemId) else {
                throw MTPError.operation("重命名失败", "无法读取文件元数据")
            }
            defer {
                LIBMTP_destroy_file_t(file)
            }
            let result = LIBMTP_Set_File_Name(device, file, newName)
            if result != 0 {
                throw MTPError.operation("重命名失败", drainErrorStack(device: device))
            }
        }
    }

    func renameFolder(folderId: UInt32, currentName: String, newName: String) throws {
        try queue.sync {
            guard let device = device else {
                throw MTPError.notConnected
            }
            LIBMTP_Clear_Errorstack(device)
            guard let folder = LIBMTP_new_folder_t() else {
                throw MTPError.operation("重命名失败", "内存分配失败")
            }
            defer {
                LIBMTP_destroy_folder_t(folder)
            }
            folder.pointee.folder_id = folderId
            folder.pointee.name = strdup(currentName)
            let result = LIBMTP_Set_Folder_Name(device, folder, newName)
            if result != 0 {
                throw MTPError.operation("重命名失败", drainErrorStack(device: device))
            }
        }
    }

    func moveObject(itemId: UInt32, destinationStorageId: UInt32, destinationParentId: UInt32) throws {
        try queue.sync {
            guard let device = device else {
                throw MTPError.notConnected
            }
            LIBMTP_Clear_Errorstack(device)
            let result = LIBMTP_Move_Object(device, itemId, destinationStorageId, destinationParentId)
            if result != 0 {
                throw MTPError.operation("移动失败", drainErrorStack(device: device))
            }
        }
    }

    func copyObject(itemId: UInt32, destinationStorageId: UInt32, destinationParentId: UInt32) throws {
        try queue.sync {
            guard let device = device else {
                throw MTPError.notConnected
            }
            LIBMTP_Clear_Errorstack(device)
            let result = LIBMTP_Copy_Object(device, itemId, destinationStorageId, destinationParentId)
            if result != 0 {
                throw MTPError.operation("复制失败", drainErrorStack(device: device))
            }
        }
    }

    func disconnect() {
        queue.sync {
            if let device = device {
                LIBMTP_Release_Device(device)
                self.device = nil
            }
        }
    }

    private func openDeviceLocked() throws -> UnsafeMutablePointer<LIBMTP_mtpdevice_t> {
        LIBMTP_Init()
        var rawDevices: UnsafeMutablePointer<LIBMTP_raw_device_t>?
        var count: Int32 = 0
        let result = LIBMTP_Detect_Raw_Devices(&rawDevices, &count)
        guard result == LIBMTP_ERROR_NONE else {
            if let rawDevices = rawDevices {
                free(UnsafeMutableRawPointer(rawDevices))
            }
            if result == LIBMTP_ERROR_NO_DEVICE_ATTACHED {
                throw MTPError.noDevice
            }
            throw MTPError.connectFailed
        }
        guard let raw = rawDevices, count > 0 else {
            if let rawDevices = rawDevices {
                free(UnsafeMutableRawPointer(rawDevices))
            }
            throw MTPError.noDevice
        }
        var opened: UnsafeMutablePointer<LIBMTP_mtpdevice_t>?
        for index in 0..<Int(count) {
            var rawDevice = raw[index]
            opened = LIBMTP_Open_Raw_Device(&rawDevice)
            if opened != nil {
                vendorID = rawDevice.device_entry.vendor_id
                productID = rawDevice.device_entry.product_id
                break
            }
        }
        free(UnsafeMutableRawPointer(raw))
        guard let device = opened else {
            throw MTPError.openFailed
        }
        return device
    }

    private func readDeviceInfo(device: UnsafeMutablePointer<LIBMTP_mtpdevice_t>) -> DeviceInfo {
        let friendly = takeString(LIBMTP_Get_Friendlyname(device))
        let model = takeString(LIBMTP_Get_Modelname(device))
        let manufacturer = takeString(LIBMTP_Get_Manufacturername(device))
        let serial = takeString(LIBMTP_Get_Serialnumber(device))
        let storages = readStorages(device: device)
        return DeviceInfo(
            friendlyName: friendly.isEmpty ? model : friendly,
            model: model,
            manufacturer: manufacturer,
            serialNumber: serial,
            storages: storages, vendorID: vendorID, productID: productID,
            partialRead: !serial.isEmpty && LIBMTP_Check_Capability(device, LIBMTP_DEVICECAP_GetPartialObject) != 0,
            partialWrite: !serial.isEmpty && LIBMTP_Check_Capability(device, LIBMTP_DEVICECAP_GetPartialObject) != 0 &&
                LIBMTP_Check_Capability(device, LIBMTP_DEVICECAP_SendPartialObject) != 0 &&
                LIBMTP_Check_Capability(device, LIBMTP_DEVICECAP_EditObjects) != 0
        )
    }

    private func readStorages(device: UnsafeMutablePointer<LIBMTP_mtpdevice_t>) -> [StorageInfo] {
        _ = LIBMTP_Get_Storage(device, Int32(LIBMTP_STORAGE_SORTBY_NOTSORTED))
        var storages: [StorageInfo] = []
        var cursor = device.pointee.storage
        while let storage = cursor {
            let description = storage.pointee.StorageDescription.map { String(cString: $0) } ?? "Internal Storage"
            let info = StorageInfo(
                id: storage.pointee.id,
                description: description,
                maxCapacity: storage.pointee.MaxCapacity,
                freeSpace: storage.pointee.FreeSpaceInBytes
            )
            storages.append(info)
            cursor = storage.pointee.next
        }
        return storages
    }

    private func loadSnapshotLocked() throws -> DeviceSnapshot {
        guard let device = device else {
            throw MTPError.notConnected
        }
        let folderPointer = LIBMTP_Get_Folder_List(device)
        let folders = convertFolders(folderPointer)
        if let folderPointer = folderPointer {
            LIBMTP_destroy_folder_t(folderPointer)
        }
        let filePointer = LIBMTP_Get_Filelisting_With_Callback(device, nil, nil)
        let files = convertFiles(filePointer)
        destroyFileList(filePointer)
        let storages = readStorages(device: device)
        LIBMTP_Clear_Errorstack(device)
        return DeviceSnapshot(folders: folders, files: files, storages: storages)
    }

    private func convertFolders(_ pointer: UnsafeMutablePointer<LIBMTP_folder_t>?) -> [FolderNode] {
        var result: [FolderNode] = []
        var current = pointer
        while let folder = current {
            let name = folder.pointee.name.map { String(cString: $0) } ?? ""
            let children = convertFolders(folder.pointee.child)
            let node = FolderNode(
                id: folder.pointee.folder_id,
                parentId: folder.pointee.parent_id,
                storageId: folder.pointee.storage_id,
                name: name,
                children: children.isEmpty ? nil : children
            )
            result.append(node)
            current = folder.pointee.sibling
        }
        return result
    }

    private func convertFiles(_ pointer: UnsafeMutablePointer<LIBMTP_file_t>?) -> [FileItem] {
        var result: [FileItem] = []
        var current = pointer
        while let file = current {
            let node = file.pointee
            let name = node.filename.map { String(cString: $0) } ?? ""
            let description = LIBMTP_Get_Filetype_Description(node.filetype).map { String(cString: $0) } ?? "Unknown"
            let item = FileItem(
                id: node.item_id,
                parentId: node.parent_id,
                storageId: node.storage_id,
                name: name,
                size: node.filesize,
                modificationDate: Date(timeIntervalSince1970: TimeInterval(node.modificationdate)),
                typeDescription: description
            )
            result.append(item)
            current = node.next
        }
        return result
    }

    private func destroyFileList(_ pointer: UnsafeMutablePointer<LIBMTP_file_t>?) {
        var current = pointer
        while let file = current {
            let next = file.pointee.next
            LIBMTP_destroy_file_t(file)
            current = next
        }
    }

    private func takeString(_ pointer: UnsafeMutablePointer<CChar>?) -> String {
        guard let pointer = pointer else {
            return ""
        }
        let value = String(cString: pointer)
        LIBMTP_FreeMemory(UnsafeMutableRawPointer(pointer))
        return value
    }

    private func drainErrorStack(device: UnsafeMutablePointer<LIBMTP_mtpdevice_t>) -> String {
        var messages: [String] = []
        var error = LIBMTP_Get_Errorstack(device)
        while let current = error {
            if let text = current.pointee.error_text {
                messages.append(String(cString: text))
            }
            error = current.pointee.next
        }
        LIBMTP_Clear_Errorstack(device)
        return messages.joined(separator: "；")
    }

    private func fileTypeForExtension(_ ext: String) -> LIBMTP_filetype_t {
        switch ext.lowercased() {
        case "mp3":
            return LIBMTP_FILETYPE_MP3
        case "wav":
            return LIBMTP_FILETYPE_WAV
        case "wma":
            return LIBMTP_FILETYPE_WMA
        case "ogg":
            return LIBMTP_FILETYPE_OGG
        case "flac":
            return LIBMTP_FILETYPE_FLAC
        case "aac":
            return LIBMTP_FILETYPE_AAC
        case "m4a":
            return LIBMTP_FILETYPE_M4A
        case "mp4":
            return LIBMTP_FILETYPE_MP4
        case "jpg", "jpeg":
            return LIBMTP_FILETYPE_JPEG
        case "png":
            return LIBMTP_FILETYPE_PNG
        case "gif":
            return LIBMTP_FILETYPE_GIF
        case "bmp":
            return LIBMTP_FILETYPE_BMP
        case "txt":
            return LIBMTP_FILETYPE_TEXT
        case "xml":
            return LIBMTP_FILETYPE_XML
        case "bin":
            return LIBMTP_FILETYPE_FIRMWARE
        default:
            return LIBMTP_FILETYPE_UNKNOWN
        }
    }
}

extension MTPClient {
    /// Resolve the path after each reconnect. MTP object handles are not persistent IDs.
    func openPartial(_ folder: MobileFolder) throws -> MobileConnection {
        try queue.sync {
            guard let device, folder.kind == .mtp, folder.device == transferID, !transferID.isEmpty,
                  LIBMTP_Check_Capability(device, LIBMTP_DEVICECAP_GetPartialObject) != 0 else {
                throw FileProblem.message("请重新连接原 MTP 设备并启用文件传输。")
            }
            var parent: UInt32 = 0
            if !folder.path.isEmpty {
                let tree = LIBMTP_Get_Folder_List(device)
                defer { if let tree { LIBMTP_destroy_folder_t(tree) } }
                var children = tree
                for part in folder.path {
                    var node = children
                    var found: UnsafeMutablePointer<LIBMTP_folder_t>?
                    while let current = node {
                        if current.pointee.storage_id == folder.storage,
                           let name = current.pointee.name, String(cString: name) == part {
                            guard found == nil else { throw FileProblem.message("手机目录存在重名。") }
                            found = current
                        }
                        node = current.pointee.sibling
                    }
                    guard let found else { throw FileProblem.message("找不到原手机目录。") }
                    parent = found.pointee.folder_id
                    children = found.pointee.child
                }
            }
            return Partial(client: self, folder: folder, parent: parent, session: session)
        }
    }

    private final class Partial: MobileConnection {
        typealias Device = UnsafeMutablePointer<LIBMTP_mtpdevice_t>
        let client: MTPClient
        let folder: MobileFolder
        let parent: UInt32
        let session: UUID
        private var ids = [String: UInt32]()

        init(client: MTPClient, folder: MobileFolder, parent: UInt32, session: UUID) {
            self.client = client; self.folder = folder; self.parent = parent; self.session = session
        }
        func access<T>(_ body: (Device) throws -> T) throws -> T {
            try client.queue.sync {
                guard let device = client.device, client.session == session else { throw MTPError.notConnected }
                LIBMTP_Clear_Errorstack(device)
                return try body(device)
            }
        }

        func stat(_ name: String) throws -> MobileFile? {
            try access { device in
                let list = LIBMTP_Get_Filelisting_With_Callback(device, nil, nil)
                defer { client.destroyFileList(list) }
                if list == nil && LIBMTP_Get_Errorstack(device) != nil { throw MTPError.notConnected }
                var node = list
                var result: MobileFile?
                while let item = node {
                    let value = item.pointee
                    node = value.next
                    guard value.storage_id == folder.storage, value.parent_id == parent, let filename = value.filename,
                          String(cString: filename).caseInsensitiveCompare(name) == .orderedSame else { continue }
                    guard result == nil, String(cString: filename) == name else { throw FileProblem.message("手机存在同名项。") }
                    ids[name] = value.item_id
                    result = MobileFile(folder: folder, name: name, size: Int64(clamping: value.filesize),
                                        modified: Int64(value.modificationdate))
                }
                return result
            }
        }

        func read(_ name: String, offset: Int64, count: Int) throws -> Data {
            try access { device in
                guard let id = ids[name] else { throw MTPError.notConnected }
                var bytes: UnsafeMutablePointer<UInt8>?
                var size: UInt32 = 0
                let code = LIBMTP_GetPartialObject(device, id, UInt64(offset), UInt32(count), &bytes, &size)
                guard code == 0, let bytes, size > 0, size <= count else {
                    if let bytes { free(bytes) }
                    throw FileProblem.message("MTP 分段读取失败，进度已保留。")
                }
                return Data(bytesNoCopy: bytes, count: Int(size), deallocator: .free)
            }
        }

        func append(_ name: String, offset: Int64, data: Data) throws {
            try access { device in
                guard LIBMTP_Check_Capability(device, LIBMTP_DEVICECAP_SendPartialObject) != 0,
                      LIBMTP_Check_Capability(device, LIBMTP_DEVICECAP_EditObjects) != 0 else {
                    throw FileProblem.message("设备不支持分段写入。")
                }
                if ids[name] == nil && offset == 0 {
                    // Seed a regular object. Some Android implementations reject an empty initial upload.
                    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try data.write(to: temp, options: .withoutOverwriting)
                    defer { try? FileManager.default.removeItem(at: temp) }
                    guard let file = LIBMTP_new_file_t() else { throw POSIXError(.ENOMEM) }
                    defer { LIBMTP_destroy_file_t(file) }
                    file.pointee.filename = strdup(name)
                    file.pointee.filesize = UInt64(data.count)
                    file.pointee.filetype = LIBMTP_FILETYPE_UNKNOWN
                    file.pointee.storage_id = folder.storage
                    file.pointee.parent_id = parent
                    guard LIBMTP_Send_File_From_File(device, temp.path, file, nil, nil) == 0,
                          file.pointee.item_id != 0 else { throw FileProblem.message("无法在手机上创建分段文件。") }
                    ids[name] = file.pointee.item_id
                    return
                }
                guard let id = ids[name], LIBMTP_BeginEditObject(device, id) == 0 else {
                    throw FileProblem.message("手机无法打开分段编辑会话。")
                }
                let result = data.withUnsafeBytes { raw in
                    LIBMTP_SendPartialObject(device, id, UInt64(offset),
                        UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress), UInt32(data.count))
                }
                let closed = LIBMTP_EndEditObject(device, id)
                guard result == 0, closed == 0 else { throw FileProblem.message("分段写入中断，请连接原设备后继续。") }
            }
        }

        func publish(_ name: String, as final: String) throws {
            try access { device in
                guard let id = ids[name], let file = LIBMTP_Get_Filemetadata(device, id) else { throw MTPError.notConnected }
                defer { LIBMTP_destroy_file_t(file) }
                guard LIBMTP_Set_File_Name(device, file, final) == 0 else { throw FileProblem.message("手机文件重命名失败。") }
            }
        }
        func remove(_ name: String) throws {
            try access { device in
                guard let id = ids[name], name.hasPrefix("mtp-part-"), LIBMTP_Delete_Object(device, id) == 0 else {
                    throw FileProblem.message("无法移除手机中的暂存文件。")
                }
            }
        }
    }
}
