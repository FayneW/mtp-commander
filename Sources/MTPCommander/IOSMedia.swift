import Foundation
import ImageCaptureCore

/// Sessions live only while the user is browsing this tool. No timer or auto-import.
final class IOSMedia: NSObject, ObservableObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    let browser = ICDeviceBrowser()
    @Published private(set) var devices: [ICCameraDevice] = []
    @Published private(set) var camera: ICCameraDevice?
    @Published private(set) var files: [ICCameraFile] = []
    @Published private(set) var importing = false
    @Published var message = "请连接并解锁 iPhone 或 iPad，在设备上选择信任此电脑。"
    private var refresh: DispatchWorkItem?
    private var generation = UUID()
    private var progress: Progress?

    func start() {
        browser.delegate = self
        browser.start()
    }
    func stop() {
        select(nil)
        browser.stop()
        browser.delegate = nil
        devices.removeAll()
    }
    func select(_ next: ICCameraDevice?) {
        generation = UUID()
        progress?.cancel()
        progress = nil
        importing = false
        refresh?.cancel()
        camera?.delegate = nil
        camera?.requestCloseSession()
        files = []
        camera = next
        if let next {
            message = "正在读取设备，请保持解锁…"
            next.delegate = self
            next.requestOpenSession()
        } else { message = "等待设备连接，请解锁设备并信任此电脑。" }
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard let camera = device as? ICCameraDevice,
              camera.usbVendorID == 0x05ac || ["iphone", "ipad"].contains(where: { camera.name?.lowercased().contains($0) == true }),
              !devices.contains(where: { $0 === camera }) else { return }
        devices.append(camera)
        if self.camera == nil { select(camera) }
    }
    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) { didRemove(device) }
    func didRemove(_ device: ICDevice) {
        devices.removeAll { $0 === device }
        if camera === device { select(devices.first) }
    }
    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        guard camera === device else { return }
        if let error { message = error.localizedDescription }
        else if let camera { update(camera) }
    }
    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        if device === camera { files = []; message = error?.localizedDescription ?? "设备会话已关闭" }
    }
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) { update(device) }
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) { update(camera) }
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) { update(camera) }
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) { update(camera) }
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) { update(camera) }
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {
        if device === camera, let camera { update(camera) }
    }
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        if device === camera { files = []; message = "请解锁设备并信任此电脑。" }
    }
    private func update(_ sender: ICCameraDevice) {
        guard camera === sender else { return }
        refresh?.cancel()
        let work = DispatchWorkItem { [weak self, weak sender] in
            guard let self, let sender, self.camera === sender else { return }
            guard !sender.isAccessRestrictedAppleDevice else {
                self.files = []
                self.message = "请先在设备上解锁并信任此电脑。"
                return
            }
            self.files = sender.mediaFiles?.compactMap { $0 as? ICCameraFile } ?? []
            if !self.importing { self.message = "\(self.files.count) 项 · 仅导入，不删除设备上的原件" }
        }
        refresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func download(_ selection: Set<ObjectIdentifier>, into directory: URL) {
        guard !importing, camera != nil else { return }
        let items = files.filter { selection.contains(ObjectIdentifier($0)) }
        guard !items.isEmpty else { return }
        importing = true
        next(items, index: 0, folder: directory, failed: 0, token: generation)
    }
    private func next(_ items: [ICCameraFile], index: Int, folder: URL, failed: Int, token: UUID) {
        guard token == generation else { return }
        guard index < items.count else {
            progress = nil
            importing = false
            message = "已导入 \(items.count - failed) 项 · 跳过同名或失败 \(failed) 项"
            return
        }
        let file = items[index]
        message = "正在导入 \(index + 1)/\(items.count) · \(file.name ?? "")"
        let done: (Bool) -> Void = { [weak self] success in
            DispatchQueue.main.async {
                self?.next(items, index: index + 1, folder: folder, failed: failed + (success ? 0 : 1), token: token)
            }
        }
        do {
            let target = try FileRules.child(file.name ?? "", in: folder)
            try FileRules.requireAvailable(target)
            let stage = folder.appendingPathComponent(".mtp-part-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            progress = file.requestDownload(options: [.downloadsDirectoryURL: stage, .overwrite: false,
                .saveAsFilename: target.lastPathComponent, .deleteAfterSuccessfulDownload: false]) { filename, error in
                defer { try? FileManager.default.removeItem(at: stage) }
                do {
                    guard error == nil, let filename else { done(false); return }
                    let result = try FileRules.child((filename as NSString).lastPathComponent, in: stage)
                    guard try FileStamp(result).regular else { done(false); return }
                    try FileManager.default.moveItem(at: result, to: target)
                    done(true)
                } catch { done(false) }
            }
        } catch { done(false) }
    }
}

/// The panel owns the camera. A queued task borrows it only for a single read request.
final class CameraSource: MobileConnection {
    weak var media: IOSMedia?
    let folder: MobileFolder
    init(_ folder: MobileFolder, media: IOSMedia?) {
        self.folder = folder
        self.media = media
    }
    static func item(_ file: ICCameraFile, on camera: ICCameraDevice) throws -> MobileFile {
        guard let key = camera.uuidString ?? camera.persistentIDString, !key.isEmpty,
              let name = file.name, FileRules.validName(name), file.fileSize > 0 else {
            throw FileProblem.message("媒体缺少稳定标识，请使用普通导入。")
        }
        let date = Int64((file.creationDate?.timeIntervalSince1970 ?? 0) * 1000)
        let folder = MobileFolder(kind: .media, device: key, path: [String(date), String(file.fileSize)])
        return MobileFile(folder: folder, name: name, size: file.fileSize, modified: date)
    }
    private func match(_ name: String) throws -> (MobileFile, ICCameraFile) {
        guard let media, let camera = media.camera else { throw FileProblem.message("请先打开 iPhone 与 iPad 面板，连接原设备。") }
        var match: (MobileFile, ICCameraFile)?
        for file in media.files where file.name == name {
            guard let item = try? Self.item(file, on: camera), item.folder == folder else { continue }
            guard match == nil else { throw FileProblem.message("存在同名同大小的媒体，请使用普通导入。") }
            match = (item, file)
        }
        guard let match else { throw FileProblem.message("请在照片与视频面板中等待原设备载入。") }
        return match
    }
    private weak var file: ICCameraFile?
    func stat(_ name: String) throws -> MobileFile? {
        try DispatchQueue.main.sync {
            let result = try match(name)
            file = result.1
            return result.0
        }
    }

    private final class Reply {
        let ready = DispatchSemaphore(value: 0)
        var data: Data?
    }

    func read(_ name: String, offset: Int64, count: Int) throws -> Data {
        let reply = Reply()
        DispatchQueue.main.async {
            guard let file = self.file, self.media?.camera != nil else { reply.ready.signal(); return }
            file.requestReadData(atOffset: offset, length: Int64(count)) { bytes, error in
                if error == nil { reply.data = bytes }
                reply.ready.signal()
            }
        }
        guard reply.ready.wait(timeout: .now() + 45) == .success, let data = reply.data else {
            throw FileProblem.message("媒体分段读取中断，请保持设备解锁。若设备不支持此格式，请普通导入。")
        }
        return data
    }
    func append(_ name: String, offset: Int64, data: Data) throws { throw POSIXError(.EROFS) }
    func publish(_ name: String, as final: String) throws { throw POSIXError(.EROFS) }
    func remove(_ name: String) throws { throw POSIXError(.EROFS) }
}
