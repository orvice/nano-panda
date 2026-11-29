import AppKit
import NanoPandaCore
import SwiftUI

/// 220pt 宽的侧栏：主导航、MCP 服务列表、常用工具和底部品牌条。
struct SidebarView: View {
    static let width: CGFloat = 220
    /// 顶部与窗口标题栏等高的区域，红绿灯悬浮在其左侧。
    static let chromeHeight: CGFloat = 52

    @Bindable var state: AppState
    let collapse: () -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            column(scrolling: false)
            column(scrolling: true)
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(WorkspaceStyle.sidebar)
        .overlay(alignment: .trailing) { Rectangle().fill(WorkspaceStyle.border).frame(width: 1) }
    }

    private func column(scrolling: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            topRow
            VStack(alignment: .leading, spacing: Gap.lg) {
                navigation
                if scrolling {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Gap.lg) {
                            servers
                            utilities
                        }
                    }
                    .scrollIndicators(.automatic)
                } else {
                    servers
                    utilities
                }
            }
            .padding(.horizontal, Gap.md)
            if !scrolling { Spacer(minLength: Gap.lg) }
            footer
        }
    }

    // MARK: 顶部

    private var topRow: some View {
        HStack(spacing: Gap.xs) {
            Spacer(minLength: 0)
            NotificationsButton(state: state)
            IconButton(symbol: "sidebar.left", label: "收起侧栏", action: collapse)
        }
        .padding(.horizontal, Gap.md)
        .frame(height: Self.chromeHeight)
        .background { WindowDragArea() }
    }

    // MARK: 主导航

    private var navigation: some View {
        VStack(alignment: .leading, spacing: Gap.xs) {
            row("概览", symbol: "house", selected: state.destination == .overview) { state.destination = .overview }
            row("工具矩阵", symbol: "square.grid.2x2", selected: state.destination == .matrix) { state.destination = .matrix }
            row("Agent 工具", symbol: "cable.connector", selected: state.destination == .tools) {
                state.destination = .tools
            } accessory: {
                Text(ToolID.allCases.count, format: .number)
                    .font(WorkspaceStyle.monoLabel).foregroundStyle(WorkspaceStyle.muted)
            }
            row("云端同步", symbol: "checkmark.icloud", selected: state.destination == .cloud, action: state.openCloud) {
                if state.cloud.isSyncing {
                    ProgressView().controlSize(.small).scaleEffect(0.55).frame(width: 8, height: 8)
                } else if state.cloud.configuration != nil || state.cloud.configurationError != nil {
                    StatusDot(color: state.cloud.tint)
                }
            }
        }
    }

    // MARK: MCP 服务

    private var servers: some View {
        VStack(alignment: .leading, spacing: Gap.xs) {
            HStack(spacing: Gap.xs) {
                Text("MCP 服务").font(WorkspaceStyle.caption).foregroundStyle(WorkspaceStyle.muted)
                    .accessibilityAddTraits(.isHeader)
                if state.serverFilter != .all {
                    Text(state.serverFilter.rawValue).font(WorkspaceStyle.caption).foregroundStyle(WorkspaceStyle.blue)
                }
                Spacer(minLength: 0)
                Menu {
                    Picker("筛选", selection: $state.serverFilter) {
                        ForEach(ServerFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button("导入配置文件…", action: state.showArchiveImport)
                    Button("导出 MCP 配置…", action: state.showArchiveExport).disabled(state.servers.isEmpty)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(WorkspaceStyle.muted)
                        .frame(width: 24, height: 20)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .fixedSize()
                .help("筛选、导入或导出 MCP")
                .accessibilityLabel("MCP 服务选项")
                .disabled(!state.canEdit)
            }
            .padding(.horizontal, Gap.sm).padding(.bottom, Gap.xs)

            ForEach(state.visibleServers) { server in serverRow(server) }

            if state.servers.isEmpty {
                Text("还没有 MCP").font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
                    .padding(.horizontal, Gap.sm).padding(.vertical, Gap.xs)
            } else if state.visibleServers.isEmpty {
                Text("没有匹配的 MCP").font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
                    .padding(.horizontal, Gap.sm).padding(.vertical, Gap.xs)
            }

            row("新建 MCP", symbol: "plus", muted: true, action: state.newServer)
                .disabled(!state.canEdit)
        }
    }

    private func serverRow(_ server: MCPServer) -> some View {
        let selected = state.destination == .server(server.id)
        let health = state.overview(for: server).health
        return row(server.id, symbol: server.symbolName, selected: selected, truncation: .middle) {
            state.destination = .server(server.id)
        } accessory: {
            if health != .idle { StatusDot(color: health.dot) }
        }
        .accessibilityValue(health.label)
        .contextMenu {
            Button("编辑参数…") { state.edit(server.id) }.disabled(!state.canEdit)
            Button("复制名称") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(server.id, forType: .string)
            }
            Divider()
            Button("删除…", role: .destructive) { state.deletionCandidate = server.id }.disabled(!state.canEdit)
        }
    }

    // MARK: 工具

    private var utilities: some View {
        VStack(alignment: .leading, spacing: Gap.xs) {
            Text("工具").font(WorkspaceStyle.caption).foregroundStyle(WorkspaceStyle.muted)
                .padding(.horizontal, Gap.sm).padding(.bottom, Gap.xs)
                .accessibilityAddTraits(.isHeader)
            row("粘贴 JSON", symbol: "doc.on.clipboard", action: state.paste).disabled(!state.canEdit)
            row("扫描导入", symbol: "dot.radiowaves.left.and.right", action: state.scan).disabled(!state.canEdit)
            row("CLI 工具", symbol: "terminal", selected: state.destination == .cli) { state.destination = .cli }
        }
    }

    // MARK: 底部

    private var footer: some View {
        VStack(spacing: Gap.md) {
            Rectangle().fill(WorkspaceStyle.border).frame(height: 1)
            HStack(spacing: Gap.sm) {
                PandaMark(size: 24, circle: true)
                Text("Nano Panda").font(WorkspaceStyle.smallLabel)
                    .help(Self.versionHelp)
                Spacer(minLength: 0)
                Image(systemName: state.backupIssue == nil ? "checkmark.shield" : "exclamationmark.shield")
                    .font(.system(size: 13))
                    .foregroundStyle(state.backupIssue == nil ? WorkspaceStyle.green : WorkspaceStyle.amber)
                    .help(state.backupIssue == nil ? "自动备份已启用：每次写入前都会备份原配置" : "无法读取备份历史")
                    .accessibilityLabel(state.backupIssue == nil ? "自动备份已启用" : "备份历史不可用")
            }
            .padding(.horizontal, Gap.xs)
        }
        .padding(.horizontal, Gap.md).padding(.bottom, Gap.md)
    }

    private static var versionHelp: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return version.map { "Nano Panda v" + $0 } ?? "Nano Panda"
    }

    // MARK: 行

    private func row<Accessory: View>(
        _ title: String, symbol: String, selected: Bool = false, muted: Bool = false,
        truncation: Text.TruncationMode = .tail, action: @escaping () -> Void,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        let tint = selected ? WorkspaceStyle.ink : muted ? WorkspaceStyle.muted : WorkspaceStyle.secondary
        return Button(action: action) {
            HStack(spacing: Gap.sm) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(selected ? WorkspaceStyle.ink : WorkspaceStyle.muted)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(title).font(WorkspaceStyle.label).lineLimit(1).truncationMode(truncation)
                Spacer(minLength: Gap.xs)
                accessory()
            }
            .foregroundStyle(tint)
            .padding(.horizontal, Gap.sm)
            .frame(height: 28)
            .hoverHighlight(selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func row(
        _ title: String, symbol: String, selected: Bool = false, muted: Bool = false, action: @escaping () -> Void
    ) -> some View {
        row(title, symbol: symbol, selected: selected, muted: muted, action: action) { EmptyView() }
    }
}
