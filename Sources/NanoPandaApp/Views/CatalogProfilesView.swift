import NanoPandaCore
import SwiftUI

struct CatalogView: View {
    let state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.lg) {
            HStack(spacing: Gap.sm) {
                Text("MCP 目录").font(WorkspaceStyle.headline)
                Spacer()
                Button("扫描本机导入", systemImage: "tray.and.arrow.down", action: state.scan)
                    .buttonStyle(WorkspaceButton())
                Button("新建 MCP", systemImage: "plus", action: state.newServer)
                    .buttonStyle(WorkspaceButton(kind: .primary))
            }
            .disabled(!state.canEdit)
            if state.visibleServers.isEmpty {
                ContentUnavailableView(
                    state.servers.isEmpty ? "目录为空" : "没有匹配的 MCP",
                    systemImage: state.servers.isEmpty ? "square.grid.2x2" : "magnifyingglass",
                    description: state.servers.isEmpty ? Text("新建定义，或从本机 Agent 工具导入。") : nil
                )
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(state.visibleServers) { server in
                            Button {
                                state.destination = .server(server.id)
                            } label: {
                                HStack(spacing: Gap.md) {
                                    Label(server.id, systemImage: server.symbolName)
                                        .font(WorkspaceStyle.label)
                                    Text(server.displayEndpoint)
                                        .font(WorkspaceStyle.mono).foregroundStyle(WorkspaceStyle.muted)
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    FormatBadge(label: server.transport.formatLabel)
                                    Image(systemName: "chevron.right").foregroundStyle(WorkspaceStyle.muted)
                                }
                                .padding(Gap.md).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .hoverHighlight()
                            if server.id != state.visibleServers.last?.id { Divider() }
                        }
                    }
                    .workspaceCard(padding: Gap.xs)
                    .padding(1)
                }
            }
        }
        .padding(Gap.xl)
    }
}

struct ProfilesView: View {
    let state: AppState
    @State private var deletion: MCPProfile?

