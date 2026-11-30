import Foundation
import NanoPandaCore
import Observation

enum Destination: Hashable {
    case overview, server(String), profiles, environments, matrix, tools, cli, cloud
}

enum ActiveSheet: String, Identifiable {
    case new, edit, paste, scan, sync, path, restore, inspect, importArchive, exportArchive
    case profileEditor, environmentEditor, environmentPreview, environmentRestore, environmentReconcile
    case cloudConflicts, cloudRestore, cloudCreateSnapshot
    var id: Self { self }
}

/// 服务工作区底部胶囊栏的分页。
enum ServerTab: String, CaseIterable, Identifiable {
    case overview, environment, source, audit
    var id: Self { self }

    func title(remote: Bool) -> String {
        switch self {
        case .overview: return "概览"
        case .environment: return remote ? "请求头" : "环境变量"
        case .source: return "JSON 源码"
        case .audit: return "安全审计"
        }
    }
}

enum ServerFilter: String, CaseIterable, Identifiable {
    case all = "全部", stdio = "Stdio", remote = "远程"
    var id: Self { self }
}

@MainActor @Observable
final class AppState {
    let engine: SyncEngine
    let cloud: CloudWorkspaceState
    private(set) var registry = Registry()
    private(set) var plan: SyncPlan
    private(set) var snapshots: [BackupSnapshot] = []
    private(set) var canEdit = false
    var destination: Destination? = .overview
    var serverTab = ServerTab.overview
    var serverFilter = ServerFilter.all
    var sheet: ActiveSheet?
    var discovery: DiscoveryResult?
    var restorePlan: RestorePlan?
    var editingTool: ToolID = .claudeCode
    var editingServerID: String?
    var deletionCandidate: String?
    var failure: String?
    var backupIssue: String?
    var matrixEdits: [ToolAssignment: Bool] = [:]
    var search = ""
    var cliSearch = ""
    var searchRequest = 0
    var previewRegistry: Registry?
    var selectedProfileID: UUID?
    var selectedEnvironmentID: UUID?
    var editingProfile: MCPProfile?
    var editingEnvironment: MCPEnvironment?
    var operationEnvironment: MCPEnvironment?
    var selectedBackup: BackupSnapshot?
    var environmentResults: [UUID: EnvironmentSyncResult] = [:]
    var environmentHistoryRevision = 0
    var environmentsAwaitingReconciliation: Set<UUID> = []
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    @ObservationIgnored private var deferredCloudConflict = false
    @ObservationIgnored private var backStack: [Destination] = []
    @ObservationIgnored private var forwardStack: [Destination] = []
    @ObservationIgnored private var isTraversingHistory = false

    init(engine: SyncEngine = SyncEngine()) {
        self.engine = engine
        cloud = CloudWorkspaceState(store: engine.store)
        plan = engine.preview(Registry())
        cloud.reloadRegistry = { [weak self] in try self?.reloadCloudRegistry() }
        cloud.presentConflicts = { [weak self] in self?.presentCloudConflicts() }
        do {
            registry = try engine.store.load()
            canEdit = true
            refresh()
        } catch {
            failure = "无法读取中央配置库。\n" + error.localizedDescription
        }
    }

