import SwiftUI
import QuickLook
import QuickLookThumbnailing
import UniformTypeIdentifiers

struct LocalPaneView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var pane: PaneState
    @ObservedObject var store: LocalStore
    @AppStorage("colorNames") private var colorNames = false
    @AppStorage("dateColumn") private var dateColumn = true
    @AppStorage("sizeColumn") private var sizeColumn = true
    @State private var targeted = false
    @State private var path = ""
    @FocusState private var editing: Bool
    @State private var anchor: String?
    @State private var archive: LocalEntry?

    private var active: Bool { pane === workspace.current }
    private var folder: URL { store.currentDirectory }

    var body: some View {
        VStack(spacing: 0) {
            tabs
            Rule()
            navigation
            Rule()
            if !store.query.text.isEmpty {
                HStack {
                    Text(store.query.isRecursive ? "搜索子文件夹" : "筛选")
                    Text("“\(store.query.text)”").lineLimit(1)
                    Spacer()
                    if store.isLoading {
                        Button("停止") { store.query.text = "" }
                    } else { Button("清除") { store.query.text = "" } }
                }.buttonStyle(.plain).font(.caption).foregroundStyle(Color.brand)
                    .padding(.horizontal, 14).frame(height: 27).background(Color.brand.opacity(0.06))
            }
            GeometryReader { geometry in
                let wide = dateColumn && (geometry.size.width >= 445 || !sizeColumn)
                VStack(spacing: 0) {
                    if store.viewMode != .icons {
                        columns(wide: wide)
                        Rule()
                    }
                    ScrollViewReader { proxy in
                        fileArea(wide: wide)
                            .onChange(of: store.scrollTo) { _, id in
                                guard let id else { return }
                                proxy.scrollTo(id)
                                store.scrollTo = nil
                            }
                    }
                }
            }
            Rule()
            status
        }
        .alert(item: $store.alertMessage) { message in
            Alert(title: Text("文件操作"), message: Text(message.text), dismissButton: .default(Text("好")))
        }
        .sheet(item: $archive) { entry in ArchiveBrowser(url: entry.url, jobs: workspace.jobs) }
        .quickLookPreview($store.preview, in: store.preview == nil ? [] : store.selectedEntries.map(\.url))
        .onAppear { store.appear() }
        .onDisappear { store.disappear() }
        .onChange(of: editing) { _, value in if !value { store.editPath = false } }
        .onChange(of: store.selection) { _, ids in
            if !ids.isEmpty && !active && !store.isLoading { workspace.select(pane) }
        }
        .onChange(of: active) { _, active in if !active { store.editPath = false } }
    }

    private var tabs: some View {
        HStack(spacing: 3) {
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    HStack(spacing: 3) {
                        ForEach(pane.tabs) { tab in
                            FolderTab(pane: pane, tab: tab, active: active) { workspace.select(pane) }
                                .id(tab.id)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onAppear { scroll.scrollTo(pane.selectedID) }
            }
            ToolButton(icon: "plus", title: "新建标签页  ⌘T", size: 24) {
                workspace.select(pane)
                pane.addTab()
            }
            Menu {
                Button("新建标签页") { workspace.select(pane); pane.addTab() }
                Button("关闭此标签页") { pane.closeTab(store) }.disabled(pane.tabs.count < 2)
                Button("关闭其他标签页") { pane.tabs = [store] }.disabled(pane.tabs.count < 2)
                Divider()
                Button("切换到 MTP 设备") { workspace.select(pane); pane.kind = .device }
                Divider()
                ForEach(pane.tabs) { tab in
                    Button(tab.currentDirectory.path) { workspace.select(pane); pane.selectedID = tab.id }
                }
            } label: { Image(systemName: "chevron.down").font(.caption) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().padding(.trailing, 7)
        }
        .padding(.horizontal, 7).frame(height: 39)
        .background(Color.rail)
    }

    private var navigation: some View {
        HStack(spacing: 1) {
            ToolButton(icon: "chevron.left", title: "后退  ⌘[", size: 24) { store.goBack() }
                .disabled(!store.canGoBack)
            ToolButton(icon: "chevron.right", title: "前进  ⌘]", size: 24) { store.goForward() }
                .disabled(!store.canGoForward)
            ToolButton(icon: "arrow.up", title: "上一级  ⌘↑", size: 24) { store.goUp() }.disabled(folder.path == "/")
            if store.editPath {
                TextField("输入路径", text: $path)
                    .textFieldStyle(.roundedBorder).focused($editing)
                    .onAppear {
                        path = folder.path
                        DispatchQueue.main.async { editing = true }
                    }
                    .onSubmit { if store.navigateToPath(path) { store.editPath = false } }
                    .onExitCommand { store.editPath = false }
            } else {
                breadcrumbs
            }
            ToolButton(icon: workspace.favorites.contains(folder.path) ? "star.fill" : "star",
                       title: "收藏当前文件夹  ⌘D", selected: workspace.favorites.contains(folder.path), size: 25) {
                workspace.toggleFavorite(folder)
            }
            ToolButton(icon: "arrow.clockwise", title: "刷新  ⌘R", size: 25) { store.refresh() }
        }
        .padding(.horizontal, 9).frame(height: 40)
    }

    private var breadcrumbs: some View {
        let components = folder.pathComponents
        let start = max(1, components.count - 3)
        return HStack(spacing: 7) {
            Menu {
                ForEach(components.indices.reversed(), id: \.self) { i in
                    let url = ancestor(i)
                    Button(url.folderLabel) { store.navigate(to: url) }
                }
                Divider()
                Button("编辑路径…") { store.editPath = true }
                Button("复制路径") { store.copyPath(url: folder) }
            } label: {
                Image(systemName: start > 1 ? "ellipsis" : "internaldrive")
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            ForEach(start..<components.count, id: \.self) { i in
                let last = i == components.count - 1
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium)).foregroundStyle(.tertiary)
                Button(ancestor(i).folderLabel) {
                    if last { store.editPath = true }
                    else { store.navigate(to: ancestor(i)) }
                }
                .buttonStyle(.plain).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(last ? Color.primary : .secondaryInk)
                .fontWeight(last ? .medium : .regular)
                .layoutPriority(last ? 1 : 0)
            }
            if folder.path == "/" { Text(folder.folderLabel).lineLimit(1) }
            Spacer(minLength: 0).contentShape(Rectangle()).onTapGesture { store.editPath = true }
        }
        .font(.system(size: 12)).frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 9).help("\(folder.path)   ⌘L 编辑路径")
    }

    private func ancestor(_ i: Int) -> URL {
        URL(fileURLWithPath: NSString.path(withComponents: Array(folder.pathComponents.prefix(i + 1))), isDirectory: true)
    }

    private func columns(wide: Bool) -> some View {
        HStack(spacing: 12) {
            column(.name).frame(maxWidth: .infinity, alignment: .leading)
            if store.viewMode == .details {
                if wide { column(.modified).frame(width: 115, alignment: .leading) }
                if sizeColumn { column(.size).frame(width: 71, alignment: .trailing) }
            } else {
                column(.kind).frame(width: 74, alignment: .trailing)
            }
        }.font(.system(size: 11, weight: .medium)).foregroundStyle(Color.secondaryInk)
            .padding(.leading, 25).padding(.trailing, 42).frame(height: 27).background(Color.chrome)
    }

    private func column(_ field: SortField) -> some View {
        Button { store.chooseSort(field) } label: {
            HStack(spacing: 5) {
                Text(field.rawValue)
                if store.sort.field == field {
                    Image(systemName: store.sort.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(Color.brand)
                }
            }
        }.buttonStyle(.plain)
    }

    private func fileArea(wide: Bool) -> some View {
        Group {
            if store.entries.isEmpty {
                VStack(spacing: 10) {
                    if store.isLoading { ProgressView().controlSize(.small) }
                    else {
                        Image(systemName: store.readError != nil ? "exclamationmark.triangle" :
                                store.query.text.isEmpty ? "folder" : "magnifyingglass")
                            .font(.system(size: 32)).foregroundStyle(.tertiary)
                        Text(store.readError ?? (store.query.text.isEmpty ? "空文件夹" : "没有匹配的项目"))
                            .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                    .contextMenu { context([]) }
            } else if store.viewMode == .icons {
                iconGrid
            } else {
                List(selection: $store.selection) {
                    ForEach(store.entries) { item in
                        fileRow(item, wide: wide)
                            .tag(item.id)
                            .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
                            .listRowSeparator(.hidden)
                            .itemProvider { NSItemProvider(object: item.url as NSURL) }
                    }
                }
                .environment(\.defaultMinListRowHeight, store.viewMode == .compact ? 22 : 31)
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: String.self) { ids in
                    context(ids)
                } primaryAction: { ids in
                    workspace.select(pane)
                    if let item = store.entries.first(where: { ids.contains($0.id) }) { store.openEntry(item) }
                }
                .id(folder.path)
            }
        }
        .onDrop(of: [.localItems, .fileURL, .deviceItems], isTargeted: $targeted, perform: handleDrop)
        .overlay {
            if targeted { Rectangle().strokeBorder(Color.brand, lineWidth: 2).allowsHitTesting(false) }
        }
    }

    private func fileRow(_ item: LocalEntry, wide: Bool) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                FileIcon(item: item, size: store.viewMode == .compact ? 15 : 19)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(colorNames && !store.selection.contains(item.id) ? Color(nsColor: item.tint) : Color.primary)
                    if store.query.isRecursive {
                        Text(item.url.deletingLastPathComponent().path).font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.head)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if store.viewMode == .details {
                if wide {
                    Text(item.dateText).font(.system(size: 11)).foregroundStyle(.secondary)
                        .frame(width: 115, alignment: .leading)
                }
                if sizeColumn {
                    Text(item.sizeText).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 71, alignment: .trailing).lineLimit(1)
                }
            } else {
                Text(item.typeText).font(.caption).foregroundStyle(.secondary)
                    .frame(width: 74, alignment: .trailing).lineLimit(1)
            }
        }
        .font(.system(size: store.viewMode == .compact ? 12 : 13))
        .frame(minHeight: store.viewMode == .compact ? 21 : 30)
        .contentShape(Rectangle())
        .help(item.id)
    }

    private var iconGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 5)], spacing: 8) {
                ForEach(store.entries) { item in
                    VStack(spacing: 6) {
                        Thumbnail(item: item)
                        Text(item.name).font(.callout).lineLimit(2).truncationMode(.middle)
                            .foregroundStyle(colorNames ? Color(nsColor: item.tint) : Color.primary)
                            .multilineTextAlignment(.center).frame(height: 32, alignment: .top)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 7)
                    .background(store.selection.contains(item.id) ? Color.brand.opacity(0.15) : .clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { workspace.select(pane); store.openEntry(item) }
                    .onTapGesture { selectIcon(item) }
                    .onDrag { dragProvider(item) }
                    .contextMenu { context(store.selection.contains(item.id) ? store.selection : [item.id]) }
                    .help(item.id)
                }
            }.padding(10)
        }.id(folder.path)
    }

    private func selectIcon(_ item: LocalEntry) {
        workspace.select(pane)
        if NSEvent.modifierFlags.contains(.command) { store.selection.formSymmetricDifference([item.id]) }
        else if NSEvent.modifierFlags.contains(.shift),
                let start = store.entries.firstIndex(where: { $0.id == anchor }),
                let end = store.entries.firstIndex(where: { $0.id == item.id }) {
            store.selection = Set(store.entries[min(start, end)...max(start, end)].map(\.id))
        } else { store.selection = [item.id] }
        anchor = item.id
    }

    @ViewBuilder private func context(_ ids: Set<String>) -> some View {
        let items = ids.isEmpty ? [] : store.entries.filter { ids.contains($0.id) }
        let urls = items.map(\.url)
        if let first = items.first {
            if items.count == 1 {
                Button("打开") { store.openEntry(first) }
                if first.isDirectory {
                    Button("在新标签页中打开") { workspace.select(pane); pane.addTab(first.url) }
                    Button(workspace.favorites.contains(first.id) ? "取消收藏" : "添加到收藏夹") { workspace.toggleFavorite(first.url) }
                }
                if first.isPackage { Button("显示包内容") { store.navigate(to: first.url) } }
                Button("快速查看") { store.selection = ids; store.preview = first.url }
                Button("显示简介…") { present(.info, items) }
            }
            Divider()
            Button(items.count > 1 ? "批量重命名…" : "重命名…") { present(.rename, items) }
            Button("拷贝") { workspace.copyFiles(items) }
            Button("复制到…") { present(.copy, items) }
            Button("移动到…") { present(.move, items) }
            if workspace.mtp.isConnected {
                Button("上传到设备") { workspace.upload(urls) }.disabled(workspace.mtp.transfer != nil)
            }
            Button("压缩…") { present(.compress, items) }.disabled(store.query.isRecursive)
            if urls.allSatisfy(Archives.isArchive) {
                if items.count == 1 { Button("浏览压缩包…") { archive = first } }
                Button("解压到独立文件夹") { workspace.jobs.extract(urls, subfolder: true) }
                Button("解压到当前文件夹") { workspace.jobs.extract(urls, subfolder: false) }
            }
            Divider()
            Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            Button("复制路径") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
            }
            Button("移到废纸篓", role: .destructive) { workspace.jobs.trash(urls) }
        } else {
            Button("新建文件夹…") { present(.newFolder, []) }
            Button("新建文件…") { present(.newFile, []) }
            Button("粘贴") { workspace.select(pane); workspace.paste() }
            Button("刷新") { store.refresh() }
        }
    }

    private func present(_ action: FileAction, _ items: [LocalEntry]) {
        workspace.select(pane)
        workspace.present(action, items: items)
    }

    private var status: some View {
        HStack(spacing: 9) {
            if store.isLoading { ProgressView().controlSize(.mini) }
            Text("\(store.entries.count) 项")
            if !store.selection.isEmpty {
                Text("已选 \(store.selection.count) 项").foregroundStyle(Color.brand)
                let bytes = store.selectedEntries.reduce(UInt64(0)) { $0 &+ ($1.isDirectory ? 0 : $1.size) }
                if bytes > 0 { Text(MTPStore.formatSize(bytes)) }
            }
            if !store.note.isEmpty { Text(store.note) }
            Spacer()
            if store.showHiddenFiles { Image(systemName: "eye") }
            if active { Circle().fill(Color.brand).frame(width: 5, height: 5).help("当前栏") }
            ForEach(ViewMode.allCases, id: \.self) { mode in
                Button { store.viewMode = mode; workspace.select(pane) } label: {
                    Image(systemName: mode.icon).foregroundStyle(store.viewMode == mode ? Color.brand : .secondaryInk)
                        .frame(width: 17, height: 20)
                }.buttonStyle(.plain).help(mode.rawValue)
            }
        }
        .lineLimit(1).font(.system(size: 11)).foregroundStyle(Color.secondaryInk)
        .padding(.horizontal, 14).frame(height: 28).background(Color.chrome)
    }

    private func dragProvider(_ item: LocalEntry) -> NSItemProvider {
        let provider = NSItemProvider(object: item.url as NSURL)
        if store.selection.contains(item.id), store.selection.count > 1 {
            let urls = store.selectedEntries.map(\.url)
            provider.registerDataRepresentation(forTypeIdentifier: UTType.localItems.identifier, visibility: .ownProcess) { done in
                done(try? JSONEncoder().encode(urls), nil)
                return nil
            }
        }
        return provider
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let destination = folder
        if let device = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.deviceItems.identifier) }) {
            device.loadDataRepresentation(forTypeIdentifier: UTType.deviceItems.identifier) { data, _ in
                guard let data, let ids = try? JSONDecoder().decode([UInt32].self, from: data) else { return }
                DispatchQueue.main.async { workspace.mtp.downloadEntries(ids: ids, to: destination) }
            }
            return true
        }
        let move = NSEvent.modifierFlags.contains(.command)
        return DropLoader.load(providers) { urls in workspace.jobs.transfer(urls, to: destination, move: move) }
    }
}

