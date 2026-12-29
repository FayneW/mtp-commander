import Foundation
import CryptoKit

/// Standard rclone chunker v2, no-rename transactions. Only publish the index after all parts exist.
struct CloudChunks {
    static let block = 8 * 1024 * 1024
    static let suffix = ".mtp_chunk."
    let client: Rclone
    let folder: RemotePath
    let name: String
    let token: String
    let size: Int64
    var count: Int { (Int(size) - 1) / Self.block + 1 }
    func length(_ index: Int) -> Int { min(Self.block, Int(size) - index * Self.block) }
    func part(_ index: Int) -> String { name + Self.suffix + String(format: "%03d", index + 1) + "_" + token }

    struct Piece: Decodable {
        let Name: String
        let Size: Int64
        let IsDir: Bool
        let Hashes: [String: String]?
    }
    typealias Index = [String: Piece]

    init(client: Rclone, folder: RemotePath, name: String, token: String, size: Int64) throws {
        guard client.vault == nil, FileRules.validName(name), !name.contains(Self.suffix), size > 0,
              token.count == 6, token.allSatisfy(\.isHexDigit) else { throw FileProblem.message("此文件名或连接无法使用分块上传。") }
        self.client = client
        self.folder = folder
        self.name = name
        self.token = token
        self.size = size
    }

    func inspect() throws -> Index {
        let bytes = try client.run(["lsjson", folder.path, "--no-mimetype", "--no-modtime"])
        var result = Index()
        for piece in try JSONDecoder().decode([Piece].self, from: bytes)
        where piece.Name.lowercased() == name.lowercased() || piece.Name.hasPrefix(name + Self.suffix) {
            guard result[piece.Name] == nil else { throw FileProblem.message("远程出现重名分块，请检查。") }
            result[piece.Name] = piece
        }
        return result
    }
    func requireUnpublished(_ items: Index) throws {
        guard !items.keys.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw FileProblem.message("远程已有同名文件，本次操作已停止。")
        }
    }

    func send(_ bytes: Data, index: Int, existing: Index) throws {
        let label = part(index)
        let path = try folder.child(label).path
        if let previous = existing[label] {
            guard !previous.IsDir, previous.Size == bytes.count else { throw FileProblem.message("远程分块已改变。") }
            let details = try client.run(["lsjson", path, "--stat", "--hash", "--hash-type", "SHA-256", "--no-mimetype"])
            let info = try JSONDecoder().decode(Piece.self, from: details)
            let valid: Bool
            if let hash = info.Hashes?["sha256"], !hash.isEmpty {
                valid = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == hash.lowercased()
            } else {
                // On a backend without a usable hash, compare the stored chunk instead of uploading it again.
                var hash = SHA256()
                try client.run(["cat", path, "--count", "\(bytes.count + 1)"], stream: { hash.update(data: $0) })
                valid = hash.finalize() == SHA256.hash(data: bytes)
            }
            guard valid else { throw FileProblem.message("远程分块校验失败，未发布文件。") }
            return
        }
        try client.run(["rcat", path, "--size", "\(bytes.count)", "--buffer-size", "512Ki"], input: bytes)
    }

    func publish() throws {
        let current = try inspect()
        try requireUnpublished(current)
        for index in 0..<count {
            guard let piece = current[part(index)], !piece.IsDir, piece.Size == length(index) else {
                throw FileProblem.message("分块不完整，请重试。")
            }
        }
        let data = Data("{\"ver\":2,\"size\":\(size),\"nchunks\":\(count),\"txn\":\"\(token)\"}".utf8)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: temp, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temp) }
        let target = try folder.child(name).path
        try client.run(["copyto", temp.path, target, "--ignore-existing", "--no-update-modtime"])
        guard try client.run(["cat", target, "--count", "512"]) == data else {
            throw FileProblem.message("远端索引发布失败，请检查同名文件。")
        }
    }
    func discard() throws {
        let items = try inspect()
        try requireUnpublished(items)
        for index in 0..<count {
            if let piece = items[part(index)], !piece.IsDir {
                try client.run(["deletefile", try folder.child(part(index)).path])
            }
        }
    }
}

extension Rclone {
    func logicalPath(_ location: RemotePath) -> String {
        if vault != nil { return location.path }
        let source = location.name.replacingOccurrences(of: "'", with: "''")
        return ":chunker,remote='\(source):',chunk_size=8Mi,name_format='*.mtp_chunk.###',hash_type=none,transactions=norename:" +
            location.components.joined(separator: "/")
    }
}
