import Foundation

public struct EnvironmentConflict: Hashable, Identifiable, Sendable {
    public enum Kind: String, Sendable {
        case overwrite, remove
    }

    public let tool: ToolID
    public let serverID: String
    public let kind: Kind
    public var id: Self { self }

    fileprivate let environmentID: UUID
    fileprivate let profileID: UUID
    fileprivate let sshTarget: String?
    fileprivate let connectionID: String?
    fileprivate let path: String
    fileprivate let beforePermissions: Int?
    fileprivate let beforeDigest: String?
    fileprivate let proposedDigest: String?
}

public struct EnvironmentToolChange: Identifiable, Sendable {
    public let tool: ToolID
    public let path: String
    public let status: SyncStatus
    public let diff: String
    public let removedIDs: [String]
    public let conflicts: [EnvironmentConflict]
    public let warnings: [String]
    public let error: String?
    public let requiresReconciliation: Bool
    public var id: ToolID { tool }
    public var hasChanges: Bool { mutation.map { $0.before != $0.after } ?? false }
    public var createsFile: Bool { mutation.map { $0.before.data == nil && $0.after.data != nil } ?? false }

    fileprivate let mutation: EnvironmentMutation?
}

public struct EnvironmentSyncPlan: Sendable {
    public let environment: MCPEnvironment
    public let profile: MCPProfile
    public let tools: [EnvironmentToolChange]
    public var changeCount: Int { tools.filter(\.hasChanges).count }
    public var canApply: Bool {
        tools.allSatisfy { $0.error == nil } && tools.contains { $0.mutation?.needsCommit == true }
    }

    fileprivate let selection: EnvironmentSelection
}

public enum EnvironmentToolStatus: String, Equatable, Sendable {
    case unchanged, applied, failed, rolledBack, notAttempted, unknown
}

public struct EnvironmentToolResult: Identifiable, Sendable {
    public let id: String
    public let tool: ToolID
    public let path: String
    public let status: EnvironmentToolStatus
    public let error: String?
}

public struct EnvironmentSyncResult: Sendable {
    public let tools: [EnvironmentToolResult]
    public let error: String?
    public var succeeded: Bool { tools.allSatisfy { $0.status == .applied || $0.status == .unchanged } }

    fileprivate init(tools: [EnvironmentToolResult], error: String? = nil) {
        self.tools = tools
        self.error = error
    }
}

public struct EnvironmentRestorePlan: Sendable {
    public let snapshot: BackupSnapshot
    public let diff: String
    public var hasChanges: Bool { mutation.before != mutation.after }

    fileprivate let mutation: EnvironmentMutation
}

struct EnvironmentFileIdentity: Codable, Equatable, Sendable {
    let environmentID: UUID
    let target: EnvironmentTarget
    let tool: ToolID
    let path: String
    let connectionID: String?
    let collisionPath: String

    func sameDestination(as other: Self) -> Bool {
        guard collisionPath == other.collisionPath else { return false }
        if let connectionID, let otherConnectionID = other.connectionID { return connectionID == otherConnectionID }
        return target == other.target && connectionID == other.connectionID
    }

    func sameReceiptScope(as other: Self) -> Bool {
        environmentID == other.environmentID && tool == other.tool && target == other.target && sameDestination(as: other)
    }
}

struct EnvironmentReceipt: Codable, Equatable, Sendable {
    let identity: EnvironmentFileIdentity
    let digest: String?
    let entries: [String: ConfigValue]
}

private struct EnvironmentSelection: Equatable, Sendable {
    let environment: MCPEnvironment
    let profile: MCPProfile
    let servers: [MCPServer]

    init(_ registry: Registry, environmentID: UUID) throws {
        guard let environment = registry.environments.first(where: { $0.id == environmentID }),
              let profile = registry.profiles.first(where: { $0.id == environment.profileID }) else {
            throw PandaError.invalid("请为环境绑定一个有效的 Profile。")
        }
        self.environment = environment
        self.profile = profile
        servers = registry.servers.filter { profile.serverIDs.contains($0.id) }.sorted { $0.id < $1.id }
    }
}

private struct EnvironmentMutation: Sendable {
    let identity: EnvironmentFileIdentity
    let before: EnvironmentFileSnapshot
    let after: EnvironmentFileSnapshot
    let previous: EnvironmentReceipt?
    let receipt: EnvironmentReceipt?
    var needsCommit: Bool { before != after || previous != receipt }
}

