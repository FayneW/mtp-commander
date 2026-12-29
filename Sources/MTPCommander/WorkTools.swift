import SwiftUI

enum WorkTool: String, CaseIterable, Identifiable {
    case sync = "文件夹同步"
    case disk = "磁盘分析与清理"
    case vault = "云端加密保险库"
    case ios = "iPhone 与 iPad"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .sync: "arrow.triangle.2.circlepath"
        case .disk: "chart.pie"
        case .vault: "lock.shield"
        case .ios: "iphone"
        }
    }
}

struct WorkPanel<Content: View>: View {
    let title: String
    let icon: String
    var busy = false
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: icon).font(.title2).foregroundStyle(Color.brand)
                Text(title).font(.title3.weight(.semibold))
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }
            content()
        }
        .padding(20).frame(width: 748, height: 504)
        .background(Color.chrome)
    }
}

struct FolderChoice: View {
    let title: String
    @Binding var folder: URL?
    var body: some View {
        Button {
            let picker = NSOpenPanel()
            picker.directoryURL = folder
            picker.canChooseDirectories = true
            picker.canChooseFiles = false
            if picker.runModal() == .OK { folder = picker.url }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "folder.fill").foregroundStyle(Color.folder)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.caption).foregroundStyle(.secondary)
                    Text(folder?.path ?? "选择文件夹…").lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }.padding(10).contentShape(Rectangle()).background(Color.paper, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain).help(folder?.path ?? title)
    }
}

struct SyncPanel: View {
    let workspace: Workspace
    @State private var left: URL?
    @State private var right: URL?
    @AppStorage("sync.direction") private var direction = SyncDirection.send
    @AppStorage("sync.hidden") private var hidden = false
    @AppStorage("sync.compareContents") private var contents = false
    @State private var plan: SyncPlan?
    @State private var selection = Set<String>()
    @State private var task: Task<Void, Never>?
    @State private var message = "选择两个目录后生成预览。同步会保留目标中的额外文件。"
    @State private var confirm = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WorkPanel(title: WorkTool.sync.rawValue, icon: "arrow.triangle.2.circlepath") {
            HStack {
                FolderChoice(title: "左侧", folder: $left)
                FolderChoice(title: "右侧", folder: $right)
            }.disabled(task != nil)
            HStack {
                Picker("方向", selection: $direction) {
                    ForEach(SyncDirection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 244)
                Toggle("含隐藏项", isOn: $hidden)
                Toggle("逐字节比较", isOn: $contents)
                Spacer()
                Button(task == nil ? "生成预览" : "停止") {
                    if task == nil { scan() } else { stop() }
                }.disabled(left == nil || right == nil)
            }
            if let plan {
                HStack {
                    Button("仅选新增") { selection = Set(plan.steps.filter { $0.selectable && !$0.overwrites }.map(\.id)) }
                    Button("选择全部可同步项") { selection = Set(plan.steps.filter(\.selectable).map(\.id)) }
                    Button("清空") { selection = [] }
                    Spacer()
                    Text("差异 \(plan.steps.count) · 跳过 \(plan.skipped) · 冲突 \(plan.steps.filter { !$0.selectable }.count)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                List(plan.steps) { step in
                    HStack {
                        Toggle("", isOn: membership(step.id, in: $selection)).labelsHidden().disabled(!step.selectable)
                        Image(systemName: step.action == .conflict ? "exclamationmark.triangle" :
                                (step.action == .send ? "arrow.right" : "arrow.left"))
                            .foregroundStyle(step.overwrites ? Color.orange : .brand)
                        Text(step.relative).lineLimit(1).truncationMode(.middle).help(step.relative)
                        Spacer()
                        Text(step.reason).font(.caption)
                        Text(step.bytes.storageText).frame(width: 85, alignment: .trailing)
                    }.padding(.vertical, 2)
                }.overlay { if plan.steps.isEmpty { Text("所比较的项目一致").foregroundStyle(.secondary) } }
            } else {
                Spacer()
                if task != nil { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
                Text(message).frame(maxWidth: .infinity).foregroundStyle(.secondary)
                Spacer()
            }
            HStack {
                Text("不传播删除。覆盖前的版本保存在目标的 .mtp-sync-backups 中。")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("同步所选 \(selection.count) 项…") { confirm = true }
                    .buttonStyle(.borderedProminent).disabled(selection.isEmpty || plan == nil)
            }
        }
        .onAppear { left = workspace.local.currentDirectory; right = workspace.destinations.first }
        .onChange(of: left) { reset() }.onChange(of: right) { reset() }
        .onChange(of: hidden) { reset() }.onChange(of: contents) { reset() }.onChange(of: direction) { reset() }
        .onDisappear { stop() }
        .alert("执行所选同步操作？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("同步") { submit() }
        } message: {
            if let plan {
                let items = plan.steps.filter { selection.contains($0.id) }
                Text("将写入 \(items.count) 项，其中 \(items.filter(\.overwrites).count) 项会替换已有文件。未选的父目录如有需要会自动创建。")
            }
        }
    }

    private func stop() {
        if task != nil { message = "对比已停止。" }
        task?.cancel()
        task = nil
    }
    private func reset() { stop(); plan = nil; selection.removeAll() }

    private func scan() {
        guard let left, let right else { return }
        reset()
        message = "正在比较目录…"
        let mode = direction, include = hidden, check = contents
        task = Task.detached(priority: .utility) {
            do {
                let result = try SyncPlan.build(left, right, direction: mode, hidden: include, byContent: check)
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    plan = result
                    selection = Set(result.steps.filter { $0.selectable && !$0.overwrites }.map(\.id))
                    task = nil
                }
            } catch {
                await MainActor.run { if !Task.isCancelled { message = error.localizedDescription; task = nil } }
            }
        }
    }

    private func submit() {
        guard let plan else { return }
        let items = plan.steps.filter { selection.contains($0.id) }
        let lookup = Dictionary(uniqueKeysWithValues: items.map { (plan.left.url.appendingPathComponent($0.id), $0) })
        workspace.jobs.submit("同步", items: items.map { plan.left.url.appendingPathComponent($0.id) },
                              changed: [plan.left.url.path, plan.right.url.path]) { key in
            if let step = lookup[key] { try plan.apply(step) }
        }
        dismiss()
    }
}

func membership(_ id: String, in values: Binding<Set<String>>) -> Binding<Bool> {
    Binding(get: { values.wrappedValue.contains(id) }, set: { selected in
        if selected { values.wrappedValue.insert(id) }
        else { values.wrappedValue.remove(id) }
    })
}
