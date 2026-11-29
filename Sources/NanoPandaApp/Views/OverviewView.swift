import NanoPandaCore
import SwiftUI

/// 工作区概览：全部 MCP 与 Agent 工具的整体状态，以及需要处理的事项。
struct OverviewView: View {
    @Bindable var state: AppState

    var body: some View {
        if state.servers.isEmpty {
            VStack(spacing: Gap.lg) {
                if !state.registry.agentWrites.isEmpty { writeActivity }
                emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: 880)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(Gap.xl)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Gap.lg) {
                    statistics
                    writeActivity
                    attention
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: Gap.lg) {
                            toolsCard
                            serversCard
                        }
                        .frame(minWidth: 640)
                        VStack(spacing: Gap.lg) {
                            toolsCard
                            serversCard
                        }
                    }
                }
                .frame(maxWidth: 880)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Gap.xl).padding(.top, Gap.lg).padding(.bottom, Gap.xl)
            }
        }
    }

    // MARK: 空状态

    private var emptyState: some View {
        VStack(spacing: Gap.lg) {
            PandaMark(size: 56, circle: true)
            VStack(spacing: Gap.xs) {
                Text("添加第一个 MCP").font(WorkspaceStyle.headline)
                Text("Nano Panda 把 MCP 配置集中保存在中央配置库，再安全地合并到各个 Agent 工具。")
                    .font(WorkspaceStyle.body).foregroundStyle(WorkspaceStyle.muted)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: Gap.sm) {
                Button("扫描本机导入", systemImage: "dot.radiowaves.left.and.right", action: state.scan)
                    .buttonStyle(WorkspaceButton(kind: .primary))
                Button("粘贴 JSON", systemImage: "doc.on.clipboard", action: state.paste)
                    .buttonStyle(WorkspaceButton())
                Button("新建 MCP", systemImage: "plus", action: state.newServer)
                    .buttonStyle(WorkspaceButton())
            }
            .disabled(!state.canEdit)
        }
        // 略微上移，视觉上比几何居中更稳。
        .padding(.bottom, Gap.xxl)
    }

    // MARK: 统计

    private var statistics: some View {
        let servers = state.servers
        let remote = servers.filter { $0.transport.isRemote }.count
        let covered = ToolID.workspaceOrder.filter { tool in servers.contains { state.enabled($0, in: tool) } }.count
        let pending = state.pendingTools.count
        return ViewThatFits(in: .horizontal) {
            statisticGrid(columns: 4, servers: servers.count, remote: remote, covered: covered, pending: pending)
                .frame(minWidth: 560)
            statisticGrid(columns: 2, servers: servers.count, remote: remote, covered: covered, pending: pending)
        }
    }

    private var writeActivity: some View {
        let counts = state.writeActivity()
        return VStack(alignment: .leading, spacing: Gap.md) {
            CardHeader(symbol: "chart.line.uptrend.xyaxis", title: "近 14 天写入") {
                Text("成功写入 \(Int(counts.reduce(0, +))) 次")
                    .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
            }
            Sparkline(values: counts)
                .frame(height: 48)
                .accessibilityHidden(true)
        }
        .workspaceCard()
    }

    private func statisticGrid(columns: Int, servers: Int, remote: Int, covered: Int, pending: Int) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: Gap.lg, alignment: .top), count: columns),
            spacing: Gap.lg
        ) {
            statistic("MCP 服务", value: "\(servers)", detail: "Stdio \(servers - remote) · 远程 \(remote)")
            statistic("已分发的工具", value: "\(covered) / \(ToolID.allCases.count)", detail: "至少启用了一个 MCP 的工具")
            statistic(
                "待同步", value: "\(pending)", unit: "个工具",
                detail: pending == 0 ? "配置文件均与中央配置库一致" : "确认预览后写入配置文件",
                tint: pending == 0 ? WorkspaceStyle.greenInk : WorkspaceStyle.amberInk
            )
            Button(action: state.openCloud) {
                statistic(
                    "云端同步", value: state.cloud.status,
                    detail: state.cloud.summary.map { "上次同步 " + RelativeTime.text(for: $0.date) } ?? "加密备份到 S3 或 WebDAV",
                    tint: state.cloud.ink
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func statistic(_ label: String, value: String, unit: String? = nil, detail: String, tint: Color = WorkspaceStyle.ink) -> some View {
        VStack(alignment: .leading, spacing: Gap.xs) {
            Text(label).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
            HStack(alignment: .firstTextBaseline, spacing: Gap.xs) {
                Text(value).font(WorkspaceStyle.headline).foregroundStyle(tint).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
                if let unit { Text(unit).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted) }
            }
            Text(detail).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted).lineLimit(2)
        }
        .workspaceCard()
        .accessibilityElement(children: .combine)
    }

    // MARK: 待处理

    private var attention: some View {
        let items = state.attentionItems
        return VStack(alignment: .leading, spacing: Gap.md) {
            CardHeader(symbol: "bell", title: "需要处理") {
                Text(items.isEmpty ? "没有待处理事项" : "\(items.count) 项")
                    .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
            }
            if items.isEmpty {
                Label("所有工具的配置都与中央配置库一致。", systemImage: "checkmark.circle.fill")
                    .font(WorkspaceStyle.body).foregroundStyle(WorkspaceStyle.greenInk)
                    .symbolRenderingMode(.hierarchical)
            } else {
                VStack(spacing: Gap.sm) {
                    ForEach(items) { item in attentionRow(item) }
                }
            }
        }
        .workspaceCard()
    }

    private func attentionRow(_ item: AttentionItem) -> some View {
        let error = item.tone == .error
        return HStack(alignment: .top, spacing: Gap.md) {
            Image(systemName: error ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 13)).foregroundStyle(error ? WorkspaceStyle.red : WorkspaceStyle.amber)
                .padding(.top, 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(WorkspaceStyle.label)
                Text(item.detail).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.secondary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Gap.md)
            if let title = item.actionTitle, let action = item.action {
                Button(title, action: action).buttonStyle(WorkspaceButton())
            }
        }
        .padding(Gap.md)
        .background(error ? WorkspaceStyle.redTint : WorkspaceStyle.amberTint.opacity(0.55), in: RoundedRectangle(cornerRadius: Corner.md))
        .overlay { RoundedRectangle(cornerRadius: Corner.md).strokeBorder((error ? WorkspaceStyle.red : WorkspaceStyle.amber).opacity(0.25)) }
    }

    // MARK: Agent 工具

    private var toolsCard: some View {
        VStack(alignment: .leading, spacing: Gap.sm) {
            CardHeader(symbol: "cable.connector", title: "Agent 工具") {
                Button("管理") { state.destination = .tools }
                    .buttonStyle(.plain).font(WorkspaceStyle.smallLabel).foregroundStyle(WorkspaceStyle.blue)
            }
            VStack(spacing: 0) {
                ForEach(ToolID.workspaceOrder) { tool in
                    toolRow(tool)
                }
            }
        }
        .workspaceCard()
    }

    private func toolRow(_ tool: ToolID) -> some View {
        let change = state.plan.tools.first { $0.tool == tool }
        let assigned = state.servers.filter { state.enabled($0, in: tool) }.count
        return Button { state.inspect(tool) } label: {
            HStack(spacing: Gap.sm) {
                Text(tool.title).font(WorkspaceStyle.label).lineLimit(1)
                FormatBadge(label: tool.formatLabel)
                Spacer(minLength: Gap.sm)
                Text("\(assigned) 个 MCP").font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted).monospacedDigit()
                if let change {
                    WorkspaceStatus(status: change.hasChanges && change.status == .missing ? .pending : change.status, filled: false)
                        .frame(minWidth: 72, alignment: .trailing)
                }
            }
            .padding(.horizontal, Gap.sm).frame(height: 32)
            .hoverHighlight()
        }
        .buttonStyle(.plain)
        .help("查看 \(tool.title) 的配置文件")
    }

    // MARK: MCP 服务

    private var serversCard: some View {
        VStack(alignment: .leading, spacing: Gap.sm) {
            CardHeader(symbol: "server.rack", title: "MCP 服务") {
                Text("\(state.servers.count) 个").font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
            }
            VStack(spacing: 0) {
                ForEach(state.servers) { server in
                    let overview = state.overview(for: server)
                    Button { state.destination = .server(server.id) } label: {
                        HStack(spacing: Gap.sm) {
                            Image(systemName: server.symbolName)
                                .font(.system(size: 13)).foregroundStyle(WorkspaceStyle.muted)
                                .frame(width: 18).accessibilityHidden(true)
                            Text(server.id).font(WorkspaceStyle.label).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: Gap.sm)
                            Text("\(overview.assignedCount) 个工具")
                                .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted).monospacedDigit()
                            HStack(spacing: 5) {
                                StatusDot(color: overview.health.dot, size: 6)
                                Text(overview.health.label).font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(WorkspaceStyle.secondary)
                            }
                            .frame(minWidth: 64, alignment: .trailing)
                        }
                        .padding(.horizontal, Gap.sm).frame(height: 32)
                        .hoverHighlight()
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .workspaceCard()
    }
}