    var body: some View {
        HStack(alignment: .top, spacing: Gap.lg) {
            WorkspaceSelection(title: "Profiles", newLabel: "新建 Profile", canEdit: state.canEdit) {
                state.editProfile(nil)
            } rows: {
                ForEach(state.registry.profiles, id: \.id) { profile in
                    WorkspaceSelectionRow(
                        title: profile.name, detail: "\(profile.serverIDs.count) 个 MCP",
                        symbol: "square.stack", selected: state.selectedProfile?.id == profile.id
                    ) { state.selectedProfileID = profile.id }
                }
            }
            if let profile = state.selectedProfile {
                ScrollView {
                    VStack(alignment: .leading, spacing: Gap.lg) {
                        HStack {
                            Text(profile.name).font(WorkspaceStyle.headline)
                            Spacer()
                            Button("删除 Profile", systemImage: "trash", role: .destructive) { deletion = profile }
                                .buttonStyle(WorkspaceButton(kind: .danger))
                            Button("编辑 Profile", systemImage: "pencil") { state.editProfile(profile) }
                                .buttonStyle(WorkspaceButton(kind: .primary))
                        }
                        .disabled(!state.canEdit)
                        members(profile)
                        let environments = state.registry.environments.filter { $0.profileID == profile.id }
                        if !environments.isEmpty {
                            VStack(alignment: .leading, spacing: Gap.sm) {
                                CardHeader(symbol: "desktopcomputer", title: "绑定的环境")
                                ForEach(environments, id: \.id) { environment in
                                    Button {
                                        state.selectedEnvironmentID = environment.id
                                        state.destination = .environments
                                    } label: {
                                        Label(environment.name, systemImage: environment.target.workspaceSymbol)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .workspaceCard()
                        }
                    }
                    .padding(1)
                }
            } else {
                ContentUnavailableView("没有 Profile", systemImage: "square.stack",
                                       description: Text("新建 Profile，再从目录选择 MCP。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(Gap.xl)
        .confirmationDialog("删除 Profile？", isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), titleVisibility: .visible, presenting: deletion) { profile in
            Button("删除「\(profile.name)」", role: .destructive) { state.deleteProfile(profile) }
        }
    }

    private func members(_ profile: MCPProfile) -> some View {
        VStack(alignment: .leading, spacing: Gap.sm) {
            CardHeader(symbol: "square.grid.2x2", title: "MCP 成员")
            if profile.serverIDs.isEmpty {
                Text("此 Profile 还没有 MCP。").foregroundStyle(WorkspaceStyle.muted)
            }
            ForEach(profile.serverIDs.sorted(), id: \.self) { id in
                if let server = state.servers.first(where: { $0.id == id }) {
                    Button { state.destination = .server(id) } label: {
                        HStack {
                            Label(id, systemImage: server.symbolName)
                            Spacer()
                            FormatBadge(label: server.transport.formatLabel)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Label("\(id) · 已从目录移除", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(WorkspaceStyle.amberInk)
                }
            }
        }
        .workspaceCard()
    }
}

struct WorkspaceSelection<Rows: View>: View {
    let title: String
    let newLabel: String
    let canEdit: Bool
    let add: () -> Void
    @ViewBuilder var rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.md) {
            HStack {
                Text(title).font(WorkspaceStyle.title)
                Spacer()
                IconButton(symbol: "plus", label: newLabel, action: add).disabled(!canEdit)
            }
            ScrollView {
                VStack(spacing: Gap.xs) { rows }
            }
        }
        .workspaceCard(padding: Gap.md)
        .frame(width: 236)
    }
}

struct WorkspaceSelectionRow: View {
    let title: String
    let detail: String
    let symbol: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Gap.sm) {
                Image(systemName: symbol).foregroundStyle(selected ? WorkspaceStyle.blue : WorkspaceStyle.muted)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: Gap.xs) {
                    Text(title).font(WorkspaceStyle.label).lineLimit(1)
                    Text(detail).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(Gap.sm).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(selected: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ProfileEditorSheet: View {
    let state: AppState
    let profile: MCPProfile?
    @State private var name: String
    @State private var selection: Set<String>
    @State private var query = ""
    @State private var error: String?

    init(state: AppState, profile: MCPProfile?) {
        self.state = state
        self.profile = profile
        _name = State(initialValue: profile?.name ?? "")
        _selection = State(initialValue: (profile?.serverIDs ?? []).intersection(state.servers.map(\.id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.lg) {
            Text(profile == nil ? "新建 Profile" : "编辑 Profile").font(WorkspaceStyle.headline)
            TextField("Profile 名称", text: $name)
            TextField("搜索目录", text: $query)
            ScrollView {
                VStack(alignment: .leading, spacing: Gap.sm) {
                    ForEach(state.servers.filter { query.isEmpty || $0.id.localizedCaseInsensitiveContains(query) }) { server in
                        Toggle(isOn: Binding(
                            get: { selection.contains(server.id) },
                            set: { if $0 { selection.insert(server.id) } else { selection.remove(server.id) } }
                        )) {
                            Label(server.id, systemImage: server.symbolName)
                        }
                        .padding(.vertical, Gap.xs)
                    }
                    if state.servers.isEmpty {
                        Text("目录为空。可以先保存空 Profile。").foregroundStyle(WorkspaceStyle.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(WorkspaceStyle.red) }
            HStack {
                Text("已选择 \(selection.count) 个 MCP").foregroundStyle(WorkspaceStyle.muted)
                Spacer()
                Button("取消") { state.sheet = nil }.buttonStyle(WorkspaceButton()).keyboardShortcut(.cancelAction)
                Button("保存") {
                    do { try state.saveProfile(name: name, serverIDs: selection, replacing: profile) }
                    catch { self.error = error.localizedDescription }
                }
                .buttonStyle(WorkspaceButton(kind: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Gap.xl)
        .frame(width: 560, height: 520)
    }
}
