import AppKit

enum FileProblem: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self { case .message(let message): return message }
    }
}

enum FileRules {
    static func validName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name != "." && name != ".."
        && !name.contains("/") && !name.contains("\0")
    }

    static func child(_ name: String, in directory: URL) throws -> URL {
        guard validName(name) else { throw FileProblem.message("文件名无效，不能使用 /、. 或 ..") }
        return directory.appendingPathComponent(name)
    }

    static func requireAvailable(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) ||
            (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
            throw FileProblem.message("「\(url.lastPathComponent)」已存在，原文件已保留")
        }
    }

    static func destination(_ source: URL, to folder: URL, move: Bool, keepBoth: Bool) throws -> URL? {
        let fm = FileManager.default
        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        var target = try child(source.lastPathComponent, in: folder)
        if move && source.standardizedFileURL.path == target.standardizedFileURL.path { return nil }
        if values.isDirectory == true && values.isSymbolicLink != true {
            let src = source.resolvingSymlinksInPath()
            let dst = folder.resolvingSymlinksInPath()
            var relation = FileManager.URLRelationship.other
            try fm.getRelationship(&relation, ofDirectoryAt: src, toItemAt: dst)
            guard relation == .other else { throw FileProblem.message("不能将目录放入它自身或其子目录") }
        }
        if keepBoth && fm.fileExists(atPath: target.path) {
            let ext = values.isDirectory == true ? "" : source.pathExtension
            let base = ext.isEmpty ? source.lastPathComponent : source.deletingPathExtension().lastPathComponent
            var index = 2
            repeat {
                target = folder.appendingPathComponent("\(base) \(index)" + (ext.isEmpty ? "" : ".\(ext)"))
                index += 1
            } while fm.fileExists(atPath: target.path)
        }
        try requireAvailable(target)
        return target
    }

    static func transfer(_ source: URL, to folder: URL, move: Bool, keepBoth: Bool, center: TransferCenter? = nil,
                         preferClone: Bool = true) throws {
        guard let target = try destination(source, to: folder, move: move, keepBoth: keepBoth) else { return }
        let fm = FileManager.default
        if !move, let center, let stamp = try? FileStamp(source), stamp.regular, stamp.bytes >= TransferCenter.minimum {
            // APFS can make a copy without reading file contents or allocating a second set of blocks.
            if preferClone && clonefile(source.path, target.path, UInt32(CLONE_NOFOLLOW)) == 0 { return }
            try center.prepare(.local(source, stamp), target: target)
            return
        }
        if move { try fm.moveItem(at: source, to: target) }
        else { try fm.copyItem(at: source, to: target) }
    }
}

struct RenamePlan {
    var prefix = ""
    var find = ""
    var replacement = ""
    var number = false

    func target(_ item: LocalEntry, index: Int) throws -> URL {
        let ext = item.isDirectory ? "" : item.url.pathExtension
        let base = ext.isEmpty ? item.name : item.url.deletingPathExtension().lastPathComponent
        let name = find.isEmpty ? base : base.replacingOccurrences(of: find, with: replacement)
        let suffix = number ? String(format: "-%03d", index + 1) : ""
        return try FileRules.child(prefix + name + suffix + (ext.isEmpty ? "" : "." + ext),
                                   in: item.url.deletingLastPathComponent())
    }
}

/// Local mutations share a serial queue. Cancellation never interrupts a partially moved item.
final class FileJobs: ObservableObject {
    struct Job: Identifiable {
        let id = UUID()
        let title: String
        let total: Int
        var done = 0
        var stopping = false
        let operation = BlockOperation()
    }

    @Published private(set) var jobs: [Job] = []
    @Published var alert: AlertMessage?
    @Published var lastResult = ""
    private let queue = DispatchQueue(label: "com.mtpcommander.files", qos: .utility)
    var onChange: ((Set<String>) -> Void)?

    lazy var transfers: TransferCenter = {
        let center = TransferCenter(queue: queue)
        center.completed = { [weak self] target in
            self?.lastResult = "传输完成 · \(target.lastPathComponent)"
            self?.onChange?([target.deletingLastPathComponent().path])
        }
        return center
    }()

    func cancel(_ job: Job) {
        job.operation.cancel()
        if let i = jobs.firstIndex(where: { $0.id == job.id }) { jobs[i].stopping = true }
    }

    func submit(_ title: String, items: [URL], changed: Set<String>, action: @escaping (URL) throws -> Void) {
        guard !items.isEmpty else { return }
        let job = Job(title: title, total: items.count)
        jobs.append(job)
        queue.async {
            var issues: [String] = []
            var completed = 0
            var lastUpdate = Date.distantPast
            for item in items {
                if job.operation.isCancelled { break }
                do {
                    try action(item)
                    completed += 1
                } catch {
                    issues.append("\(item.lastPathComponent) · \(error.localizedDescription)")
                }
                if Date().timeIntervalSince(lastUpdate) > 0.15 {
                    lastUpdate = Date()
                    let count = completed + issues.count
                    DispatchQueue.main.async {
                        if let i = self.jobs.firstIndex(where: { $0.id == job.id }) { self.jobs[i].done = count }
                    }
                }
            }
            let message = "\(title) \(completed)/\(items.count)" + (job.operation.isCancelled ? " · 已停止" : "")
            let failures = issues.prefix(8).joined(separator: "\n") + (issues.count > 8 ? "\n另有 \(issues.count - 8) 个错误" : "")
            DispatchQueue.main.async {
                self.jobs.removeAll { $0.id == job.id }
                self.lastResult = message
                if !failures.isEmpty { self.alert = AlertMessage(text: failures) }
                self.onChange?(changed)
            }
        }
    }

    func transfer(_ urls: [URL], to folder: URL, move: Bool = false, keepBoth: Bool = false, preferClone: Bool = true) {
        var changed: Set<String> = [folder.path]
        if move { changed.formUnion(urls.map { $0.deletingLastPathComponent().path }) }
        let center = transfers
        submit(move ? "移动" : "复制", items: urls, changed: changed) {
            try FileRules.transfer($0, to: folder, move: move, keepBoth: keepBoth, center: center, preferClone: preferClone)
        }
    }

    func rename(_ pairs: [(URL, URL)]) {
        let targets = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
        guard targets.count == pairs.count && Set(targets.values).count == pairs.count else {
            alert = AlertMessage(text: "新名称有重复，请修改命名规则。")
            return
        }
        let sources = pairs.filter { $0.0.path != $0.1.path }.map(\.0)
        submit("重命名", items: sources, changed: Set(sources.map { $0.deletingLastPathComponent().path })) { url in
            guard let target = targets[url], url.deletingLastPathComponent() == target.deletingLastPathComponent()
            else { throw FileProblem.message("名称无效") }
            try FileManager.default.moveItem(at: url, to: target)
        }
    }

    func trash(_ urls: [URL]) {
        submit("移到废纸篓", items: urls, changed: Set(urls.map { $0.deletingLastPathComponent().path })) {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }
    }

    func create(_ name: String, in folder: URL, file: Bool) {
        submit(file ? "新建文件" : "新建文件夹", items: [folder], changed: [folder.path]) { directory in
            let target = try FileRules.child(name, in: directory)
            if file { try Data().write(to: target, options: .withoutOverwriting) }
            else { try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false) }
        }
    }
}
