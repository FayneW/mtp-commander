import AppKit
import SwiftUI

struct SavedWorkspace: Identifiable, Codable {
    struct Tab: Codable {
        let path: String
        let sort: SortOrder
        let mode: ViewMode
        let hidden: Bool
        let search: FileQuery?

        init(_ store: LocalStore, includePath: Bool) {
            path = includePath ? store.currentDirectory.path : ""
            sort = store.sort
            mode = store.viewMode
            hidden = store.showHiddenFiles
            search = store.query.options
        }

        func restore(fallback: URL) -> LocalStore {
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : fallback
            let tab = LocalStore(directory: url)
            tab.sort = sort
            tab.viewMode = mode
            tab.showHiddenFiles = hidden
            tab.query = search ?? FileQuery()
            return tab
        }
    }

    struct Pane: Codable {
        let tabs: [Tab]
        let selected: Int
        let device: Bool
        let widths: ColumnWidths?
        // Optional fields keep workspaces saved by earlier versions readable.
        let remote: Bool?
        let deviceOrder: SortOrder?
        let remoteOrder: SortOrder?

        init(_ pane: PaneState, rememberTabs: Bool = true, includeWidths: Bool = true) {
            let stores = rememberTabs ? pane.tabs : [pane.localStore]
            tabs = stores.map { Tab($0, includePath: rememberTabs) }
            selected = stores.firstIndex { $0.id == pane.selectedID } ?? 0
            device = rememberTabs && pane.kind == .device
            remote = rememberTabs && pane.kind == .remote
            widths = includeWidths ? pane.columns.widths : nil
            deviceOrder = pane.deviceOrder
            remoteOrder = pane.remoteOrder
        }

        func restore(slot: Int, defaults: UserDefaults, fallback: URL) -> PaneState {
            let pane = PaneState(directory: fallback, slot: slot, defaults: defaults)
            if let widths { pane.columns.widths = widths }
            if !tabs.isEmpty {
                pane.tabs = tabs.map { $0.restore(fallback: fallback) }
                pane.selectedID = pane.tabs[tabs.indices.contains(selected) ? selected : 0].id
            }
            pane.deviceOrder = deviceOrder ?? SortOrder()
            pane.remoteOrder = remoteOrder ?? SortOrder()
            // Reopen the source picker, never a live remote or a device-specific folder ID.
            pane.kind = device ? .device : (remote == true ? .remote : .local)
            return pane
        }
    }

    let id: UUID
    var name: String
    let layout: PaneLayout
    let active: Int
    let panes: [Pane]
}

enum FileAction: String, Identifiable {
    case newFolder = "新建文件夹", newFile = "新建文件", rename = "重命名", batch = "批量重命名"
    case compress = "压缩", copy = "复制到", move = "移动到", info = "显示简介"
    case save = "保存工作区", server = "连接服务器", compare = "对比文件夹"
    var id: String { rawValue }
}

struct FileDialog: Identifiable {
    let id = UUID()
    let action: FileAction
    let directory: URL
    let entries: [LocalEntry]
    let destinations: [URL]
}

