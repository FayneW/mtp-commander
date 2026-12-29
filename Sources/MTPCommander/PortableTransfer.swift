import Foundation
import CryptoKit

struct MobileFolder: Codable, Equatable {
    enum Kind: String, Codable { case mtp, media, documents }
    let kind: Kind
    let device: String
    var storage: UInt32 = 0
    var app = ""
    var path: [String] = []

    func validate() throws {
        guard !device.isEmpty, path.allSatisfy(FileRules.validName),
              kind != .documents || FileRules.validName(app) else {
            throw FileProblem.message("无法识别设备或目标路径。")
        }
    }
}

struct MobileFile: Codable, Equatable {
    let folder: MobileFolder
    let name: String
    let size: Int64
    let modified: Int64
    var identifier: String = ""
}

/// Implementations are accessed from a utility queue. Never keep device handles in a checkpoint.
protocol MobileConnection: AnyObject {
    func stat(_ name: String) throws -> MobileFile?
    func read(_ name: String, offset: Int64, count: Int) throws -> Data
    func append(_ name: String, offset: Int64, data: Data) throws
    func publish(_ name: String, as final: String) throws
    func remove(_ name: String) throws
}

extension MobileConnection {
    func checked(_ expected: MobileFile) throws {
        guard FileRules.validName(expected.name), try stat(expected.name) == expected else {
            throw FileProblem.message("手机文件已改变或找不到，请重新检查。")
        }
    }
    func readExactly(_ name: String, at offset: Int64, count: Int) throws -> Data {
        var result = Data()
        while result.count < count {
            let request = count - result.count
            let data = try read(name, offset: offset + Int64(result.count), count: request)
            guard !data.isEmpty, data.count <= request else { throw FileProblem.message("设备返回的文件长度异常。") }
            if data.count == count { return data }
            result.append(data)
        }
        return result
    }
}

typealias MobileConnector = (MobileFolder) throws -> MobileConnection
func disconnected(_ folder: MobileFolder) throws -> MobileConnection {
    throw FileProblem.message("请连接并解锁原设备后继续。导入照片时请先打开 iPhone 与 iPad 面板。")
}

enum UploadTarget: Codable {
    case mobile(MobileFolder)
    case remote(RemotePath)
}

struct UploadCheckpoint: Codable, Identifiable {
    let id: UUID
    let file: URL
    let stamp: FileStamp
    let destination: UploadTarget
    private(set) var offset: Int64 = 0
    var name: String { file.lastPathComponent }
    var stage: String { "mtp-part-" + id.uuidString.lowercased() + ".tmp" }
    private var transaction: String { String(id.uuidString.lowercased().prefix(6)) }
    private func manifest(_ folder: URL) -> URL { folder.appendingPathComponent(id.uuidString + ".upload") }
    private static let block = 2 * 1024 * 1024

    static func begin(_ file: URL, to destination: UploadTarget, records: URL) throws -> Self {
        let stamp = try FileStamp(file)
        guard file.isFileURL, stamp.regular, stamp.bytes > 0, FileRules.validName(file.lastPathComponent) else {
            throw FileProblem.message("请选择非空普通文件。")
        }
        if case .mobile(let folder) = destination { try folder.validate() }
        if case .remote = destination {
            guard stamp.bytes > CloudChunks.block, !file.lastPathComponent.contains(CloudChunks.suffix) else {
                throw FileProblem.message("分块上传仅适用于大于 8 MiB 且名称不含 .mtp_chunk. 的普通文件。")
            }
        }
        let record = Self(id: UUID(), file: file, stamp: stamp, destination: destination)
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try record.save(records)
        return record
    }

    private func save(_ records: URL) throws {
        try JSONEncoder().encode(self).write(to: manifest(records), options: .atomic)
    }
    static func load(_ directory: URL) -> [Self] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            guard url.pathExtension == "upload", let item = try? JSONDecoder().decode(Self.self, from: Data(contentsOf: url)),
                  item.manifest(directory).lastPathComponent == url.lastPathComponent, item.file.isFileURL, item.stamp.regular, item.stamp.bytes > 0,
                  item.offset >= 0, item.offset <= item.stamp.bytes, FileRules.validName(item.name) else { return nil }
            return item
        }
    }

    mutating func run(records: URL, client: Rclone = Rclone(), connector: MobileConnector = disconnected,
                      paused: () -> Bool, progress: (Int64) -> Void = { _ in }) throws {
        if paused() { throw CancellationError() }
        try stamp.check(file)
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        switch destination {
        case .mobile(let folder):
            try folder.validate()
            let connection = try connector(folder)
            guard try connection.stat(name) == nil else { throw FileProblem.message("手机中已有同名项目，未覆盖。") }
            let remoteBytes = try connection.stat(stage)?.size ?? 0
            guard remoteBytes >= 0, remoteBytes <= stamp.bytes else { throw FileProblem.message("设备暂存文件大小异常。") }
            // The phone can have committed more than the local manifest when USB was unplugged.
            // Verify every reused byte before appending. Never truncate a foreign object.
            var cursor: Int64 = 0
            while cursor < remoteBytes {
                if paused() { throw CancellationError() }
                let count = min(Self.block, Int(remoteBytes - cursor))
                let bytes = try connection.readExactly(stage, at: cursor, count: count)
                guard try input.read(upToCount: count) == bytes else { throw FileProblem.message("手机暂存数据与本地内容不同，已停止。") }
                cursor += Int64(count)
            }
            offset = remoteBytes
            progress(offset)
            var last = offset
            while offset < stamp.bytes {
                if paused() { try save(records); throw CancellationError() }
                let count = min(Self.block, Int(stamp.bytes - offset))
                guard let bytes = try input.read(upToCount: count), bytes.count == count else { throw FileProblem.message("源文件读取不完整。") }
                try connection.append(stage, offset: offset, data: bytes)
                offset += Int64(count)
                progress(offset)
                if offset - last >= 16 * 1024 * 1024 { try save(records); last = offset }
            }
            try save(records)
            if paused() { throw CancellationError() }
            try stamp.check(file)
            guard try connection.stat(stage)?.size == stamp.bytes, try connection.stat(name) == nil else {
                throw FileProblem.message("手机暂存文件异常或目标重名。")
            }
            try connection.publish(stage, as: name)
        case .remote(let folder):
            let chunks = try CloudChunks(client: client, folder: folder, name: name, token: transaction, size: stamp.bytes)
            let existing = try chunks.inspect()
            try chunks.requireUnpublished(existing)
            offset = 0
            for index in 0..<chunks.count {
                if paused() { throw CancellationError() }
                let count = chunks.length(index)
                guard let data = try input.read(upToCount: count), data.count == count else {
                    throw FileProblem.message("源文件读取不完整。")
                }
                try chunks.send(data, index: index, existing: existing)
                offset += Int64(count)
                try save(records)
                progress(offset)
            }
            if paused() { throw CancellationError() }
            try stamp.check(file)
            try chunks.publish()
        }
        try? FileManager.default.removeItem(at: manifest(records))
    }

    func discard(records: URL, client: Rclone = Rclone(), connector: MobileConnector = disconnected) throws {
        switch destination {
        case .mobile(let folder):
            try folder.validate()
            let mobile = try connector(folder)
            if let partial = try mobile.stat(stage) {
                guard partial.size <= stamp.bytes else { throw FileProblem.message("设备暂存文件已改变。") }
                try mobile.remove(stage)
            }
        case .remote(let folder):
            try CloudChunks(client: client, folder: folder, name: name, token: transaction, size: stamp.bytes).discard()
        }
        try FileManager.default.removeItem(at: manifest(records))
    }
}
