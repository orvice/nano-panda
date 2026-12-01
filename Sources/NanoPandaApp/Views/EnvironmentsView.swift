import NanoPandaCore
import SwiftUI

struct EnvironmentsView: View {
    let state: AppState
    @State private var deletion: MCPEnvironment?

    var body: some View {
        HStack(alignment: .top, spacing: Gap.lg) {
            WorkspaceSelection(title: "环境", newLabel: "新建环境", canEdit: state.canEdit) {
                state.editEnvironment(nil)
            } rows: {
                ForEach(state.registry.environments, id: \.id) { environment in
                    WorkspaceSelectionRow(
                        title: environment.name, detail: environment.target.workspaceLabel,
                        symbol: environment.target.workspaceSymbol, selected: state.selectedEnvironment?.id == environment.id
                    ) { state.selectedEnvironmentID = environment.id }
                }
            }
            if let environment = state.selectedEnvironment {
                EnvironmentDetailView(state: state, environment: environment) { deletion = environment }
                    .id(environment.id)
            } else {
                ContentUnavailableView("没有环境", systemImage: "desktopcomputer",
                                       description: Text("添加本机或 SSH 环境，再绑定一个 Profile。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(Gap.xl)
        .confirmationDialog("删除环境？", isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), titleVisibility: .visible, presenting: deletion) { environment in
            Button("删除「\(environment.name)」", role: .destructive) { state.deleteEnvironment(environment) }
        } message: { _ in
            Text("环境将从这台 Mac 移除，目标上的 Agent 配置文件会保留。")
        }
    }
}

private struct EnvironmentDetailView: View {
    let state: AppState
    let environment: MCPEnvironment
    let delete: () -> Void

    private var profile: MCPProfile? { state.profile(for: environment) }
    private var tools: [ToolID] { ToolID.workspaceOrder.filter(environment.enabledTools.contains) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Gap.lg) {
                HStack(alignment: .top, spacing: Gap.sm) {
                    VStack(alignment: .leading, spacing: Gap.xs) {
                        Text(environment.name).font(WorkspaceStyle.headline)
                        Label(environment.target.workspaceLabel, systemImage: environment.target.workspaceSymbol)
                            .font(WorkspaceStyle.mono).foregroundStyle(WorkspaceStyle.muted)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Menu {
                        Button("编辑环境…") { state.editEnvironment(environment) }
                        Button("删除环境…", role: .destructive, action: delete)
                    } label: {
                        Label("环境选项", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                    }
                    .fixedSize()
                    .disabled(!state.canEdit)
                    Button("预览并应用", systemImage: "doc.text.magnifyingglass") { state.showEnvironmentPreview(environment) }
                        .buttonStyle(WorkspaceButton(kind: .primary))
                        .disabled(!state.canEdit || profile == nil || tools.isEmpty || state.hasUnknownWrites(in: environment))
                }
                VStack(alignment: .leading, spacing: Gap.sm) {
                    CardHeader(symbol: "square.stack", title: "绑定的 Profile") {
                        Button(profile == nil ? "重新绑定…" : "更改绑定…") { state.editEnvironment(environment) }
                            .buttonStyle(WorkspaceButton()).disabled(!state.canEdit)
                    }
                    if let profile {
                        Button {
                            state.selectedProfileID = profile.id
                            state.destination = .profiles
                        } label: {
                            Text("\(profile.name) · \(profile.serverIDs.count) 个 MCP").foregroundStyle(WorkspaceStyle.blue)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Label("绑定的 Profile 已删除。请重新绑定后再应用。", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(WorkspaceStyle.amberInk)
                    }
                }
                .workspaceCard()
                toolCard
                EnvironmentHistoryView(state: state, environment: environment)
            }
            .padding(1)
        }
    }

    private var toolCard: some View {
        VStack(alignment: .leading, spacing: Gap.md) {
            CardHeader(symbol: "cable.connector", title: "Agent 工具与配置路径") {
                Button("配置工具…") { state.editEnvironment(environment) }
                    .buttonStyle(WorkspaceButton()).disabled(!state.canEdit)
            }
            if tools.isEmpty {
                Text("请选择要管理的 Agent 工具。").foregroundStyle(WorkspaceStyle.muted)
            }
            ForEach(tools) { tool in
                HStack(spacing: Gap.md) {
                    Label(tool.title, systemImage: "checkmark.circle")
                        .font(WorkspaceStyle.label).foregroundStyle(WorkspaceStyle.greenInk)
                    Spacer()
                    Text(environment.customPaths[tool] ?? state.defaultPath(for: tool, target: environment.target))
                        .font(WorkspaceStyle.mono).foregroundStyle(WorkspaceStyle.secondary)
                        .truncationMode(.middle).lineLimit(1).textSelection(.enabled)
                    FormatBadge(label: tool.formatLabel)
                }
            }
        }
        .workspaceCard()
    }
}

struct EnvironmentEditorSheet: View {
    let state: AppState
    let environment: MCPEnvironment?
    @State private var name: String
    @State private var remote: Bool
    @State private var host: String
    @State private var profileID: UUID?
    @State private var enabledTools: Set<ToolID>
    @State private var paths: [ToolID: String]
    @State private var busy = false
    @State private var tested = false
    @State private var error: String?

    init(state: AppState, environment: MCPEnvironment?) {
        self.state = state
        self.environment = environment
        _name = State(initialValue: environment?.name ?? "")
        if case let .ssh(host) = environment?.target {
            _host = State(initialValue: host)
            _remote = State(initialValue: true)
        } else {
            _host = State(initialValue: "")
            _remote = State(initialValue: false)
        }
        let profileID = environment.flatMap(state.profile(for:))?.id
        _profileID = State(initialValue: environment == nil ? state.selectedProfile?.id : profileID)
        _enabledTools = State(initialValue: environment?.enabledTools ?? [])
        _paths = State(initialValue: environment?.customPaths ?? [:])
    }

    private var target: EnvironmentTarget {
        remote ? .ssh(host.trimmingCharacters(in: .whitespacesAndNewlines)) : .local
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.md) {
            Text(environment == nil ? "新建环境" : "编辑环境").font(WorkspaceStyle.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: Gap.lg) {
                    TextField("环境名称", text: $name)
                    Picker("连接方式", selection: $remote) {
                        Text("本机").tag(false)
                        Text("SSH").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if remote { connectionFields }
                    Picker("绑定 Profile", selection: $profileID) {
                        Text("选择 Profile").tag(nil as UUID?)
                        ForEach(state.registry.profiles, id: \.id) { profile in
                            Text(profile.name).tag(Optional(profile.id))
                        }
                    }
                    if state.registry.profiles.isEmpty {
                        Text("请先在「Profiles」中创建可绑定的 Profile。").foregroundStyle(WorkspaceStyle.amberInk)
                    }
                    Divider()
                    Text("Agent 工具与配置路径").font(WorkspaceStyle.title)
                    ForEach(ToolID.workspaceOrder) { tool in toolRow(tool) }
                }
                .padding(.horizontal, 1)
            }
            .disabled(busy)
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(WorkspaceStyle.red)
                    .textSelection(.enabled)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { state.sheet = nil }
                    .buttonStyle(WorkspaceButton()).keyboardShortcut(.cancelAction).disabled(busy)
                Button(remote ? "测试并保存" : "保存") { validateAndSave() }
                    .buttonStyle(WorkspaceButton(kind: .primary)).keyboardShortcut(.defaultAction)
                    .disabled(busy || profileID == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Gap.xl)
        .frame(width: 620, height: 650)
        .interactiveDismissDisabled(busy)
        .onChange(of: host) { _, _ in tested = false }
        .onChange(of: remote) { _, _ in tested = false }
    }

    private var connectionFields: some View {
        VStack(alignment: .leading, spacing: Gap.sm) {
            TextField("SSH 目标", text: $host, prompt: Text("例如 dev-box 或 user@nas"))
                .font(WorkspaceStyle.mono)
            Text("NAS 也通过 SSH 连接。使用本机 SSH 配置中的主机别名、认证与跳板设置。")
                .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
            HStack {
                Button("测试连接", systemImage: "network") { connect(target) {} }
                    .buttonStyle(WorkspaceButton())
                if tested {
                    Label("连接成功", systemImage: "checkmark.circle").foregroundStyle(WorkspaceStyle.greenInk)
                }
            }
        }
    }

    private func toolRow(_ tool: ToolID) -> some View {
        VStack(alignment: .leading, spacing: Gap.xs) {
            Toggle(tool.title, isOn: Binding(
                get: { enabledTools.contains(tool) },
                set: { if $0 { enabledTools.insert(tool) } else { enabledTools.remove(tool) } }
            ))
            if enabledTools.contains(tool) {
                TextField(
                    "\(tool.title) 自定义路径",
                    text: Binding(get: { paths[tool] ?? "" }, set: { paths[tool] = $0 }),
                    prompt: Text(state.defaultPath(for: tool, target: target))
                )
                .font(WorkspaceStyle.mono)
                .padding(.leading, Gap.lg)
                .help("留空使用默认路径。支持绝对路径和 ~/ 路径。")
            }
        }
    }

    private func validateAndSave() {
        guard let profileID else { return }
        let custom = paths.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.value.isEmpty }
        guard custom.values.allSatisfy({ $0.hasPrefix("/") || $0.hasPrefix("~/") }) else {
            error = "配置路径必须是绝对路径或以 ~/ 开头。"
            return
        }
        let draft = MCPEnvironment(
            id: environment?.id ?? UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            target: target, profileID: profileID, enabledTools: enabledTools, customPaths: custom
        )
        let save = {
            do { try state.saveEnvironment(draft, replacing: environment) }
            catch { self.error = error.localizedDescription }
        }
        if remote { connect(draft.target, then: save) } else { save() }
    }

    private func connect(_ target: EnvironmentTarget, then completion: @escaping @MainActor () -> Void) {
        guard case let .ssh(host) = target, !host.isEmpty else {
            error = "请输入 SSH 主机别名或 user@host。"
            return
        }
        busy = true
        tested = false
        error = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try SystemEnvironmentFileAccess(target: target).testConnection()
                }.value
                tested = true
                completion()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
