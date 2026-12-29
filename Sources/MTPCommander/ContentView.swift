import SwiftUI
import AppKit

struct ContentView: View {
    @ObservedObject var workspace: Workspace
    let delegate: CommanderDelegate
    @Environment(\.openWindow) private var openWindow
    @StateObject private var sizing = WindowSizing()
    @AppStorage("sidebarWidth") private var sidebarWidth = 184.0
    @State private var sidebarPreview: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            TopBar(workspace: workspace, pane: workspace.current, sizing: sizing)
            Rule()
            HStack(spacing: 0) {
                if workspace.showSidebar {
                    Sidebar(workspace: workspace, pane: workspace.current, mtp: workspace.mtp)
                        .frame(width: sidebarPreview ?? sidebarWidth)
                    Rule(vertical: true)
                }
                layoutContent
            }
            .overlay(alignment: .leading) {
                if workspace.showSidebar {
                    let original = sidebarWidth
                    ResizeGrip(hint: "拖动调整侧边栏，双击恢复默认宽度", fullHeight: true) { delta, done in
                        let width = min(246, max(154, original + delta.rounded()))
                        if done { sidebarWidth = width; sidebarPreview = nil }
                        else { sidebarPreview = width }
                    } reset: { sidebarWidth = 184 }
                    .frame(width: 8)
                    .offset(x: (sidebarPreview ?? sidebarWidth) - 3.5)
                }
            }
            Rule()
            ActionBar(workspace: workspace, pane: workspace.current, jobs: workspace.jobs, mtp: workspace.mtp, transfers: workspace.jobs.transfers)
        }
        .frame(minWidth: 940, maxWidth: .infinity, minHeight: 590, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
        .tint(.brand)
        .background(Color.paper)
        .background(KeyboardRouter(workspace: workspace))
        .sheet(item: $workspace.tool) { tool in
            Group {
                switch tool {
                case .sync: SyncPanel(workspace: workspace)
                case .disk: DiskPanel(workspace: workspace)
                case .vault: VaultPanel(workspace: workspace, jobs: workspace.jobs)
                case .ios: IOSPanel(workspace: workspace)
                }
            }.tint(.brand)
        }
        .sheet(item: $workspace.dialog) { dialog in
            FileSheet(workspace: workspace, dialog: dialog)
                .tint(.brand)
        }
        .onAppear {
            delegate.openMainWindow = { [openWindow] in openWindow(id: "commander") }
            workspace.refreshVolumes()
            workspace.mtp.startMonitoring()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            workspace.refreshVolumes()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            workspace.refreshVolumes()
        }
        .focusedSceneObject(workspace)
        .focusedSceneObject(sizing)
    }

    @ViewBuilder private var layoutContent: some View {
        switch workspace.layout {
        case .one: pane(0)
        case .two:
            HSplitView { pane(0).background(SplitPosition("two.columns")); pane(1) }
        case .three:
            HSplitView {
                pane(0).background(SplitPosition("three.columns"))
                VSplitView { pane(1).background(SplitPosition("three.rows")); pane(2) }
            }
        case .four:
            VSplitView {
                HSplitView { pane(0).background(SplitPosition("four.top")); pane(1) }
                    .background(SplitPosition("four.rows"))
                HSplitView { pane(2).background(SplitPosition("four.bottom")); pane(3) }
            }
        }
    }

    private func pane(_ index: Int) -> some View {
        BrowserPane(workspace: workspace, pane: workspace.panes[index])
            .id(workspace.panes[index].id)
            .frame(minWidth: 340, maxWidth: .infinity, minHeight: 195, maxHeight: .infinity)
            .background(Color.paper)
            .clipped()
    }
}

struct BrowserPane: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var pane: PaneState

    var body: some View {
        Group {
            if pane.kind == .local {
                LocalPaneView(workspace: workspace, pane: pane, store: pane.localStore)
                    .id(pane.localStore.id)
            } else if pane.kind == .remote {
                RemotePane(workspace: workspace, pane: pane, jobs: workspace.jobs)
            } else {
                DevicePaneView(pane: pane, store: workspace.mtp) {
                    workspace.visibleLocal.first?.currentDirectory ?? pane.localStore.currentDirectory
                }
            }
        }
        .contentShape(Rectangle())
        .background(PaneFocus(workspace: workspace, pane: pane))
    }
}

