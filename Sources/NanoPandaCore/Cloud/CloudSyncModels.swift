import Foundation

public enum CloudSyncMode: Equatable, Sendable {
    case merge
    case forceLocal
    case forceRemote
}

public enum CloudConflictChoice: Equatable, Sendable {
    case local
    case remote
}

public struct CloudConflict: Identifiable, Sendable {
    public let id: String
    public let base: MCPServer?
    public let local: MCPServer?
    public let remote: MCPServer?
    public let baseProfile: MCPProfile?
    public let localProfile: MCPProfile?
    public let remoteProfile: MCPProfile?
    public let addedMembershipProfiles: [String]

    public var profileID: UUID? { (localProfile ?? remoteProfile ?? baseProfile)?.id }
    public var name: String { (localProfile ?? remoteProfile ?? baseProfile)?.name ?? id }

    init(id: String, base: MCPServer?, local: MCPServer?, remote: MCPServer?, addedMembershipProfiles: [String]) {
        self.id = id
        self.base = base
        self.local = local
        self.remote = remote
        baseProfile = nil
        localProfile = nil
        remoteProfile = nil
        self.addedMembershipProfiles = addedMembershipProfiles
    }

    init(id: UUID, base: MCPProfile?, local: MCPProfile?, remote: MCPProfile?) {
        self.id = cloudProfileKey(id)
        self.base = nil
        self.local = nil
        self.remote = nil
        baseProfile = base
        localProfile = local
        remoteProfile = remote
        addedMembershipProfiles = []
    }
}

public struct CloudConflictPreview: Sendable {
    public let conflicts: [CloudConflict]
    let configurationID: UUID
    let localWorkspace: CloudWorkspace
    let remoteRevision: UUID?
    let remoteDigest: Data?

    public func resolve(choices: [String: CloudConflictChoice]) throws -> CloudConflictResolution {
        guard Set(choices.keys) == Set(conflicts.map(\.id)) else {
            throw PandaError.invalid("请为每一项云端同步冲突选择要保留的配置。")
        }
        return CloudConflictResolution(preview: self, choices: choices)
    }
}

public struct CloudConflictResolution: Sendable {
    let preview: CloudConflictPreview
    let choices: [String: CloudConflictChoice]
}

public struct CloudSyncSummary: Codable, Equatable, Sendable {
    public let date: Date
    public let added: Int
    public let modified: Int
    public let deleted: Int
    public let uploaded: Bool
}

public enum CloudSyncResult: Sendable {
    case synced(CloudSyncSummary)
    case conflicts(CloudConflictPreview)
}

public struct CloudSnapshotSummary: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let date: Date
    public let note: String?
    public let sourceDevice: String
    public let serverCount: Int
    public let profileCount: Int
}

public enum CloudSnapshotChangeKind: Equatable, Sendable {
    case added
    case modified
    case deleted
    case unchanged
}

public struct CloudSnapshotChange: Identifiable, Sendable {
    public let id: String
    public let current: MCPServer?
    public let target: MCPServer?
    public let kind: CloudSnapshotChangeKind
    public let currentProfile: MCPProfile?
    public let targetProfile: MCPProfile?

    public var profileID: UUID? { (targetProfile ?? currentProfile)?.id }
    public var name: String { (targetProfile ?? currentProfile)?.name ?? id }
}

public struct CloudSnapshotPreview: Sendable {
    public let snapshot: CloudSnapshotSummary
    public let changes: [CloudSnapshotChange]
    public let remoteChanges: [CloudSnapshotChange]
    let reviewedMainDigest: Data?
    let configurationID: UUID
    let localWorkspace: CloudWorkspace
    let remoteDigest: Data
    let remoteETag: String?
}

struct CloudTombstone: Codable, Equatable, Sendable {
    let date: Date
    let revision: UUID
}

struct CloudWorkspace: Equatable, Sendable {
    var servers: [MCPServer]
    var profiles: [MCPProfile]

    func withValidMemberships() -> Self {
        let serverIDs = Set(servers.map(\.id))
        return CloudWorkspace(servers: servers, profiles: profiles.map { profile in
            var updated = profile
            updated.serverIDs.formIntersection(serverIDs)
            return updated
        })
    }
}

extension Registry {
    var cloudWorkspace: CloudWorkspace { CloudWorkspace(servers: servers, profiles: profiles) }
}

func cloudProfileKey(_ id: UUID) -> String {
    "\u{1F}profile:\(id.uuidString.lowercased())"
}

struct CloudSyncPayload: Codable, Equatable, Sendable {
    let version: Int
    let revision: UUID
    let servers: [MCPServer]
    let tombstones: [String: CloudTombstone]
    let profiles: [MCPProfile]?
    let profileTombstones: [UUID: CloudTombstone]?

    init(
        revision: UUID, workspace: CloudWorkspace, tombstones: [String: CloudTombstone],
        profileTombstones: [UUID: CloudTombstone]
    ) {
        version = 2
        self.revision = revision
        servers = workspace.servers
        profiles = workspace.profiles
        self.tombstones = tombstones
        self.profileTombstones = profileTombstones
    }

    func workspace(preserving existingProfiles: [MCPProfile]) -> CloudWorkspace {
        CloudWorkspace(servers: servers, profiles: profiles ?? existingProfiles).withValidMemberships()
    }

