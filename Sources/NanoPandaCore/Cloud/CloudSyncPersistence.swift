import Darwin
import Foundation

struct SavedCloudConfiguration: Codable {
    let id: UUID
    let value: CloudConfiguration
}

struct CloudPendingWrite: Codable {
    let payload: CloudSyncPayload
    let localServers: [MCPServer]
    var localProfiles: [MCPProfile]?
    var confirmed = false
    var restorationID: UUID?

    func replayLocalChanges(from current: CloudWorkspace) -> CloudWorkspace {
        CloudWorkspace(
            servers: payload.servers.replayChanges(observed: localServers, current: current.servers),
            profiles: (payload.profiles ?? current.profiles).replayChanges(
                observed: localProfiles ?? current.profiles, current: current.profiles
            )
        ).withValidMemberships()
    }
}

enum CloudRestoreScope: Codable, Equatable {
    case all
    case selected(Set<String>)
}

struct CloudSnapshotRestoration: Codable {
    let id: UUID
    let scope: CloudRestoreScope
    let reviewedMainDigest: Data?
}

struct CloudLocalState: Codable {
    let configurationID: UUID
    var baseline: CloudSyncPayload?
    var etag: String?
    var summary: CloudSyncSummary?
    var pending: CloudPendingWrite?
    var restoration: CloudRestoreScope?
    var snapshotRestoration: CloudSnapshotRestoration?
    var stagedRestoration: CloudSnapshotRestoration?
}

extension RegistryStore {
    private var cloudConfigurationURL: URL { directory.appendingPathComponent("cloud-configuration.json") }
    private var cloudStateURL: URL { directory.appendingPathComponent("cloud-baseline.json") }

    func loadCloudConfiguration() throws -> SavedCloudConfiguration? {
        try LocalFile.read(cloudConfigurationURL).map { try JSONDecoder().decode(SavedCloudConfiguration.self, from: $0) }
    }

    func saveCloudConfiguration(_ value: CloudConfiguration) throws {
        try value.validate()
        let current = try loadCloudConfiguration()
        let sameDestination = current?.value.target.hasSameLocation(as: value.target) == true
            && current?.value.encryption == value.encryption
        let config = SavedCloudConfiguration(id: sameDestination ? current?.id ?? UUID() : UUID(), value: value)
        try LocalFile.write(try JSONEncoder().encode(config), to: cloudConfigurationURL, permissions: 0o600)
        if !sameDestination { try LocalFile.restore(nil, to: cloudStateURL) }
    }

    func disconnectCloud() throws {
        try LocalFile.restore(nil, to: cloudStateURL)
        try LocalFile.restore(nil, to: cloudConfigurationURL)
    }

    func cloudState(configurationID: UUID) throws -> CloudLocalState {
        if let data = try LocalFile.read(cloudStateURL) {
            let state = try JSONDecoder().decode(CloudLocalState.self, from: data)
            if state.configurationID == configurationID {
                try state.baseline?.validate()
                if let pending = state.pending {
                    try pending.payload.validate()
                    try validateCloudServers(pending.localServers)
                    try validateProfiles(pending.localProfiles ?? [], serverIDs: Set(pending.localServers.map(\.id)))
                }
                return state
            }
        }
        return CloudLocalState(configurationID: configurationID)
    }

    func saveCloudState(_ state: CloudLocalState) throws {
        try LocalFile.write(try JSONEncoder().encode(state), to: cloudStateURL, permissions: 0o600)
    }

    func replaceCloudWorkspace(
        _ workspace: CloudWorkspace, replacing expected: Registry, restorationID: UUID? = nil
    ) throws {
        try locked {
            guard try load() == expected else {
                throw PandaError.stale("中央配置库在云端操作期间已变化，请重试。")
            }
            let servers = workspace.servers.ordered(like: expected.servers)
            let profiles = workspace.profiles.ordered(like: expected.profiles)
            guard expected.servers != servers || expected.profiles != profiles || restorationID != nil else { return }
            var updated = expected
            updated.servers = servers
            updated.profiles = profiles
            if let restorationID {
                updated.cloudRestorationID = restorationID
                try validateProfileBindings(in: updated, replacing: expected)
            }
            let backupDirectory = directory.appendingPathComponent("cloud-registry-backups", isDirectory: true)
            let backupURL = backupDirectory.appendingPathComponent(UUID().uuidString + ".json")
            let backup = try LocalFile.read(registryURL) ?? JSONEncoder().encode(expected)
            try LocalFile.write(backup, to: backupURL, permissions: 0o600)
            try write(updated)
        }
    }

    func withCloudOperation<Result>(_ operation: () throws -> Result) throws -> Result {
        let descriptor = try acquireCloudOperation()
        defer { close(descriptor) }
        return try operation()
    }

    func acquireCloudOperation() throws -> Int32 {
        try LocalFile.privateDirectory(directory)
        let path = directory.appendingPathComponent(".cloud-sync.lock").path
        let descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw LocalFile.posixError(path) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let error = LocalFile.posixError(path)
            close(descriptor)
            if error.code == Int(EWOULDBLOCK) {
                throw PandaError.transaction("此设备已有云端操作正在运行。")
            }
            throw error
        }
        return descriptor
    }
}

private extension CloudTarget {
    func hasSameLocation(as other: Self) -> Bool {
        switch (self, other) {
        case let (.s3(a), .s3(b)):
            return a.endpoint == b.endpoint && a.bucket == b.bucket
                && a.objectKey == b.objectKey && a.pathStyle == b.pathStyle
        case let (.webDAV(a), .webDAV(b)):
            return a.endpoint == b.endpoint && a.objectKey == b.objectKey
                // Some WebDAV servers resolve the same path relative to the authenticated user.
                && a.username == b.username
        default:
            return false
        }
    }
}