private struct EnvironmentSyncState: Codable {
    var receipts: [EnvironmentReceipt] = []
    var pending: [PendingEnvironmentWrite] = []

    func receipt(for identity: EnvironmentFileIdentity) -> EnvironmentReceipt? {
        receipts.first { $0.identity.sameReceiptScope(as: identity) }
    }

    mutating func record(_ receipt: EnvironmentReceipt?, for identity: EnvironmentFileIdentity) {
        receipts.removeAll { $0.identity.sameReceiptScope(as: identity) }
        if let receipt { receipts.append(receipt) }
    }
}

private struct PendingEnvironmentWrite: Codable {
    struct FileStamp: Codable, Equatable {
        let digest: String?
        let permissions: Int?

        init(_ snapshot: EnvironmentFileSnapshot) {
            digest = SyncEngine.digest(snapshot.data)
            permissions = snapshot.permissions
        }
    }

    let identity: EnvironmentFileIdentity
    let before: FileStamp
    let after: FileStamp
    let receipt: EnvironmentReceipt?

    init(_ change: EnvironmentMutation) {
        identity = change.identity
        before = FileStamp(change.before)
        after = FileStamp(change.after)
        receipt = change.receipt
    }
}

extension SyncEngine {
    public func preview(_ registry: Registry, environmentID: UUID,
                        confirmedConflicts: Set<EnvironmentConflict> = []) throws -> EnvironmentSyncPlan {
        let selection = try EnvironmentSelection(registry, environmentID: environmentID)
        let access = try fileAccess(selection.environment.target)
        let state = try store.environmentSyncState()
        let paths = try environmentPaths(selection.environment, using: access)
        let tools = ToolID.allCases.filter(selection.environment.enabledTools.contains).map { tool in
            let identity = try? paths[tool]?.get()
            do {
                guard let path = try paths[tool]?.get() else { throw missingPath(tool) }
                try requireReconciled(path, in: state)
                return try previewTool(path, access: access, selection: selection,
                                       previous: state.receipt(for: path), confirmed: confirmedConflicts)
            } catch {
                return EnvironmentToolChange(tool: tool, path: identity?.path ?? pathInput(tool, in: selection.environment),
                                             status: .unavailable, diff: "", removedIDs: [], conflicts: [],
                                             warnings: [], error: error.localizedDescription,
                                             requiresReconciliation: identity.map { needsReconciliation($0, in: state) } ?? false,
                                             mutation: nil)
            }
        }
        return EnvironmentSyncPlan(environment: selection.environment, profile: selection.profile,
                                   tools: tools, selection: selection)
    }

    @discardableResult
    public func apply(_ plan: EnvironmentSyncPlan) throws -> EnvironmentSyncResult {
        guard plan.canApply else { throw PandaError.invalid("没有可应用的配置变更。") }
        return try store.locked {
            let environment = plan.environment
            let registry = try store.load()
            guard let current = try? EnvironmentSelection(registry, environmentID: environment.id),
                  current == plan.selection else { throw staleEnvironmentPreview() }
            let access = try fileAccess(environment.target)
            let paths = try environmentPaths(environment, using: access)
            let state = try store.environmentSyncState()
            let inspected = plan.tools.compactMap(\.mutation)
            for change in inspected {
                let identity = change.identity
                try requireReconciled(identity, in: state)
                guard try paths[identity.tool]?.get() == identity,
                      try access.read(identity.path) == change.before,
                      state.receipt(for: identity) == change.previous else {
                    throw staleEnvironmentPreview()
                }
            }
            return try commitEnvironment(inspected, using: access, state: state, trigger: .sync)
        }
    }

    public func backups(environmentID: UUID) throws -> [BackupSnapshot] {
        try allBackups().filter { $0.environmentID == environmentID }
    }

    public func hasPendingReconciliation(environmentID: UUID) throws -> Bool {
        try store.pendingEnvironmentIDs().contains(environmentID)
    }