    func validate() throws {
        guard (version == 1 && profiles == nil && profileTombstones == nil)
            || (version == 2 && profiles != nil && profileTombstones != nil) else {
            throw PandaError.invalid("此云端同步数据版本不受支持。")
        }
        try validateCloudServers(servers)
        guard Set(servers.map(\.id)).isDisjoint(with: tombstones.keys),
              tombstones.keys.allSatisfy(isCloudServerID),
              Set((profiles ?? []).map(\.id)).isDisjoint(with: (profileTombstones ?? [:]).keys) else {
            throw PandaError.invalid("云端同步数据含有无效的删除墓碑。")
        }
        try validateProfiles(profiles ?? [], serverIDs: Set(servers.map(\.id)))
    }
}

struct CloudSnapshotPayload: Codable, Sendable {
    let version: Int
    let date: Date
    let note: String?
    let sourceDevice: String
    let id: String
    let servers: [MCPServer]
    let profiles: [MCPProfile]?

    init(id: String, note: String?, sourceDevice: String, workspace: CloudWorkspace) {
        self.version = 2
        self.id = id
        self.date = Date()
        self.note = note
        self.sourceDevice = sourceDevice
        servers = workspace.servers
        profiles = workspace.profiles
    }

    var summary: CloudSnapshotSummary {
        CloudSnapshotSummary(
            id: id, date: date, note: note, sourceDevice: sourceDevice,
            serverCount: servers.count, profileCount: profiles?.count ?? 0
        )
    }

    func workspace(preserving existingProfiles: [MCPProfile]) -> CloudWorkspace {
        CloudWorkspace(servers: servers, profiles: profiles ?? existingProfiles).withValidMemberships()
    }

    func validate(id: String) throws {
        guard self.id == id, (version == 1 && profiles == nil) || (version == 2 && profiles != nil) else {
            throw PandaError.invalid("远端版本快照的版本或标识无效。")
        }
        try validateCloudServers(servers)
        try validateProfiles(profiles ?? [], serverIDs: Set(servers.map(\.id)))
    }
}

func validateCloudServers(_ servers: [MCPServer]) throws {
    guard Set(servers.map(\.id)).count == servers.count else {
        throw PandaError.invalid("云端数据含有重复的 MCP 名称。")
    }
    for server in servers { try server.validate() }
}

private func isCloudServerID(_ id: String) -> Bool {
    !id.isEmpty && id == id.trimmingCharacters(in: .whitespacesAndNewlines)
        && id.rangeOfCharacter(from: .controlCharacters) == nil
}

extension MCPServer {
    func hasSameCloudConfiguration(as other: MCPServer) -> Bool {
        id == other.id && transport == other.transport && enabledTools == other.enabledTools
            && notes == other.notes && tags == other.tags && perToolOverrides == other.perToolOverrides
    }
}

func cloudSnapshotChanges(from current: CloudWorkspace, to target: CloudWorkspace) -> [CloudSnapshotChange] {
    let oldServers = Dictionary(uniqueKeysWithValues: current.servers.map { ($0.id, $0) })
    let newServers = Dictionary(uniqueKeysWithValues: target.servers.map { ($0.id, $0) })
    let oldProfiles = Dictionary(uniqueKeysWithValues: current.profiles.map { ($0.id, $0) })
    let newProfiles = Dictionary(uniqueKeysWithValues: target.profiles.map { ($0.id, $0) })
    let serverChanges = Set(oldServers.keys).union(newServers.keys).sorted().map { id in
        CloudSnapshotChange(
            id: id, current: oldServers[id], target: newServers[id],
            kind: changeKind(from: oldServers[id], to: newServers[id], equal: { $0.hasSameCloudConfiguration(as: $1) }),
            currentProfile: nil, targetProfile: nil
        )
    }
    let profileChanges = Set(oldProfiles.keys).union(newProfiles.keys).sorted().map { id in
        CloudSnapshotChange(
            id: cloudProfileKey(id), current: nil, target: nil,
            kind: changeKind(from: oldProfiles[id], to: newProfiles[id], equal: ==),
            currentProfile: oldProfiles[id], targetProfile: newProfiles[id]
        )
    }
    return serverChanges + profileChanges
}

private func changeKind<Value>(
    from current: Value?, to target: Value?, equal: (Value, Value) -> Bool
) -> CloudSnapshotChangeKind {
    switch (current, target) {
    case let (before?, after?): return equal(before, after) ? .unchanged : .modified
    case (nil, _): return .added
    case (_, nil): return .deleted
    }
}

extension Array where Element: Identifiable, Element.ID: Comparable {
    func ordered(like existing: [Element]) -> [Element] {
        var entries = Dictionary(uniqueKeysWithValues: map { ($0.id, $0) })
        return existing.compactMap { entries.removeValue(forKey: $0.id) } + entries.values.sorted { $0.id < $1.id }
    }

    func replayChanges(observed: [Element], current: [Element]) -> [Element] where Element: Equatable {
        let previous = Dictionary(uniqueKeysWithValues: observed.map { ($0.id, $0) })
        let actual = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        var entries = Dictionary(uniqueKeysWithValues: map { ($0.id, $0) })
        for id in Set(previous.keys).union(actual.keys) where previous[id] != actual[id] {
            entries[id] = actual[id]
        }
        return entries.values.sorted { $0.id < $1.id }
    }
}
