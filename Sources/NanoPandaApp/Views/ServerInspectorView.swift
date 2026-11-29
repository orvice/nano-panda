import NanoPandaCore
import SwiftUI

/// 右侧悬浮的服务检查器：状态提示、关键指标、参数摘要和 Agent 工具分布图。
struct ServerInspectorView: View {
    static let width: CGFloat = 360

    let state: AppState
    let server: MCPServer
    let overview: ServerOverview
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.lg) {
            header
            ForEach(callouts, id: \.title) { callout in calloutView(callout) }
            tiles
            summaryRows
            toolMatrix
        }
        .padding(Gap.lg)
        .frame(width: Self.width)
        .workspaceSurface(RoundedRectangle(cornerRadius: Corner.lg), shadow: .large)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("服务详情检查器")
    }

    // MARK: 标题

    private var header: some View {
        HStack(alignment: .top, spacing: Gap.md) {
            VStack(alignment: .leading, spacing: 0) {
                Text(server.id).font(WorkspaceStyle.section).lineLimit(1).truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                Text(server.displaySubtitle)
                    .font(WorkspaceStyle.monoLabel).foregroundStyle(WorkspaceStyle.muted)
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkspaceStyle.muted)
                    .frame(width: 28, height: 28)
                    .background(WorkspaceStyle.inset, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("关闭检查器")
            .accessibilityLabel("关闭检查器")
        }
    }

    // MARK: 状态提示

    private struct Callout {
        enum Tone { case info, success, warning, error }
        let tone: Tone
        let title: String
        let message: String
    }

    private var callouts: [Callout] {
        var result: [Callout] = []
        let unavailable = overview.tools(in: .unavailable)
        if !unavailable.isEmpty {
            result.append(Callout(
                tone: .error, title: "\(names(unavailable)) 配置无法读取",
                message: "请检查对应配置文件的格式和权限。读取失败的工具不会被写入。"
            ))
        }
        let pending = overview.tools(in: .pending)
        let drift = overview.tools(in: .drift)
        if !pending.isEmpty || !drift.isEmpty {
            result.append(Callout(
                tone: .warning,
                title: pending.isEmpty ? "\(names(drift)) 配置被外部修改" : "\(names(pending + drift)) 待写入更新",
                message: pending.isEmpty
                    ? "这些配置文件在上次同步后发生了变化，同步预览会列出差异，确认后才会写入。"
                    : "本地中央配置库已更新参数，点击右上角「同步变更」以安全合并至对应配置文件。"
            ))
        }
        if result.isEmpty {
            if overview.assignedCount == 0 {
                result.append(Callout(
                    tone: .info, title: "尚未分配给任何工具",
                    message: "在下方的 Agent 工具分布图中选择要启用的工具，再点击「同步变更」写入配置。"
                ))
            } else {
                result.append(Callout(
                    tone: .success, title: "已同步到 \(overview.assignedCount) 个工具",
                    message: "这些工具的配置文件与中央配置库一致。"
                ))
            }
        }
        return result
    }

    private func names(_ tools: [ToolID]) -> String {
        switch tools.count {
        case 1: return tools[0].title
        case 2: return tools[0].title + " 与 " + tools[1].title
        default: return tools[0].title + "、" + tools[1].title + " 等 \(tools.count) 个工具"
        }
    }

    private func calloutView(_ callout: Callout) -> some View {
        let palette: (fill: Color, stroke: Color, ink: Color, symbol: String) = switch callout.tone {
        case .info: (WorkspaceStyle.inset, WorkspaceStyle.border, WorkspaceStyle.secondary, "info.circle")
        case .success: (WorkspaceStyle.greenTint, WorkspaceStyle.green.opacity(0.3), WorkspaceStyle.greenInk, "checkmark.circle")
        case .warning: (WorkspaceStyle.amberTint, WorkspaceStyle.amber.opacity(0.3), WorkspaceStyle.amberInk, "exclamationmark.triangle")
        case .error: (WorkspaceStyle.redTint, WorkspaceStyle.red.opacity(0.3), WorkspaceStyle.red, "exclamationmark.octagon")
        }
        return VStack(alignment: .leading, spacing: Gap.xs) {
            Label {
                Text(callout.title).font(WorkspaceStyle.smallLabel)
            } icon: {
                Image(systemName: palette.symbol).font(.system(size: 12))
            }
            Text(callout.message).font(WorkspaceStyle.small)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(palette.ink)
        .padding(Gap.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.fill, in: RoundedRectangle(cornerRadius: Corner.md))
        .overlay { RoundedRectangle(cornerRadius: Corner.md).strokeBorder(palette.stroke) }
        .accessibilityElement(children: .combine)
    }

    // MARK: 指标

    private var tiles: some View {
        HStack(spacing: Gap.sm) {
            StatTile(label: "传输协议", value: server.transport.formatLabel)
            StatTile(label: "已启用", value: "\(overview.assignedCount)", unit: "工具")
            StatTile(label: "云端同步", value: state.cloud.status, tint: state.cloud.ink)
        }
    }

    // MARK: 参数摘要

    private var summaryRows: some View {
        let variables = server.variables
        // 凭据排在前面：最值得在检查器里一眼确认的是令牌有没有填。
        let shown = variables.sorted { lhs, rhs in
            SecretMask.isSensitiveKey(lhs.key) && !SecretMask.isSensitiveKey(rhs.key)
        }.prefix(2)
        return VStack(alignment: .leading, spacing: Gap.sm) {
            Divider().overlay(WorkspaceStyle.border)
            KeyValueRow(label: server.transport.isRemote ? "地址" : "命令", value: server.displayEndpoint)
            ForEach(Array(shown), id: \.key) { variable in
                KeyValueRow(label: variable.key, value: Self.display(variable.value))
            }
            if variables.count > shown.count {
                Button("另有 \(variables.count - shown.count) 项，在「\(ServerTab.environment.title(remote: server.transport.isRemote))」中查看") {
                    state.serverTab = .environment
                }
                .buttonStyle(.plain)
                .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.blue)
            }
            if !server.tags.isEmpty {
                KeyValueRow(label: "标签", value: server.tags.joined(separator: ", "))
            }
            KeyValueRow(label: "合并模式", value: "安全合并 · 保留注释", mono: false, tint: WorkspaceStyle.greenInk)
        }
    }

    /// 变量引用（`$NAME`）本身不是凭据，原样显示；其余一律遮罩。
    private static func display(_ value: String) -> String {
        SecretMask.isReference(value) ? value : SecretMask.masked(value)
    }

    // MARK: 工具分布图

    private var toolMatrix: some View {
        VStack(alignment: .leading, spacing: Gap.sm) {
            Divider().overlay(WorkspaceStyle.border)
            HStack {
                Text("Agent 工具分布图").font(WorkspaceStyle.smallLabel).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(overview.assignedCount) / \(overview.entries.count)")
                    .font(WorkspaceStyle.monoLabel).foregroundStyle(WorkspaceStyle.muted).monospacedDigit()
            }
            .padding(.top, Gap.xs)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Gap.xs), count: 4), spacing: Gap.xs) {
                ForEach(overview.entries) { entry in tile(entry) }
            }
            legend
        }
    }

    private func tile(_ entry: ServerOverview.ToolEntry) -> some View {
        let tone = entry.state.tile
        let assigned = entry.isEnabled
        let status = assigned == server.enabledTools.contains(entry.tool)
            ? entry.state.label : (assigned ? "待启用" : "待停用")
        return Button {
            state.toggleAssignment(server, in: entry.tool)
        } label: {
            Text(entry.tool.shortTitle)
                .font(WorkspaceStyle.monoLabel)
                .foregroundStyle(tone.ink)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, Gap.sm).padding(.horizontal, 2)
                .background(tone.fill, in: RoundedRectangle(cornerRadius: Corner.sm))
                .overlay { RoundedRectangle(cornerRadius: Corner.sm).strokeBorder(tone.stroke) }
                .contentShape(RoundedRectangle(cornerRadius: Corner.sm))
        }
        .buttonStyle(.plain)
        .disabled(!state.canEdit)
        .help("\(entry.tool.title) · \(status)。点击\(assigned ? "停用" : "启用")，同步变更后才会写入配置文件。")
        .accessibilityLabel(entry.tool.title)
        .accessibilityValue(status)
        .accessibilityHint(assigned ? "停用此工具" : "启用此工具")
    }

    private var legend: some View {
        HStack(spacing: Gap.md) {
            legendItem("已同步", WorkspaceStyle.green)
            legendItem("待写入", WorkspaceStyle.amber)
            if overview.count(.unavailable) > 0 { legendItem("无法读取", WorkspaceStyle.red) }
            legendItem("未启用", WorkspaceStyle.strongBorder)
        }
        .padding(.top, Gap.xs)
    }

    private func legendItem(_ label: String, _ color: Color) -> some View {
        HStack(spacing: Gap.xs) {
            StatusDot(color: color)
            Text(label).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
        }
    }
}
