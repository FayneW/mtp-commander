import Foundation
import CryptoKit

struct UsageItem: Identifiable {
    let entry: TreeEntry
    let bytes: Int64
    var id: String { entry.relative }
    var directory: Bool { entry.stamp.directory }
    var reclaimable: Bool { entry.stamp.regular && entry.stamp.links == 1 }
}

struct DiskUsage {
    let snapshot: TreeSnapshot
    let entries: [UsageItem]
    let children: [String: [UsageItem]]
    let protected: Set<String>
    let originals: [String: String]
    var duplicates: Set<String> { Set(originals.keys) }

    static func analyze(_ directory: URL, hidden: Bool, compare: Bool, progress: (Int) -> Void = { _ in }) throws -> DiskUsage {
        let snapshot = try TreeSnapshot.scan(directory, hidden: hidden, packages: true, progress: progress)
        var totals: [String: Int64] = [:]
        var counted = Set<FileStamp.Identity>()
        var categories: [Int64: [TreeEntry]] = [:]
        var protected = Set<String>()
        var directories = [TreeEntry]()
        var entries = [UsageItem]()
        entries.reserveCapacity(snapshot.files.count)
        for entry in snapshot.files.values {
            try Task.checkCancellation()
            let info = entry.stamp
            if info.directory { directories.append(entry); continue }
            let bytes = info.links == 1 || counted.insert(info.identity).inserted ? info.allocated : 0
            totals[entry.parent, default: 0] += bytes
            entries.append(UsageItem(entry: entry, bytes: bytes))
            if compare && info.bytes > 0 && info.links == 1 && !entry.packaged {
                categories[info.bytes, default: []].append(entry)
            }
        }
        // Aggregate only directory subtotals, once each, from deepest to shallowest.
        directories.sort { $0.relative.utf8.count > $1.relative.utf8.count }
        for dir in directories {
            let bytes = totals[dir.id] ?? 0
            totals[dir.parent, default: 0] += bytes
            entries.append(UsageItem(entry: dir, bytes: bytes))
        }
        var originals: [String: String] = [:]
        for candidates in categories.values where candidates.count > 1 {
            var seen: [Data: TreeEntry] = [:]
            for entry in candidates.sorted(by: { $0.relative < $1.relative }) {
                try Task.checkCancellation()
                let url = try snapshot.root.resolve(entry.relative)
                guard let digest = try? fingerprint(entry, at: url) else { continue }
                if let original = seen[digest] {
                    originals[entry.id] = original.id
                    protected.insert(original.id)
                } else { seen[digest] = entry }
            }
        }
        try Task.checkCancellation()
        entries.sort { a, b in
            if a.bytes == b.bytes { return a.id < b.id }
            return a.bytes > b.bytes
        }
        return DiskUsage(snapshot: snapshot, entries: entries, children: Dictionary(grouping: entries) { $0.entry.parent },
                         protected: protected, originals: originals)
    }

    private static func fingerprint(_ item: TreeEntry, at url: URL) throws -> Data {
        try item.stamp.check(url)
        // A file with a separate resource fork may have meaningful data outside the data fork.
        let length = getxattr(url.path, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW)
        guard length == 0 || (length < 0 && (errno == ENOATTR || errno == ENOTSUP)) else {
            throw FileProblem.message("无法确认资源分支，已跳过。")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        try item.stamp.check(url)
        return Data(hash.finalize())
    }

    func mayTrash(_ item: UsageItem) -> Bool {
        guard item.reclaimable, !item.entry.packaged, !protected.contains(item.id) else { return false }
        let path = snapshot.root.url.appendingPathComponent(item.id).path
        return !["/System/", "/bin/", "/sbin/", "/usr/", "/Library/", "/private/etc/"].contains(where: path.hasPrefix)
    }

    func checkedForTrash(_ id: String) throws -> URL {
        guard let entry = snapshot.files[id], mayTrash(UsageItem(entry: entry, bytes: entry.stamp.allocated)) else {
            throw FileProblem.message("此项不可清理")
        }
        if let keeper = originals[id] {
            guard let original = snapshot.files[keeper] else { throw FileProblem.message("找不到需保留的原件") }
            try original.stamp.check(snapshot.root.resolve(keeper))
        }
        let url = try snapshot.root.resolve(id)
        try entry.stamp.check(url)
        return url
    }
}

extension Int64 {
    var storageText: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}
