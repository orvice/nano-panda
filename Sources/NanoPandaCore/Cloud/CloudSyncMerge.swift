import Foundation

private enum CloudEntry<Value> {
    case missing
    case deleted(CloudTombstone?)
    case active(Value)

    var value: Value? {
        if case let .active(value) = self { return value }
        return nil
    }

    var tombstone: CloudTombstone? {
        if case let .deleted(value) = self { return value }
        return nil
    }

    func hasSameConfiguration(as other: Self, equal: (Value, Value) -> Bool) -> Bool {
        switch (self, other) {
        case let (.active(a), .active(b)): return equal(a, b)
        case (.deleted, .deleted), (.missing, .missing): return true
        default: return false
        }
    }
}

private struct CloudEntryMerge<Value: Identifiable> where Value.ID: Comparable {
    private struct Comparison {
        let id: Value.ID
        let base: CloudEntry<Value>
        let local: CloudEntry<Value>
        let remote: CloudEntry<Value>
        let merged: CloudEntry<Value>?
    }

    private let comparisons: [Comparison]

    init(
        base: [Value], baseTombstones: [Value.ID: CloudTombstone], local: [Value],
        remote: [Value]?, remoteTombstones: [Value.ID: CloudTombstone],
        explicitlyRestored: Set<String>, requiringChoice: Set<Value.ID> = [],
        key: (Value.ID) -> String, equal: (Value, Value) -> Bool
    ) {
        let baseEntries = Self.entries(base, tombstones: baseTombstones)
        let localEntries = Dictionary(uniqueKeysWithValues: local.map { ($0.id, CloudEntry.active($0)) })
        let remoteEntries = remote.map { Self.entries($0, tombstones: remoteTombstones) } ?? baseEntries
        comparisons = Set(baseEntries.keys).union(localEntries.keys).union(remoteEntries.keys).sorted().map { id in
            let original = baseEntries[id] ?? .missing
            let local = localEntries[id] ?? Self.deletion(from: original)
            let remote = remoteEntries[id] ?? original
            let merged: CloudEntry<Value>?
            if requiringChoice.contains(id) {
                merged = nil
            } else if local.hasSameConfiguration(as: remote, equal: equal) {
                merged = remote
            } else if !explicitlyRestored.contains(key(id)), local.hasSameConfiguration(as: original, equal: equal) {
                merged = remote
            } else if remote.hasSameConfiguration(as: original, equal: equal) {
                merged = local
            } else {
                merged = nil
            }
            return Comparison(id: id, base: original, local: local, remote: remote, merged: merged)
        }
    }

    func conflicts(_ build: (Value.ID, Value?, Value?, Value?) -> CloudConflict) -> [CloudConflict] {
        comparisons.compactMap { entry in
            guard entry.merged == nil else { return nil }
            return build(entry.id, entry.base.value, entry.local.value, entry.remote.value)
        }
    }

    func result(
        mode: CloudSyncMode, choices: [String: CloudConflictChoice],
        key: (Value.ID) -> String, deletedNow: CloudTombstone
    ) throws -> (values: [Value], tombstones: [Value.ID: CloudTombstone]) {
        var values = [Value]()
        var tombstones = [Value.ID: CloudTombstone]()
        for entry in comparisons {
            let selected: CloudEntry<Value>
            switch mode {
            case .forceLocal:
                selected = entry.local.value == nil ? .deleted(nil) : entry.local
            case .forceRemote:
                selected = entry.remote
            case .merge:
                if let merged = entry.merged {
                    selected = merged
                } else {
                    guard let choice = choices[key(entry.id)] else {
                        throw PandaError.invalid("请先解决所有云端同步冲突。")
                    }
                    selected = choice == .local ? entry.local : entry.remote
                }
            }
            switch selected {
            case let .active(value): values.append(value)
            case .deleted:
                tombstones[entry.id] = entry.remote.tombstone ?? selected.tombstone ?? entry.base.tombstone ?? deletedNow
            case .missing: break
            }
        }
        return (values, tombstones)
    }

