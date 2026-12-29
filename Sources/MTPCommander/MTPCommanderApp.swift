import SwiftUI

@main
struct MTPCommanderApp: App {
    @NSApplicationDelegateAdaptor(CommanderDelegate.self) private var delegate
    // The workspace owns jobs and device connections even when the window is closed.
    @StateObject private var workspace = Workspace()

    var body: some Scene {
        Window("MTP Commander", id: "commander") {
            ContentView(workspace: workspace, delegate: delegate)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1220, height: 742)
        .commands { FileCommands() }
    }
}

@MainActor
final class CommanderDelegate: NSObject, NSApplicationDelegate {
    var openMainWindow: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, let openMainWindow else { return true }
        openMainWindow()
        return false
    }
}

struct FileCommands: Commands {
    @FocusedObject private var workspace: Workspace?
    @FocusedObject private var sizing: WindowSizing?
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("打开主窗口") { openWindow(id: "commander") }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("新建标签页") {
                if let workspace { workspace.current.addTab() }
                else { openWindow(id: "commander") }
            }.keyboardShortcut("t")
            Button("新建文件…") { workspace?.present(.newFile) }.keyboardShortcut("n")
                .disabled(workspace?.current.kind != .local)
            Button("新建文件夹…") { workspace?.present(.newFolder) }.keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(workspace?.current.kind != .local)
            Button("保存工作区…") { workspace?.present(.save) }.keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(workspace == nil)
            Button("连接服务器…") { workspace?.present(.server) }.keyboardShortcut("k")
                .disabled(workspace == nil)
        }
        CommandMenu("工具") {
            ForEach(WorkTool.allCases) { tool in
                Button(tool.rawValue + "…") { workspace?.tool = tool }
                    .disabled(workspace == nil || workspace?.dialog != nil || workspace?.tool != nil)
            }
        }
        CommandMenu("布局") {
            ForEach(PaneLayout.allCases) { layout in
                Button(layout.title) { workspace?.layout = layout }
                    .keyboardShortcut(KeyEquivalent(Character(String(layout.rawValue))))
                    .disabled(workspace == nil)
            }
            Divider()
            Button(sizing?.maximized == true ? "还原窗口" : "最大化窗口") { sizing?.toggle() }
                .keyboardShortcut("m", modifiers: [.command, .control])
                .disabled(sizing == nil || sizing?.fullScreen == true || workspace?.dialog != nil || workspace?.tool != nil)
            Button("显示或隐藏侧边栏") { workspace?.showSidebar.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(workspace == nil)
            Toggle("启动时恢复标签页", isOn: Binding(get: { workspace?.rememberTabs ?? true },
                                               set: { workspace?.rememberTabs = $0 }))
                .disabled(workspace == nil)
            Button("切换隐藏文件") { workspace?.local.showHiddenFiles.toggle() }
                .keyboardShortcut(".", modifiers: [.command, .shift])
                .disabled(workspace?.current.kind != .local)
        }
    }
}

/// Route file shortcuts only in this window, leaving field editors and sheets alone.
struct KeyboardRouter: NSViewRepresentable {
    let workspace: Workspace

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let pointer = WindowCursorRouter()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved]) { [weak view, weak workspace] event in
            if event.type == .mouseMoved {
                if let window = view?.window { pointer.moved(in: window, event: event) }
                return event
            }
            guard let workspace, let window = view?.window, window.isKeyWindow, event.window === window,
                  window.attachedSheet == nil, workspace.dialog == nil, workspace.tool == nil, NSApp.modalWindow == nil else { return event }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let text = event.charactersIgnoringModifiers?.lowercased()
            let pane = workspace.current
            let store = pane.localStore
            if flags == .command && text == "w" && pane.tabs.count > 1 && pane.kind == .local {
                pane.closeTab(store)
                return nil
            }
            if event.keyCode == 48 && (flags.isEmpty || flags == .shift) && !(window.firstResponder is NSTextView) {
                let count = workspace.layout.rawValue
                workspace.active = (workspace.active + (flags.isEmpty ? 1 : count - 1)) % count
                window.makeFirstResponder(nil)
                return nil
            }
            guard pane.kind == .local else { return event }
            if flags == .command && text == "l" { store.editPath = true; return nil }
            if (flags == .command || flags == [.command, .shift]) && text == "f" {
                store.query.recursive = flags.contains(.shift)
                workspace.searchRequest += 1
                return nil
            }
            guard !(window.firstResponder is NSTextView) else { return event }
            if flags == .command {
                switch text {
                case "a": store.selection = Set(store.entries.map(\.id))
                case "c": workspace.copyFiles(store.selectedEntries)
                case "v": workspace.paste()
                case "i": workspace.present(.info)
                case "d": workspace.toggleFavorite(store.currentDirectory)
                case "[": store.goBack()
                case "]": store.goForward()
                case "r": store.refresh()
                default:
                    switch event.keyCode {
                    case 51: workspace.jobs.trash(store.selectedEntries.map(\.url))
                    case 126: store.goUp()
                    case 125: if let item = store.selectedEntries.first { store.openEntry(item) }
                    default: return event
                    }
                }
            } else if flags == [.command, .option] && text == "v" {
                workspace.paste(move: true)
            } else if flags == [.command, .option] && text == "c" {
                if let item = store.selectedEntries.first { store.copyPath(url: item.url) }
            } else if flags == .control && event.keyCode == 48 {
                pane.cycleTab(1)
            } else if flags == [.control, .shift] && event.keyCode == 48 {
                pane.cycleTab(-1)
            } else if flags.isEmpty {
                switch event.keyCode {
                case 36, 76: if let item = store.selectedEntries.first { store.openEntry(item) }
                case 49, 99: store.preview = store.selectedEntries.first?.url
                case 120: workspace.present(.rename)
                case 96: workspace.present(.copy)
                case 97: workspace.present(.move)
                case 98: workspace.present(.newFolder)
                case 100: workspace.jobs.trash(store.selectedEntries.map(\.url))
                case 51: store.goUp()
                case 53: store.query.text = ""; store.selection.removeAll()
                case 125, 126:
                    guard !store.entries.isEmpty else { return event }
                    let idx = store.entries.firstIndex { store.selection.contains($0.id) }
                    let step = event.keyCode == 125 ? 1 : -1
                    let next = min(store.entries.count - 1, max(0, (idx ?? -step) + step))
                    store.selection = [store.entries[next].id]
                    store.scrollTo = store.entries[next].id
                default: return event
                }
            } else { return event }
            return nil
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var monitor: Any?
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
