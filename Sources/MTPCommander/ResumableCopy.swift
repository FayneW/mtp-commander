import Foundation
import CryptoKit
import Darwin

struct RemoteStamp: Codable, Equatable {
    let size: Int64
    let modified: String
    let id: String?
    enum CodingKeys: String, CodingKey { case size = "Size", modified = "ModTime", id = "ID" }

    static func read(_ path: RemotePath, client: Rclone) throws -> Self {
        let response = try client.run(["lsjson", "--stat", "--no-mimetype", client.logicalPath(path)])
        let stamp = try JSONDecoder().decode(Self.self, from: response)
        guard stamp.size >= 0, !stamp.modified.isEmpty else { throw FileProblem.message("无法验证远程文件状态。") }
        return stamp
    }
}

enum CopySource: Codable {
    case local(URL, FileStamp)
    case remote(RemotePath, RemoteStamp)
    case mobile(MobileFile)

    var size: Int64 {
        switch self {
        case .local(_, let info): return info.bytes
        case .remote(_, let info): return info.size
        case .mobile(let file): return file.size
        }
    }

    func validate(_ client: Rclone, mobile: MobileConnection?) throws {
        switch self {
        case .mobile(let file):
            guard let mobile else { throw MTPError.notConnected }
            try mobile.checked(file)
        case .local(let url, let stamp):
            guard stamp.regular else { throw FileProblem.message("只支持普通文件续传") }
            try stamp.check(url)
        case .remote(let path, let stamp):
            guard try RemoteStamp.read(path, client: client) == stamp else { throw FileProblem.message("远程文件已变化，请重新下载。") }
        }
    }

    func stream(from offset: Int64, client: Rclone, mobile: MobileConnection?, write: (Data) throws -> Void) throws {
        switch self {
        case .mobile(let file):
            guard let mobile else { throw MTPError.notConnected }
            var position = offset
            while position < file.size {
                let count = min(Int(file.size - position), 2 * 1024 * 1024)
                let buffer = try mobile.readExactly(file.name, at: position, count: count)
                try write(buffer)
                position += Int64(count)
            }
        case .local(let url, _):
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            try input.seek(toOffset: UInt64(offset))
            while let block = try input.read(upToCount: 1024 * 1024), !block.isEmpty { try write(block) }
        case .remote(let path, _):
            try withoutActuallyEscaping(write) { sink in
                _ = try client.run(["cat", client.logicalPath(path), "--offset", "\(offset)", "--count", "\(size - offset)"], stream: sink)
            }
        }
    }
}

/// Each record owns exactly one randomly named staging file in the destination folder.
struct CopyCheckpoint: Codable, Identifiable {
    let id: UUID
    let source: CopySource
    let target: URL
    let stageID: FileStamp.Identity
    private(set) var offset: Int64 = 0
    private var digest = Data()

