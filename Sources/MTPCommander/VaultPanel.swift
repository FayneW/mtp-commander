import SwiftUI

struct VaultPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var jobs: FileJobs
    @StateObject private var pane = PaneState(directory: FileManager.default.homeDirectoryForCurrentUser)
    @AppStorage("vaultProfiles") private var saved = Data()
    @State private var connections: [RemotePath] = []
    @State private var selection: VaultProfile?
    @State private var name = ""
    @State private var remoteName = ""
    @State private var directory = ""
    @State private var password = ""
    @State private var again = ""
    @State private var salt = ""
    @State private var saltAgain = ""
    @State private var create = true
    @State private var client: Rclone?
    @State private var error = ""
    @State private var busy = false
    @State private var forget = false
    @State private var confirm = false

    private var profiles: [VaultProfile] { (try? JSONDecoder().decode([VaultProfile].self, from: saved)) ?? [] }
    private var creating: Bool { selection == nil && create }
    private var ready: Bool {
        if password.isEmpty || busy { return false }
        if let _ = selection { return true }
        return !remoteName.isEmpty && !directory.isEmpty && !name.isEmpty &&
            (!create || (password == again && salt == saltAgain && password.count >= 12))
    }

    var body: some View {
        WorkPanel(title: WorkTool.vault.rawValue, icon: client == nil ? "lock.shield" : "lock.open", busy: busy) {
            if let client {
                RemotePane(workspace: workspace, pane: pane, jobs: jobs, client: client, closeVault: close)
                    .background(Color.paper)
                Text("上传时加密，下载到本地后是明文。锁定后不能启动新传输，已启动的进程可完成当前操作。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 20) {
                    VStack(alignment: .leading) {
                        Button("添加保险库") { select(nil) }
                        List(profiles) { profile in
                            Button { select(profile) } label: {
                                Label(profile.title, systemImage: "lock").lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(profile.id == selection?.id ? Color.brand : .primary)
                            }.buttonStyle(.plain)
                        }
                    }.frame(width: 190)
                    VStack(alignment: .leading, spacing: 10) {
                        if let selection {
                            Text(selection.title).font(.headline)
                            Text(selection.storage.path).lineLimit(1).truncationMode(.middle)
                        } else {
                            Picker("模式", selection: $create) {
                                Text("新建").tag(true)
                                Text("接入已有库").tag(false)
                            }.pickerStyle(.segmented)
                            TextField("本地显示名称", text: $name)
                            Picker("已有 rclone 连接", selection: $remoteName) {
                                Text("请选择").tag("")
                                ForEach(connections, id: \.name) { Text($0.name).tag($0.name) }
                            }
                            TextField("远端子目录，如 backup/private", text: $directory)
                        }
                        SecureField(creating ? "新口令，至少 12 个字符" : "口令", text: $password)
                        if creating { SecureField("确认口令", text: $again) }
                        SecureField("第二口令（可选，作为加密盐）", text: $salt)
                        if creating && !salt.isEmpty { SecureField("确认第二口令", text: $saltAgain) }
                        Text("仅保存库名与位置。请单独保管两项口令，遗失后无法恢复。已有库须为本应用创建的保险库。")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if !error.isEmpty { Text(error).foregroundStyle(.red).font(.caption).lineLimit(3) }
                        Spacer(minLength: 0)
                        HStack {
                            if selection != nil { Button("移除本机记录…") { forget = true } }
                            Spacer()
                            if busy { ProgressView().controlSize(.small) }
                            Button(creating ? "创建并解锁…" : "解锁") {
                                if creating { confirm = true } else { open() }
                            }.buttonStyle(.borderedProminent).disabled(!ready)
                        }
                    }
                }.disabled(busy)
            }
        }
        .interactiveDismissDisabled(busy)
        .onDisappear { close() }
        .alert("在 \(remoteName):\(directory) 新建加密库？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("创建") { open() }
        } message: { Text("会向这个新目录写入加密的校验文件。请确认口令已妥善保存。") }
        .alert("仅移除本机记录？", isPresented: $forget) {
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                saved = (try? JSONEncoder().encode(profiles.filter { $0.id != selection?.id })) ?? saved
                select(nil)
            }
        } message: { Text("远程文件会保留。重新接入需要原路径和相同的口令。") }
        .task {
            do {
                connections = try await Task.detached { try Rclone().connections() }.value
                if connections.isEmpty { error = "没有可用连接，请先使用 rclone config 配置存储。" }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func select(_ profile: VaultProfile?) {
        selection = profile; password = ""; again = ""; salt = ""; saltAgain = ""; error = ""
    }

    private func close() {
        client?.vault?.close()
        client = nil
        pane.remote = nil
        select(selection)
    }

    private func open() {
        guard ready else { return }
        let secret = password, second = salt, new = creating
        busy = true; error = ""
        Task {
            defer { busy = false }
            do {
                let profile = try selection ?? VaultProfile(title: name, connection: RemotePath(name: remoteName), directory: directory)
                let access = try await Task.detached(priority: .utility) {
                    try VaultAccess.open(profile, password: secret, salt: second, create: new, base: Rclone())
                }.value
                if !profiles.contains(where: { $0.storage == profile.storage }) {
                    saved = try JSONEncoder().encode(profiles + [profile])
                }
                select(profile)
                pane.remote = access.vault?.remote
                client = access
            } catch {
                self.error = new ? error.localizedDescription : "无法解锁。请核对连接、加密目录、口令和第二口令。"
            }
        }
    }
}
