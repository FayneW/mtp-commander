import Foundation

enum SyncDirection: String, CaseIterable {
    case send = "左 → 右", receive = "右 → 左", both = "双向合并"
}

struct SyncStep: Identifiable {
    enum Action { case send, receive, conflict }
    let relative: String
    let left: FileStamp?
    let right: FileStamp?
    let action: Action
    let reason: String
    var id: String { relative }
    var overwrites: Bool { left != nil && right != nil }
    var selectable: Bool { action != .conflict }
    var bytes: Int64 {
        let source = action == .send ? left : right
        return source?.regular == true ? source?.bytes ?? 0 : 0
    }
}

struct SyncPlan {
    let left: CheckedRoot
    let right: CheckedRoot
    let steps: [SyncStep]
    let skipped: Int
    let backupName = UUID().uuidString

    static func build(_ a: URL, _ b: URL, direction: SyncDirection, hidden: Bool, byContent: Bool) throws -> SyncPlan {
        let leftPath = a.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let rightPath = b.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        guard !leftPath.starts(with: rightPath), !rightPath.starts(with: leftPath),
              try FileStamp(a.resolvingSymlinksInPath()).identity != FileStamp(b.resolvingSymlinksInPath()).identity else {
            throw FileProblem.message("同步目录必须不同，并且不能互相包含。")
        }
        for (parent, child) in [(a, b), (b, a)] {
            var relation = FileManager.URLRelationship.other
            try FileManager.default.getRelationship(&relation, ofDirectoryAt: parent.resolvingSymlinksInPath(),
                                                    toItemAt: child.resolvingSymlinksInPath())
            guard relation == .other else { throw FileProblem.message("同步目录不能互相包含。") }
        }
        let left = try TreeSnapshot.scan(a, hidden: hidden)
        let right = try TreeSnapshot.scan(b, hidden: hidden)
        let paths = Set(left.files.keys).union(right.files.keys).sorted()
        var steps: [SyncStep] = []
        var blocked = Set<String>()
        for path in paths {
            try Task.checkCancellation()
            let l = left.files[path]?.stamp
            let r = right.files[path]?.stamp
            let parent = (path as NSString).deletingLastPathComponent
            func add(_ action: SyncStep.Action, _ reason: String) {
                steps.append(SyncStep(relative: path, left: l, right: r, action: action, reason: reason))
            }
            if blocked.contains(parent) {
                blocked.insert(path)
                continue
            }
            guard let l, let r else {
                if r == nil && direction != .receive { add(.send, "右侧缺少") }
                if l == nil && direction != .send { add(.receive, "左侧缺少") }
                continue
            }
            if l.directory != r.directory {
                add(.conflict, "文件与目录冲突")
                blocked.insert(path)
                continue
            }
            if l.directory { continue }
            let sameTime = l.seconds == r.seconds && l.nanos == r.nanos
            if l.bytes == r.bytes {
                if byContent {
                    let first = try left.root.resolve(path)
                    let second = try right.root.resolve(path)
                    if try FileComparison.equal(first, second) { continue }
                } else if sameTime { continue }
            }
            switch direction {
            case .send: add(.send, "更新右侧")
            case .receive: add(.receive, "更新左侧")
            case .both:
                if sameTime { add(.conflict, "时间相同，内容不同") }
                else if (l.seconds, l.nanos) > (r.seconds, r.nanos) { add(.send, "左侧较新") }
                else { add(.receive, "右侧较新") }
            }
        }
        return SyncPlan(left: left.root, right: right.root, steps: steps, skipped: left.skipped + right.skipped)
    }

    func apply(_ item: SyncStep) throws {
        guard item.selectable else { throw FileProblem.message("请先处理冲突") }
        let send = item.action == .send
        let src = try (send ? left : right).resolve(item.relative)
        let destination = send ? right : left
        guard let original = send ? item.left : item.right else { throw FileProblem.message("源文件缺失") }
        let existing = send ? item.right : item.left
        if original.directory {
            guard try FileStamp(src).identity == original.identity else { throw FileProblem.message("源目录已变化") }
        } else { try original.check(src) }
        let target = try destination.resolve(item.relative, createParents: true)
        let fm = FileManager.default
        if original.directory {
            try FileRules.requireAvailable(target)
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            return
        }
        if let existing { try existing.check(target) }
        else { try FileRules.requireAvailable(target) }
        let stage = target.deletingLastPathComponent().appendingPathComponent(".mtp-part-\(UUID().uuidString)")
        try fm.copyItem(at: src, to: stage)
        let identity = try FileStamp(stage).identity
        defer { fm.removeTemporary(stage, identity: identity) }
        try original.check(src)
        _ = try destination.resolve(item.relative)
        if let existing {
            let backup = try destination.resolve(".mtp-sync-backups/\(backupName)/\(item.relative)", createParents: true)
            try existing.replace(target, with: stage, backup: backup)
        } else { try fm.moveItem(at: stage, to: target) }
    }
}

enum FileComparison {
    static func equal(_ lhs: URL, _ rhs: URL) throws -> Bool {
        let a = try FileHandle(forReadingFrom: lhs)
        defer { try? a.close() }
        let b = try FileHandle(forReadingFrom: rhs)
        defer { try? b.close() }
        while true {
            try Task.checkCancellation()
            let block = try a.read(upToCount: 1024 * 1024)
            guard try b.read(upToCount: 1024 * 1024) == block else { return false }
            if block?.isEmpty != false { return true }
        }
    }
}
