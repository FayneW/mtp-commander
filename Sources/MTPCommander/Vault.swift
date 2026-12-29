import Foundation

struct VaultProfile: Codable, Identifiable, Equatable {
    let id: UUID
    let title: String
    let storage: RemotePath

    init(title: String, connection: RemotePath, directory: String) throws {
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { throw FileProblem.message("请输入保险库名称") }
        self.id = UUID()
        self.title = title
        self.storage = try directory.components(separatedBy: "/").reduce(connection) { try $0.child($1) }
    }
}

/// Only metadata is persisted. rclone's reversible password encoding remains in the session.
final class VaultAccess {
    static let marker = ".mtp-vault-check"
    private static let markerData = Data("MTP Commander vault 1\n".utf8)
    let profile: VaultProfile
    let remote: RemotePath
    private let lock = NSLock()
    private var settings: [String: String]?

    private init(profile: VaultProfile, password: String, salt: String, base: Rclone) throws {
        self.profile = profile
        remote = try RemotePath(name: "mtp" + profile.id.uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        let key = "RCLONE_CONFIG_" + remote.name.uppercased() + "_"
        func encode(_ secret: String) throws -> String {
            guard !secret.isEmpty, secret.utf8.count <= 1024, !secret.contains(where: { $0.isNewline }), !secret.contains("\0") else {
                throw FileProblem.message("口令不能为空，不能包含换行，且不能超过 1024 字节。")
            }
            let data = try base.run(["obscure", "-"], input: Data((secret + "\n").utf8))
            let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { throw FileProblem.message("无法初始化保险库。") }
            return value
        }
        settings = [
            key + "TYPE": "crypt", key + "REMOTE": profile.storage.path,
            key + "PASSWORD": try encode(password), key + "PASSWORD2": salt.isEmpty ? "" : try encode(salt),
            key + "FILENAME_ENCRYPTION": "standard", key + "DIRECTORY_NAME_ENCRYPTION": "true",
            key + "NO_DATA_ENCRYPTION": "false"
        ]
    }

    func environment() throws -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        guard let settings else { throw FileProblem.message("保险库已锁定，请重新解锁。") }
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("RCLONE_CRYPT_") }
        environment.merge(settings) { _, new in new }
        return environment
    }

    func close() {
        lock.lock()
        settings = nil
        lock.unlock()
    }

    static func open(_ profile: VaultProfile, password: String, salt: String, create: Bool, base: Rclone) throws -> Rclone {
        let access = try VaultAccess(profile: profile, password: password, salt: salt, base: base)
        let client = Rclone(config: base.config, vault: access)
        let check = try access.remote.child(marker).path
        if create {
            guard let parent = profile.storage.parent, let name = profile.storage.components.last else {
                throw FileProblem.message("请选择独立子目录")
            }
            guard try !base.list(parent).contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw FileProblem.message("远端目录已存在。请选择新的目录，或使用「接入已有库」。")
            }
            try client.run(["rcat", check], input: markerData)
        }
        guard try client.run(["cat", check, "--count", "128"]) == markerData else {
            throw FileProblem.message("保险库校验失败，请确认位置和两项口令。")
        }
        return client
    }
}
