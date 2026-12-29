import Foundation

struct RemoteItem: Decodable, Identifiable {
    var id: String { name }
    let name: String
    let size: Int64
    let directory: Bool
    enum CodingKeys: String, CodingKey {
        case name = "Name", size = "Size", directory = "IsDir"
    }
}

struct RemotePath: Equatable, Codable {
    let name: String
    private(set) var components: [String] = []

    init(name: String) throws {
        guard FileRules.validName(name), !name.contains(":"), !name.contains(","), !name.hasPrefix("-") else {
            throw FileProblem.message("连接名无效")
        }
        self.name = name
    }

    private enum CodingKeys: CodingKey { case name, components }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(name: values.decode(String.self, forKey: .name))
        for part in try values.decode([String].self, forKey: .components) {
            self = try child(part)
        }
    }

    var path: String { name + ":" + components.joined(separator: "/") }

    func child(_ name: String) throws -> RemotePath {
        guard FileRules.validName(name) else { throw FileProblem.message("远程文件名无效") }
        var copy = self
        copy.components.append(name)
        return copy
    }

    var parent: RemotePath? {
        if components.isEmpty { return nil }
        var copy = self
        copy.components.removeLast()
        return copy
    }
}

/// Uses existing rclone profiles. No shell, credentials, mount, or background daemon.
struct Rclone {
    var config: URL?
    var vault: VaultAccess?
    static var executable: URL? {
        ["/opt/homebrew/bin/rclone", "/usr/local/bin/rclone"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }.map { URL(fileURLWithPath: $0) }
    }

    @discardableResult
    func run(_ arguments: [String], input: Data? = nil, stream: ((Data) throws -> Void)? = nil) throws -> Data {
        guard let binary = Self.executable else {
            throw FileProblem.message("未找到 rclone。安装并用 rclone config 配置连接后，请刷新。")
        }
        let process = Process()
        process.executableURL = binary
        var options = ["--ask-password=false", "--retries=1", "--log-level=ERROR", "--contimeout=15s", "--timeout=1m"]
        if let config { options += ["--config", config.path] }
        process.arguments = options + arguments
        if let vault { process.environment = try vault.environment() }
        let stdin = Pipe()
        if input != nil {
            // Treat an early remote disconnect as a write error, not SIGPIPE in the app.
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            process.standardInput = stdin
        }
        else { process.standardInput = FileHandle.nullDevice }
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        var data = Data()
        do {
            if let input {
                try stdin.fileHandleForWriting.write(contentsOf: input)
                try stdin.fileHandleForWriting.close()
            }
            if let stream {
                while let part = try out.fileHandleForReading.read(upToCount: 256 * 1024), !part.isEmpty {
                    try stream(part)
                }
            } else { data = out.fileHandleForReading.readDataToEndOfFile() }
        } catch {
            try? out.fileHandleForReading.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let code = process.terminationStatus
            throw FileProblem.message("rclone 操作失败（\(code)），请检查连接配置、访问权限、网络或同名冲突。")
        }
        return data
    }

    func connections() throws -> [RemotePath] {
        let data = try run(["listremotes"])
        return try String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
            .filter { $0.last == ":" }.map { try RemotePath(name: String($0.dropLast())) }
    }

    func list(_ path: RemotePath) throws -> [RemoteItem] {
        let data = try run(["lsjson", logicalPath(path), "--no-modtime", "--no-mimetype"])
        let items = try JSONDecoder().decode([RemoteItem].self, from: data)
        guard items.allSatisfy({ FileRules.validName($0.name) }), Set(items.map(\.name)).count == items.count else {
            throw FileProblem.message("此目录含有重名或无效的项目，请先在服务端处理。")
        }
        return items.filter { vault == nil || $0.name != VaultAccess.marker }.sorted {
            if $0.directory != $1.directory { return $0.directory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func copy(_ source: String, _ destination: String, directory: Bool) throws {
        var arguments = [directory ? "copy" : "copyto", source, destination, "--ignore-existing", "--no-update-modtime"]
        if directory { arguments.append("--create-empty-src-dirs") }
        try run(arguments)
    }

    func upload(_ source: URL, into folder: RemotePath) throws {
        if vault != nil && source.lastPathComponent == VaultAccess.marker { throw FileProblem.message("此名称由保险库保留") }
        let target = try folder.child(source.lastPathComponent)
        // Some rclone backends do not enforce --immutable on a single copyto.
        // Refuse existing names up front and also ask the transfer to skip races.
        if try list(folder).contains(where: { $0.name.caseInsensitiveCompare(source.lastPathComponent) == .orderedSame }) {
            throw FileProblem.message("远程已存在同名项目，已跳过")
        }
        let info = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isSymbolicLink != true else { throw FileProblem.message("请直接选择原文件，不支持上传符号链接。") }
        try copy(source.path, target.path, directory: info.isDirectory == true)
    }

    func download(_ item: RemoteItem, from folder: RemotePath, into local: URL) throws {
        let target = try FileRules.child(item.name, in: local)
        try FileRules.requireAvailable(target)
        let temporary = local.appendingPathComponent(".rclone-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try copy(logicalPath(folder.child(item.name)), temporary.path, directory: item.directory)
        try FileManager.default.moveItem(at: temporary, to: target)
    }

    func createFolder(_ name: String, in folder: RemotePath) throws {
        if vault != nil && name == VaultAccess.marker { throw FileProblem.message("此名称由保险库保留") }
        try run(["mkdir", try folder.child(name).path])
    }
}