    public func previewRestore(_ snapshot: BackupSnapshot, environmentID: UUID) throws -> EnvironmentRestorePlan {
        let identity = try restoreIdentity(snapshot, environmentID: environmentID)
        let access = try fileAccess(identity.target)
        try validateRestorePath(identity, using: access)
        let state = try store.environmentSyncState()
        try requireReconciled(identity, in: state)
        let before = try access.read(identity.path)
        let after = try EnvironmentFileSnapshot(data: snapshotContents(snapshot), permissions: snapshot.permissions)
        let previous = state.receipt(for: identity)
        return EnvironmentRestorePlan(
            snapshot: snapshot,
            diff: UnifiedDiff.make(before: restoreText(before.data), after: restoreText(after.data),
                                   path: identity.path, existed: before.data != nil, exists: after.data != nil),
            mutation: EnvironmentMutation(identity: identity, before: before, after: after,
                                          previous: previous, receipt: before == after ? previous : snapshot.environmentReceipt)
        )
    }

    @discardableResult
    public func restore(_ plan: EnvironmentRestorePlan) throws -> EnvironmentSyncResult {
        try store.locked {
            let change = plan.mutation
            let identity = try restoreIdentity(plan.snapshot, environmentID: change.identity.environmentID)
            let access = try fileAccess(identity.target)
            try validateRestorePath(identity, using: access)
            let state = try store.environmentSyncState()
            try requireReconciled(identity, in: state)
            guard try access.read(identity.path) == change.before,
                  try snapshotContents(plan.snapshot) == change.after.data,
                  state.receipt(for: identity) == change.previous else {
                throw PandaError.stale("配置或备份已更改，请重新预览恢复。")
            }
            return try commitEnvironment([change], using: access, state: state, trigger: .restore)
        }
    }

    @discardableResult
    public func reconcile(environmentID: UUID) throws -> EnvironmentSyncResult {
        try store.locked {
            var state = try store.environmentSyncState()
            let pending = state.pending.filter { $0.identity.environmentID == environmentID }
            guard !pending.isEmpty else { return EnvironmentSyncResult(tools: []) }
            guard let environment = try store.load().environments.first(where: { $0.id == environmentID }) else {
                throw PandaError.invalid("原应用环境已不存在。")
            }
            let access = try fileAccess(environment.target)
            let results = pending.map { change -> EnvironmentToolResult in
                let identity = change.identity
                do {
                    guard identity.target == environment.target else {
                        throw PandaError.stale("原应用环境的连接目标已更改。")
                    }
                    try validateRestorePath(identity, using: access)
                    let observed = try PendingEnvironmentWrite.FileStamp(access.read(identity.path))
                    state.pending.removeAll { $0.identity == identity }
                    if observed == change.after {
                        state.record(change.receipt, for: identity)
                        return result(identity, .applied)
                    }
                    if observed == change.before { return result(identity, .rolledBack) }
                    return result(identity, .failed, "当前文件与写入前和预期写入的内容均不同。")
                } catch {
                    return result(identity, .unknown, error.localizedDescription)
                }
            }
            try store.writeEnvironmentSyncState(state)
            return EnvironmentSyncResult(tools: results)
        }
    }

    private func restoreIdentity(_ snapshot: BackupSnapshot, environmentID: UUID) throws -> EnvironmentFileIdentity {
        guard let identity = snapshot.environmentIdentity, identity.environmentID == environmentID,
              let environment = try store.load().environments.first(where: { $0.id == environmentID }),
              environment.target == identity.target else {
            throw PandaError.stale("此备份的原环境或连接目标已更改。")
        }
        guard snapshot.environmentReceipt.map({ $0.identity.sameReceiptScope(as: identity) }) ?? true else {
            throw PandaError.invalid("备份的应用记录与原配置路径不符。")
        }
        return identity
    }

    private func validateRestorePath(_ identity: EnvironmentFileIdentity, using access: any EnvironmentFileAccess) throws {
        try verifyConnection(identity, using: access)
        guard try access.resolvePath(identity.path, for: identity.tool) == identity.path,
              access.collisionIdentity(identity.path) == identity.collisionPath else {
            throw PandaError.stale("备份的原配置路径已重定向。")
        }
        if case .local = identity.target { try validateEnvironmentLocalPath(identity.collisionPath, using: access) }
    }

