import SwiftUI

struct ActionBar: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var pane: PaneState
    @ObservedObject var jobs: FileJobs
    @ObservedObject var mtp: MTPStore
    @ObservedObject var transfers: TransferCenter
    @State private var discard: TransferCenter.Row?
    private var count: Int { jobs.jobs.count + transfers.rows.count }

    private func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        HStack(spacing: 18) {
            if pane.kind == .local {
                LocalShortcuts(workspace: workspace, store: pane.localStore)
            } else if pane.kind == .remote {
                Label(pane.remote?.name ?? "远程连接", systemImage: "cloud")
            } else {
                Label(mtp.deviceInfo?.friendlyName ?? "MTP 设备", systemImage: "cable.connector")
                if mtp.isConnected {
                    Button("断开设备") { mtp.disconnect() }.disabled(mtp.transfer != nil || mtp.partialActive)
                }
            }
            Spacer(minLength: 4)
            if let transfer = mtp.transfer {
                Text(transfer.title).lineLimit(1).truncationMode(.middle)
                if let progress = transfer.progress {
                    ProgressView(value: progress.fraction).frame(width: 80)
                }
            } else if let row = transfers.rows.first(where: { $0.signal != nil }) {
                Text(row.record.title + " · " + row.record.target.lastPathComponent).lineLimit(1).truncationMode(.middle)
                ProgressView(value: Double(row.done), total: Double(max(row.record.size, 1))).frame(width: 70)
            } else if count == 0 && !jobs.lastResult.isEmpty {
                Text(jobs.lastResult).lineLimit(1).foregroundStyle(.secondary)
            }
            Button { workspace.showQueue.toggle() } label: {
                Label(count == 0 ? "任务队列" : "\(count) 个任务", systemImage:
                      transfers.rows.contains { $0.error != nil } ? "exclamationmark.triangle" : "list.bullet.rectangle")
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .popover(isPresented: $workspace.showQueue) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("文件任务").font(.headline)
                    if count == 0 { Text(jobs.lastResult.isEmpty ? "暂无本地文件任务" : jobs.lastResult).foregroundStyle(.secondary) }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(transfers.rows) { row in
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(row.record.title + " · " + row.record.target.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                        .help(row.record.target.path)
                                    ProgressView(value: Double(row.done), total: Double(max(1, row.record.size)))
                                    HStack {
                                        Text("\(formatted(row.done)) / \(formatted(row.record.size))")
                                            .font(.caption).monospacedDigit()
                                        Spacer()
                                        if let signal = row.signal {
                                            Button(signal.isCancelled ? "暂停中…" : "暂停") { signal.cancel() }.disabled(signal.isCancelled)
                                        } else {
                                            Button("丢弃") { discard = row }
                                            Button("继续") { transfers.resume(row.id) }
                                        }
                                    }
                                    if let error = row.error { Text(error).font(.caption).foregroundStyle(.orange) }
                                }
                            }
                            ForEach(jobs.jobs) { job in
                                HStack {
                                    Text("\(job.title) · \(job.done)/\(job.total)")
                                    Spacer()
                                    Button(job.stopping ? "正在停止…" : "停止") { jobs.cancel(job) }.disabled(job.stopping)
                                }
                                ProgressView(value: Double(job.done), total: Double(job.total))
                            }
                        }
                    }.frame(height: min(350, CGFloat(count) * 106))
                }.frame(width: 326).padding(20)
                .alert("丢弃传输进度？", isPresented: Binding(get: { discard != nil }, set: { if !$0 { discard = nil } }), presenting: discard) { row in
                    Button("丢弃", role: .destructive) { transfers.discard(row) }
                    Button("取消", role: .cancel) { }
                } message: { row in Text("仅移除「\(row.record.target.lastPathComponent)」的临时文件或远端分块及续传记录。") }
                .alert(item: $transfers.failure) { Alert(title: Text("传输任务"), message: Text($0.text)) }
            }
            .alert(item: $jobs.alert) { message in
                Alert(title: Text("部分操作未完成"), message: Text(message.text), dismissButton: .default(Text("好")))
            }
        }
        .font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
        .padding(.horizontal, 18).frame(height: 39).background(Color.chrome)
        .onChange(of: mtp.isConnected) { _, connected in
            if !connected {
                for pane in workspace.panes where pane.kind == .device {
                    pane.resetDeviceNavigation()
                    pane.kind = .local
                }
            }
        }
        .alert(item: $mtp.alertMessage) { message in
            Alert(title: Text("MTP 设备"), message: Text(message.text), dismissButton: .default(Text("好")))
        }
    }
}

private struct LocalShortcuts: View {
    let workspace: Workspace
    @ObservedObject var store: LocalStore

    var body: some View {
        shortcut("F2", "重命名") { workspace.present(.rename) }
        shortcut("F3", "预览") { store.preview = store.selectedEntries.first?.url }
        shortcut("F5", "复制") { workspace.present(.copy) }
        shortcut("F6", "移动") { workspace.present(.move) }
        shortcut("F7", "新建文件夹", always: true) { workspace.present(.newFolder) }
        shortcut("F8", "废纸篓") { workspace.jobs.trash(store.selectedEntries.map(\.url)) }
    }

    private func shortcut(_ key: String, _ title: String, always: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(key).font(.system(size: 10, weight: .medium, design: .rounded))
                    .frame(width: 24, height: 17)
                    .background(Color.paper, in: RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.26), lineWidth: 0.7))
                Text(title)
            }.fixedSize()
        }
        .buttonStyle(.plain)
        .disabled(!always && store.selection.isEmpty)
    }
}
