import Foundation

/// Access is always limited by CoreDevice and the app's authorization.
enum IOSDocuments {
    struct Endpoint: Identifiable, Hashable {
        let id: String
        let name: String
    }
    struct Item: Identifiable, Equatable {
        let name: String
        let directory: Bool
        let size: Int64?
        var id: String { name }
    }

    private static func run(_ arguments: [String], transfer: Bool = false) throws -> Data {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let result = dir.appendingPathComponent("result.json")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        proc.arguments = ["devicectl"] + arguments + ["--timeout", transfer ? "3600" : "15", "--quiet", "--json-output", result.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw FileProblem.message("无法访问设备或应用。请检查 Xcode、设备信任、开发者模式和应用容器权限。")
        }
        return try Data(contentsOf: result)
    }

    private static func rows(_ data: Data, key: String) throws -> [[String: Any]] {
        guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = response["result"] as? [String: Any], let rows = result[key] as? [[String: Any]] else {
            throw FileProblem.message("无法识别此版本的设备数据")
        }
        return rows
    }
    static func devices() throws -> [Endpoint] {
        try parseDevices(run(["list", "devices"]))
    }
    static func parseDevices(_ data: Data) throws -> [Endpoint] {
        try rows(data, key: "devices").compactMap { row in
            let props = row["deviceProperties"] as? [String: Any]
            let hardware = row["hardwareProperties"] as? [String: Any]
            let platform = (hardware?["platform"] as? String)?.lowercased() ?? ""
            guard ["ios", "ipados"].contains(platform), let id = row["identifier"] as? String, UUID(uuidString: id) != nil else { return nil }
            return Endpoint(id: id, name: props?["name"] as? String ?? id)
        }
    }
    static func applications(_ device: Endpoint) throws -> [Endpoint] {
        try rows(run(["device", "info", "apps", "--device", device.id]), key: "apps").compactMap { row in
            guard let bundle = row["bundleIdentifier"] as? String, FileRules.validName(bundle), !bundle.hasPrefix("-") else { return nil }
            return Endpoint(id: bundle, name: row["name"] as? String ?? bundle)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    struct Location: Equatable {
        let device: Endpoint
        let application: Endpoint
        var folders: [String] = []
        var shared = false
        var mobile: MobileFolder { MobileFolder(kind: .documents, device: device.id, app: application.id, path: folders) }
        var path: String { (["Documents"] + folders).joined(separator: "/") }
        private var domain: [String] {
            ["--device", device.id, "--domain-type", "appDataContainer", "--domain-identifier", application.id]
        }
        func list() throws -> [Item] {
            if shared { return try SharedDocuments(mobile).list() }
            guard folders.allSatisfy(FileRules.validName) else { throw FileProblem.message("无效的设备路径") }
            let data = try run(["device", "info", "files"] + domain + ["--subdirectory", path])
            return try IOSDocuments.parseFiles(data, path: path)
        }
        func upload(_ file: URL) throws {
            let name = file.lastPathComponent
            guard FileRules.validName(name), try FileStamp(file).regular else { throw FileProblem.message("请上传普通文件。") }
            guard try !list().contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw FileProblem.message("设备已有同名项目，已跳过。")
            }
            _ = try run(["device", "copy", "to"] + domain + ["--source", file.path, "--destination", path + "/" + name], transfer: true)
        }
        func download(_ item: Item, into folder: URL) throws {
            let url = try FileRules.child(item.name, in: folder)
            guard !item.directory, try list().contains(item) else { throw FileProblem.message("设备文档已改变，请刷新。") }
            try FileRules.requireAvailable(url)
            let stage = folder.appendingPathComponent(".mtp-part-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: stage) }
            _ = try run(["device", "copy", "from"] + domain + ["--source", path + "/" + item.name, "--destination", stage.path], transfer: true)
            let info = try FileStamp(stage)
            guard info.regular, item.size == nil || item.size == info.bytes else { throw FileProblem.message("下载结果与设备文件不符。") }
            try FileManager.default.moveItem(at: stage, to: url)
        }
    }

    static func parseFiles(_ data: Data, path: String) throws -> [Item] {
        var items = [Item]()
        var seen = Set<String>()
        for row in try rows(data, key: "files") {
            guard var name = row["relativePath"] as? String, let flags = row["resources"] as? [String: Any],
                  let directory = flags["isDirectory"] as? Bool else {
                throw FileProblem.message("无法识别此版本的文档信息")
            }
            if name.hasPrefix(path + "/") { name.removeFirst(path.count + 1) }
            if name.last == "/" { name.removeLast() }
            if name == "." || name.isEmpty { continue }
            guard FileRules.validName(name), seen.insert(name).inserted else { throw FileProblem.message("设备返回了重名或非直接子项。") }
            if flags["isSymbolicLink"] as? Bool == true { continue }
            let metadata = row["metadata"] as? [String: Any]
            items.append(Item(name: name, directory: directory, size: (metadata?["size"] as? NSNumber)?.int64Value))
        }
        return items.sorted { $0.directory == $1.directory ? $0.name < $1.name : $0.directory }
    }
}