    private func previewTool(_ identity: EnvironmentFileIdentity, access: any EnvironmentFileAccess,
                             selection: EnvironmentSelection, previous: EnvironmentReceipt?,
                             confirmed: Set<EnvironmentConflict>) throws -> EnvironmentToolChange {
        let before = try access.read(identity.path)
        let adapter = AgentAdapter(identity.tool)
        let inventory = try adapter.inventory(before.data)
        let servers = selection.servers
        let desiredIDs = Set(servers.map(\.id))
        let priorEntries = previous?.entries ?? [:]
        let candidates = Set(priorEntries.keys).intersection(inventory.ids).subtracting(desiredIDs)
        let proposed = try adapter.merge(before.data, servers: servers, removing: [])
        let proposedEntries = try adapter.inventory(proposed).entries
        var conflicts: [EnvironmentConflict] = []
        var blocked: Set<String> = []
        let beforeDigest = Self.digest(before.data)
        let proposedDigest = Self.digest(proposed)
        let sshTarget: String?
        if case let .ssh(destination) = identity.target { sshTarget = destination } else { sshTarget = nil }
        func permits(_ id: String, _ kind: EnvironmentConflict.Kind) -> Bool {
            let conflict = EnvironmentConflict(tool: identity.tool, serverID: id, kind: kind,
                                               environmentID: identity.environmentID, profileID: selection.profile.id,
                                               sshTarget: sshTarget, connectionID: identity.connectionID, path: identity.path,
                                               beforePermissions: before.permissions, beforeDigest: beforeDigest,
                                               proposedDigest: proposedDigest)
            conflicts.append(conflict)
            return confirmed.contains(conflict)
        }

        var confirmedDrift: Set<String> = []
        for id in desiredIDs.intersection(inventory.ids.union(priorEntries.keys)).sorted() {
            let current = inventory.entries[id]
            let prior = priorEntries[id]
            let changed = prior.map { $0 != current } ?? (current == nil || current != proposedEntries[id])
            if changed {
                if !permits(id, .overwrite) { blocked.insert(id) }
                else if prior != nil { confirmedDrift.insert(id) }
            }
        }
        let removals = Set(candidates.sorted().filter { id in
            priorEntries[id] == inventory.entries[id] || permits(id, .remove)
        })
        let upserts = servers.filter { server in
            !blocked.contains(server.id) && (!inventory.ids.contains(server.id) ||
                                           inventory.entries[server.id] != proposedEntries[server.id])
        }
        let data = try adapter.merge(before.data, servers: upserts, removing: removals)
        let merged = try adapter.inventory(data)
        var entries = priorEntries.filter { (inventory.ids.contains($0.key) || blocked.contains($0.key)) &&
                                          !removals.contains($0.key) }
        for id in Set(upserts.map(\.id)).union(confirmedDrift) { entries[id] = merged.entries[id] }
        let updatesReceipt = before.data != data || !confirmedDrift.isEmpty
        let receipt = updatesReceipt ? EnvironmentReceipt(identity: identity, digest: Self.digest(data), entries: entries) : previous
        let status: SyncStatus
        if let previous, previous.digest != Self.digest(before.data) { status = .drift }
        else if before.data == nil { status = .missing }
        else if before.data != data || !conflicts.isEmpty { status = .pending }
        else { status = previous == nil ? .unmanaged : .synced }

        let after = EnvironmentFileSnapshot(data: data, permissions: data == nil ? nil : before.permissions ?? 0o600)
        let diff = try UnifiedDiff.make(before: ConfigEncoding.text(before.data), after: ConfigEncoding.text(data),
                                        path: identity.path, existed: before.data != nil, exists: data != nil)
        return EnvironmentToolChange(
            tool: identity.tool, path: identity.path, status: status, diff: diff, removedIDs: removals.sorted(),
            conflicts: conflicts, warnings: inventory.issues + servers.flatMap(adapter.warnings), error: nil,
            requiresReconciliation: false,
            mutation: EnvironmentMutation(identity: identity, before: before, after: after, previous: previous, receipt: receipt)
        )
    }

