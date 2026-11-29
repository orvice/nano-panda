import NanoPandaCore
import SwiftUI

/// 单个 MCP 的工作区：中间是随标签页切换的画布，右侧是悬浮的检查器。
struct ServerWorkspaceView: View {
    /// 给检查器卡片的阴影留出的边距，避免被滚动区域裁掉。
    private static let shadowRoom: CGFloat = 12

    @Bindable var state: AppState
    let server: MCPServer
    @Binding var inspectorVisible: Bool
    @State private var audit: ServerAudit?

    private var overview: ServerOverview { state.overview(for: server) }

    var body: some View {
        HStack(alignment: .top, spacing: Self.shadowRoom) {
            canvas
            if inspectorVisible {
                ScrollView {
                    ServerInspectorView(state: state, server: server, overview: overview) {
                        inspectorVisible = false
                    }
                    .padding(Self.shadowRoom)
                    .padding(.bottom, Gap.md)
                }
                .frame(width: ServerInspectorView.width + Self.shadowRoom * 2)
                .scrollIndicators(.hidden)
            }
        }
        .padding(.leading, Gap.xl)
        .padding(.trailing, inspectorVisible ? Gap.xl - Self.shadowRoom : Gap.xl)
        .task(id: server) { await runAudit() }
    }

    // MARK: 画布

    private var canvas: some View {
        ScrollView {
            VStack(spacing: Gap.lg) {
                switch state.serverTab {
                case .overview: ServerOverviewTab(state: state, server: server, overview: overview)
                case .environment: EnvironmentCard(state: state, server: server)
                case .source: SourceCard(state: state, server: server, overview: overview)
                case .audit: AuditCard(server: server, audit: audit) { state.edit(server.id) }
                }
            }
            .id(server.id)
            .frame(maxWidth: 880)
            .frame(maxWidth: .infinity)
            // 概览页的拓扑图自带上边距；其余标签页的卡片不要紧贴头部。
            .padding(.top, state.serverTab == .overview ? 0 : Gap.lg)
            .padding(.bottom, Gap.lg)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PillTabs(
                options: ServerTab.allCases, selection: $state.serverTab,
                title: { $0.title(remote: server.transport.isRemote) },
                flagged: { $0 == .audit && (audit?.warningCount ?? 0) > 0 }
            )
            .padding(.top, Gap.sm).padding(.bottom, Gap.lg)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: 审计

    private func runAudit() async {
        let server = server
        let home = state.engine.home
        audit = nil
        audit = await Task.detached(priority: .utility) {
            let lookup = CLIExecutableLookup(home: home)
            return ServerAudit(server, executableExists: lookup.canLaunch)
        }.value
    }
}
