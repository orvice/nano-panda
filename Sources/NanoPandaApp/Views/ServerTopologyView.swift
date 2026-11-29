import NanoPandaCore
import SwiftUI

/// 概览页顶部的连接拓扑：中央配置库里的这个 MCP，按同步状态分发到各组 Agent 工具。
struct ServerTopologyView: View {
    private static let cardHeight: CGFloat = 50
    private static let cardSpacing = Gap.sm
    private static let connectorWidth: CGFloat = 64
    private static let nodeWidth: CGFloat = 112
    private static let cardMinWidth: CGFloat = 230

    let server: MCPServer
    let overview: ServerOverview

    var body: some View {
        let groups = overview.groups
        VStack(spacing: Gap.md) {
            // 与设计稿的 grid-cols-[1fr_auto_1fr] 一致：两侧等宽、连线居中。
            // 窗口较窄时，先保证分组卡片有足够宽度（文字不被截断），节点一侧只留下节点本身的宽度。
            HStack(alignment: .center, spacing: Gap.md) {
                registryNode
                    .frame(minWidth: Self.nodeWidth, maxWidth: .infinity)
                connectors(groups)
                VStack(spacing: Self.cardSpacing) {
                    ForEach(groups) { group in groupCard(group) }
                }
                .frame(minWidth: Self.cardMinWidth, maxWidth: .infinity)
            }
            .padding(.bottom, Gap.xl)
            .frame(maxWidth: 672)

            Text(footnote)
                .font(WorkspaceStyle.monoLabel)
                .foregroundStyle(WorkspaceStyle.muted)
                .monospacedDigit()
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, Gap.lg)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    private var footnote: String {
        overview.assignedCount == 0
            ? "中央配置库 · 尚未分发到任何 Agent 工具"
            : "中央配置库 · 已分发至 \(overview.assignedCount) 个 Agent 工具 · 安全合并模式"
    }

    // MARK: 节点

    private var registryNode: some View {
        VStack(spacing: Gap.xs) {
            Image(systemName: server.symbolName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(WorkspaceStyle.ink, in: RoundedRectangle(cornerRadius: Corner.base))
                .accessibilityHidden(true)
            Text(server.id)
                .font(WorkspaceStyle.monoLabel)
                .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.85)
        }
        .padding(.horizontal, Gap.sm)
        .frame(width: Self.nodeWidth, height: 80)
        .workspaceSurface(RoundedRectangle(cornerRadius: Corner.lg), fill: WorkspaceStyle.inset, shadow: .small)
        .overlay(alignment: .bottom) {
            Text(server.displayEndpoint + " · " + server.transport.formatLabel)
                .font(WorkspaceStyle.monoLabel)
                .foregroundStyle(WorkspaceStyle.muted)
                .lineLimit(1).truncationMode(.middle)
                .frame(width: 160)
                .offset(y: Gap.sm + 18)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: 连线

    private func connectors(_ groups: [ServerOverview.Group]) -> some View {
        let count = groups.count
        let height = CGFloat(count) * Self.cardHeight + CGFloat(max(count - 1, 0)) * Self.cardSpacing
        return Canvas { context, size in
            let origin = CGPoint(x: 0, y: size.height / 2)
            for (index, group) in groups.enumerated() {
                let endY = Self.cardHeight / 2 + CGFloat(index) * (Self.cardHeight + Self.cardSpacing)
                var path = Path()
                path.move(to: origin)
                path.addCurve(
                    to: CGPoint(x: size.width, y: endY),
                    control1: CGPoint(x: size.width * 0.375, y: origin.y),
                    control2: CGPoint(x: size.width * 0.5, y: endY)
                )
                let dashed = group.state == .disabled
                context.stroke(
                    path, with: .color(group.state.dot),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: dashed ? [3, 3] : [])
                )
            }
        }
        .frame(width: Self.connectorWidth, height: max(height, Self.cardHeight))
        .accessibilityHidden(true)
    }

    // MARK: 工具分组

    private func groupCard(_ group: ServerOverview.Group) -> some View {
        let disabled = group.state == .disabled
        return HStack(spacing: Gap.md) {
            VStack(alignment: .leading, spacing: 0) {
                Text(group.title)
                    .font(WorkspaceStyle.smallLabel)
                    .foregroundStyle(disabled ? WorkspaceStyle.muted : WorkspaceStyle.ink)
                    .lineLimit(1).minimumScaleFactor(0.85)
                Text(subtitle(group))
                    .font(WorkspaceStyle.monoLabel)
                    .foregroundStyle(group.state == .pending || group.state == .drift ? WorkspaceStyle.amberInk
                                     : group.state == .unavailable ? WorkspaceStyle.red : WorkspaceStyle.muted)
                    .lineLimit(1).minimumScaleFactor(0.85)
            }
            Spacer(minLength: 0)
            if !disabled { StatusDot(color: group.state.dot) }
        }
        .padding(.horizontal, Gap.md)
        .frame(height: Self.cardHeight)
        .background(disabled ? WorkspaceStyle.inset : .white, in: RoundedRectangle(cornerRadius: Corner.md))
        .overlay {
            RoundedRectangle(cornerRadius: Corner.md)
                .strokeBorder(group.state == .synced || disabled ? WorkspaceStyle.border : group.state.dot.opacity(0.4))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(group.tools.map(\.title).joined(separator: "、"))
        .accessibilityValue(group.state.label)
    }

    private func subtitle(_ group: ServerOverview.Group) -> String {
        switch group.state {
        case .synced: return "\(group.formats) · 已同步"
        case .pending: return "\(group.formats) · \(group.tools.count) 个待写入"
        case .drift: return "\(group.formats) · 外部有修改"
        case .unavailable: return "\(group.formats) · 无法读取"
        case .disabled: return "未启用"
        }
    }
}