    private func commitEnvironment(_ inspected: [EnvironmentMutation], using access: any EnvironmentFileAccess,
                                   state initialState: EnvironmentSyncState, trigger: BackupTrigger) throws -> EnvironmentSyncResult {
        let changes = inspected.filter { $0.before != $0.after }
        var committed = initialState
        for change in inspected where change.needsCommit { committed.record(change.receipt, for: change.identity) }
        guard !changes.isEmpty else {
            if inspected.contains(where: \.needsCommit) { try store.writeEnvironmentSyncState(committed) }
            return EnvironmentSyncResult(tools: inspected.map { result($0, .unchanged) })
        }
        try saveBackups(changes.map { change in
            Mutation(tool: change.identity.tool, url: URL(fileURLWithPath: change.identity.path),
                     before: change.before.data, after: change.after.data, beforePermissions: change.before.permissions,
                     managedIDs: [], afterPermissions: change.after.permissions, environmentIdentity: change.identity,
                     environmentReceipt: change.previous)
        }, trigger: trigger)
        var state = initialState
        state.pending += changes.map(PendingEnvironmentWrite.init)
        try store.writeEnvironmentSyncState(state)

        var attempted: [EnvironmentMutation] = []
        var verified: Set<ToolID> = []
        var results: [ToolID: EnvironmentToolResult] = [:]
        do {
            for change in changes {
                try verifyConnection(change.identity, using: access)
                attempted.append(change)
                do {
                    try access.replace(change.identity.path, expected: change.before, with: change.after)
                } catch PandaError.stale(let reason) {
                    attempted.removeLast()
                    let rejection = PandaError.stale(reason)
                    results[change.identity.tool] = result(change, .failed, rejection.localizedDescription)
                    throw rejection
                }
                try verifyConnection(change.identity, using: access)
                guard try access.read(change.identity.path) == change.after else { throw staleEnvironmentPreview() }
                verified.insert(change.identity.tool)
            }
            try store.writeEnvironmentSyncState(committed)
            return EnvironmentSyncResult(tools: inspected.map { result($0, $0.before == $0.after ? .unchanged : .applied) })
        } catch {
            let failure = error.localizedDescription
            for change in attempted.reversed() {
                results[change.identity.tool] = rollback(change, using: access,
                                                        verified: verified.contains(change.identity.tool), failure: failure)
            }
            state.pending.removeAll { pending in
                changes.contains { $0.identity == pending.identity } &&
                    results[pending.identity.tool]?.status != .unknown
            }
            try store.writeEnvironmentSyncState(state)
            return EnvironmentSyncResult(tools: inspected.map { change in
                results[change.identity.tool] ?? result(change, change.before == change.after ? .unchanged : .notAttempted)
            }, error: failure)
        }
    }

    private func rollback(_ change: EnvironmentMutation, using access: any EnvironmentFileAccess,
                          verified: Bool, failure: String) -> EnvironmentToolResult {
        let identity = change.identity
        do {
            try validateRestorePath(identity, using: access)
            let observed = try access.read(identity.path)
            if observed == change.before { return result(change, verified ? .rolledBack : .failed, failure) }
            guard observed == change.after else { return result(change, .failed, "检测到外部修改。") }
            do {
                try access.replace(identity.path, expected: change.after, with: change.before)
            } catch {
                try validateRestorePath(identity, using: access)
                guard try access.read(identity.path) == change.before else { throw error }
                return result(change, .rolledBack)
            }
            try validateRestorePath(identity, using: access)
            guard try access.read(identity.path) == change.before else { throw staleEnvironmentPreview() }
            return result(change, .rolledBack)
        } catch {
            return result(change, .unknown, error.localizedDescription)
        }
    }

    private func result(_ change: EnvironmentMutation, _ status: EnvironmentToolStatus,
                        _ error: String? = nil) -> EnvironmentToolResult {
        result(change.identity, status, error)
    }

    private func result(_ identity: EnvironmentFileIdentity, _ status: EnvironmentToolStatus,
                        _ error: String? = nil) -> EnvironmentToolResult {
        let destination: String
        switch identity.target {
        case .local: destination = ""
        case let .ssh(alias): destination = alias
        }
        let id = [identity.tool.rawValue, destination, identity.connectionID ?? "", identity.path].joined(separator: "\0")
        return EnvironmentToolResult(id: id, tool: identity.tool, path: identity.path, status: status, error: error)
    }

    private func requireReconciled(_ identity: EnvironmentFileIdentity, in state: EnvironmentSyncState) throws {
        guard !needsReconciliation(identity, in: state) else {
            throw PandaError.invalid("配置文件的写入状态未知，请先核对。")
        }
    }

    private func needsReconciliation(_ identity: EnvironmentFileIdentity, in state: EnvironmentSyncState) -> Bool {
        state.pending.contains { $0.identity.sameDestination(as: identity) }
    }

