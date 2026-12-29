import Foundation
import SwiftUI

enum PaneKind: String, Codable {
    case local
    case device
    case remote
}

enum PaneLayout: Int, Codable, CaseIterable, Identifiable {
    case one = 1
    case two = 2
    case three = 3
    case four = 4

    var id: Int {
        return rawValue
    }

    var title: String {
        return "\(rawValue) 栏"
    }
}

final class PaneState: ObservableObject, Identifiable {
    let id = UUID()
    let columns: PaneColumns
    @Published var remote: RemotePath?
    @Published var kind: PaneKind {
        didSet { if kind != oldValue { sessionChanged?() } }
    }
    @Published var deviceOrder = SortOrder() {
        didSet { if deviceOrder != oldValue { sessionChanged?() } }
    }
    @Published var remoteOrder = SortOrder() {
        didSet { if remoteOrder != oldValue { sessionChanged?() } }
    }
    @Published var deviceFolderId: UInt32 = 0
    @Published private(set) var canDeviceGoBack = false
    @Published private(set) var canDeviceGoForward = false
    var sessionChanged: (() -> Void)? {
        didSet { for tab in tabs { tab.preferencesChanged = sessionChanged } }
    }
    @Published var tabs: [LocalStore] {
        didSet {
            for tab in oldValue { tab.preferencesChanged = nil }
            for tab in tabs { tab.preferencesChanged = sessionChanged }
            sessionChanged?()
        }
    }
    @Published var selectedID: UUID {
        didSet { if selectedID != oldValue { sessionChanged?() } }
    }
    var localStore: LocalStore { tabs.first { $0.id == selectedID } ?? tabs[0] }

    private var deviceHistory: [UInt32] = [0]
    private var deviceHistoryIndex = 0

    init(directory: URL, slot: Int? = nil, defaults: UserDefaults = .standard) {
        columns = PaneColumns(slot: slot, defaults: defaults)
        let tab = LocalStore(directory: directory)
        kind = .local
        tabs = [tab]
        selectedID = tab.id
    }

    // The vault only remembers presentation settings, never the decrypted path.
    static func vaultBrowser(defaults: UserDefaults = .standard) -> PaneState {
        let pane = PaneState(directory: FileManager.default.homeDirectoryForCurrentUser, slot: -1, defaults: defaults)
        let key = "vault.sort"
        if let value = defaults.data(forKey: key), let order = try? JSONDecoder().decode(SortOrder.self, from: value) {
            pane.remoteOrder = order
        }
        pane.sessionChanged = { [weak pane] in
            guard let pane else { return }
            defaults.set(try? JSONEncoder().encode(pane.remoteOrder), forKey: key)
        }
        return pane
    }

    func addTab(_ directory: URL? = nil) {
        let tab = LocalStore(directory: directory ?? localStore.currentDirectory)
        tab.viewMode = localStore.viewMode
        tab.sort = localStore.sort
        tab.query = localStore.query.options
        tab.showHiddenFiles = localStore.showHiddenFiles
        tabs.append(tab)
        selectedID = tab.id
        kind = .local
    }

    func closeTab(_ tab: LocalStore) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        if selectedID == tab.id { selectedID = tabs[index > 0 ? index - 1 : 1].id }
        tabs.remove(at: index)
    }

    func cycleTab(_ delta: Int) {
        guard let index = tabs.firstIndex(where: { $0.id == selectedID }) else { return }
        selectedID = tabs[(index + delta + tabs.count) % tabs.count].id
    }

    func navigateDevice(to folderId: UInt32) {
        if folderId == deviceFolderId {
            return
        }
        if deviceHistoryIndex < deviceHistory.count - 1 {
            deviceHistory = Array(deviceHistory[0...deviceHistoryIndex])
        }
        deviceHistory.append(folderId)
        deviceHistoryIndex = deviceHistory.count - 1
        updateDeviceHistoryState()
        deviceFolderId = folderId
    }

    func deviceGoBack() {
        guard deviceHistoryIndex > 0 else {
            return
        }
        deviceHistoryIndex -= 1
        updateDeviceHistoryState()
        deviceFolderId = deviceHistory[deviceHistoryIndex]
    }

    func deviceGoForward() {
        guard deviceHistoryIndex < deviceHistory.count - 1 else {
            return
        }
        deviceHistoryIndex += 1
        updateDeviceHistoryState()
        deviceFolderId = deviceHistory[deviceHistoryIndex]
    }

    func resetDeviceNavigation() {
        deviceHistory = [0]
        deviceHistoryIndex = 0
        updateDeviceHistoryState()
        deviceFolderId = 0
    }

    private func updateDeviceHistoryState() {
        canDeviceGoBack = deviceHistoryIndex > 0
        canDeviceGoForward = deviceHistoryIndex < deviceHistory.count - 1
    }
}