private struct FolderTab: View {
    @ObservedObject var pane: PaneState
    @ObservedObject var tab: LocalStore
    let active: Bool
    let focus: () -> Void
    private var selected: Bool { pane.selectedID == tab.id }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "folder.fill").foregroundStyle(active && selected ? Color.brand : .folder)
            Text(tab.currentDirectory.folderLabel).lineLimit(1).truncationMode(.middle).frame(maxWidth: 143)
            if pane.tabs.count > 1 {
                Button { focus(); pane.closeTab(tab) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }.buttonStyle(.plain)
            }
        }
        .font(.system(size: 12, weight: selected ? .semibold : .regular))
        .padding(.horizontal, 10).frame(height: 27)
        .foregroundStyle(selected && active ? Color.brand : .primary)
        .background(selected ? (active ? Color.brand.opacity(0.12) : Color.paper) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onTapGesture { focus(); pane.selectedID = tab.id }
        .help(tab.currentDirectory.path)
    }
}

private struct FileIcon: View {
    let item: LocalEntry
    let size: CGFloat
    var body: some View {
        // Finder aliases to applications can be regular files with an .app suffix.
        if item.isPackage || item.name.lowercased().hasSuffix(".app") {
            PackageIcon(item: item, size: size)
        } else {
            Image(systemName: item.iconName).resizable().aspectRatio(contentMode: .fit)
                .foregroundStyle(Color(nsColor: item.tint)).frame(width: size, height: size * 0.86)
                .frame(width: size, height: size)
        }
    }
}

private struct Thumbnail: View {
    let item: LocalEntry
    @AppStorage("thumbnails") private var enabled = true
    @Environment(\.displayScale) private var scale
    @State private var preview: NSImage?

    var body: some View {
        Group {
            if enabled, let preview {
                Image(nsImage: preview).resizable().aspectRatio(contentMode: .fit).frame(width: 42, height: 42)
            } else { FileIcon(item: item, size: 42) }
        }
        .task(id: enabled ? item.modificationDate : nil) {
            preview = nil
            guard enabled, !item.isDirectory, !item.isLink, !item.isPackage, item.size > 0,
                  ["jpg", "jpeg", "png", "heic", "webp", "gif", "pdf", "mov", "mp4"].contains(item.url.pathExtension.lowercased()),
                  !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
            do {
                try await Task.sleep(nanoseconds: 160_000_000)
                let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 42, height: 42),
                                                         scale: scale, representationTypes: .thumbnail)
                let thumbnail = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
                try Task.checkCancellation()
                preview = thumbnail.nsImage
            } catch { /* The ordinary file icon stays visible. */ }
        }
        .onDisappear { preview = nil }
    }
}
