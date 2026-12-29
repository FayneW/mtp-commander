import Foundation
import Darwin

enum SortField: String, Codable, CaseIterable {
    case name = "名称", size = "大小", modified = "修改日期", kind = "种类"
}

enum ViewMode: String, Codable, CaseIterable {
    case details = "详细信息", compact = "紧凑列表", icons = "图标"

    var icon: String {
        switch self {
        case .details: return "list.bullet"
        case .compact: return "text.justify"
        case .icons: return "square.grid.2x2"
        }
    }
}

struct SortOrder: Codable, Equatable {
    var field = SortField.name
    var ascending = true
    var foldersFirst = true

    mutating func choose(_ next: SortField) {
        ascending = field == next ? !ascending : next == .name || next == .kind
        field = next
    }

    func precedes(_ a: LocalEntry, _ b: LocalEntry) -> Bool {
        if foldersFirst && a.isDirectory != b.isDirectory { return a.isDirectory }
        let (x, y) = ascending ? (a, b) : (b, a)
        switch field {
        case .size where x.size != y.size: return x.size < y.size
        case .modified where x.modificationDate != y.modificationDate: return x.modificationDate < y.modificationDate
        case .kind where x.typeText != y.typeText: return x.typeText < y.typeText
        default:
            let order = x.name.localizedStandardCompare(y.name)
            return order == .orderedSame ? x.id < y.id : order == .orderedAscending
        }
    }
}

struct FileQuery: Equatable, Codable {
    // Only these search options belong in a session or a named workspace.
    private enum CodingKeys: CodingKey { case mode, caseSensitive, recursive }
    enum Mode: String, CaseIterable, Codable {
        case contains = "包含", wildcard = "通配符", regex = "正则表达式"
    }
    var text = ""
    var mode = Mode.contains
    var caseSensitive = false
    var recursive = false
    var options: FileQuery { FileQuery(mode: mode, caseSensitive: caseSensitive, recursive: recursive) }
    var isRecursive: Bool { recursive && !text.isEmpty }

    func matcher() throws -> (String) -> Bool {
        if text.isEmpty { return { _ in true } }
        let pattern: String
        switch mode {
        case .contains:
            return { caseSensitive ? $0.contains(text) : $0.localizedCaseInsensitiveContains(text) }
        case .wildcard:
            pattern = "^" + NSRegularExpression.escapedPattern(for: text)
                .replacingOccurrences(of: "\\*", with: ".*")
                .replacingOccurrences(of: "\\?", with: ".") + "$"
        case .regex: pattern = text
        }
        let expression = try NSRegularExpression(pattern: pattern, options: caseSensitive ? [] : [.caseInsensitive])
        return { name in
            expression.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }
    }
}

struct DirectoryListing {
    var entries: [LocalEntry] = []
    var order: SortOrder?
    var skipped = 0
    var limited = false
    var freeSpace: Int64?
    var totalSpace: Int64?
}

enum DirectoryReader {
    static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .fileSizeKey,
                                            .contentModificationDateKey, .isSymbolicLinkKey]
    static func read(_ directory: URL, hidden: Bool, query: FileQuery = FileQuery(),
                     cancelled: () -> Bool = { false }) throws -> DirectoryListing {
        let matches = try query.matcher()
        let options: FileManager.DirectoryEnumerationOptions = hidden ? [] : [.skipsHiddenFiles]
        let manager = FileManager.default
        let capacity = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
        var listing = DirectoryListing(freeSpace: capacity?.volumeAvailableCapacity.map(Int64.init),
                                       totalSpace: capacity?.volumeTotalCapacity.map(Int64.init))
        var pending = [directory]
        // Work in batches of one directory, never follow links or descend into app bundles.
        while let folder = pending.popLast() {
            if cancelled() { throw CancellationError() }
            do {
                let urls = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: options)
                for url in urls {
                    if cancelled() { throw CancellationError() }
                    guard let values = try? url.resourceValues(forKeys: keys) else {
                        listing.skipped += 1
                        continue
                    }
                    let isDirectory = values.isDirectory == true && values.isPackage != true
                    // Retain only the path and our compact values, not Foundation's full prefetched URL cache.
                    let plain = URL(fileURLWithPath: url.path, isDirectory: values.isDirectory == true)
                    if isDirectory && query.isRecursive && values.isSymbolicLink != true { pending.append(plain) }
                    let name = url.lastPathComponent
                    guard matches(name) else { continue }
                    listing.entries.append(LocalEntry(id: url.path, url: plain, name: name,
                        isDirectory: isDirectory, size: UInt64(max(0, values.fileSize ?? 0)),
                        modificationDate: values.contentModificationDate ?? .distantPast,
                        isPackage: values.isPackage == true, isLink: values.isSymbolicLink == true))
                    if query.isRecursive && listing.entries.count >= 10000 {
                        listing.limited = true
                        return listing
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                if folder == directory { throw error }
                listing.skipped += 1
            }
        }
        return listing
    }

    static func folderSize(_ directory: URL, cancelled: () -> Bool) -> (bytes: UInt64, skipped: Int) {
        var skipped = 0
        var bytes: UInt64 = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        if let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys),
            errorHandler: { _, _ in skipped += 1; return true }) {
            for case let url as URL in files {
                if cancelled() { break }
                guard let item = try? url.resourceValues(forKeys: keys) else { skipped += 1; continue }
                if item.isRegularFile == true { bytes += UInt64(max(0, item.fileSize ?? 0)) }
            }
        }
        return (bytes, skipped)
    }
}

/// One descriptor per visible local directory. Coalesce bursts from large copies.
final class DirectoryWatch {
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    init(_ directory: URL, changed: @escaping () -> Void) {
        let fd = open(directory.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .revoke, .attrib], queue: .main)
        self.source = source
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in
            self?.pending?.cancel()
            let work = DispatchWorkItem(block: changed)
            self?.pending = work
            let delay = ProcessInfo.processInfo.isLowPowerModeEnabled ? 550 : 240
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
        }
        source.resume()
    }

    deinit {
        pending?.cancel()
        source?.cancel()
    }
}