final class Workspace: ObservableObject {
    @Published private(set) var panes: [PaneState]
    @Published var active = 0 {
        didSet { if active != oldValue { defaults.set(active, forKey: "activePane") } }
    }
    @Published var layout = PaneLayout.two {
        didSet {
            if active >= layout.rawValue { active = 0 }
            defaults.set(layout.rawValue, forKey: "layout")
        }
    }
    @Published var favorites: [String] {
        didSet { defaults.set(favorites, forKey: "favorites") }
    }
    @Published var saved: [SavedWorkspace] {
        didSet { defaults.set(try? JSONEncoder().encode(saved), forKey: "workspaces") }
    }
    @Published var tool: WorkTool?
    @Published var dialog: FileDialog?
    @Published var showSidebar: Bool {
        didSet { defaults.set(showSidebar, forKey: "showSidebar") }
    }
    @Published var rememberTabs: Bool {
        didSet {
            guard rememberTabs != oldValue else { return }
            defaults.set(rememberTabs, forKey: "rememberTabs")
            persistPanes()
            persistBranches()
        }
    }
    private(set) var expandedBranches: Set<String>
    @Published var searchRequest = 0
    @Published var mounted: [URL] = []
    @Published var showQueue = false
    let jobs = FileJobs()
    let mtp: MTPStore
    weak var mediaSession: IOSMedia?
    private let defaults: UserDefaults
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)

    private static let locations = [
        FileManager.default.homeDirectoryForCurrentUser, URL(fileURLWithPath: "/Applications", isDirectory: true),
        URL(fileURLWithPath: "/", isDirectory: true), URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true)
    ]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mtp = MTPStore(defaults: defaults)
        showSidebar = defaults.object(forKey: "showSidebar") as? Bool ?? true
        let remember = defaults.object(forKey: "rememberTabs") as? Bool ?? true
        rememberTabs = remember
        expandedBranches = remember ? Set(defaults.stringArray(forKey: "tree.expanded") ?? []) : []
        panes = Self.locations.enumerated().map { slot, fallback in
            guard let data = defaults.data(forKey: "session.pane.\(slot)"),
                  let saved = try? JSONDecoder().decode(SavedWorkspace.Pane.self, from: data) else {
                return PaneState(directory: fallback, slot: slot, defaults: defaults)
            }
            return saved.restore(slot: slot, defaults: defaults, fallback: fallback)
        }
        favorites = defaults.stringArray(forKey: "favorites") ?? []
        saved = (try? JSONDecoder().decode([SavedWorkspace].self, from: defaults.data(forKey: "workspaces") ?? Data())) ?? []
        layout = PaneLayout(rawValue: defaults.integer(forKey: "layout")) ?? .two
        let index = defaults.integer(forKey: "activePane")
        active = (0..<layout.rawValue).contains(index) ? index : 0
        observePanes()
        pressure.setEventHandler { [weak self] in
            guard let self else { return }
            for pane in self.panes { pane.tabs.forEach { $0.releaseCache() } }
            self.mtp.releaseCache()
            Task { await PackageIcons.shared.clear() }
        }
        pressure.resume()
        mtp.resumable = jobs.transfers
        jobs.transfers.connector = { [weak self, weak mtp] folder in
            if folder.kind == .documents { return try SharedDocuments(folder) }
            if folder.kind == .media {
                return DispatchQueue.main.sync { CameraSource(folder, media: self?.mediaSession) }
            }
            if folder.kind == .mtp, let mtp { return try mtp.client.openPartial(folder) }
            return try disconnected(folder)
        }
        jobs.transfers.didFinish = { [weak mtp] record in
            if record.mobileKind == .mtp { mtp?.refresh() }
        }
        jobs.onChange = { [weak self] paths in
            guard let self else { return }
            for store in self.visibleLocal where store.query.isRecursive || paths.contains(store.currentDirectory.path) {
                store.refresh()
            }
        }
    }

    var current: PaneState { panes[active] }
    var local: LocalStore { current.localStore }
    var visiblePanes: ArraySlice<PaneState> { panes.prefix(layout.rawValue) }
    var visibleLocal: [LocalStore] { visiblePanes.filter { $0.kind == .local }.map(\.localStore) }
    var destinations: [URL] {
        let others = visibleLocal.filter { $0 !== local }.map(\.currentDirectory)
        return others.enumerated().filter { !others.prefix($0.offset).contains($0.element) }.map(\.element)
    }

    func select(_ pane: PaneState) {
        if let i = visiblePanes.firstIndex(where: { $0 === pane }), i != active { active = i }
    }

    func open(_ url: URL) {
        current.kind = .local
        local.navigate(to: url)
    }

    func setExpanded(_ expanded: Bool, at directory: URL) {
        if expanded { expandedBranches.insert(directory.path) }
        else { expandedBranches.remove(directory.path) }
        persistBranches()
    }

    private func persistBranches() {
        if rememberTabs { defaults.set(Array(expandedBranches), forKey: "tree.expanded") }
        else { defaults.removeObject(forKey: "tree.expanded") }
    }

    func toggleFavorite(_ url: URL) {
        if favorites.contains(url.path) { favorites.removeAll { $0 == url.path } }
        else { favorites.append(url.path) }
    }

    // Persist only durable changes in the affected pane, never row selection, directory
    // listings, progress or search text. Widths already have independent keys.
    private func observePanes() {
        for (slot, pane) in panes.enumerated() {
            pane.sessionChanged = { [weak self, weak pane] in
                guard let self, let pane, self.panes[slot] === pane else { return }
                let snapshot = SavedWorkspace.Pane(pane, rememberTabs: self.rememberTabs, includeWidths: false)
                guard let data = try? JSONEncoder().encode(snapshot) else { return }
                self.defaults.set(data, forKey: "session.pane.\(slot)")
            }
        }
    }

    private func persistPanes() {
        for pane in panes { pane.sessionChanged?() }
    }

    func save(_ name: String) {
        saved.append(SavedWorkspace(id: UUID(), name: name, layout: layout, active: active,
                                    panes: panes.map { SavedWorkspace.Pane($0) }))
    }

    func restore(_ saved: SavedWorkspace) {
        guard saved.panes.count == 4 else { return }
        panes = saved.panes.enumerated().map { slot, record in
            record.restore(slot: slot, defaults: defaults, fallback: Self.locations[slot])
        }
        observePanes()
        persistPanes()
        layout = saved.layout
        active = (0..<layout.rawValue).contains(saved.active) ? saved.active : 0
    }

    func refreshVolumes() {
        mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeLocalizedNameKey],
            options: [.skipHiddenVolumes])?.filter { $0.path != "/" && $0.path.hasPrefix("/Volumes/") } ?? []
    }

    func present(_ action: FileAction, items: [LocalEntry]? = nil) {
        let selection = items ?? local.selectedEntries
        let actual = action == .rename && selection.count > 1 ? .batch : action
        if [.rename, .batch, .compress, .copy, .move, .info].contains(actual) && selection.isEmpty { return }
        dialog = FileDialog(action: actual, directory: local.currentDirectory, entries: selection, destinations: destinations)
    }

    func upload(_ urls: [URL]) {
        let target = visiblePanes.first { $0.kind == .device }?.deviceFolderId ?? 0
        mtp.upload(urls: urls, to: target)
    }

    func copyFiles(_ items: [LocalEntry]) {
        guard !items.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(items.map { $0.url as NSURL })
    }

    func paste(move: Bool = false) {
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        guard let urls, !urls.isEmpty else { return }
        jobs.transfer(urls, to: local.currentDirectory, move: move, keepBoth: !move)
    }

    func openTerminal() {
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            NSWorkspace.shared.open([local.currentDirectory], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
