import Foundation
import CPhone

/// Only requests documents explicitly shared by the selected app. No device-wide file service.
final class SharedDocuments: MobileConnection {
    private static let transport: UnsafePointer<MCPhoneAPI>? = {
        guard let root = Bundle.main.privateFrameworksURL else { return nil }
        return MCLoadPhone(root.appendingPathComponent("IOSFiles.dylib").path)
    }()
    private static func api() throws -> MCPhoneAPI {
        guard let transport else { throw FileProblem.message("未找到文件共享模块，请使用完整的应用包。") }
        return transport.pointee
    }
    private static func unpack<T>(_ raw: UnsafeMutablePointer<CChar>?) throws -> T {
        guard let raw else { throw FileProblem.message("请通过数据线连接 iPhone 或 iPad，解锁并信任此电脑。") }
        defer { free(raw) }
        let bytes = Data(bytes: raw, count: strlen(raw))
        guard let value = try PropertyListSerialization.propertyList(from: bytes, options: [], format: nil) as? T else {
            throw FileProblem.message("设备返回了无法识别的信息。")
        }
        return value
    }

    static func devices() throws -> [IOSDocuments.Endpoint] {
        let rows: [[String: String]] = try unpack(api().devices())
        return rows.compactMap { item in
            guard let id = item["id"], !id.isEmpty else { return nil }
            return IOSDocuments.Endpoint(id: id, name: item["name"] ?? "iOS")
        }
    }
    static func apps(_ id: String) throws -> [IOSDocuments.Endpoint] {
        let rows: [[String: Any]] = try unpack(api().applications(id))
        return rows.compactMap { item -> IOSDocuments.Endpoint? in
            guard let bundle = item["CFBundleIdentifier"] as? String, FileRules.validName(bundle),
                  (item["UIFileSharingEnabled"] as? Bool) == true else { return nil }
            let name = item["CFBundleDisplayName"] as? String ?? item["CFBundleName"] as? String ?? bundle
            return IOSDocuments.Endpoint(id: bundle, name: name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private let functions: MCPhoneAPI
    private let session: UnsafeMutableRawPointer
    private let folder: MobileFolder
    private var base = "/"
    private let interrupted = FileProblem.message("文件共享中断或文档已改变，请检查设备后重试。")

    init(_ folder: MobileFolder) throws {
        try folder.validate()
        let api = try Self.api()
        guard folder.kind == .documents, let session = api.connect(folder.device, folder.app) else {
            throw FileProblem.message("无法打开共享文档，请保持设备解锁并确认应用允许文件共享。")
        }
        self.functions = api
        self.session = session
        self.folder = folder
        // VendDocuments may expose Documents as a subdirectory or as the service root.
        var size: Int64 = 0, time: Int64 = 0
        if api.info(session, "/Documents", &size, &time) == 2 { base = "/Documents" }
        for part in folder.path {
            base = try path(part)
            guard api.info(session, base, &size, &time) == 2 else { throw interrupted }
        }
    }
    deinit { functions.close(session) }

    private func path(_ name: String) throws -> String {
        guard FileRules.validName(name) else { throw FileProblem.message("设备文件名无效。") }
        return (base == "/" ? "/" : base + "/") + name
    }
    func list() throws -> [IOSDocuments.Item] {
        let names: [String] = try Self.unpack(functions.list(session, base))
        var items = [IOSDocuments.Item]()
        for name in names {
            var size: Int64 = 0, time: Int64 = 0
            let kind = try functions.info(session, path(name), &size, &time)
            if kind == -1 { throw interrupted }
            if kind == 1 || kind == 2 {
                items.append(IOSDocuments.Item(name: name, directory: kind == 2, size: kind == 1 ? size : nil))
            }
        }
        return items.sorted { $0.directory == $1.directory ? $0.name < $1.name : $0.directory }
    }
    func stat(_ name: String) throws -> MobileFile? {
        var size: Int64 = 0, time: Int64 = 0
        let kind = try functions.info(session, path(name), &size, &time)
        if kind == 0 { return nil }
        guard kind == 1 else { throw interrupted }
        return MobileFile(folder: folder, name: name, size: size, modified: time)
    }
    func read(_ name: String, offset: Int64, count: Int) throws -> Data {
        let full = try path(name)
        var data = Data(count: count)
        let n = data.withUnsafeMutableBytes { functions.read(session, full, offset, $0.baseAddress, UInt32(count)) }
        guard n > 0, n <= count else { throw interrupted }
        data.count = Int(n)
        return data
    }
    func append(_ name: String, offset: Int64, data: Data) throws {
        let full = try path(name)
        guard data.withUnsafeBytes({ functions.append(session, full, offset, $0.baseAddress, UInt32(data.count)) }) == 0
        else { throw interrupted }
    }
    func publish(_ name: String, as final: String) throws {
        guard try functions.rename(session, path(name), path(final)) == 0 else { throw interrupted }
    }
    func remove(_ name: String) throws {
        guard name.hasPrefix("mtp-part-"), try functions.remove(session, path(name)) == 0 else { throw interrupted }
    }
}