private struct TopBar: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var pane: PaneState

    @ObservedObject var sizing: WindowSizing

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 5) {
                Spacer()
                ToolButton(icon: "sidebar.left", title: "显示或隐藏侧边栏  ⌘⌥S") {
                    workspace.showSidebar.toggle()
                }
            }.frame(width: 157)
            Text("MTP Commander")
                .font(.system(size: 15, weight: .semibold)).lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .overlay(WindowTitleArea(sizing: sizing))
            if pane.kind == .local {
                TopActions(workspace: workspace, store: pane.localStore)
            }
            Menu {
                ForEach(WorkTool.allCases) { item in
                    Button { workspace.tool = item } label: { Label(item.rawValue, systemImage: item.icon) }
                }
            } label: { Label("工具", systemImage: "wrench.and.screwdriver") }
                .menuStyle(.borderlessButton).fixedSize().help("同步、磁盘分析、云端加密和 iOS 设备")
            Rule(vertical: true).frame(height: 19)
            HStack(spacing: 2) {
                ForEach(PaneLayout.allCases) { layout in
                    let active = layout == workspace.layout
                    Button { workspace.layout = layout } label: {
                        LayoutSymbol(layout: layout)
                            .foregroundStyle(active ? Color.brand : .secondaryInk)
                            .frame(width: 32, height: 25)
                            .background(active ? Color.paper : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(layout.title)布局  ⌘\(layout.rawValue)")
                    .accessibilityLabel(layout.title)
                }
            }
            .padding(3)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
            if pane.kind == .local {
                SearchField(workspace: workspace, store: pane.localStore).id(pane.localStore.id)
            }
            if !sizing.fullScreen {
                ToolButton(icon: sizing.maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           title: sizing.maximized ? "还原窗口  ⌃⌘M" : "最大化窗口  ⌃⌘M") {
                    sizing.toggle()
                }
            }
        }
        .padding(.trailing, 16)
        .frame(height: 55)
        .background(Color.chrome)
    }
}

private struct TopActions: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var store: LocalStore
    @AppStorage("showTree") private var showTree = false
    @AppStorage("colorNames") private var colorNames = false
    @AppStorage("thumbnails") private var thumbnails = true

    var body: some View {
        HStack(spacing: 5) {
            ToolButton(icon: "folder.badge.plus", title: "新建文件夹  ⇧⌘N") { workspace.present(.newFolder) }
            ToolButton(icon: "doc.badge.plus", title: "新建文件  ⌘N") { workspace.present(.newFile) }
            ToolButton(icon: "eye", title: "快速查看  空格") { store.preview = store.selectedEntries.first?.url }
                .disabled(store.selection.isEmpty)
            ToolButton(icon: "archivebox", title: "压缩所选项目") { workspace.present(.compress) }
                .disabled(store.selection.isEmpty)
            ToolButton(icon: "trash", title: "移到废纸篓  ⌘⌫") { workspace.jobs.trash(store.selectedEntries.map(\.url)) }
                .disabled(store.selection.isEmpty)
            Rule(vertical: true).frame(height: 19).padding(.horizontal, 6)
            Menu {
                Picker("视图", selection: $store.viewMode) {
                    ForEach(ViewMode.allCases, id: \.self) { mode in
                        Label(mode.rawValue, systemImage: mode.icon).tag(mode)
                    }
                }.pickerStyle(.inline)
                Divider()
                Menu("显示选项") {
                    Toggle("显示目录树", isOn: $showTree)
                    Toggle("按类型为文件名着色", isOn: $colorNames)
                    Toggle("图标视图显示缩略图", isOn: $thumbnails)
                }
                LocalColumnMenu(store: store)
                Toggle("显示隐藏文件", isOn: $store.showHiddenFiles)
                Divider()
                Button("对比文件夹…") { workspace.present(.compare) }.disabled(workspace.destinations.isEmpty)
                Button("导出目录清单…") { ListingExport.save(store) }
                Button("打印目录清单…") { ListingExport.printList(store) }
                Button("在终端中打开") { workspace.openTerminal() }
            } label: { Image(systemName: store.viewMode.icon) }
                .menuStyle(.borderlessButton).fixedSize().help("视图与工具")
        }
    }
}

private struct SearchField: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var store: LocalStore
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 5) {
            Menu {
                Toggle("包含子文件夹", isOn: $store.query.recursive)
                Toggle("区分大小写", isOn: $store.query.caseSensitive)
                Divider()
                Picker("匹配方式", selection: $store.query.mode) {
                    ForEach(FileQuery.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.inline)
            } label: {
                Image(systemName: store.query.recursive ? "folder.badge.magnifyingglass" : "magnifyingglass")
            }.menuStyle(.borderlessButton).fixedSize().help("搜索范围与匹配方式")
            TextField(store.query.recursive ? "搜索子文件夹" : "筛选当前栏", text: $store.query.text)
                .textFieldStyle(.plain).focused($focused)
                .onExitCommand { store.query.text = ""; focused = false }
                .onSubmit { focused = false }
            if !store.query.text.isEmpty {
                Button { store.query.text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            } else {
                Text("⌘F").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 9).frame(width: 190, height: 30)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused ? Color.brand : Color.rule))
        .onAppear {
            DispatchQueue.main.async { focused = false }
        }
        .onChange(of: workspace.searchRequest) { _, _ in focused = true }
    }
}

/// Observe pane activation without attaching a competing gesture to the file list.
private struct PaneFocus: NSViewRepresentable {
    let workspace: Workspace
    let pane: PaneState

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak view, weak workspace, weak pane] event in
            guard let view, let workspace, let pane, workspace.current !== pane,
                  let window = view.window, window === event.window,
                  view.bounds.contains(view.convert(event.locationInWindow, from: nil)) else { return event }
            workspace.select(pane)
            return event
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
