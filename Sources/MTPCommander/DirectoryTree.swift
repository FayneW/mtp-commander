import SwiftUI

struct TreeRoots: View {
    let workspace: Workspace
    @ObservedObject var store: LocalStore

    var body: some View {
        DirectoryTree(workspace: workspace, directory: URL(fileURLWithPath: "/"), hidden: store.showHiddenFiles)
        DirectoryTree(workspace: workspace, directory: FileManager.default.homeDirectoryForCurrentUser,
                      hidden: store.showHiddenFiles)
    }
}

/// A branch reads only its direct children, and only on expansion.
struct DirectoryTree: View {
    let workspace: Workspace
    let directory: URL
    let hidden: Bool
    @State private var expanded: Bool
    @State private var children: [URL] = []
    @State private var note: String?

    init(workspace: Workspace, directory: URL, hidden: Bool) {
        self.workspace = workspace
        self.directory = directory
        self.hidden = hidden
        _expanded = State(initialValue: workspace.expandedBranches.contains(directory.path))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Button {
                    expanded.toggle()
                    workspace.setExpanded(expanded, at: directory)
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .medium)).frame(width: 15, height: 22)
                        .contentShape(Rectangle())
                }.help(expanded ? "折叠" : "展开")
                Button { workspace.open(directory) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill").foregroundStyle(Color.folder)
                        Text(directory.folderLabel).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.help(directory.path)
            }.buttonStyle(.plain)
            if expanded {
                if let note { Text(note).foregroundStyle(.secondary).font(.caption).padding(.leading, 19) }
                ForEach(children, id: \.path) { child in
                    DirectoryTree(workspace: workspace, directory: child, hidden: hidden).padding(.leading, 11)
                }
            }
        }.font(.system(size: 12))
        .task(id: expanded ? hidden : nil) {
            guard expanded else { children = []; note = nil; return }
            do {
                let folder = directory, includeHidden = hidden
                let result = try await Task.detached(priority: .utility) {
                    try DirectoryReader.read(folder, hidden: includeHidden).entries
                        .filter { $0.isDirectory && !$0.isLink }
                        .sorted(by: SortOrder().precedes).map(\.url)
                }.value
                try Task.checkCancellation()
                children = result
                note = result.isEmpty ? "无子文件夹" : nil
            } catch {
                if !Task.isCancelled { note = "无法读取" }
            }
        }
    }
}
