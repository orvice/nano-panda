import NanoPandaCore
import SwiftUI

struct MainSplitView: View {
    @Bindable var state: AppState
    @AppStorage("sidebarExpanded") private var sidebarExpanded = true
    @AppStorage("inspectorVisible") private var inspectorVisible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            if sidebarExpanded {
                SidebarView(state: state, collapse: toggleSidebar)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            VStack(spacing: 0) {
                WorkspaceHeader(state: state, sidebarExpanded: $sidebarExpanded, inspectorVisible: $inspectorVisible)
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(Color.white)
        .background { WindowChromeAligner(height: SidebarView.chromeHeight) }
        .foregroundStyle(WorkspaceStyle.ink)
        .font(WorkspaceStyle.body)
        .tint(WorkspaceStyle.blue)
        .preferredColorScheme(.light)
        .onChange(of: state.destination) { old, new in state.destinationDidChange(from: old, to: new) }
        .sheet(item: $state.sheet, onDismiss: state.presentDeferredCloudConflict) { sheet in
            switch sheet {
            case .new: ServerEditorView(state: state, server: nil).frame(width: 720, height: 680)
            case .edit:
                if let id = state.editingServerID, let server = state.servers.first(where: { $0.id == id }) {
                    ServerEditorView(state: state, server: server).frame(width: 720, height: 680)
                }
            case .paste: PasteSheet(state: state)
            case .scan:
                if let discovery = state.discovery { ImportWizardSheet(state: state, discovery: discovery) }
            case .sync: SyncPreviewSheet(state: state, initialPlan: state.preview(.managed))
            case .path: ToolPathSheet(state: state, tool: state.editingTool)
            case .restore:
                if let preview = state.restorePlan { RestoreSheet(state: state, preview: preview) }
            case .inspect: ToolInspectSheet(state: state, tool: state.editingTool)
            case .importArchive: ArchiveImportSheet(state: state)
            case .exportArchive: ArchiveExportSheet(state: state)
            case .cloudConflicts:
                if let preview = state.cloud.conflict {
                    CloudConflictSheet(state: state, preview: preview).id(state.cloud.conflictVersion)
                }
            case .cloudRestore:
                if let preview = state.cloud.restorePreview {
                    CloudSnapshotRestoreSheet(state: state, preview: preview)
                }
            case .cloudCreateSnapshot: CloudSnapshotCreateSheet(state: state)
            case .profileEditor: ProfileEditorSheet(state: state, profile: state.editingProfile)
            case .environmentEditor: EnvironmentEditorSheet(state: state, environment: state.editingEnvironment)
            case .environmentPreview:
                if let environment = state.operationEnvironment {
                    EnvironmentPreviewSheet(state: state, environment: environment)
                }
            case .environmentRestore:
                if let environment = state.operationEnvironment, let snapshot = state.selectedBackup {
                    EnvironmentRestoreSheet(state: state, environment: environment, snapshot: snapshot)
                }
            case .environmentReconcile:
                if let environment = state.operationEnvironment {
                    EnvironmentReconciliationSheet(state: state, environment: environment)
                }
            }
        }
        .confirmationDialog(
            "删除「\(state.deletionCandidate ?? "")」？",
            isPresented: Binding(get: { state.deletionCandidate != nil }, set: { if !$0 { state.deletionCandidate = nil } }),
            titleVisibility: .visible, presenting: state.deletionCandidate
        ) { id in
            Button("删除 MCP", role: .destructive) { state.delete(id) }
        } message: { _ in
            Text("将从目录和引用它的 Profile 中移除。各环境的文件变更可在下次应用前预览。")
        }
        .alert("操作未完成", isPresented: Binding(
            get: { state.failure != nil }, set: { if !$0 { state.failure = nil } }
        )) {
            Button("好") { state.failure = nil }
        } message: {
            Text(state.failure ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state.destination {
        case .matrix: ToolMatrixView(state: state)
        case .tools: ToolSettingsView(state: state)
        case .profiles: ProfilesView(state: state)
        case .environments: EnvironmentsView(state: state)
        case .cli: CLIToolsView(home: state.engine.home, query: state.cliSearch)
        case .cloud: CloudSyncView(state: state)
        case let .server(id):
            if let server = state.servers.first(where: { $0.id == id }) {
                ServerWorkspaceView(state: state, server: server, inspectorVisible: $inspectorVisible)
            } else {
                CatalogView(state: state)
            }
        case .overview, nil:
            CatalogView(state: state)
        }
    }

    private func toggleSidebar() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            sidebarExpanded.toggle()
        }
    }
}
