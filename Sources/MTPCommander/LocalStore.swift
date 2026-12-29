import AppKit

final class LocalStore: ObservableObject, Identifiable {
    let id = UUID()
    var preferencesChanged: (() -> Void)?
    @Published private(set) var currentDirectory: URL {
        didSet { if currentDirectory != oldValue { preferencesChanged?() } }
    }
    @Published private(set) var entries: [LocalEntry] = []
    @Published var selection = Set<String>()
    @Published var preview: URL?
    @Published var scrollTo: String?
    @Published var viewMode = ViewMode.details {
        didSet { if viewMode != oldValue { preferencesChanged?() } }
    }
    @Published var sort = SortOrder() {
        didSet {
            guard oldValue != sort else { return }
            preferencesChanged?()
            requestRead(sorting: true)
        }
    }
    @Published var query = FileQuery() {
        didSet {
            if query.options != oldValue.options { preferencesChanged?() }
            if query != oldValue && (!query.text.isEmpty || !oldValue.text.isEmpty) {
                revealAfterRead = nil
                if oldValue.isRecursive || query.isRecursive { cached = nil }
                requestRead(delay: query.isRecursive ? 0.4 : 0.12)
            }
        }
    }
    @Published var showHiddenFiles = true {
        didSet {
            guard showHiddenFiles != oldValue else { return }
            preferencesChanged?()
            refresh()
        }
    }
    @Published private(set) var isLoading = false
    @Published var alertMessage: AlertMessage?
    @Published private(set) var readError: String?
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var capacity: (free: Int64, total: Int64)?
    @Published private(set) var note = ""
    @Published var editPath = false