    var servers: [MCPServer] { registry.servers.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending } }

    func refresh() {
        guard canEdit else { return }
        do {
            snapshots = try engine.backups()
            try refreshReconciliation()
            backupIssue = nil
        } catch {
            backupIssue = error.localizedDescription
        }
    }

    func openCloud() { destination = .cloud }

    func syncCloudNow() {
        guard cloud.canSync, canEdit else { return }
        if cloud.conflict != nil {
            presentCloudConflicts()
        } else {
            Task { await cloud.synchronize() }
        }
    }

    func presentCloudConflicts() {
        guard cloud.conflict != nil else { return }
        if sheet == nil {
            deferredCloudConflict = false
            sheet = .cloudConflicts
        } else if sheet != .cloudConflicts {
            deferredCloudConflict = true
        }
    }

    func presentDeferredCloudConflict() {
        guard deferredCloudConflict else { return }
        deferredCloudConflict = false
        presentCloudConflicts()
    }

    func newServer() { if canEdit { sheet = .new } }
    func paste() { if canEdit { sheet = .paste } }
    func showArchiveImport() { if canEdit { sheet = .importArchive } }
    func showArchiveExport() { if canEdit && !servers.isEmpty { sheet = .exportArchive } }

    func importArchive(_ entries: [MCPServer], conflicts: MCPArchive.ConflictPolicy) throws {
        let existing = Set(registry.servers.map(\.id))
        let updated = try MCPArchive.merging(entries, into: registry, conflicts: conflicts)
        if updated != registry { try save(updated) }
        if let first = entries.first(where: { !existing.contains($0.id) || conflicts == .replace }) {
            destination = .server(first.id)
        }
        sheet = nil
    }

    func validateArchiveDestination(_ url: URL) throws {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
        let registryPath = engine.store.directory.path.lowercased()
        let localTargets = registry.environments.filter { $0.target == .local }
        let pathSets = [Registry()] + localTargets.map { environment in
            var paths = Registry()
            paths.customPaths = environment.customPaths
            return paths
        }
        let toolPaths = pathSets.flatMap { paths in
            ToolID.allCases.map {
                engine.path(for: $0, in: paths).standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
            }
        }
        guard path != registryPath, !path.hasPrefix(registryPath + "/"), !toolPaths.contains(path) else {
            throw PandaError.invalid("请选择 Nano Panda 配置目录和 Agent 配置文件之外的导出位置。")
        }
    }

    func scan() {
        guard canEdit else { return }
        discovery = engine.discover(discoveryRegistry)
        sheet = .scan
    }

    private var discoveryRegistry: Registry {
        var source = registry
        let local = registry.environments.first { $0.id == MCPEnvironment.localID && $0.target == .local } ??
            registry.environments.first { $0.target == .local }
        source.customPaths = local?.customPaths ?? [:]
        source.receipts = [:]
        return source
    }

    func focusSearch() {
        // 搜索结果显示在侧栏的服务列表中，侧栏被收起时需要先展开。
        if destination != .cli { UserDefaults.standard.set(true, forKey: "sidebarExpanded") }
        searchRequest += 1
    }

    var visibleServers: [MCPServer] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return servers.filter { server in
            (serverFilter == .all || server.transport.isRemote == (serverFilter == .remote)) &&
                (query.isEmpty || server.id.localizedCaseInsensitiveContains(query) ||
                 server.tags.contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }

    func edit(_ id: String) {
        guard canEdit else { return }
        editingServerID = id
        sheet = .edit
    }

    // MARK: 导航历史

    /// 由视图在 `destination` 变化时调用，记录后退与前进栈。
    func destinationDidChange(from old: Destination?, to new: Destination?) {
        if isTraversingHistory {
            isTraversingHistory = false
            return
        }
        guard let old, old != new else { return }
        backStack.append(old)
        if backStack.count > 50 { backStack.removeFirst() }
        forwardStack.removeAll()
        updateHistoryFlags()
    }

    func goBack() { traverseHistory(backward: true) }
    func goForward() { traverseHistory(backward: false) }

    private func traverseHistory(backward: Bool) {
        while let target = backward ? backStack.popLast() : forwardStack.popLast() {
            if case let .server(id) = target, !registry.servers.contains(where: { $0.id == id }) { continue }
            if let current = destination {
                if backward { forwardStack.append(current) } else { backStack.append(current) }
            }
            isTraversingHistory = target != destination
            destination = target
            break
        }
        updateHistoryFlags()
    }

    private func updateHistoryFlags() {
        canGoBack = !backStack.isEmpty
        canGoForward = !forwardStack.isEmpty
    }

    // MARK: 逐工具的分配状态

    /// 暂存的分配修改尚未写入任何文件，因此一律视为待写入。
    func assignmentState(_ server: MCPServer, in tool: ToolID) -> AssignmentState {
        if matrixEdits[ToolAssignment(serverID: server.id, tool: tool)] != nil { return .pending }
        return plan.state(of: server, in: tool)
    }

    func overview(for server: MCPServer) -> ServerOverview {
        ServerOverview(server: server, entries: ToolID.workspaceOrder.map {
            ServerOverview.ToolEntry(tool: $0, state: assignmentState(server, in: $0), isEnabled: enabled(server, in: $0))
        })
    }

    func toggleAssignment(_ server: MCPServer, in tool: ToolID) {
        guard canEdit else { return }
        stage(server, in: tool, enabled: !enabled(server, in: tool))
    }

    func inspect(_ tool: ToolID) {
        editingTool = tool
        plan = engine.preview(registry)
        refresh()
        sheet = .inspect
    }

    var pendingTools: [ToolID] {
        let planned = Set(plan.tools.filter { $0.hasChanges || $0.status == .drift || $0.status == .pending }.map(\.tool))
        let affected = planned.union(matrixEdits.keys.map(\.tool))
        return ToolID.workspaceOrder.filter(affected.contains)
    }

    func preview() {
        guard canEdit else { return }
        plan = engine.preview(registry)
        refresh()
        if matrixEdits.isEmpty {
            previewRegistry = nil
        } else {
            var draft = registry
            for (assignment, enabled) in matrixEdits { draft.set(assignment, enabled: enabled) }
            previewRegistry = draft
        }
        sheet = .sync
    }

    func preview(_ mode: SyncMode) -> SyncPlan {
        if let draft = previewRegistry {
            return engine.preview(draft, mode: mode, replacing: registry)
        }
        return mode == .managed ? plan : engine.preview(registry, mode: mode)
    }

    func enabled(_ server: MCPServer, in tool: ToolID) -> Bool {
        matrixEdits[ToolAssignment(serverID: server.id, tool: tool)] ?? server.enabledTools.contains(tool)
    }

    func stage(_ server: MCPServer, in tool: ToolID, enabled: Bool) {
        let assignment = ToolAssignment(serverID: server.id, tool: tool)
        matrixEdits[assignment] = enabled == server.enabledTools.contains(tool) ? nil : enabled
    }

    func hasPendingChanges(_ server: MCPServer) -> Bool {
        matrixEdits.keys.contains { $0.serverID == server.id } ||
            plan.tools.contains { $0.changedIDs.contains(server.id) || ($0.status == .drift && $0.configuredIDs.contains(server.id)) }
    }

    func apply(_ preview: SyncPlan) throws {
        let previous = registry.servers
        registry = try engine.apply(preview)
        if previewRegistry != nil { matrixEdits.removeAll() }
        previewRegistry = nil
        sheet = nil
        refresh()
        if registry.servers != previous { cloud.registryDidChange() }
    }

    func restore(_ preview: RestorePlan) throws {
        let previous = registry.servers
        registry = try engine.restore(preview)
        sheet = nil
        refresh()
        if registry.servers != previous { cloud.registryDidChange() }
    }

    func startRestore(_ snapshot: BackupSnapshot) {
        perform {
            restorePlan = try engine.previewRestore(snapshot)
            sheet = .restore
        }
    }

    func choosePath(_ tool: ToolID) {
        editingTool = tool
        sheet = .path
    }

    func savePath(_ input: String, for tool: ToolID) throws {
        var updated = registry
        let path = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty {
            updated.customPaths.removeValue(forKey: tool)
        } else {
            guard path.hasPrefix("/") || path.hasPrefix("~/") else {
                throw PandaError.invalid("请输入绝对路径或以 ~/ 开头的路径。")
            }
            updated.customPaths[tool] = path
        }
        try save(updated)
        sheet = nil
    }

    func saveServer(_ server: MCPServer, replacing original: String?) throws {
        var updated = registry
        if server.id != original && updated.servers.contains(where: { $0.id == server.id }) {
            throw PandaError.invalid("中央配置库已存在「\(server.id)」。")
        }
        if let original, !updated.servers.contains(where: { $0.id == original }) {
            throw PandaError.stale("MCP 已删除。请重新打开目录。")
        }
        try updated.upsertServer(server, replacing: original)
        try save(updated)
        sheet = nil
        destination = .server(server.id)
    }

    func savePasted(_ entries: [MCPServer], replacingExisting: Bool) throws {
        var updated = registry
        for var entry in entries {
            if let index = updated.servers.firstIndex(where: { $0.id == entry.id }) {
                guard replacingExisting else {
                    throw PandaError.invalid("中央配置库已存在「\(entry.id)」，请确认是否替换其传输配置。")
                }
                entry.enabledTools = updated.servers[index].enabledTools
                entry.tags = updated.servers[index].tags
                entry.notes = updated.servers[index].notes
                entry.perToolOverrides = updated.servers[index].perToolOverrides.merging(entry.perToolOverrides) { _, latest in latest }
                updated.servers[index] = entry
            } else {
                entry.enabledTools = []
                updated.servers.append(entry)
            }
        }
        try save(updated)
        sheet = nil
        if let first = entries.first { destination = .server(first.id) }
    }

    func importDiscovery(_ discovery: DiscoveryResult, choices: [String: ImportChoice], profileID: UUID?) throws {
        let imported = try discovery.importing(choices, into: discoveryRegistry)
        var updated = registry
        let original = Dictionary(uniqueKeysWithValues: registry.servers.map { ($0.id, $0) })
        updated.servers = imported.servers.map { entry in
            var server = entry
            server.enabledTools = original[server.id]?.enabledTools ?? []
            return server
        }
        if let profileID {
            guard let index = updated.profiles.firstIndex(where: { $0.id == profileID }) else {
                throw PandaError.stale("所选 Profile 已删除。请选择其他 Profile。")
            }
            let existing = Set(registry.servers.map(\.id))
            let selected = discovery.groups.filter { group in
                choices[group.id] != .skip && (choices[group.id] != .separate || group.existing == nil)
            }.map(\.id)
            updated.profiles[index].serverIDs.formUnion(selected)
            updated.profiles[index].serverIDs.formUnion(updated.servers.map(\.id).filter { !existing.contains($0) })
        }
        try save(updated)
        sheet = nil
    }

    func delete(_ id: String) {
        perform {
            var updated = registry
            updated.removeServer(id: id)
            try save(updated)
            destination = .overview
            if sheet == .edit { sheet = nil }
        }
    }

    func save(_ updated: Registry) throws {
        guard canEdit else { throw PandaError.invalid("中央配置库无法编辑。") }
        try engine.store.save(updated, replacing: registry)
        let sharedChanged = updated.servers != registry.servers || updated.profiles != registry.profiles
        updateRegistry(updated)
        if sharedChanged { cloud.registryDidChange() }
    }

    private func reloadCloudRegistry() throws {
        let updated = try engine.store.load()
        guard updated != registry || !canEdit else { return }
        canEdit = true
        updateRegistry(updated)
        if case let .server(id) = destination, !updated.servers.contains(where: { $0.id == id }) {
            destination = .overview
        }
    }

    private func updateRegistry(_ updated: Registry) {
        registry = updated
        matrixEdits = matrixEdits.filter { assignment, enabled in
            updated.servers.contains { $0.id == assignment.serverID && $0.enabledTools.contains(assignment.tool) != enabled }
        }
        refresh()
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() }
        catch { failure = error.localizedDescription }
    }
}
