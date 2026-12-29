import AppKit
import SwiftUI

struct SavedWorkspace: Identifiable, Codable {
    struct Tab: Codable {
        let path: String
        let sort: SortOrder
        let mode: ViewMode
        let hidden: Bool

        init(_ store: LocalStore) {
            path = store.currentDirectory.path
            sort = store.sort
            mode = store.viewMode
            hidden = store.showHiddenFiles
        }

        func restore() -> LocalStore {
            let tab = LocalStore(directory: URL(fileURLWithPath: path, isDirectory: true))
            tab.sort = sort
            tab.viewMode = mode
            tab.showHiddenFiles = hidden
            return tab
        }
    }

    struct Pane: Codable {
        let tabs: [Tab]
        let selected: Int
        let device: Bool
        let widths: ColumnWidths?

        init(_ pane: PaneState) {
            tabs = pane.tabs.map(Tab.init)
            selected = pane.tabs.firstIndex { $0.id == pane.selectedID } ?? 0
            device = pane.kind == .device
            widths = pane.columns.widths
        }

        func restore(slot: Int, defaults: UserDefaults) -> PaneState {
            let pane = PaneState(directory: FileManager.default.homeDirectoryForCurrentUser, slot: slot, defaults: defaults)
            if let widths { pane.columns.widths = widths }
            if !tabs.isEmpty { pane.tabs = tabs.map { $0.restore() } }
            if pane.tabs.indices.contains(selected) { pane.selectedID = pane.tabs[selected].id }
            pane.kind = device ? .device : .local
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
    @Published var active = 0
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
    @Published var showSidebar = true
    @Published var searchRequest = 0
    @Published var mounted: [URL] = []
    @Published var showQueue = false
    let jobs = FileJobs()
    let mtp = MTPStore()
    weak var mediaSession: IOSMedia?
    private let defaults: UserDefaults
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let home = FileManager.default.homeDirectoryForCurrentUser
        panes = [home, URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/"),
                 URL(fileURLWithPath: "/System/Applications/Utilities")].enumerated().map {
            PaneState(directory: $0.element, slot: $0.offset, defaults: defaults)
        }
        favorites = defaults.stringArray(forKey: "favorites") ?? []
        saved = (try? JSONDecoder().decode([SavedWorkspace].self, from: defaults.data(forKey: "workspaces") ?? Data())) ?? []
        layout = PaneLayout(rawValue: defaults.integer(forKey: "layout")) ?? .two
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

    func toggleFavorite(_ url: URL) {
        if favorites.contains(url.path) { favorites.removeAll { $0 == url.path } }
        else { favorites.append(url.path) }
    }

    func save(_ name: String) {
        saved.append(SavedWorkspace(id: UUID(), name: name, layout: layout, active: active,
                                    panes: panes.map(SavedWorkspace.Pane.init)))
    }

    func restore(_ saved: SavedWorkspace) {
        guard saved.panes.count == 4 else { return }
        panes = saved.panes.enumerated().map { $0.element.restore(slot: $0.offset, defaults: defaults) }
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
