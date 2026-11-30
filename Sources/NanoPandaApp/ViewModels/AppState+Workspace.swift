import Foundation
import NanoPandaCore

extension AppState {
    var selectedProfile: MCPProfile? {
        registry.profiles.first { $0.id == selectedProfileID } ?? registry.profiles.first
    }

    var selectedEnvironment: MCPEnvironment? {
        registry.environments.first { $0.id == selectedEnvironmentID } ?? registry.environments.first
    }

    func profile(for environment: MCPEnvironment) -> MCPProfile? {
        registry.profiles.first { $0.id == environment.profileID }
    }

    func defaultPath(for tool: ToolID, target: EnvironmentTarget) -> String {
        if case .local = target { return engine.path(for: tool, in: Registry()).path }
        return "~/" + tool.relativePath
    }

    func showEnvironmentPreview(_ environment: MCPEnvironment) {
        guard canEdit, profile(for: environment) != nil else { return }
        operationEnvironment = environment
        sheet = .environmentPreview
    }

    func showEnvironmentRestore(_ snapshot: BackupSnapshot, in environment: MCPEnvironment) {
        guard canEdit else { return }
        operationEnvironment = environment
        selectedBackup = snapshot
        sheet = .environmentRestore
    }

    func showEnvironmentReconciliation(_ environment: MCPEnvironment) {
        guard canEdit else { return }
        operationEnvironment = environment
        sheet = .environmentReconcile
    }

    func hasUnknownWrites(in environment: MCPEnvironment) -> Bool {
        environmentsAwaitingReconciliation.contains(environment.id) ||
            environmentResults[environment.id]?.tools.contains { $0.status == .unknown } == true
    }

    func refreshReconciliation() throws {
        var pending: Set<UUID> = []
        for environment in registry.environments where try engine.hasPendingReconciliation(environmentID: environment.id) {
            pending.insert(environment.id)
        }
        environmentsAwaitingReconciliation = pending
    }

    func record(_ result: EnvironmentSyncResult, for environment: MCPEnvironment) {
        environmentResults[environment.id] = result
        environmentHistoryRevision += 1
        refresh()
    }

    func editProfile(_ profile: MCPProfile?) {
        guard canEdit else { return }
        editingProfile = profile
        sheet = .profileEditor
    }

    func saveProfile(name: String, serverIDs: Set<String>, replacing original: MCPProfile?) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw PandaError.invalid("请输入 Profile 名称。") }
        var updated = registry
        guard serverIDs.isSubset(of: Set(updated.servers.map(\.id))) else {
            throw PandaError.stale("所选 MCP 已更改。请重新打开 Profile。")
        }
        let profile = MCPProfile(id: original?.id ?? UUID(), name: name, serverIDs: serverIDs)
        if let original {
            guard let index = updated.profiles.firstIndex(where: { $0.id == original.id }),
                  updated.profiles[index] == original else {
                throw PandaError.stale("Profile 已更改。请重新打开编辑器。")
            }
            updated.profiles[index] = profile
        } else {
            updated.profiles.append(profile)
        }
        try save(updated)
        selectedProfileID = profile.id
        sheet = nil
    }

    func deleteProfile(_ profile: MCPProfile) {
        let bound = registry.environments.filter { $0.profileID == profile.id }.map(\.name)
        guard bound.isEmpty else {
            failure = "请先在「环境」中为 \(bound.joined(separator: "、")) 重新绑定 Profile。"
            return
        }
        var updated = registry
        do {
            try updated.removeProfile(id: profile.id)
            try save(updated)
        }
        catch { failure = error.localizedDescription }
    }

    func editEnvironment(_ environment: MCPEnvironment?) {
        guard canEdit else { return }
        editingEnvironment = environment
        sheet = .environmentEditor
    }

    func saveEnvironment(_ environment: MCPEnvironment, replacing original: MCPEnvironment?) throws {
        guard profile(for: environment) != nil else {
            throw PandaError.stale("所选 Profile 已删除。请选择其他 Profile。")
        }
        var updated = registry
        if let original {
            if original.target != environment.target, try engine.hasPendingReconciliation(environmentID: original.id) {
                throw PandaError.invalid("请先核对此环境的写入状态，再更改连接目标。")
            }
            guard let index = updated.environments.firstIndex(where: { $0.id == original.id }),
                  updated.environments[index] == original else {
                throw PandaError.stale("环境已更改。请重新打开编辑器。")
            }
            updated.environments[index] = environment
        } else {
            updated.environments.append(environment)
        }
        try save(updated)
        if original?.target != environment.target {
            environmentResults.removeValue(forKey: environment.id)
        }
        selectedEnvironmentID = environment.id
        sheet = nil
    }

    func deleteEnvironment(_ environment: MCPEnvironment) {
        var updated = registry
        updated.environments.removeAll { $0.id == environment.id }
        do {
            guard try !engine.hasPendingReconciliation(environmentID: environment.id) else {
                throw PandaError.invalid("请先核对此环境的写入状态，再删除环境。")
            }
            try save(updated)
            environmentResults.removeValue(forKey: environment.id)
        }
        catch { failure = error.localizedDescription }
    }
}

extension EnvironmentTarget {
    var workspaceLabel: String {
        switch self {
        case .local: return "本机"
        case let .ssh(host): return host
        }
    }

    var workspaceSymbol: String {
        switch self {
        case .local: return "desktopcomputer"
        case .ssh: return "server.rack"
        }
    }
}