    private func verifyConnection(_ identity: EnvironmentFileIdentity, using access: any EnvironmentFileAccess) throws {
        guard try access.connectionIdentity() == identity.connectionID else {
            throw PandaError.stale("SSH 连接目标已更改，请重新预览。")
        }
    }

    private func environmentPaths(_ environment: MCPEnvironment, using access: any EnvironmentFileAccess)
        throws -> [ToolID: Result<EnvironmentFileIdentity, Error>] {
        guard !environment.enabledTools.isEmpty else { return [:] }
        let connectionID = try access.connectionIdentity()
        var paths: [ToolID: Result<EnvironmentFileIdentity, Error>] = [:]
        for tool in ToolID.allCases where environment.enabledTools.contains(tool) {
            paths[tool] = Result {
                let path = try access.resolvePath(pathInput(tool, in: environment), for: tool)
                guard path.hasPrefix("/") else { throw missingPath(tool) }
                let collisionPath = access.collisionIdentity(path)
                if case .local = environment.target { try validateEnvironmentLocalPath(collisionPath, using: access) }
                return EnvironmentFileIdentity(environmentID: environment.id, target: environment.target,
                                               tool: tool, path: path, connectionID: connectionID, collisionPath: collisionPath)
            }
        }
        let resolved = paths.values.compactMap { try? $0.get() }
        var collisions = Set(Dictionary(grouping: resolved, by: \.collisionPath).values
            .filter { $0.count > 1 }.flatMap { $0.map(\.tool) })
        if case .ssh = environment.target, resolved.count > 1 {
            let fileIDs = try Dictionary(uniqueKeysWithValues: resolved.compactMap { identity -> (ToolID, String)? in
                guard let fileID = try access.existingFileIdentity(identity.path) else { return nil }
                return (identity.tool, fileID)
            })
            for (index, first) in resolved.enumerated() {
                for second in resolved.dropFirst(index + 1) {
                    let aliases: Bool
                    if let firstID = fileIDs[first.tool], let secondID = fileIDs[second.tool] {
                        aliases = firstID == secondID
                    } else {
                        aliases = first.path.caseInsensitiveCompare(second.path) == .orderedSame
                    }
                    if aliases { collisions.formUnion([first.tool, second.tool]) }
                }
            }
        }
        for identity in resolved where collisions.contains(identity.tool) {
            paths[identity.tool] = .failure(PandaError.invalid("多个工具指向同一个配置文件：\(identity.path)"))
        }
        return paths
    }

    private func validateEnvironmentLocalPath(_ collisionPath: String, using access: any EnvironmentFileAccess) throws {
        let directory = try SystemEnvironmentFileAccess.canonicalLocalPath(store.directory)
        let privatePath = access.collisionIdentity(directory)
        guard collisionPath != privatePath, !collisionPath.hasPrefix(privatePath + "/") else {
            throw PandaError.invalid("工具配置路径不能位于 Nano Panda 数据目录中。")
        }
    }

    private func pathInput(_ tool: ToolID, in environment: MCPEnvironment) -> String {
        if case .local = environment.target { return localPath(for: tool, customPaths: environment.customPaths).path }
        return environment.customPaths[tool] ?? ""
    }

    private func missingPath(_ tool: ToolID) -> PandaError {
        .invalid("无法解析 \(tool.title) 的配置路径。")
    }

    private func staleEnvironmentPreview() -> PandaError {
        .stale("环境、Profile 或工具配置已更改，请重新预览。")
    }
}

extension RegistryStore {
    func pendingEnvironmentIDs() throws -> Set<UUID> {
        Set(try environmentSyncState().pending.map(\.identity.environmentID))
    }

    private var environmentSyncStateURL: URL { directory.appendingPathComponent("environment-sync.json") }

    fileprivate func environmentSyncState() throws -> EnvironmentSyncState {
        guard let data = try LocalFile.read(environmentSyncStateURL) else { return EnvironmentSyncState() }
        return try JSONDecoder().decode(EnvironmentSyncState.self, from: data)
    }

    fileprivate func writeEnvironmentSyncState(_ state: EnvironmentSyncState) throws {
        try LocalFile.write(Data(try ConfigEncoding.json(state, pretty: true).utf8),
                            to: environmentSyncStateURL, permissions: 0o600)
    }
}
