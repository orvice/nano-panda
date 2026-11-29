import NanoPandaCore
import SwiftUI

/// 服务工作区「概览」页：拓扑图和三张状态卡片。
struct ServerOverviewTab: View {
    let state: AppState
    let server: MCPServer
    let overview: ServerOverview

    var body: some View {
        VStack(spacing: Gap.lg) {
            ServerTopologyView(server: server, overview: overview)
            SyncStatusCard(state: state, overview: overview)
            LaunchCard(state: state, server: server)
            CoverageCard(state: state, server: server, overview: overview)
        }
    }
}

// MARK: 同步状态

private struct SyncStatusCard: View {
    let state: AppState
    let overview: ServerOverview

    var body: some View {
        let written = state.lastWrite(of: overview)
        VStack(alignment: .leading, spacing: Gap.md) {
            CardHeader(symbol: "bolt", title: "同步状态") {
                Text(written.map { "最近写入 " + RelativeTime.text(for: $0) } ?? "尚未写入")
                    .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
            }
            HStack(alignment: .bottom, spacing: Gap.lg) {
                HStack(spacing: Gap.xxl) {
                    stat("已同步", overview.count(.synced), tint: WorkspaceStyle.greenInk)
                    stat("待同步", overview.waitingCount, tint: WorkspaceStyle.ink)
                    if overview.count(.unavailable) > 0 {
                        stat("无法读取", overview.count(.unavailable), tint: WorkspaceStyle.red)
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    Sparkline(values: state.writeActivity(of: overview))
                        .frame(width: 160, height: 36)
                    Text("近 14 天写入")
                        .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.muted)
                }
            }
        }
        .workspaceCard()
    }

    private func stat(_ label: String, _ value: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
            HStack(alignment: .firstTextBaseline, spacing: Gap.xs) {
                Text(value, format: .number).font(WorkspaceStyle.headline).foregroundStyle(tint).monospacedDigit()
                Text("工具").font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: 启动命令

private struct LaunchCard: View {
    let state: AppState
    let server: MCPServer

    var body: some View {
        let remote = server.transport.isRemote
        VStack(alignment: .leading, spacing: Gap.md) {
            CardHeader(symbol: remote ? "network" : "terminal", title: remote ? "连接地址" : "启动命令与参数") {
                Button("编辑参数") { state.edit(server.id) }
                    .buttonStyle(.plain)
                    .font(WorkspaceStyle.smallLabel)
                    .foregroundStyle(WorkspaceStyle.blue)
                    .disabled(!state.canEdit)
            }
            HStack(alignment: .firstTextBaseline, spacing: Gap.md) {
                Text(server.displayCommand)
                    .font(WorkspaceStyle.monoLabel)
                    .lineLimit(3).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                Text(server.transport.formatLabel)
                    .font(WorkspaceStyle.monoLabel)
                    .foregroundStyle(WorkspaceStyle.secondary)
                    .padding(.horizontal, Gap.sm).padding(.vertical, 2)
                    .background(.white, in: RoundedRectangle(cornerRadius: Corner.sm))
                    .overlay { RoundedRectangle(cornerRadius: Corner.sm).strokeBorder(WorkspaceStyle.border) }
            }
            .padding(.horizontal, Gap.md).padding(.vertical, Gap.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WorkspaceStyle.inset, in: RoundedRectangle(cornerRadius: Corner.sm))
            .overlay { RoundedRectangle(cornerRadius: Corner.sm).strokeBorder(WorkspaceStyle.border) }
        }
        .workspaceCard()
    }
}

// MARK: 配置覆盖

private struct CoverageCard: View {
    let state: AppState
    let server: MCPServer
    let overview: ServerOverview

    private var cloud: CloudWorkspaceState { state.cloud }

    var body: some View {
        let variables = server.variables
        let literal = variables.filter { SecretMask.isLiteralSecret(key: $0.key, value: $0.value) }.count
        let hasConflict = cloud.conflict?.conflicts.contains { $0.id == server.id } == true
        VStack(alignment: .leading, spacing: Gap.md) {
            CardHeader(symbol: "slider.horizontal.3", title: "当前配置覆盖") {
                Text(summary).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
            }
            ViewThatFits(in: .horizontal) {
                metrics(columns: 4, variables: variables, literal: literal, hasConflict: hasConflict).frame(minWidth: 440)
                metrics(columns: 2, variables: variables, literal: literal, hasConflict: hasConflict)
            }
        }
        .workspaceCard()
    }

    private var summary: String {
        switch overview.health {
        case .idle: return "未启用"
        case .synced: return "正常"
        case .pending: return "有待同步的变更"
        case .error: return "需要检查"
        }
    }

    private func metrics(columns: Int, variables: [(key: String, value: String)], literal: Int, hasConflict: Bool) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: Gap.lg, alignment: .top), count: columns),
            alignment: .leading, spacing: Gap.lg
        ) {
            MetricBar(
                label: "工具覆盖",
                value: "\(Int((overview.coverage * 100).rounded()))%",
                fraction: overview.coverage
            )
            MetricBar(
                label: server.transport.isRemote ? "请求头" : "环境变量",
                value: "\(variables.count) 项",
                // 条的长度是没有明文凭据的比例：全部以变量引用或普通值保存时为满。
                fraction: variables.isEmpty ? 0 : Double(variables.count - literal) / Double(variables.count),
                tint: literal > 0 ? WorkspaceStyle.amber : WorkspaceStyle.green
            )
            MetricBar(label: "云端同步", value: cloud.status, fraction: cloudProgress)
            MetricBar(
                label: "冲突数", value: hasConflict ? "1" : "0",
                fraction: hasConflict ? 1 : 0.08,
                tint: hasConflict ? WorkspaceStyle.amber : WorkspaceStyle.green
            )
        }
    }

    private var cloudProgress: Double {
        if cloud.configuration == nil { return 0 }
        if cloud.isSyncing || cloud.conflict != nil || cloud.localChangesPending || cloud.summary == nil { return 0.5 }
        return cloud.syncError == nil ? 1 : 0
    }
}
