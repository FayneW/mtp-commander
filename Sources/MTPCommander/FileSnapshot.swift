import Foundation
import Darwin

/// Identity and timestamps are always read afresh, never from a cached NSURL.
struct FileStamp: Equatable, Codable {
    struct Identity: Hashable, Codable {
        let device: Int32
        let inode: UInt64
    }
    let identity: Identity
    let bytes: Int64
    let allocated: Int64
    let mode: mode_t
    let links: UInt16
    let seconds: Int
    let nanos: Int
    let changed: Int
    let changeNanos: Int

    var directory: Bool { mode & S_IFMT == S_IFDIR }
    var regular: Bool { mode & S_IFMT == S_IFREG }
    var modified: Date { Date(timeIntervalSince1970: Double(seconds) + Double(nanos) / 1e9) }

    init(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        identity = Identity(device: info.st_dev, inode: info.st_ino)
        bytes = info.st_size
        allocated = info.st_blocks * 512
        mode = info.st_mode
        links = info.st_nlink
        seconds = info.st_mtimespec.tv_sec
        nanos = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec
        changeNanos = info.st_ctimespec.tv_nsec
    }

    func check(_ url: URL) throws {
        guard try FileStamp(url) == self else { throw FileProblem.message("「\(url.lastPathComponent)」已变化，请重新检查。") }
    }

    /// Publish a fully written sibling file without destroying the old version.
    func replace(_ original: URL, with ready: URL, backup: URL) throws {
        try FileRules.requireAvailable(backup)
        try check(original)
        guard regular, renamex_np(ready.path, original.path, UInt32(RENAME_SWAP)) == 0 else {
            throw FileProblem.message("此卷不支持安全替换，已保留原文件。")
        }
        do {
            try FileManager.default.moveItem(at: ready, to: backup)
        } catch {
            if renamex_np(ready.path, original.path, UInt32(RENAME_SWAP)) != 0 {
                throw FileProblem.message("备份移动失败，旧文件已留在 \(ready.path)")
            }
            throw error
        }
    }
}

extension FileManager {
    /// Only clean up the staging file we created. After a swap the path may hold the original.
    func removeTemporary(_ url: URL, identity: FileStamp.Identity?) {
        if let identity, (try? FileStamp(url).identity) == identity { try? removeItem(at: url) }
    }
}

struct CheckedRoot {
    let url: URL
    let identity: FileStamp.Identity

    init(_ directory: URL) throws {
        url = directory.standardizedFileURL.resolvingSymlinksInPath()
        let info = try FileStamp(url)
        guard info.directory else { throw FileProblem.message("请选择文件夹") }
        identity = info.identity
    }

    func resolve(_ relative: String, createParents: Bool = false) throws -> URL {
        let parts = relative.components(separatedBy: "/")
        guard parts.allSatisfy(FileRules.validName), try FileStamp(url).identity == identity,
              url.resolvingSymlinksInPath().path == url.path else {
            throw FileProblem.message("目录已变化或相对路径无效，请重新扫描。")
        }
        var current = url
        for part in parts.dropLast() {
            current.appendPathComponent(part, isDirectory: true)
            if createParents, !FileManager.default.fileExists(atPath: current.path) {
                try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
            }
            let info = try FileStamp(current)
            guard info.directory, info.identity.device == identity.device else {
                throw FileProblem.message("中间路径不是同一卷内的普通文件夹。")
            }
        }
        return current.appendingPathComponent(parts.last!)
    }
}

final class TreeEntry: Identifiable {
    let relative: String
    let stamp: FileStamp
    let packaged: Bool
    init(relative: String, stamp: FileStamp, packaged: Bool) {
        self.relative = relative
        self.stamp = stamp
        self.packaged = packaged
    }
    var id: String { relative }
    var name: String { (relative as NSString).lastPathComponent }
    var parent: String { (relative as NSString).deletingLastPathComponent }
}

struct TreeSnapshot {
    let root: CheckedRoot
    var files: [String: TreeEntry] = [:]
    var skipped = 0
    var total: Int64 = 0

    static func scan(_ directory: URL, hidden: Bool, packages: Bool = false,
                     cancelled: () -> Bool = { Task.isCancelled },
                     progress: (Int) -> Void = { _ in }) throws -> TreeSnapshot {
        let root = try CheckedRoot(directory)
        var snapshot = TreeSnapshot(root: root)
        var counted = Set<FileStamp.Identity>()
        var inside = false
        var ancestor = root.url
        while packages && ancestor.path != "/" {
            if (try? ancestor.resourceValues(forKeys: [.isPackageKey]).isPackage) == true { inside = true; break }
            ancestor.deleteLastPathComponent()
        }
        var pending: [(URL, String, Bool)] = [(root.url, "", inside)]
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isPackageKey]
        var last = Date()
        while let (folder, prefix, inPackage) = pending.popLast() {
            if cancelled() { throw CancellationError() }
            let entries: [URL]
            do {
                guard try FileStamp(folder).directory else { snapshot.skipped += 1; continue }
                entries = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                     options: hidden ? [] : [.skipsHiddenFiles])
            } catch {
                if prefix.isEmpty { throw error }
                snapshot.skipped += 1
                continue
            }
            for url in entries {
                if cancelled() { throw CancellationError() }
                let name = url.lastPathComponent
                if name == ".mtp-sync-backups" || name.hasPrefix(".mtp-part-") || name == ".Trash" || name == ".Trashes" { continue }
                guard FileRules.validName(name), let info = try? FileStamp(url),
                      info.identity.device == root.identity.device, info.directory || info.regular else {
                    snapshot.skipped += 1
                    continue
                }
                let relative = prefix + name
                var packaged = inPackage
                if info.directory {
                    packaged = packaged || (try? url.resourceValues(forKeys: keys).isPackage) == true
                    if !packages && packaged {
                        snapshot.skipped += 1
                        continue
                    }
                    pending.append((url, relative + "/", packaged))
                } else if info.links == 1 || counted.insert(info.identity).inserted {
                    snapshot.total += info.allocated
                }
                guard snapshot.files[relative] == nil else {
                    throw FileProblem.message("存在 Unicode 等价的重名项目，无法安全分析。")
                }
                snapshot.files[relative] = TreeEntry(relative: relative, stamp: info, packaged: packaged)
                if snapshot.files.count % 256 == 0, Date().timeIntervalSince(last) > 0.25 {
                    progress(snapshot.files.count)
                    last = Date()
                }
            }
        }
        return snapshot
    }
}