    private static func entries(
        _ values: [Value], tombstones: [Value.ID: CloudTombstone]
    ) -> [Value.ID: CloudEntry<Value>] {
        var entries = tombstones.mapValues { CloudEntry<Value>.deleted($0) }
        for value in values { entries[value.id] = .active(value) }
        return entries
    }

    private static func deletion(from original: CloudEntry<Value>) -> CloudEntry<Value> {
        switch original {
        case .active: return .deleted(nil)
        case .missing, .deleted: return original
        }
    }
}

struct CloudSyncMerge {
    private let servers: CloudEntryMerge<MCPServer>
    private let profiles: CloudEntryMerge<MCPProfile>
    private let membershipConflicts: [String: Set<String>]

    init(base: CloudSyncPayload?, local: CloudWorkspace, remote: CloudSyncPayload?, explicitlyRestored: Set<String>) {
        let baseProfiles = base?.profiles ?? [.defaultProfile]
        let baseMemberships = Dictionary(uniqueKeysWithValues: baseProfiles.map { ($0.id, $0.serverIDs) })
        let localIDs = Set(local.servers.map(\.id))
        let remoteIDs = Set((remote?.servers ?? []).map(\.id))
        let localDeletions = Set((base?.servers ?? []).map(\.id)).subtracting(localIDs)
        let remoteDeletions = Set((remote?.tombstones ?? [:]).keys)
            .subtracting((base?.tombstones ?? [:]).keys).subtracting(remoteIDs)
        var membershipConflicts: [String: Set<String>] = [:]
        for (profiles, available, deleted) in [
            (local.profiles, localIDs, remoteDeletions),
            (remote?.profiles ?? [], remoteIDs, localDeletions)
        ] {
            for profile in profiles {
                let added = profile.serverIDs.subtracting(baseMemberships[profile.id] ?? [])
                for id in added.intersection(available).intersection(deleted) {
                    membershipConflicts[id, default: []].insert(profile.name)
                }
            }
        }
        self.membershipConflicts = membershipConflicts
        servers = CloudEntryMerge(
            base: base?.servers ?? [], baseTombstones: base?.tombstones ?? [:], local: local.servers,
            remote: remote?.servers, remoteTombstones: remote?.tombstones ?? [:],
            explicitlyRestored: explicitlyRestored, requiringChoice: Set(membershipConflicts.keys),
            key: { $0 }, equal: { $0.hasSameCloudConfiguration(as: $1) }
        )
        profiles = CloudEntryMerge(
            base: baseProfiles, baseTombstones: base?.profileTombstones ?? [:],
            local: local.profiles, remote: remote?.profiles, remoteTombstones: remote?.profileTombstones ?? [:],
            explicitlyRestored: explicitlyRestored, key: cloudProfileKey, equal: ==
        )
    }

    var conflicts: [CloudConflict] {
        servers.conflicts { id, base, local, remote in
            CloudConflict(id: id, base: base, local: local, remote: remote,
                          addedMembershipProfiles: membershipConflicts[id]?.sorted() ?? [])
        } + profiles.conflicts(CloudConflict.init(id:base:local:remote:))
    }

    func result(mode: CloudSyncMode, choices: [String: CloudConflictChoice]) throws -> CloudSyncPayload {
        let revision = UUID()
        let deletedNow = CloudTombstone(date: Date(), revision: revision)
        let catalog = try servers.result(mode: mode, choices: choices, key: { $0 }, deletedNow: deletedNow)
        let profileSet = try profiles.result(mode: mode, choices: choices, key: cloudProfileKey, deletedNow: deletedNow)
        return CloudSyncPayload(
            revision: revision,
            workspace: CloudWorkspace(servers: catalog.values, profiles: profileSet.values).withValidMemberships(),
            tombstones: catalog.tombstones, profileTombstones: profileSet.tombstones
        )
    }
}