    var stage: URL { Self.staging(target, id) }
    private static func staging(_ url: URL, _ id: UUID) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".mtp-part-" + id.uuidString)
    }
    private func manifest(_ folder: URL) -> URL { folder.appendingPathComponent(id.uuidString + ".json") }

    static func begin(_ source: CopySource, to target: URL, records: URL) throws -> CopyCheckpoint {
        let id = UUID(), file = staging(target, id)
        try FileRules.requireAvailable(target)
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(file.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw FileProblem.message("无法在目标目录创建续传文件") }
        close(fd)
        do {
            let record = CopyCheckpoint(id: id, source: source, target: target, stageID: try FileStamp(file).identity)
            try record.save(records)
            return record
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private func save(_ folder: URL) throws {
        try JSONEncoder().encode(self).write(to: manifest(folder), options: .atomic)
    }

    static func load(_ records: URL) -> [CopyCheckpoint] {
        let files = (try? FileManager.default.contentsOfDirectory(at: records, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            guard url.pathExtension == "json",
                  let record = try? JSONDecoder().decode(Self.self, from: Data(contentsOf: url)),
                  record.id.uuidString + ".json" == url.lastPathComponent,
                  record.target.isFileURL, record.offset >= 0, record.offset <= record.source.size else { return nil }
            return record
        }
    }

    func discard(records: URL) throws {
        if let info = try? FileStamp(stage) {
            guard info.identity == stageID && info.regular else { throw FileProblem.message("临时文件已经改变，未删除。") }
            try FileManager.default.removeItem(at: stage)
        }
        try FileManager.default.removeItem(at: manifest(records))
    }

    /// Only persisted, digest-checked bytes are reused. A crash can leave an extra tail.
    mutating func run(records: URL, client: Rclone = Rclone(), connector: MobileConnector = disconnected, paused: () -> Bool,
                      progress: (Int64) -> Void = { _ in }) throws {
        if paused() { throw CancellationError() }
        var mobile: MobileConnection?
        if case .mobile(let file) = source {
            try file.folder.validate()
            mobile = try connector(file.folder)
        }
        try source.validate(client, mobile: mobile)
        try FileRules.requireAvailable(target)
        let identity = try FileStamp(stage)
        guard identity.identity == stageID, identity.regular, identity.links == 1, identity.bytes >= offset else {
            throw FileProblem.message("续传文件已被移动、截短或替换。")
        }
        let fd = open(stage.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw FileProblem.message("无法打开续传文件。") }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_ino == stageID.inode, info.st_dev == stageID.device, info.st_nlink == 1 else {
            throw FileProblem.message("续传文件身份不一致。")
        }
        var hash = SHA256(), remaining = offset
        while remaining > 0 {
            if paused() { throw CancellationError() }
            guard let block = try output.read(upToCount: min(Int(remaining), 1024 * 1024)), !block.isEmpty else {
                throw FileProblem.message("续传数据缺失")
            }
            if case .mobile(let file) = source, let mobile {
                // Stable modification metadata is checked before and after copying. Sample both
                // ends of a reused prefix without transferring the entire prefix over USB again.
                let start = offset - remaining
                if file.modified == 0 || start == 0 || remaining == block.count {
                    let count = file.modified == 0 ? block.count : min(block.count, 64 * 1024)
                    let skip = remaining == block.count && start > 0 ? block.count - count : 0
                    let check = try mobile.readExactly(file.name, at: start + Int64(skip), count: count)
                    guard block.dropFirst(skip).prefix(count) == check else {
                        throw FileProblem.message("手机中的原文件内容已变化。")
                    }
                }
            }
            hash.update(data: block)
            remaining -= Int64(block.count)
        }
        if offset > 0, Data(hash.finalize()) != digest { throw FileProblem.message("续传数据校验失败。请丢弃此任务并重新复制。") }
        if identity.bytes > offset { try output.truncate(atOffset: UInt64(offset)) }
        var written = offset
        var lastUpdate = Date.distantPast
        var lastSave = Date()
        func checkpoint(_ record: inout CopyCheckpoint) throws {
            guard written != record.offset else { return }
            try output.synchronize()
            record.offset = written
            record.digest = Data(hash.finalize())
            try record.save(records)
        }
        do {
            if paused() { throw CancellationError() }
            if offset < source.size {
                let input = source
                try input.stream(from: offset, client: client, mobile: mobile) { block in
                    if paused() { throw CancellationError() }
                    guard written + Int64(block.count) <= input.size else { throw FileProblem.message("源文件长度已变化。") }
                    try output.write(contentsOf: block)
                    hash.update(data: block)
                    written += Int64(block.count)
                    if Date().timeIntervalSince(lastUpdate) > 0.2 {
                        progress(written)
                        lastUpdate = Date()
                    }
                    if written - offset >= 32 * 1024 * 1024 || Date().timeIntervalSince(lastSave) >= 5 {
                        try checkpoint(&self)
                        lastSave = Date()
                    }
                }
            }
            guard written == source.size else { throw FileProblem.message("传输中断，已保留进度。") }
            try checkpoint(&self)
            if paused() { throw CancellationError() }
            try source.validate(client, mobile: mobile)
            let result = try FileStamp(stage)
            guard result.identity == stageID, result.links == 1, result.bytes == source.size else {
                throw FileProblem.message("续传结果异常。")
            }
            if case .local(let url, let original) = source {
                // Keep resource forks, Finder tags and quarantine attributes.
                guard copyfile(url.path, stage.path, nil, copyfile_flags_t(COPYFILE_XATTR)) == 0 else {
                    throw FileProblem.message("无法复制文件扩展属性，已保留进度。")
                }
                try FileManager.default.setAttributes([.modificationDate: original.modified,
                    .posixPermissions: NSNumber(value: original.mode & 0o777)], ofItemAtPath: stage.path)
            }
            try FileManager.default.moveItem(at: stage, to: target)
            try? FileManager.default.removeItem(at: manifest(records))
        } catch {
            try checkpoint(&self)
            throw error
        }
    }
}

enum TransferRecord: Identifiable {
    case download(CopyCheckpoint)
    case upload(UploadCheckpoint)
    var id: UUID {
        switch self { case .download(let r): r.id; case .upload(let r): r.id }
    }
    var target: URL {
        switch self { case .download(let r): r.target; case .upload(let r): r.file }
    }
    var offset: Int64 {
        switch self { case .download(let r): r.offset; case .upload(let r): r.offset }
    }
    var size: Int64 {
        switch self { case .download(let r): r.source.size; case .upload(let r): r.stamp.bytes }
    }
    var title: String {
        switch self {
        case .download(let r):
            switch r.source {
            case .local: "复制"
            case .remote: "远程下载"
            case .mobile: "手机导入"
            }
        case .upload(let r):
            switch r.destination {
            case .remote: "分块上传"
            case .mobile: "手机上传"
            }
        }
    }
    var mobileKind: MobileFolder.Kind? {
        switch self {
        case .download(let r):
            if case .mobile(let file) = r.source { return file.folder.kind }
        case .upload(let r):
            if case .mobile(let folder) = r.destination { return folder.kind }
        }
        return nil
    }
    mutating func run(records: URL, connector: MobileConnector, paused: () -> Bool, progress: (Int64) -> Void) throws {
        switch self {
        case .download(var r):
            defer { self = .download(r) }
            try r.run(records: records, connector: connector, paused: paused, progress: progress)
        case .upload(var r):
            defer { self = .upload(r) }
            try r.run(records: records, connector: connector, paused: paused, progress: progress)
        }
    }
}

final class TransferCenter: ObservableObject {
    struct Row: Identifiable {
        var record: TransferRecord
        var done: Int64
        var signal: BlockOperation?
        var error: String?
        var id: UUID { record.id }
    }
    @Published private(set) var rows: [Row]
    static let minimum: Int64 = 32 * 1024 * 1024
    @Published var failure: AlertMessage?
    private let folder: URL
    private let worker: DispatchQueue
    var connector: MobileConnector = disconnected
    var didFinish: ((TransferRecord) -> Void)?
    @Published private(set) var documentRevision = 0
    @Published private(set) var revision = 0
    var completed: ((URL) -> Void)?

    init(queue: DispatchQueue, folder: URL? = nil) {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.mtpcommander.app/Transfers", isDirectory: true)
        worker = queue
        rows = CopyCheckpoint.load(self.folder).map { Row(record: .download($0), done: $0.offset) }
            + UploadCheckpoint.load(self.folder).map { Row(record: .upload($0), done: $0.offset) }
    }

    // Called from FileJobs' serial worker, so no filesystem work blocks the UI.
    func prepare(_ source: CopySource, target: URL) throws {
        let item = try CopyCheckpoint.begin(source, to: target, records: folder)
        register(.download(item))
    }

    func upload(_ url: URL, to target: UploadTarget) throws {
        register(.upload(try UploadCheckpoint.begin(url, to: target, records: folder)))
    }

    private func register(_ item: TransferRecord) {
        DispatchQueue.main.async {
            self.rows.append(Row(record: item, done: 0))
            self.resume(item.id)
        }
    }

    func resume(_ id: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == id }), rows[index].signal == nil else { return }
        let stop = BlockOperation()
        rows[index].signal = stop
        rows[index].error = nil
        let checkpoint = rows[index].record, connector = self.connector
        worker.async {
            var record = checkpoint
            var failure: String?
            var finished = false
            do {
                var next = Date.distantPast
                try record.run(records: self.folder, connector: connector, paused: { stop.isCancelled }) { bytes in
                    guard Date() >= next else { return }
                    next = Date().addingTimeInterval(ProcessInfo.processInfo.isLowPowerModeEnabled ? 1.0 : 0.35)
                    DispatchQueue.main.async {
                        if let index = self.rows.firstIndex(where: { $0.id == id }) { self.rows[index].done = bytes }
                    }
                }
                finished = true
            } catch is CancellationError { }
            catch { failure = error.localizedDescription }
            let updated = record, message = failure, success = finished
            DispatchQueue.main.async {
                guard let index = self.rows.firstIndex(where: { $0.id == id }) else { return }
                if success {
                    self.rows.remove(at: index)
                    if case .download = updated { self.completed?(updated.target) }
                    self.didFinish?(updated)
                    if updated.mobileKind == .documents { self.documentRevision += 1 }
                    if case .upload(let r) = updated, case .remote = r.destination { self.revision += 1 }
                } else {
                    self.rows[index] = Row(record: updated, done: updated.offset, error: message)
                }
            }
        }
    }

    func discard(_ row: Row) {
        guard let index = rows.firstIndex(where: { $0.id == row.id }), rows[index].signal == nil else { return }
        let connector = self.connector
        let signal = BlockOperation()
        signal.cancel()
        rows[index].signal = signal
        worker.async {
            do {
                switch row.record {
                case .download(let r): try r.discard(records: self.folder)
                case .upload(let r): try r.discard(records: self.folder, connector: connector)
                }
                DispatchQueue.main.async { self.rows.removeAll { $0.id == row.id } }
            } catch {
                DispatchQueue.main.async {
                    guard let i = self.rows.firstIndex(where: { $0.id == row.id }) else { return }
                    self.rows[i].signal = nil
                    self.rows[i].error = error.localizedDescription
                }
            }
        }
    }
}
