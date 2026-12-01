import Foundation
import XCTest
@testable import NanoPandaCore

final class EnvironmentSyncTests: XCTestCase {
    func testPreviewPreservesCollisionUntilExplicitlyConfirmed() throws {
        let fixture = try Fixture()
        let config = fixture.config(.cursor)
        let original = Data(#"{"theme":"dark","mcpServers":{"collision":{"command":"external"},"independent":{"command":"other"}}}"#.utf8)
        try write(original, to: config)

        let preview = try fixture.engine.preview(fixture.registry, environmentID: fixture.environment.id)
        XCTAssertEqual(preview.tools.first?.conflicts.map(\.serverID), ["collision"])
        XCTAssertFalse(preview.canApply)
        XCTAssertEqual(try Data(contentsOf: config), original)
        XCTAssertThrowsError(try fixture.engine.apply(preview))
        XCTAssertTrue(try fixture.engine.backups(environmentID: fixture.environment.id).isEmpty)

        let conflict = try XCTUnwrap(preview.tools.first?.conflicts.first)
        let confirmed = try fixture.engine.preview(fixture.registry, environmentID: fixture.environment.id,
                                                  confirmedConflicts: [conflict])
        XCTAssertEqual(try fixture.engine.apply(confirmed).tools.first?.status, .applied)
        XCTAssertEqual(try AgentAdapter(.cursor).read(Data(contentsOf: config)).map(\.transport), [
            .stdio(command: "managed", args: [], env: [:]), .stdio(command: "other", args: [], env: [:])
        ])
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any])?["theme"] as? String,
                       "dark")
    }

    func testProfileSwitchKeepsExternallyChangedManagedEntryUntilRemovalIsConfirmed() throws {
        let fixture = try Fixture()
        let config = fixture.config(.cursor)
        let original = Data(#"{"mcpServers":{"independent":{"command":"other"}}}"#.utf8)
        try write(original, to: config)
        _ = try fixture.engine.apply(fixture.engine.preview(fixture.registry, environmentID: fixture.environment.id))

        let beforeExternalEdit = try fixture.engine.preview(fixture.registry, environmentID: fixture.environment.id)
        XCTAssertEqual(beforeExternalEdit.tools.first?.status, .synced)
        let edited = Data(#"{"mcpServers":{"collision":{"command":"edited"},"independent":{"command":"other"}}}"#.utf8)
        try write(edited, to: config)
        var switched = fixture.registry
        let profile = MCPProfile(id: UUID(), name: "Empty", serverIDs: [])
        switched.profiles.append(profile)
        switched.environments[0].profileID = profile.id
        try fixture.engine.store.save(switched, replacing: fixture.registry)

        let preview = try fixture.engine.preview(switched, environmentID: fixture.environment.id)
        XCTAssertFalse(preview.canApply)
        XCTAssertEqual(preview.tools.first?.removedIDs, [])
        let conflict = try XCTUnwrap(preview.tools.first?.conflicts.first)
        XCTAssertEqual(conflict.kind, .remove)
        let confirmed = try fixture.engine.preview(switched, environmentID: fixture.environment.id, confirmedConflicts: [conflict])
        XCTAssertEqual(confirmed.tools.first?.removedIDs, ["collision"])
        try write(Data(#"{"mcpServers":{"collision":{"command":"edited again"},"independent":{"command":"other"}}}"#.utf8),
                  to: config)
        XCTAssertThrowsError(try fixture.engine.apply(confirmed))
        XCTAssertEqual(try fixture.engine.backups(environmentID: fixture.environment.id).count, 1)
        XCTAssertFalse(try fixture.engine.preview(switched, environmentID: fixture.environment.id,
                                                  confirmedConflicts: [conflict]).canApply)
        let refreshed = try fixture.engine.preview(switched, environmentID: fixture.environment.id)
        let refreshedConflict = try XCTUnwrap(refreshed.tools.first?.conflicts.first)
        let removal = try fixture.engine.preview(switched, environmentID: fixture.environment.id,
                                                 confirmedConflicts: [refreshedConflict])
        XCTAssertTrue(try fixture.engine.apply(removal).succeeded)
        XCTAssertEqual(try AgentAdapter(.cursor).read(Data(contentsOf: config)).map(\.id), ["independent"])
    }

    func testPreviewDistinguishesCreationFromUpdatesWhileAnInvalidFileBlocksApply() throws {
        let fixture = try Fixture(tools: [.antigravity, .codex, .cursor])
        let invalid = fixture.config(.antigravity)
        let invalidData = Data("invalid JSON".utf8)
        try write(invalidData, to: invalid)
        try write(Data("{}".utf8), to: fixture.config(.cursor))

        let preview = try fixture.engine.preview(fixture.registry, environmentID: fixture.environment.id)
        XCTAssertEqual(preview.tools.filter(\.createsFile).map(\.tool), [.codex])
        XCTAssertEqual(preview.tools.filter { $0.hasChanges && !$0.createsFile }.map(\.tool), [.cursor])
        XCTAssertEqual(preview.tools.filter { $0.error != nil }.map(\.tool), [.antigravity])
        XCTAssertFalse(preview.canApply)
        XCTAssertThrowsError(try fixture.engine.apply(preview))
        XCTAssertEqual(try Data(contentsOf: invalid), invalidData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.config(.codex).path))

        try write(Data("{}".utf8), to: invalid)
        let repaired = try fixture.engine.preview(fixture.registry, environmentID: fixture.environment.id)
        XCTAssertTrue(repaired.canApply)
        XCTAssertEqual(repaired.changeCount, 3)
    }

    func testBlankJSONConfigurationsCanBeInitializedAndRestored() throws {
        let inputs: [ToolID: Data] = [
            .antigravity: Data(),
            .cursor: Data(" \t\r\n".utf8),
            .pi: Data("\u{FEFF}\n".utf8)
        ]
        let fixture = try Fixture(tools: Set(inputs.keys))
        for (tool, bytes) in inputs { try write(bytes, to: fixture.config(tool)) }

        var emptyProfile = fixture.registry
        emptyProfile.profiles[0].serverIDs = []
        let unchanged = try fixture.engine.preview(emptyProfile, environmentID: fixture.environment.id)
        XCTAssertTrue(unchanged.tools.allSatisfy { $0.error == nil })
        XCTAssertEqual(unchanged.changeCount, 0)
        XCTAssertFalse(unchanged.canApply)

        let preview = try fixture.engine.preview(fixture.registry, environmentID: fixture.environment.id)
        XCTAssertEqual(preview.changeCount, inputs.count)
        XCTAssertTrue(preview.tools.allSatisfy { $0.error == nil && !$0.createsFile })
        XCTAssertTrue(try fixture.engine.apply(preview).succeeded)
        let backups = try fixture.engine.backups(environmentID: fixture.environment.id)
        XCTAssertEqual(Set(backups.map(\.tool)), Set(inputs.keys))
        for backup in backups {
            XCTAssertTrue(backup.existed)
            let file = fixture.config(backup.tool)
            XCTAssertEqual(try AgentAdapter(backup.tool).read(Data(contentsOf: file)).map(\.id), ["collision"])
            let restore = try fixture.engine.previewRestore(backup, environmentID: fixture.environment.id)
            XCTAssertTrue(try fixture.engine.restore(restore).succeeded)
            XCTAssertEqual(try Data(contentsOf: file), try XCTUnwrap(inputs[backup.tool]))
        }
    }

    func testRestoreOriginalAbsenceAndResistDestinationChanges() throws {
        let fixture = try Fixture()
        let config = fixture.config(.cursor)
        let preview = try fixture.engine.preview(fixture.registry, environmentID: fixture.environment.id)
        XCTAssertEqual(preview.tools.filter(\.createsFile).map(\.tool), [.cursor])
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path))
        _ = try fixture.engine.apply(preview)
        let snapshot = try XCTUnwrap(fixture.engine.backups(environmentID: fixture.environment.id).first)
        XCTAssertEqual(snapshot.target, .local)
        XCTAssertFalse(snapshot.existed)

        let restore = try fixture.engine.previewRestore(snapshot, environmentID: fixture.environment.id)
        XCTAssertTrue(restore.hasChanges)
        var retargeted = fixture.registry
        retargeted.environments[0].target = .ssh("another-host")
        try fixture.engine.store.save(retargeted, replacing: fixture.registry)
        XCTAssertThrowsError(try fixture.engine.restore(restore))
        XCTAssertTrue(FileManager.default.fileExists(atPath: config.path))

        try fixture.engine.store.save(fixture.registry, replacing: retargeted)
        XCTAssertEqual(try fixture.engine.restore(restore).tools.first?.status, .applied)
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path))
    }

    func testDisconnectRollsBackVerifiedToolAndReconcilesUnknownWriteAfterReconnect() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let remote = DisconnectingAccess(home: home)
        let fixture = try Fixture(target: .ssh("build-host"), tools: [.claudeCode, .cursor]) { _ in remote }
        let preview = try fixture.engine.preview(fixture.registry, environmentID: fixture.environment.id)

        let applied = try fixture.engine.apply(preview)
        XCTAssertEqual(applied.tools.map(\.status), [.rolledBack, .unknown])
        XCTAssertNil(try remote.read(home.appendingPathComponent(ToolID.claudeCode.relativePath).path).data)
        XCTAssertEqual(try fixture.engine.backups(environmentID: fixture.environment.id).count, 2)
        XCTAssertFalse(try fixture.engine.preview(fixture.registry, environmentID: fixture.environment.id).canApply)
        XCTAssertTrue(try fixture.engine.hasPendingReconciliation(environmentID: fixture.environment.id))

        remote.reconnect()
        let engine = SyncEngine(store: fixture.engine.store, fileAccess: { _ in remote })
        let pending = try engine.preview(fixture.registry, environmentID: fixture.environment.id)
        XCTAssertFalse(pending.canApply)
        XCTAssertTrue(pending.tools.contains(where: \.requiresReconciliation))
        XCTAssertEqual(try engine.reconcile(environmentID: fixture.environment.id).tools.map(\.status), [.applied])
        XCTAssertTrue(try engine.reconcile(environmentID: fixture.environment.id).tools.isEmpty)

        var edited = fixture.registry
        edited.profiles[0].serverIDs = []
        try engine.store.save(edited, replacing: fixture.registry)
        let removal = try engine.preview(edited, environmentID: fixture.environment.id)
        XCTAssertEqual(removal.tools.first(where: { $0.tool == .cursor })?.removedIDs, ["collision"])
        XCTAssertEqual(removal.tools.first(where: { $0.tool == .claudeCode })?.removedIDs, [])
    }

    func testStaleWritePreservesExternallyWrittenProposedBytes() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let access = DisconnectingAccess(home: home, disconnectOnWrite: false, externalWriteOnReplace: true)
        let fixture = try Fixture(target: .ssh("work"), tools: [.claudeCode, .cursor]) { _ in access }

        let result = try fixture.engine.apply(fixture.engine.preview(fixture.registry, environmentID: fixture.environment.id))

        XCTAssertEqual(result.tools.map(\.status), [.rolledBack, .failed])
        XCTAssertNil(try access.read(home.appendingPathComponent(ToolID.claudeCode.relativePath).path).data)
        let external = try access.read(home.appendingPathComponent(ToolID.cursor.relativePath).path)
        XCTAssertEqual(try AgentAdapter(.cursor).read(external.data).map(\.id), ["collision"])
        XCTAssertFalse(try fixture.engine.hasPendingReconciliation(environmentID: fixture.environment.id))
    }

    func testRegistrySavePreservesEnvironmentWithPendingReconciliation() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let access = DisconnectingAccess(home: home)
        let fixture = try Fixture(target: .ssh("work"), tools: [.cursor]) { _ in access }
        let store = fixture.engine.store
        let original = try store.load()
        var removed = original
        removed.environments = []
        var retargeted = original
        retargeted.environments[0].target = .ssh("different")

        let preview = try fixture.engine.preview(original, environmentID: fixture.environment.id)
        XCTAssertEqual(try fixture.engine.apply(preview).tools.map(\.status), [.unknown])
        XCTAssertThrowsError(try store.save(removed, replacing: original))
        XCTAssertThrowsError(try store.save(retargeted, replacing: original))
        XCTAssertEqual(try store.load(), original)

        access.reconnect()
        XCTAssertEqual(try fixture.engine.reconcile(environmentID: fixture.environment.id).tools.map(\.status), [.applied])
        try store.save(retargeted, replacing: original)
        try store.save(removed, replacing: retargeted)
    }

    func testChangedEffectiveSSHConnectionInvalidatesPreviewAndBackup() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let remote = DisconnectingAccess(home: home, disconnectOnWrite: false)
        let fixture = try Fixture(target: .ssh("work")) { _ in remote }
        let preview = try fixture.engine.preview(fixture.registry, environmentID: fixture.environment.id)
        remote.retarget("new-host")
        XCTAssertThrowsError(try fixture.engine.apply(preview))
        XCTAssertTrue(try fixture.engine.backups(environmentID: fixture.environment.id).isEmpty)

        _ = try fixture.engine.apply(fixture.engine.preview(fixture.registry, environmentID: fixture.environment.id))
        let backup = try XCTUnwrap(fixture.engine.backups(environmentID: fixture.environment.id).first)
        remote.retarget("another-host")
        XCTAssertThrowsError(try fixture.engine.previewRestore(backup, environmentID: fixture.environment.id))

        var edited = fixture.registry
        edited.profiles[0].serverIDs = []
        try fixture.engine.store.save(edited, replacing: fixture.registry)
        let empty = try fixture.engine.preview(edited, environmentID: fixture.environment.id)
        XCTAssertFalse(empty.canApply)
        XCTAssertEqual(empty.tools.first?.removedIDs, [])
    }

    func testEnvironmentPathAliasesCannotWriteTheSameFileOrEnterTheStateDirectory() throws {
        let fixture = try Fixture(tools: [.cursor, .claudeCode])
        let symlink = fixture.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: fixture.root)
        var edited = fixture.registry
        edited.environments[0].customPaths = [
            .cursor: fixture.root.appendingPathComponent("config/config.json").path,
            .claudeCode: symlink.appendingPathComponent("config/config.json").path
        ]
        try fixture.engine.store.save(edited, replacing: fixture.registry)
        let collision = try fixture.engine.preview(edited, environmentID: fixture.environment.id)
        XCTAssertFalse(collision.canApply)
        XCTAssertTrue(collision.tools.allSatisfy { $0.error != nil })
        XCTAssertTrue(try fixture.engine.backups(environmentID: fixture.environment.id).isEmpty)

        var privatePath = edited
        privatePath.environments[0].customPaths = [.cursor: symlink.appendingPathComponent("state/registry.json").path]
        try fixture.engine.store.save(privatePath, replacing: edited)
        let blocked = try fixture.engine.preview(privatePath, environmentID: fixture.environment.id)
        XCTAssertFalse(blocked.canApply)
        XCTAssertNotNil(blocked.tools.first(where: { $0.tool == .cursor })?.error)
    }

    func testEnvironmentReceiptAndBackupAreIsolatedEvenWhenTwoEnvironmentsUseTheSameFile() throws {
        let fixture = try Fixture()
        _ = try fixture.engine.apply(fixture.engine.preview(fixture.registry, environmentID: fixture.environment.id))
        let backup = try XCTUnwrap(fixture.engine.backups(environmentID: fixture.environment.id).first)
        let config = fixture.config(.cursor)

        var edited = fixture.registry
        let empty = MCPProfile(name: "Empty")
        let other = MCPEnvironment(name: "Other", profileID: empty.id, enabledTools: [.cursor])
        edited.profiles.append(empty)
        edited.environments.append(other)
        try fixture.engine.store.save(edited, replacing: fixture.registry)

        let untouched = try fixture.engine.preview(edited, environmentID: other.id)
        XCTAssertFalse(untouched.canApply)
        XCTAssertEqual(untouched.tools.first?.removedIDs, [])
        XCTAssertTrue(try fixture.engine.backups(environmentID: other.id).isEmpty)
        XCTAssertThrowsError(try fixture.engine.previewRestore(backup, environmentID: other.id))

        var switched = edited
        switched.environments[0].profileID = empty.id
        try fixture.engine.store.save(switched, replacing: edited)
        let removal = try fixture.engine.preview(switched, environmentID: fixture.environment.id)
        XCTAssertEqual(removal.tools.first?.removedIDs, ["collision"])
        XCTAssertTrue(try fixture.engine.apply(removal).succeeded)
        XCTAssertTrue(try AgentAdapter(.cursor).read(Data(contentsOf: config)).isEmpty)
    }

    private final class DisconnectingAccess: EnvironmentFileAccess, @unchecked Sendable {
        private let local: SystemEnvironmentFileAccess
        private let lock = NSLock()
        private var state = State.ready
        private var connection = "original-host"
        private let disconnectOnWrite: Bool
        private let externalWriteOnReplace: Bool
        private enum State { case ready, disconnected, reconnected }
        private struct Disconnected: Error {}

        init(home: URL, disconnectOnWrite: Bool = true, externalWriteOnReplace: Bool = false) {
            local = SystemEnvironmentFileAccess(target: .local, home: home)
            self.disconnectOnWrite = disconnectOnWrite
            self.externalWriteOnReplace = externalWriteOnReplace
        }

        func connectionIdentity() throws -> String? {
            lock.withLock { connection }
        }

        func retarget(_ connection: String) {
            lock.withLock { self.connection = connection }
        }

        func reconnect() {
            lock.withLock { state = .reconnected }
        }

        func resolvePath(_ path: String, for tool: ToolID) throws -> String {
            try local.resolvePath(path, for: tool)
        }

        func read(_ path: String) throws -> EnvironmentFileSnapshot {
            try lock.withLock {
                if path.hasSuffix(ToolID.cursor.relativePath), state == .disconnected { throw Disconnected() }
                return try local.read(path)
            }
        }

        func replace(_ path: String, expected: EnvironmentFileSnapshot, with snapshot: EnvironmentFileSnapshot) throws {
            try lock.withLock {
                if externalWriteOnReplace, path.hasSuffix(ToolID.cursor.relativePath), state == .ready {
                    try local.replace(path, expected: expected, with: snapshot)
                    state = .reconnected
                }
                try local.replace(path, expected: expected, with: snapshot)
                if disconnectOnWrite, path.hasSuffix(ToolID.cursor.relativePath), state == .ready {
                    state = .disconnected
                    throw Disconnected()
                }
            }
        }
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine: SyncEngine
        let environment: MCPEnvironment
        var registry = Registry()

        init(target: EnvironmentTarget = .local, tools: Set<ToolID> = [.cursor],
             fileAccess: SyncEngine.FileAccessFactory? = nil) throws {
            engine = SyncEngine(store: RegistryStore(directory: root.appendingPathComponent("state")),
                                home: root.appendingPathComponent("home"), environment: [:], fileAccess: fileAccess)
            let profile = MCPProfile(id: UUID(), name: "Development", serverIDs: ["collision"])
            environment = MCPEnvironment(id: UUID(), name: "Development host", target: target,
                                         profileID: profile.id, enabledTools: tools, customPaths: [:])
            registry.profiles = [profile]
            registry.environments = [environment]
            registry.servers = [MCPServer(id: "collision", transport: .stdio(command: "managed", args: [], env: [:]))]
            try engine.store.save(registry, replacing: Registry())
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func config(_ tool: ToolID) -> URL { engine.home.appendingPathComponent(tool.relativePath) }
    }
}
