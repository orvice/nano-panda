import NanoPandaCore
import SwiftUI

struct ImportWizardSheet: View {
    let state: AppState
    let discovery: DiscoveryResult
    @State private var choices: [String: ImportChoice] = [:]
    @State private var error: String?
    @State private var profileID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.md) {
            VStack(alignment: .leading, spacing: Gap.xs) {
                Text("扫描本机导入").font(WorkspaceStyle.headline).accessibilityAddTraits(.isHeader)
                Text("这些 MCP 来自各 Agent 工具现有的配置文件。同名但配置不同的条目需要选择导入方式。")
                    .font(WorkspaceStyle.body).foregroundStyle(WorkspaceStyle.muted)
            }
            if discovery.groups.isEmpty && discovery.issues.isEmpty {
                ContentUnavailableView("未发现 MCP", systemImage: "magnifyingglass",
                                       description: Text("可以在「环境」中检查本机配置路径。"))
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: Gap.sm) {
                        ForEach(discovery.groups) { group in groupCard(group) }
                        if !discovery.issues.isEmpty { issuesCard }
                    }
                    .padding(1)
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.red)
            }
            HStack(spacing: Gap.sm) {
                Picker("添加到 Profile", selection: $profileID) {
                    Text("仅导入目录").tag(nil as UUID?)
                    ForEach(state.registry.profiles, id: \.id) { profile in
                        Text(profile.name).tag(Optional(profile.id))
                    }
                }
                .fixedSize()
                Spacer()
                Button("取消") { state.sheet = nil }
                    .buttonStyle(WorkspaceButton()).keyboardShortcut(.cancelAction)
                Button("导入") {
                    do { try state.importDiscovery(discovery, choices: choices, profileID: profileID) }
                    catch { self.error = error.localizedDescription }
                }
                .buttonStyle(WorkspaceButton(kind: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(!discovery.groups.contains { choices[$0.id] != .skip } ||
                          discovery.groups.contains { $0.isConflict && choices[$0.id] == nil })
            }
        }
        .padding(Gap.xl).frame(width: 700, height: 600)
    }

    private func groupCard(_ group: ImportGroup) -> some View {
        VStack(alignment: .leading, spacing: Gap.sm) {
            HStack {
                Text(group.id).font(WorkspaceStyle.title)
                Spacer()
                if group.isConflict {
                    Label("同名冲突", systemImage: "exclamationmark.triangle")
                        .font(WorkspaceStyle.smallLabel).foregroundStyle(WorkspaceStyle.amberInk)
                }
            }
            Text(group.sources.map { source in
                source.tool.title + (source.server.enabledTools.contains(source.tool) ? "" : "（停用）")
            }.joined(separator: " · "))
            .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
            if group.isConflict {
                if let existing = group.existing {
                    transport("中央配置库", server: existing)
                }
                ForEach(group.sources) { source in
                    transport(source.tool.title, server: source.server)
                }
            }
            HStack(spacing: Gap.sm) {
                Text("导入方式").font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
                Picker("导入方式", selection: Binding(
                    get: { choices[group.id] },
                    set: { choices[group.id] = $0 }
                )) {
                    Text(group.isConflict ? "请选择" : "导入").tag(Optional<ImportChoice>.none)
                    if group.existing != nil {
                        Text("使用中央配置库版本").tag(ImportChoice.existing as ImportChoice?)
                    }
                    ForEach(group.sources) { source in
                        Text("使用 \(source.tool.title) 版本").tag(ImportChoice.source(source.tool) as ImportChoice?)
                    }
                    if group.isConflict {
                        Text("另存为独立条目").tag(ImportChoice.separate as ImportChoice?)
                    }
                    Text("跳过").tag(ImportChoice.skip as ImportChoice?)
                }
                .labelsHidden()
            }
        }
        .workspaceCard(padding: Gap.md)
    }

    private var issuesCard: some View {
        VStack(alignment: .leading, spacing: Gap.sm) {
            Text("读取问题").font(WorkspaceStyle.title)
            ForEach(ToolID.allCases) { tool in
                if let issues = discovery.issues[tool] {
                    Label(tool.title + " · " + issues.joined(separator: "\n"), systemImage: "exclamationmark.triangle")
                        .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.amberInk)
                }
            }
        }
        .workspaceCard(padding: Gap.md)
    }

    private func transport(_ title: String, server: MCPServer) -> some View {
        DisclosureGroup(title) {
            Text(transportSummary(server.transport))
                .font(WorkspaceStyle.mono)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let tool = server.enabledTools.first, let extra = server.perToolOverrides[tool] {
                Text("工具专用字段 · " + extra.fields.keys.sorted().joined(separator: "、"))
                    .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
            }
        }
        .font(WorkspaceStyle.small)
    }

    private func transportSummary(_ transport: Transport) -> String {
        switch transport {
        case let .stdio(command, args, env):
            return (["stdio", "命令：\(command)", "参数：\(args.debugDescription)"] +
                env.keys.sorted().map { "\($0)=\(env[$0]!)" }).joined(separator: "\n")
        case let .http(url, headers, token):
            return (["http", url] + headers.keys.sorted().map { "\($0): \(headers[$0]!)" } +
                (token.map { ["Bearer Token 环境变量：\($0)"] } ?? [])).joined(separator: "\n")
        case let .sse(url, headers):
            return (["sse", url] + headers.keys.sorted().map { "\($0): \(headers[$0]!)" }).joined(separator: "\n")
        }
    }
}
