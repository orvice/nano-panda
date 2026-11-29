import NanoPandaCore
import SwiftUI

/// 52pt 高的面包屑头部：前进后退、当前位置、搜索与「同步变更」。
struct WorkspaceHeader: View {
    /// 侧栏收起后，红绿灯会悬浮在头部左端，需要让出这段宽度。
    static let trafficLightInset: CGFloat = 84

    @Bindable var state: AppState
    @Binding var sidebarExpanded: Bool
    @Binding var inspectorVisible: Bool
    @FocusState private var searching: Bool

    var body: some View {
        HStack(spacing: Gap.lg) {
            HStack(spacing: Gap.md) {
                if !sidebarExpanded {
                    HStack(spacing: Gap.xs) {
                        IconButton(symbol: "sidebar.left", label: "展开侧栏") { sidebarExpanded = true }
                        NotificationsButton(state: state, ring: .white)
                    }
                }
                HStack(spacing: Gap.xs) {
                    IconButton(symbol: "chevron.left", label: "后退", action: state.goBack)
                        .disabled(!state.canGoBack)
                    IconButton(symbol: "chevron.right", label: "前进", action: state.goForward)
                        .disabled(!state.canGoForward)
                }
                breadcrumb
            }
            Spacer(minLength: Gap.md)
            HStack(spacing: Gap.sm) {
                searchField
                syncButton
                if showsInspectorToggle {
                    IconButton(
                        symbol: "sidebar.right", label: inspectorVisible ? "隐藏检查器" : "显示检查器", active: inspectorVisible
                    ) { inspectorVisible.toggle() }
                }
            }
        }
        .padding(.leading, sidebarExpanded ? Gap.xl : Self.trafficLightInset)
        .padding(.trailing, Gap.xl)
        .frame(height: SidebarView.chromeHeight)
        .background { WindowDragArea() }
        .onChange(of: state.searchRequest) { _, _ in searching = true }
    }

    private var showsInspectorToggle: Bool {
        if case .server = state.destination { return true }
        return false
    }

    // MARK: 面包屑

    private var breadcrumb: some View {
        let crumb = self.crumb
        return HStack(spacing: Gap.sm) {
            Text(crumb.title).font(WorkspaceStyle.title).lineLimit(1)
            if let dot = crumb.dot { StatusDot(color: dot) }
            if !crumb.detail.isEmpty {
                Text(crumb.detail).font(WorkspaceStyle.body).foregroundStyle(WorkspaceStyle.muted).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var crumb: (title: String, dot: Color?, detail: String) {
        switch state.destination {
        case let .server(id):
            guard let server = state.servers.first(where: { $0.id == id }) else { return ("MCP 服务", nil, "") }
            let overview = state.overview(for: server)
            var parts = [server.transport.formatLabel, "全局配置"]
            if let written = state.lastWrite(of: overview) {
                parts.append(RelativeTime.text(for: written) + "写入")
            } else {
                parts.append(overview.assignedCount == 0 ? "尚未分配工具" : "尚未同步")
            }
            return (server.id, overview.health == .idle ? nil : overview.health.dot, parts.joined(separator: " · "))
        case .matrix:
            return ("工具矩阵", nil, "按工具启用或停用 MCP")
        case .tools:
            return ("Agent 工具", nil, "\(ToolID.allCases.count) 款工具的配置文件与安装状态")
        case .cli:
            return ("CLI 工具", nil, "本机开发命令行工具")
        case .cloud:
            return ("云端同步", state.cloud.tint, state.cloud.status)
        case .overview, nil:
            let pending = state.pendingTools.count
            return ("概览", nil, "\(state.servers.count) 个 MCP" + (pending > 0 ? " · \(pending) 个工具待同步" : ""))
        }
    }

    // MARK: 搜索

    private var query: Binding<String> {
        state.destination == .cli ? $state.cliSearch : $state.search
    }

    private var searchField: some View {
        HStack(spacing: Gap.sm) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(WorkspaceStyle.muted)
                .accessibilityHidden(true)
            TextField(state.destination == .cli ? "搜索 CLI 工具" : "搜索服务…", text: query)
                .textFieldStyle(.plain)
                .font(WorkspaceStyle.small)
                .focused($searching)
            if query.wrappedValue.isEmpty {
                Text("⌘K").font(WorkspaceStyle.monoLabel).foregroundStyle(WorkspaceStyle.muted)
                    .accessibilityHidden(true)
            } else {
                Button("清除搜索", systemImage: "xmark.circle.fill") { query.wrappedValue = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(WorkspaceStyle.muted)
            }
        }
        .padding(.horizontal, Gap.sm + 2)
        .frame(width: 200, height: 32)
        .background(searching ? .white : WorkspaceStyle.inset, in: RoundedRectangle(cornerRadius: Corner.sm))
        .overlay {
            RoundedRectangle(cornerRadius: Corner.sm)
                .strokeBorder(searching ? WorkspaceStyle.blue : WorkspaceStyle.border, lineWidth: searching ? 1.5 : 1)
        }
    }

    // MARK: 同步

    private var syncButton: some View {
        Button(action: state.preview) {
            HStack(spacing: Gap.xs + 2) {
                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 12, weight: .semibold))
                Text("同步变更")
                if !state.pendingTools.isEmpty {
                    Text(state.pendingTools.count, format: .number)
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(WorkspaceStyle.blue)
                        .frame(minWidth: 16, minHeight: 16)
                        .padding(.horizontal, 2)
                        .background(.white, in: Capsule())
                }
            }
        }
        .buttonStyle(WorkspaceButton(kind: .primary))
        .disabled(!state.canEdit)
        .help(state.pendingTools.isEmpty ? "预览并写入同步变更" : "\(state.pendingTools.count) 个工具有待写入的变更")
    }
}