    private let fileManager = FileManager.default
    private var history: [URL]
    private var historyIndex = 0
    private var watch: DirectoryWatch?
    private var read: Task<Void, Never>?
    private var cached: DirectoryListing?
    private var generation = 0
    private var revealAfterRead: String?
    // When the split topology changes SwiftUI can insert the new view before
    // removing the old one. Keep the watch until its last consumer leaves.
    private var viewers = 0
    var visible: Bool { viewers > 0 }

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        currentDirectory = directory
        history = [directory]
    }

    var selectedEntries: [LocalEntry] {
        selection.isEmpty ? [] : entries.filter { selection.contains($0.id) }
    }

    func appear() {
        viewers += 1
        guard viewers == 1 else { return }
        refresh()
    }

    func disappear() {
        viewers = max(0, viewers - 1)
        guard !visible else { return }
        stopReading()
        cached = nil
        watch = nil
        entries = []
        preview = nil
        editPath = false
    }

    func stopReading() {
        generation += 1
        read?.cancel()
        read = nil
        isLoading = false
    }

    func releaseCache() {
        cached = nil
    }

    func refresh() {
        cached = nil
        requestRead()
    }

    private func requestRead(delay: TimeInterval = 0, sorting: Bool = false) {
        guard visible else { return }
        stopReading()
        let token = generation
        let directory = currentDirectory
        let filter = query
        let order = sort
        let hidden = showHiddenFiles
        // A sort on completed search results must not traverse the entire subtree again.
        let previous = filter.isRecursive && !sorting ? nil : cached
        let needsWatcher = watch == nil
        readError = nil
        isLoading = true
        // Use a detached reader so enumeration and natural sorting stay off the UI thread.
        read = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                try Task.checkCancellation()
                let watcher = needsWatcher ? DirectoryWatch(directory) { [weak self] in
                    guard let self, self.visible, self.currentDirectory == directory else { return }
                    self.cached = nil
                    if !self.query.isRecursive { self.refresh() }
                } : nil
                var data = try previous ?? DirectoryReader.read(directory, hidden: hidden,
                                                              query: filter.isRecursive ? filter : FileQuery()) { Task.isCancelled }
                try Task.checkCancellation()
                // Keep a single sorted backing array. Filtering preserves the order.
                if data.order != order {
                    data.entries.sort(by: order.precedes)
                    data.order = order
                }
                let listing = data
                let result: [LocalEntry]
                if filter.isRecursive || filter.text.isEmpty {
                    result = listing.entries
                } else {
                    let match = try filter.matcher()
                    result = listing.entries.filter { match($0.name) }
                }
                try Task.checkCancellation()
                await MainActor.run { [weak self] in
                    guard let self, self.generation == token else { return }
                    if let watcher { self.watch = watcher }
                    self.cached = listing
                    self.entries = result
                    if !self.selection.isEmpty { self.selection.formIntersection(result.lazy.map(\.id)) }
                    if let name = self.revealAfterRead {
                        self.revealAfterRead = nil
                        // Enumeration may canonicalize the parent (e.g. /var to /private/var).
                        // Match within this folder and always select the listing's actual ID.
                        if let item = result.first(where: { $0.name == name }) ??
                            result.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                            self.selection = [item.id]
                            self.scrollTo = item.id
                        }
                    } else if sorting && self.selection.count == 1 {
                        self.scrollTo = self.selection.first
                    }
                    if let free = listing.freeSpace, let total = listing.totalSpace {
                        self.capacity = (free, total)
                    } else { self.capacity = nil }
                    self.note = listing.limited ? "仅显示前 10000 项" : (listing.skipped > 0 ? "跳过 \(listing.skipped) 项" : "")
                    self.isLoading = false
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.generation == token else { return }
                    self.isLoading = false
                    self.revealAfterRead = nil
                    self.readError = error.localizedDescription
                    self.entries = []
                    self.selection.removeAll()
                }
            }
        }
    }

    func chooseSort(_ field: SortField) {
        sort.choose(field)
    }

    func openEntry(_ entry: LocalEntry) {
        if entry.isDirectory { navigate(to: entry.url) }
        else { open(url: entry.url) }
    }

    func navigate(to url: URL) {
        let target = url.standardizedFileURL
        if target.path == currentDirectory.standardizedFileURL.path {
            refresh()
            return
        }
        if historyIndex < history.count - 1 {
            history = Array(history[0...historyIndex])
        }
        history.append(target)
        historyIndex = history.count - 1
        updateHistoryState()
        loadDirectory(target)
    }

    func goBack() {
        guard historyIndex > 0 else {
            return
        }
        historyIndex -= 1
        updateHistoryState()
        loadDirectory(history[historyIndex])
    }

    func goForward() {
        guard historyIndex < history.count - 1 else {
            return
        }
        historyIndex += 1
        updateHistoryState()
        loadDirectory(history[historyIndex])
    }

    func navigateToPath(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return false
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        var url: URL
        if expanded.hasPrefix("/") {
            url = URL(fileURLWithPath: expanded)
        } else {
            url = currentDirectory.appendingPathComponent(expanded)
        }
        let target = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: target.path, isDirectory: &isDirectory) else {
            alertMessage = AlertMessage(text: "路径不存在：\(target.path)")
            return false
        }
        if isDirectory.boolValue {
            navigate(to: target)
            return true
        }
        query.text = ""
        navigate(to: target.deletingLastPathComponent())
        revealAfterRead = target.lastPathComponent
        return true
    }

    private func loadDirectory(_ url: URL) {
        revealAfterRead = nil
        scrollTo = nil
        watch = nil
        selection.removeAll()
        query.text = ""
        currentDirectory = url
        capacity = nil
        entries = []
        refresh()
    }

    private func updateHistoryState() {
        canGoBack = historyIndex > 0
        canGoForward = historyIndex < history.count - 1
    }

    func goUp() {
        let parent = currentDirectory.deletingLastPathComponent()
        if parent.path != currentDirectory.path {
            let child = currentDirectory.lastPathComponent
            navigate(to: parent)
            revealAfterRead = child
        }
    }

    func open(url: URL) {
        NSWorkspace.shared.open(url)
    }

    func copyPath(url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    func infoText(for entry: LocalEntry) -> String {
        var lines: [String] = []
        lines.append("名称：\(entry.name)")
        lines.append("类型：\(entry.isDirectory ? "文件夹" : entry.typeText)")
        if !entry.isDirectory && !entry.isPackage {
            lines.append("大小：\(entry.size) 字节（\(MTPStore.formatSize(entry.size))）")
        }
        lines.append("修改时间：\(entry.dateText)")
        lines.append("路径：\(entry.url.path)")
        return lines.joined(separator: "\n")
    }

}
