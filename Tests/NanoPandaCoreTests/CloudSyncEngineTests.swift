import Foundation
import XCTest
@testable import NanoPandaCore

final class CloudSyncEngineTests: XCTestCase {
    func testProfilesSyncAndCloudDeletionPreservesLocalEnvironmentForRebinding() async throws {
        let fixture = try Fixture()
        let shared = server("shared")
        let profile = MCPProfile(name: "Development", serverIDs: [shared.id])
        let (firstEngine, secondEngine) = try await fixture.connect()
        let initial = try fixture.first.load()
        var first = initial
        first.servers = [shared]
        first.profiles[0].serverIDs = [shared.id]
        first.profiles.append(profile)
        first.environments[0].customPaths[.codex] = "/first/codex.toml"
        try fixture.first.save(first, replacing: initial)
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()

        let pulled = try fixture.second.load()
        XCTAssertEqual(pulled.profiles.first, first.profiles.first)
        XCTAssertEqual(pulled.profiles.last, profile)
        XCTAssertEqual(pulled.environments, initial.environments)
        let agentFile = fixture.directory.appendingPathComponent("agent.toml")
        let agentBytes = Data("# local Agent configuration".utf8)
        try agentBytes.write(to: agentFile)
        let environment = MCPEnvironment(
            name: "NAS", target: .ssh("nas"), profileID: profile.id,
            enabledTools: [.codex], customPaths: [.codex: agentFile.path]
        )
        var second = pulled
        second.environments.append(environment)
        try fixture.second.save(second, replacing: pulled)
        let localChanges = try await secondEngine.hasUnsyncedRegistryChanges()
        XCTAssertFalse(localChanges)

        var deletion = try fixture.first.load()
        try deletion.removeProfile(id: profile.id)
        try fixture.first.save(deletion, replacing: fixture.first.load())
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()

        let unbound = try fixture.second.load()
        XCTAssertFalse(unbound.profiles.contains { $0.id == profile.id })
        XCTAssertEqual(unbound.environments.last, environment)
        var rebound = unbound
        rebound.environments[1].profileID = initial.profiles[0].id
        try fixture.second.save(rebound, replacing: unbound)
        XCTAssertEqual(try fixture.first.load().environments, first.environments)
        XCTAssertEqual(try Data(contentsOf: agentFile), agentBytes)
    }

    func testRegistryDefaultsAndCatalogMembershipValidation() throws {
        let fixture = try Fixture()
        let legacy = Data(#"{"servers":[],"customPaths":[],"receipts":[]}"#.utf8)
        let empty = try JSONDecoder().decode(Registry.self, from: legacy)
        XCTAssertEqual(empty, Registry())
        XCTAssertEqual(empty.environments.map(\.profileID), empty.profiles.map(\.id))
        XCTAssertEqual(empty.environments.map(\.target), [.local])

        var workspace = empty
        let original = server("original")
        workspace.servers = [original]
        workspace.profiles[0].serverIDs = [original.id]
        try fixture.first.save(workspace, replacing: empty)

        var invalid = workspace
        invalid.profiles.removeAll()
        XCTAssertThrowsError(try fixture.first.save(invalid, replacing: workspace))
        invalid = workspace
        invalid.profiles[0].serverIDs.insert("missing")
        XCTAssertThrowsError(try fixture.first.save(invalid, replacing: workspace))
        invalid = workspace
        invalid.environments[0].target = .ssh("-proxy")
        XCTAssertThrowsError(try fixture.first.save(invalid, replacing: workspace))

        var edited = workspace
        try edited.upsertServer(server("renamed"), replacing: original.id)
        XCTAssertEqual(edited.profiles[0].serverIDs, ["renamed"])
        try fixture.first.save(edited, replacing: workspace)
        var removed = edited
        removed.removeServer(id: "renamed")
        try fixture.first.save(removed, replacing: edited)
        XCTAssertEqual(try fixture.first.load(), empty)
    }

    func testProfileEditVersusDeletionExposesBothVersionsAndRejectsStaleChoice() async throws {
        let fixture = try Fixture()
        let shared = server("shared")
        let profile = MCPProfile(name: "Development", serverIDs: [shared.id])
        var initial = registry([shared])
        initial.profiles.append(profile)
        try fixture.first.save(initial, replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()

        var first = initial
        try first.removeProfile(id: profile.id)
        try fixture.first.save(first, replacing: initial)
        _ = try await firstEngine.synchronize()
        var second = initial
        second.profiles[1].name = "Development on second"
        try fixture.second.save(second, replacing: initial)

        guard case let .conflicts(preview) = try await secondEngine.synchronize(),
              let conflict = preview.conflicts.first else { return XCTFail("Expected a Profile conflict") }
        XCTAssertEqual(conflict.profileID, profile.id)
        XCTAssertEqual(conflict.baseProfile, profile)
        XCTAssertEqual(conflict.localProfile, second.profiles[1])
        XCTAssertNil(conflict.remoteProfile)
        let reviewed = try preview.resolve(choices: [conflict.id: .remote])

        let deleted = first
        var restored = profile
        restored.serverIDs = []
        first.profiles.append(restored)
        try fixture.first.save(first, replacing: deleted)
        _ = try await firstEngine.synchronize()
        guard case let .conflicts(refreshed) = try await secondEngine.synchronize(resolution: reviewed),
              let updated = refreshed.conflicts.first else { return XCTFail("Expected a refreshed Profile conflict") }
        XCTAssertEqual(updated.remoteProfile, restored)
        _ = try await secondEngine.synchronize(resolution: refreshed.resolve(choices: [updated.id: .remote]))
        XCTAssertEqual(try fixture.second.load().profiles.last, restored)
    }

    func testCatalogDeletionVersusNewProfileMembershipRequiresChoiceInBothDirections() async throws {
        for deletionIsRemote in [true, false] {
            let fixture = try Fixture()
            let shared = server("shared")
            let initial = registry([shared])
            try fixture.first.save(initial, replacing: Registry())
            let (firstEngine, secondEngine) = try await fixture.connect()
            _ = try await firstEngine.synchronize()
            _ = try await secondEngine.synchronize()

            let profile = MCPProfile(name: "Development", serverIDs: [shared.id])
            var withMembership = initial
            withMembership.profiles.append(profile)
            var deleted = initial
            deleted.removeServer(id: shared.id)
            try fixture.first.save(deletionIsRemote ? deleted : withMembership, replacing: initial)
            try fixture.second.save(deletionIsRemote ? withMembership : deleted, replacing: initial)
            _ = try await firstEngine.synchronize()

            guard case let .conflicts(preview) = try await secondEngine.synchronize() else {
                return XCTFail("Expected a conflict between catalog deletion and Profile membership")
            }
            XCTAssertEqual(preview.conflicts.map(\.id), [shared.id])
            let conflict = try XCTUnwrap(preview.conflicts.first)
            XCTAssertEqual(conflict.addedMembershipProfiles, [profile.name])
            XCTAssertEqual(conflict.local?.id, deletionIsRemote ? shared.id : nil)
            XCTAssertEqual(conflict.remote?.id, deletionIsRemote ? nil : shared.id)

            _ = try await secondEngine.synchronize(resolution: preview.resolve(choices: [shared.id: .local]))
            _ = try await firstEngine.synchronize()
            for store in [fixture.first, fixture.second] {
                let resolved = try store.load()
                XCTAssertEqual(resolved.servers.map(\.id), deletionIsRemote ? [shared.id] : [])
                XCTAssertEqual(resolved.profiles.last?.id, profile.id)
                XCTAssertEqual(resolved.profiles.last?.serverIDs, deletionIsRemote ? [shared.id] : [])
            }
        }
    }

    func testProfileSnapshotSelectionRestoresMissingCatalogMembersAndKeepsEnvironment() async throws {
        let fixture = try Fixture()
        let shared = server("shared")
        let profile = MCPProfile(name: "Development", serverIDs: [shared.id])
        let environment = MCPEnvironment(name: "Remote", target: .ssh("nas"), profileID: profile.id)
        var original = registry([shared])
        original.profiles.append(profile)
        original.environments.append(environment)
        try fixture.first.save(original, replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()
        let snapshot = try await firstEngine.createSnapshot(note: nil, sourceDevice: "first")
        XCTAssertEqual(snapshot.profileCount, 2)

        let secondInitial = try fixture.second.load()
        var deletion = secondInitial
        try deletion.removeProfile(id: profile.id)
        deletion.removeServer(id: shared.id)
        try fixture.second.save(deletion, replacing: secondInitial)
        _ = try await secondEngine.synchronize()
        _ = try await firstEngine.synchronize()

        let preview = try await firstEngine.previewSnapshot(snapshot.id)
        let change = try XCTUnwrap(preview.changes.first { $0.profileID == profile.id })
        XCTAssertEqual(change.kind, .added)
        XCTAssertEqual(change.targetProfile, profile)
        _ = try await firstEngine.restoreSnapshot(preview, selectedIDs: [change.id])
        _ = try await secondEngine.synchronize()
        let restored = try fixture.first.load()
        XCTAssertEqual(restored.profiles, original.profiles)
        XCTAssertEqual(restored.servers, original.servers)
        XCTAssertEqual(restored.environments, original.environments)
        XCTAssertEqual(try fixture.second.load().profiles.last, profile)
        XCTAssertEqual(try fixture.second.load().servers, [shared])
        XCTAssertEqual(try fixture.second.load().environments, Registry().environments)
    }

    func testLegacyFullSnapshotPreservesProfilesFromTheCurrentCloudWorkspace() async throws {
        struct LegacySnapshot: Encodable {
            let version = 1
            let id: String
            let date = Date()
            let sourceDevice = "legacy"
            let servers: [MCPServer]
        }
        let fixture = try Fixture()
        let shared = server("shared")
        let legacy = LegacySnapshot(id: UUID().uuidString.lowercased(), servers: [shared])
        let bytes = try CloudEnvelope.encode(legacy, kind: .snapshot, encryption: fixture.configuration.encryption)
        let key = fixture.configuration.target.snapshotPrefix + legacy.id + ".json"
        await fixture.service.store(bytes, at: "/" + key)
        let profile = MCPProfile(name: "Remote Profile", serverIDs: [shared.id])
        var remote = registry([shared])
        remote.profiles.append(profile)
        try fixture.second.save(remote, replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await secondEngine.synchronize()

        let preview = try await firstEngine.previewSnapshot(legacy.id)
        let change = try XCTUnwrap(preview.changes.first { $0.profileID == profile.id })
        XCTAssertEqual(change.kind, .added)
        XCTAssertTrue(preview.remoteChanges.isEmpty)
        _ = try await firstEngine.restoreSnapshot(preview)
        _ = try await secondEngine.synchronize()
        XCTAssertEqual(try fixture.first.load().profiles, remote.profiles)
        XCTAssertEqual(try fixture.second.load().profiles, remote.profiles)
    }

    func testTwoDevicesPreserveLocalToolStateAndPropagateRename() async throws {
        let fixture = try Fixture()
        let first = fixture.first
        let second = fixture.second
        let original = server("original")
        try first.save(registry([original]), replacing: Registry())
        let agentFile = fixture.directory.appendingPathComponent("agent.toml")
        let agentBytes = Data("# user's local Agent configuration".utf8)
        try agentBytes.write(to: agentFile)
        var secondRegistry = Registry()
        secondRegistry.customPaths[.codex] = agentFile.path
        secondRegistry.receipts[.codex] = SyncReceipt(path: agentFile.path, digest: "local", managedIDs: ["external"])
        try second.save(secondRegistry, replacing: Registry())

        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()
        XCTAssertEqual(try second.load().servers, [original])

        var renamed = original
        renamed.id = "renamed"
        try first.save(registry([renamed]), replacing: registry([original]))
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()
        XCTAssertEqual(try second.load().servers, [renamed])
        XCTAssertEqual(try second.load().customPaths, secondRegistry.customPaths)
        XCTAssertEqual(try second.load().receipts, secondRegistry.receipts)
        XCTAssertEqual(try Data(contentsOf: agentFile), agentBytes)
    }

    func testFirstBindingRequiresAChoiceForChangedAndPreviouslyDeletedNames() async throws {
        let fixture = try Fixture()
        let shared = server("shared")
        let deleted = server("deleted")
        try fixture.first.save(registry([shared, deleted]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        try fixture.first.save(registry([shared]), replacing: registry([shared, deleted]))
        _ = try await firstEngine.synchronize()

        let local = server("shared", notes: "offline local edit")
        let unrelated = server("additional")
        try fixture.second.save(registry([local, deleted, unrelated]), replacing: Registry())
        let result = try await secondEngine.synchronize()
        guard case let .conflicts(preview) = result else { return XCTFail("Expected conflicts") }
        XCTAssertEqual(preview.conflicts.map(\.id), ["deleted", "shared"])
        XCTAssertNil(preview.conflicts.first?.remote)
        XCTAssertThrowsError(try preview.resolve(choices: ["deleted": .remote]))
        XCTAssertEqual(try fixture.second.load(), registry([local, deleted, unrelated]))

        let resolution = try preview.resolve(choices: ["deleted": .remote, "shared": .local])
        _ = try await secondEngine.synchronize(resolution: resolution)
        _ = try await firstEngine.synchronize()
        XCTAssertEqual(Set(try fixture.first.load().servers.map(\.id)), ["shared", "additional"])
        XCTAssertEqual(try fixture.first.load().servers.first, local)
    }

    func testConcurrentEditAndDeleteAreBoundToTheReviewedRemoteRevision() async throws {
        let fixture = try Fixture()
        let original = server("shared")
        try fixture.first.save(registry([original]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()

        try fixture.first.save(Registry(), replacing: registry([original]))
        let local = server("shared", notes: "device two")
        try fixture.second.save(registry([local]), replacing: registry([original]))
        _ = try await firstEngine.synchronize()
        let result = try await secondEngine.synchronize()
        guard case let .conflicts(preview) = result else { return XCTFail("Expected edit/delete conflict") }
        XCTAssertEqual(preview.conflicts.first?.base, original)
        XCTAssertEqual(preview.conflicts.first?.local, local)
        XCTAssertNil(preview.conflicts.first?.remote)
        let obsolete = try preview.resolve(choices: ["shared": .remote])

        let newer = server("shared", notes: "newer remote revision")
        try fixture.first.save(registry([newer]), replacing: Registry())
        _ = try await firstEngine.synchronize()
        let refreshed = try await secondEngine.synchronize(resolution: obsolete)
        guard case let .conflicts(latest) = refreshed else { return XCTFail("Expected refreshed conflict") }
        XCTAssertEqual(latest.conflicts.first?.remote, newer)
        XCTAssertEqual(try fixture.second.load().servers, [local])
        let resolution = try latest.resolve(choices: ["shared": .remote])
        _ = try await secondEngine.synchronize(resolution: resolution)
        XCTAssertEqual(try fixture.second.load().servers, [newer])
    }

    func testS3ConditionalRaceRereadsAndMergesDisjointChanges() async throws {
        let fixture = try Fixture(useS3: true)
        let firstOriginal = server("first")
        let secondOriginal = server("second")
        let original = registry([firstOriginal, secondOriginal])
        try fixture.first.save(original, replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()

        let firstEdit = server("first", notes: "first edit")
        let secondEdit = server("second", notes: "second edit")
        try fixture.first.save(registry([firstEdit, secondOriginal]), replacing: original)
        try fixture.second.save(registry([firstOriginal, secondEdit]), replacing: original)
        await fixture.service.interceptNextMainWrite {
            _ = try await secondEngine.synchronize()
        }
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()

        XCTAssertEqual(try fixture.first.load(), registry([firstEdit, secondEdit]))
        XCTAssertEqual(try fixture.second.load(), registry([firstEdit, secondEdit]))
    }

    func testWebDAVFallbackRereadsBeforeUnconditionalWrite() async throws {
        let fixture = try Fixture()
        let original = server("shared")
        try fixture.first.save(registry([original]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()

        let firstAddition = server("local-addition")
        let remoteAddition = server("remote-addition")
        try fixture.first.save(registry([original, firstAddition]), replacing: registry([original]))
        try fixture.second.save(registry([original, remoteAddition]), replacing: registry([original]))
        await fixture.service.rejectNextConditionalWrite {
            _ = try await secondEngine.synchronize()
        }
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()

        let expected = Set([original.id, firstAddition.id, remoteAddition.id])
        XCTAssertEqual(Set(try fixture.first.load().servers.map(\.id)), expected)
        XCTAssertEqual(Set(try fixture.second.load().servers.map(\.id)), expected)
    }

    func testWebDAVIgnoredConditionsUseFreshRemoteReadBeforeWriting() async throws {
        let fixture = try Fixture()
        let original = server("shared")
        try fixture.first.save(registry([original]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()
        let firstAddition = server("local-addition")
        let secondAddition = server("remote-addition")
        try fixture.first.save(registry([original, firstAddition]), replacing: registry([original]))
        try fixture.second.save(registry([original, secondAddition]), replacing: registry([original]))
        await fixture.service.ignoreWriteConditionsAndInterceptRead {
            _ = try await secondEngine.synchronize()
        }
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()

        let expected = Set([original.id, firstAddition.id, secondAddition.id])
        XCTAssertEqual(Set(try fixture.first.load().servers.map(\.id)), expected)
        XCTAssertEqual(Set(try fixture.second.load().servers.map(\.id)), expected)
    }

    func testInterruptedLocalCommitRecoversPulledAndNewLocalEntries() async throws {
        let fixture = try Fixture()
        let original = server("shared")
        try fixture.first.save(registry([original]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()

        let firstEdit = server("shared", notes: "edited on first")
        let secondAddition = server("added on second")
        let late = server("late local edit")
        let beforeWrite = registry([firstEdit])
        let afterWrite = registry([firstEdit, late])
        try fixture.first.save(beforeWrite, replacing: registry([original]))
        try fixture.second.save(registry([original, secondAddition]), replacing: registry([original]))
        _ = try await secondEngine.synchronize()
        let firstDirectory = fixture.first.directory
        await fixture.service.interceptNextMainWrite {
            try RegistryStore(directory: firstDirectory).save(afterWrite, replacing: beforeWrite)
        }
        do {
            _ = try await firstEngine.synchronize()
            XCTFail("Expected local compare-and-replace to reject the concurrent edit")
        } catch PandaError.stale {
            XCTAssertEqual(try fixture.first.load(), afterWrite)
        }

        // Use a new engine to exercise recovery after an app restart.
        _ = try await fixture.engine(for: fixture.first).synchronize()
        _ = try await secondEngine.synchronize()
        let expected = Set([firstEdit.id, secondAddition.id, late.id])
        XCTAssertEqual(Set(try fixture.first.load().servers.map(\.id)), expected)
        XCTAssertEqual(Set(try fixture.second.load().servers.map(\.id)), expected)
    }

    func testSnapshotLifecycleRestoresSelectedAndEntireRegistryWithoutWritingAgentFiles() async throws {
        let fixture = try Fixture()
        let original = server("shared")
        let deletedLater = server("restored")
        let initial = registry([original, deletedLater])
        try fixture.first.save(initial, replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()
        let snapshot = try await firstEngine.createSnapshot(note: "migration credentials", sourceDevice: "Mac One")
        XCTAssertEqual(snapshot.serverCount, 2)
        let snapshotData = await fixture.service.snapshotBytes()
        XCTAssertFalse(String(decoding: try XCTUnwrap(snapshotData), as: UTF8.self).contains("migration credentials"))

        let updated = server("shared", notes: "current")
        let added = server("new")
        let agentFile = fixture.directory.appendingPathComponent("claude.json")
        let agentBytes = Data(#"{"unmanaged":true}"#.utf8)
        try agentBytes.write(to: agentFile)
        var current = registry([updated, added])
        current.customPaths[.claudeCode] = agentFile.path
        try fixture.first.save(current, replacing: initial)
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()
        await fixture.service.removeMain()
        let available = try await firstEngine.listSnapshots()
        XCTAssertEqual(available, [snapshot])

        let preview = try await firstEngine.previewSnapshot(snapshot.id)
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: preview.changes.map { ($0.id, $0.kind) }),
            ["shared": .modified, "restored": .added, "new": .deleted]
        )
        _ = try await firstEngine.restoreSnapshot(preview, selectedIDs: ["restored"])
        _ = try await secondEngine.synchronize()
        XCTAssertEqual(Set(try fixture.second.load().servers.map(\.id)), ["shared", "restored", "new"])
        XCTAssertEqual(try fixture.first.load().servers.first, updated)

        let latestPreview = try await firstEngine.previewSnapshot(snapshot.id)
        _ = try await firstEngine.restoreSnapshot(latestPreview)
        _ = try await secondEngine.synchronize()
        XCTAssertEqual(Set(try fixture.second.load().servers.map(\.id)), [original.id, deletedLater.id])
        XCTAssertTrue(try fixture.second.load().servers.contains(original))
        XCTAssertTrue(try fixture.second.load().servers.contains(deletedLater))
        XCTAssertEqual(try fixture.first.load().customPaths, current.customPaths)
        XCTAssertEqual(try Data(contentsOf: agentFile), agentBytes)

        let backupDirectory = fixture.first.directory.appendingPathComponent("cloud-registry-backups")
        let backups = try FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil)
        XCTAssertEqual(backups.count, 2)
        for url in backups { XCTAssertEqual(try mode(at: url), 0o600) }
        let prior = try backups.map { try JSONDecoder().decode(Registry.self, from: Data(contentsOf: $0)) }
        XCTAssertTrue(prior.contains(current))

        try await firstEngine.deleteSnapshot(snapshot.id)
        let deleted = try await firstEngine.listSnapshots()
        XCTAssertTrue(deleted.isEmpty)
    }

    func testSnapshotOperationsAreIsolatedByMainObjectKeyWithinOneDirectory() async throws {
        let fixture = try Fixture()
        let firstEngine = fixture.engine(for: fixture.first)
        let secondEngine = fixture.engine(for: fixture.second)
        guard case let .webDAV(target) = fixture.configuration.target else {
            return XCTFail("Expected WebDAV fixture")
        }
        var work = target
        work.objectKey = "profiles/work.json"
        var personal = target
        personal.objectKey = "profiles/personal.json"
        try await firstEngine.saveConfiguration(CloudConfiguration(
            target: .webDAV(work), encryption: fixture.configuration.encryption
        ))
        try await secondEngine.saveConfiguration(CloudConfiguration(
            target: .webDAV(personal), encryption: fixture.configuration.encryption
        ))
        let workSnapshot = try await firstEngine.createSnapshot(note: "Work", sourceDevice: "First device")
        let personalSnapshot = try await secondEngine.createSnapshot(note: "Personal", sourceDevice: "Second device")

        let workHistory = try await firstEngine.listSnapshots()
        XCTAssertEqual(workHistory.map(\.id), [workSnapshot.id])
        let personalHistory = try await secondEngine.listSnapshots()
        XCTAssertEqual(personalHistory.map(\.id), [personalSnapshot.id])
        do {
            _ = try await firstEngine.previewSnapshot(personalSnapshot.id)
            XCTFail("Expected the snapshot ID to be unavailable under a different main object key")
        } catch PandaError.stale {}

        try await firstEngine.deleteSnapshot(personalSnapshot.id)
        try await firstEngine.deleteSnapshot(workSnapshot.id)
        let remainingPersonalHistory = try await secondEngine.listSnapshots()
        XCTAssertEqual(remainingPersonalHistory.map(\.id), [personalSnapshot.id])
    }

    func testWholeSnapshotRestoreDeletesRemoteOnlyEntriesOnFirstBinding() async throws {
        let fixture = try Fixture()
        let recorded = server("recorded")
        let remoteOnly = server("remote-only")
        try fixture.first.save(registry([recorded]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        let snapshot = try await firstEngine.createSnapshot(note: nil, sourceDevice: "First device")
        try fixture.first.save(registry([recorded, remoteOnly]), replacing: registry([recorded]))
        _ = try await firstEngine.synchronize()

        let preview = try await secondEngine.previewSnapshot(snapshot.id)
        XCTAssertEqual(preview.remoteChanges.map(\.id), ["remote-only"])
        XCTAssertEqual(preview.remoteChanges.map(\.kind), [.deleted])
        await fixture.service.failMainRead(after: 1)
        do {
            _ = try await secondEngine.restoreSnapshot(preview)
            XCTFail("Expected the forward sync to be interrupted")
        } catch CloudRemoteError.http(503) {
            XCTAssertEqual(try fixture.second.load().servers, [recorded])
        }
        let localEdit = server("added-after-restore")
        let current = try fixture.second.load()
        try fixture.second.save(registry([recorded, localEdit]), replacing: current)
        _ = try await fixture.engine(for: fixture.second).synchronize()
        _ = try await firstEngine.synchronize()

        XCTAssertEqual(Set(try fixture.first.load().servers.map(\.id)), [recorded.id, localEdit.id])
        XCTAssertEqual(Set(try fixture.second.load().servers.map(\.id)), [recorded.id, localEdit.id])
    }

    func testWholeSnapshotRestoreLeavesNewRemoteChangesForAnotherPreview() async throws {
        let fixture = try Fixture()
        let recorded = server("recorded")
        let remoteOnly = server("remote-only")
        let concurrent = server("concurrent")
        try fixture.first.save(registry([recorded]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        let snapshot = try await firstEngine.createSnapshot(note: nil, sourceDevice: "First device")
        let beforeRemoteEdit = try await secondEngine.previewSnapshot(snapshot.id)
        try fixture.first.save(registry([recorded, remoteOnly]), replacing: try fixture.first.load())
        _ = try await firstEngine.synchronize()

        do {
            _ = try await secondEngine.restoreSnapshot(beforeRemoteEdit)
            XCTFail("Expected the reviewed remote revision to be stale")
        } catch PandaError.stale {
            XCTAssertTrue(try fixture.second.load().servers.isEmpty)
        }

        let preview = try await secondEngine.previewSnapshot(snapshot.id)
        await fixture.service.interceptNextMainWrite {
            let current = try fixture.first.load()
            var edited = current
            edited.servers.append(concurrent)
            try fixture.first.save(edited, replacing: current)
            _ = try await firstEngine.synchronize()
        }
        do {
            _ = try await secondEngine.restoreSnapshot(preview)
            XCTFail("Expected conditional write retry to stop on the unreviewed remote revision")
        } catch PandaError.stale {
            XCTAssertEqual(try fixture.second.load().servers, [recorded])
        }

        let retriedEngine = fixture.engine(for: fixture.second)
        let updated = try await retriedEngine.previewSnapshot(snapshot.id)
        XCTAssertEqual(Set(updated.remoteChanges.map(\.id)), [remoteOnly.id, concurrent.id])
        XCTAssertTrue(updated.remoteChanges.allSatisfy { $0.kind == .deleted })
        _ = try await retriedEngine.restoreSnapshot(updated)
        _ = try await firstEngine.synchronize()
        XCTAssertEqual(try fixture.first.load().servers, [recorded])
    }

    func testSnapshotRestoreAuthenticatesCurrentRemoteBeforeMutatingLocalRegistry() async throws {
        let fixture = try Fixture()
        let recorded = server("recorded")
        try fixture.first.save(registry([recorded]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        let snapshot = try await firstEngine.createSnapshot(note: nil, sourceDevice: "First device")
        let preview = try await secondEngine.previewSnapshot(snapshot.id)
        await fixture.service.damageMain()

        do {
            _ = try await secondEngine.restoreSnapshot(preview)
            XCTFail("Expected restore to reject corrupted remote data")
        } catch PandaError.invalid {
            XCTAssertEqual(try fixture.second.load(), Registry())
        }
    }

    func testSnapshotRestoreRequiresDurableStateBeforeReplacingRegistry() async throws {
        let fixture = try Fixture()
        let recorded = server("recorded")
        try fixture.first.save(registry([recorded]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        let snapshot = try await firstEngine.createSnapshot(note: nil, sourceDevice: "First device")
        let preview = try await secondEngine.previewSnapshot(snapshot.id)
        let stateFile = fixture.second.directory.appendingPathComponent("cloud-baseline.json")
        try FileManager.default.createDirectory(at: stateFile, withIntermediateDirectories: false)

        do {
            _ = try await secondEngine.restoreSnapshot(preview)
            XCTFail("Expected restore to fail with unavailable cloud state")
        } catch PandaError.invalid {
            XCTAssertEqual(try fixture.second.load(), Registry())
        }
    }

    func testUncommittedSnapshotRestoreDoesNotDeleteRemoteEntries() async throws {
        let fixture = try Fixture()
        let recorded = server("recorded")
        let remoteOnly = server("remote-only")
        try fixture.first.save(registry([recorded, remoteOnly]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        try fixture.first.save(registry([recorded]), replacing: try fixture.first.load())
        let snapshot = try await firstEngine.createSnapshot(note: nil, sourceDevice: "First device")
        let preview = try await secondEngine.previewSnapshot(snapshot.id)
        let backup = fixture.second.directory.appendingPathComponent("cloud-registry-backups")
        try Data().write(to: backup)

        do {
            _ = try await secondEngine.restoreSnapshot(preview)
            XCTFail("Expected restore to fail while creating its backup")
        } catch {
            XCTAssertEqual(try fixture.second.load().servers, [])
        }
        try FileManager.default.removeItem(at: backup)
        let reopened = fixture.engine(for: fixture.second)
        _ = try await reopened.synchronize()
        XCTAssertEqual(Set(try fixture.second.load().servers.map(\.id)), [recorded.id, remoteOnly.id])
    }

    func testForceLocalCanReplaceOversizedRemoteObjectUsingItsETag() async throws {
        let fixture = try Fixture()
        let original = server("shared")
        try fixture.first.save(registry([original]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        await fixture.service.oversizeMain()
        do {
            _ = try await firstEngine.synchronize()
            XCTFail("Expected the oversized object to be rejected")
        } catch CloudRemoteError.objectTooLarge {
            XCTAssertEqual(try fixture.first.load().servers, [original])
        }
        _ = try await firstEngine.synchronize(mode: .forceLocal)
        _ = try await secondEngine.synchronize()
        XCTAssertEqual(try fixture.second.load().servers, [original])
    }

    func testForceLocalReplacesDamagedDataAndForceRemoteMakesBackup() async throws {
        let fixture = try Fixture()
        let original = server("shared")
        try fixture.first.save(registry([original]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        await fixture.service.damageMain()
        do {
            _ = try await firstEngine.synchronize()
            XCTFail("Expected the invalid envelope to be rejected")
        } catch {
            XCTAssertEqual(try fixture.first.load().servers, [original])
        }
        _ = try await firstEngine.synchronize(mode: .forceLocal)
        let obsolete = server("local-only")
        try fixture.second.save(registry([obsolete]), replacing: Registry())
        _ = try await secondEngine.synchronize(mode: .forceRemote)
        XCTAssertEqual(try fixture.second.load().servers, [original])
        let backupDirectory = fixture.second.directory.appendingPathComponent("cloud-registry-backups")
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try JSONDecoder().decode(Registry.self, from: Data(contentsOf: backup)), registry([obsolete]))
    }

    func testDisconnectClearsOnlyPrivateCloudState() async throws {
        let fixture = try Fixture()
        let original = server("shared")
        try fixture.first.save(registry([original]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        let config = fixture.first.directory.appendingPathComponent("cloud-configuration.json")
        let baseline = fixture.first.directory.appendingPathComponent("cloud-baseline.json")
        XCTAssertEqual(try mode(at: config), 0o600)
        XCTAssertEqual(try mode(at: baseline), 0o600)
        let restarted = fixture.engine(for: fixture.first)
        let lastSync = try await restarted.lastSyncSummary()
        XCTAssertNotNil(lastSync)
        try await restarted.disconnect()

        let connection = try await restarted.configuration()
        XCTAssertNil(connection)
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: baseline.path))
        XCTAssertEqual(try fixture.first.load().servers, [original])
        _ = try await secondEngine.synchronize()
        XCTAssertEqual(try fixture.second.load().servers, [original])
    }

    private func mode(at url: URL) throws -> Int? {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue
    }

    private func server(_ name: String, notes: String? = "entry note") -> MCPServer {
        MCPServer(
            id: name, transport: .http(url: "https://example.invalid/mcp", headers: ["Authorization": "secret"], bearerTokenEnvVar: nil),
            enabledTools: [.codex], notes: notes, tags: ["open"], updatedAt: Date(timeIntervalSinceReferenceDate: 100),
            perToolOverrides: [.codex: ServerOverride(fields: ["timeout": .integer(10)])]
        )
    }

    private func registry(_ servers: [MCPServer]) -> Registry {
        var store = Registry()
        store.servers = servers
        return store
    }

    func testProfileModeSyncPropagatesExportedCredentials() async throws {
        let fake = try FakeAWSCLI()
        try fake.setExportResponse(profile: "static", stdout: ProfileFixtures.staticJSON, stderr: "", exitCode: 0)
        let fixture = try Fixture(useS3: true, profileCLI: fake, exportJSON: ProfileFixtures.staticJSON)
        let original = server("shared")
        try fixture.first.save(registry([original]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()
        XCTAssertEqual(try fixture.second.load().servers, [original])
    }

    func testProfileModeSyncIncludesSessionTokenWhenTemporary() async throws {
        let fake = try FakeAWSCLI()
        try fake.setExportResponse(profile: "proc", stdout: ProfileFixtures.temporaryJSON, stderr: "", exitCode: 0)
        let fixture = try Fixture(useS3: true, profileCLI: fake, profileName: "proc", exportJSON: ProfileFixtures.temporaryJSON)
        let sawToken = EngineFlagBox()
        await fixture.service.trackAuthorization { request in
            if request.value(forHTTPHeaderField: "x-amz-security-token") == "faketokenproc" {
                sawToken.value = true
            }
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("ASIAFAKEPROC") ?? false)
        }
        let (firstEngine, secondEngine) = try await fixture.connect()
        try fixture.first.save(registry([server("only")]), replacing: Registry())
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()
        XCTAssertTrue(sawToken.value)
    }

    func testS3ProfileConditionalRaceRereadsAndMergesDisjointChanges() async throws {
        let fake = try FakeAWSCLI()
        try fake.setExportResponse(profile: "static", stdout: ProfileFixtures.staticJSON, stderr: "", exitCode: 0)
        let fixture = try Fixture(useS3: true, profileCLI: fake, exportJSON: ProfileFixtures.staticJSON)
        let firstOriginal = server("first")
        let secondOriginal = server("second")
        let original = registry([firstOriginal, secondOriginal])
        try fixture.first.save(original, replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()
        let firstEdit = server("first", notes: "first edit")
        let secondEdit = server("second", notes: "second edit")
        try fixture.first.save(registry([firstEdit, secondOriginal]), replacing: original)
        try fixture.second.save(registry([firstOriginal, secondEdit]), replacing: original)
        await fixture.service.interceptNextMainWrite {
            _ = try await secondEngine.synchronize()
        }
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()
        XCTAssertEqual(try fixture.first.load(), registry([firstEdit, secondEdit]))
    }

    func testManualToProfileSwitchSucceedsAndStripsStoredKeys() async throws {
        let manual = try Fixture(useS3: true)
        let (firstEngine, _) = try await manual.connect()
        let original = server("shared")
        try manual.first.save(registry([original]), replacing: Registry())
        _ = try await firstEngine.synchronize()

        let fake = try FakeAWSCLI()
        try fake.setExportResponse(profile: "static", stdout: ProfileFixtures.staticJSON, stderr: "", exitCode: 0)
        guard case let .s3(oldTarget) = manual.configuration.target else { return XCTFail("expected S3") }
        let profileConfig = CloudConfiguration(
            target: .s3(S3CloudTarget(
                endpoint: oldTarget.endpoint, region: oldTarget.region, bucket: oldTarget.bucket,
                objectKey: oldTarget.objectKey, authentication: .awsProfile(name: "static", cliPath: fake.executable.path),
                pathStyle: oldTarget.pathStyle, allowHTTP: oldTarget.allowHTTP
            )),
            encryption: manual.configuration.encryption
        )
        let configURL = manual.first.directory.appendingPathComponent("cloud-configuration.json")
        try await firstEngine.saveConfiguration(profileConfig)
        let saved = try await firstEngine.configuration()
        guard case let .s3(savedTarget) = saved?.target,
              case .awsProfile = savedTarget.authentication else {
            return XCTFail("expected profile configuration")
        }
        let json = try String(decoding: Data(contentsOf: configURL), as: UTF8.self)
        XCTAssertFalse(json.contains("example-access-key"))
        XCTAssertFalse(json.contains("example-secret"))
        XCTAssertEqual(try mode(at: configURL), 0o600)
        await manual.service.resetMainObjectPutCount()
        let afterSwitch = try await firstEngine.synchronize()
        guard case let .synced(summary) = afterSwitch else {
            return XCTFail("expected synced result after switch")
        }
        XCTAssertFalse(summary.uploaded)
        let mainWrites = await manual.service.recordedMainObjectPuts()
        XCTAssertEqual(mainWrites, 0)
        let unsynced = try await firstEngine.hasUnsyncedRegistryChanges()
        XCTAssertFalse(unsynced)
        XCTAssertEqual(try manual.first.load().servers, [original])
    }

    func testManualToProfileSwitchFailureKeepsManualKeys() async throws {
        let manual = try Fixture(useS3: true)
        let (firstEngine, _) = try await manual.connect()
        try manual.first.save(registry([server("x")]), replacing: Registry())
        _ = try await firstEngine.synchronize()
        let configURL = manual.first.directory.appendingPathComponent("cloud-configuration.json")
        let beforeBytes = try Data(contentsOf: configURL)

        let fake = try FakeAWSCLI()
        try fake.setExportResponse(
            profile: "sso-expired",
            stderr: "aws: [ERROR]: Error when retrieving token from sso: Token has expired and refresh failed\n",
            exitCode: 255
        )
        guard case let .s3(oldTarget) = manual.configuration.target else { return XCTFail("expected S3") }
        let profileConfig = CloudConfiguration(
            target: .s3(S3CloudTarget(
                endpoint: oldTarget.endpoint, region: oldTarget.region, bucket: oldTarget.bucket,
                objectKey: oldTarget.objectKey, authentication: .awsProfile(name: "sso-expired", cliPath: fake.executable.path),
                pathStyle: oldTarget.pathStyle, allowHTTP: oldTarget.allowHTTP
            )),
            encryption: manual.configuration.encryption
        )
        await XCTAssertThrowsErrorAsync(try await firstEngine.saveConfiguration(profileConfig)) { error in
            XCTAssertEqual(error as? AWSCLIError, .ssoLoginRequired(profile: "sso-expired"))
        }
        XCTAssertEqual(try Data(contentsOf: configURL), beforeBytes)
        _ = try await firstEngine.synchronize()
        let kept = try await firstEngine.configuration()?.target
        XCTAssertEqual(kept, manual.configuration.target)
    }

    func testManualToProfileSwitchHTTPFailureKeepsManualConfiguration() async throws {
        let manual = try Fixture(useS3: true)
        let (firstEngine, secondEngine) = try await manual.connect()
        try manual.first.save(registry([server("x")]), replacing: Registry())
        _ = try await firstEngine.synchronize()
        let configURL = manual.first.directory.appendingPathComponent("cloud-configuration.json")
        let beforeBytes = try Data(contentsOf: configURL)

        let fake = try FakeAWSCLI()
        try fake.setExportResponse(profile: "static", stdout: ProfileFixtures.staticJSON, stderr: "", exitCode: 0)
        guard case let .s3(oldTarget) = manual.configuration.target else { return XCTFail("expected S3") }
        let profileTarget = S3CloudTarget(
            endpoint: oldTarget.endpoint, region: oldTarget.region, bucket: oldTarget.bucket,
            objectKey: oldTarget.objectKey, authentication: .awsProfile(name: "static", cliPath: fake.executable.path),
            pathStyle: oldTarget.pathStyle, allowHTTP: oldTarget.allowHTTP
        )
        let engine = CloudSyncEngine(store: manual.first) { request in
            if request.httpMethod == "HEAD" {
                let url = try XCTUnwrap(request.url)
                return (Data(), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)))
            }
            return try await manual.service.execute(request)
        }
        let profileConfig = CloudConfiguration(target: .s3(profileTarget), encryption: manual.configuration.encryption)
        await XCTAssertThrowsErrorAsync(try await engine.saveConfiguration(profileConfig)) { error in
            guard case CloudRemoteError.http(403) = error else {
                return XCTFail("expected CloudRemoteError.http(403), got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: configURL), beforeBytes)
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()
    }

    func testFirstTimeProfileSaveSkipsConnectionGate() async throws {
        let fake = try FakeAWSCLI()
        let ssoStderr = "aws: [ERROR]: Error when retrieving token from sso: Token has expired and refresh failed\n"
        try fake.setExportResponse(profile: "gate-check", stderr: ssoStderr, exitCode: 255)
        let fixture = try Fixture(useS3: true, profileCLI: fake, profileName: "gate-check")
        let engine = fixture.engine(for: fixture.first)
        try await engine.saveConfiguration(fixture.configuration)
        guard case let .s3(target) = try await engine.configuration()?.target,
              case let .awsProfile(name, _) = target.authentication else {
            return XCTFail("expected saved profile configuration")
        }
        XCTAssertEqual(name, "gate-check")
    }

    func testProfileToProfileSwitchIsNotGated() async throws {
        let fake = try FakeAWSCLI()
        let ssoStderr = "aws: [ERROR]: Error when retrieving token from sso: Token has expired and refresh failed\n"
        try fake.setExportResponse(profile: "first", stdout: ProfileFixtures.staticJSON, stderr: "", exitCode: 0)
        try fake.setExportResponse(profile: "second", stderr: ssoStderr, exitCode: 255)
        let fixture = try Fixture(useS3: true, profileCLI: fake, profileName: "first", exportJSON: ProfileFixtures.staticJSON)
        let engine = fixture.engine(for: fixture.first)
        try await engine.saveConfiguration(fixture.configuration)
        let switched = CloudConfiguration(
            target: .s3(S3CloudTarget(
                endpoint: "https://s3.example.invalid", region: "us-east-1", bucket: "panda-bucket",
                objectKey: "registry.json",
                authentication: .awsProfile(name: "second", cliPath: fake.executable.path)
            )),
            encryption: fixture.configuration.encryption
        )
        try await engine.saveConfiguration(switched)
        guard case let .s3(target) = try await engine.configuration()?.target,
              case let .awsProfile(name, _) = target.authentication else {
            return XCTFail("expected profile")
        }
        XCTAssertEqual(name, "second")
    }

    func testProfileToManualSwitchRejectsEmptyKeysAndAcceptsProvidedKeys() async throws {
        let fake = try FakeAWSCLI()
        try fake.setExportResponse(profile: "static", stdout: ProfileFixtures.staticJSON, stderr: "", exitCode: 0)
        let fixture = try Fixture(useS3: true, profileCLI: fake, exportJSON: ProfileFixtures.staticJSON)
        let engine = fixture.engine(for: fixture.first)
        try await engine.saveConfiguration(fixture.configuration)
        guard case let .s3(current) = fixture.configuration.target else { return XCTFail("expected S3") }
        let emptyManual = CloudConfiguration(
            target: .s3(S3CloudTarget(
                endpoint: current.endpoint, region: current.region, bucket: current.bucket,
                objectKey: current.objectKey, accessKeyID: "", secretAccessKey: "",
                pathStyle: current.pathStyle, allowHTTP: current.allowHTTP
            )),
            encryption: fixture.configuration.encryption
        )
        await XCTAssertThrowsErrorAsync(try await engine.saveConfiguration(emptyManual)) { error in
            guard case PandaError.invalid(let message) = error else {
                return XCTFail("expected validation error")
            }
            XCTAssertEqual(message, "请输入有效的 S3 访问凭据。")
        }
        let keyedManual = CloudConfiguration(
            target: .s3(S3CloudTarget(
                endpoint: current.endpoint, region: current.region, bucket: current.bucket,
                objectKey: current.objectKey, accessKeyID: "AKIAKEY123", secretAccessKey: "secret-value",
                pathStyle: current.pathStyle, allowHTTP: current.allowHTTP
            )),
            encryption: fixture.configuration.encryption
        )
        try await engine.saveConfiguration(keyedManual)
        guard case let .s3(saved) = try await engine.configuration()?.target,
              case let .accessKey(key, secret) = saved.authentication else {
            return XCTFail("expected manual keys saved")
        }
        XCTAssertEqual(key, "AKIAKEY123")
        XCTAssertEqual(secret, "secret-value")
    }

    func testS3ProfileFirstBindingRequiresAChoiceForChangedAndPreviouslyDeletedNames() async throws {
        let fake = try FakeAWSCLI()
        try fake.setExportResponse(profile: "static", stdout: ProfileFixtures.staticJSON, stderr: "", exitCode: 0)
        let fixture = try Fixture(useS3: true, profileCLI: fake, exportJSON: ProfileFixtures.staticJSON)
        let shared = server("shared")
        let deleted = server("deleted")
        try fixture.first.save(registry([shared, deleted]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        try fixture.first.save(registry([shared]), replacing: registry([shared, deleted]))
        _ = try await firstEngine.synchronize()

        let local = server("shared", notes: "offline local edit")
        let unrelated = server("additional")
        try fixture.second.save(registry([local, deleted, unrelated]), replacing: Registry())
        let result = try await secondEngine.synchronize()
        guard case let .conflicts(preview) = result else { return XCTFail("Expected conflicts") }
        XCTAssertEqual(preview.conflicts.map(\.id), ["deleted", "shared"])
        XCTAssertNil(preview.conflicts.first?.remote)
        XCTAssertThrowsError(try preview.resolve(choices: ["deleted": .remote]))
        XCTAssertEqual(try fixture.second.load(), registry([local, deleted, unrelated]))

        let resolution = try preview.resolve(choices: ["deleted": .remote, "shared": .local])
        _ = try await secondEngine.synchronize(resolution: resolution)
        _ = try await firstEngine.synchronize()
        XCTAssertEqual(Set(try fixture.first.load().servers.map(\.id)), ["shared", "additional"])
        XCTAssertEqual(try fixture.first.load().servers.first, local)
    }

    func testS3ProfileSnapshotCreateListAndPreviewSmoke() async throws {
        let fake = try FakeAWSCLI()
        try fake.setExportResponse(profile: "static", stdout: ProfileFixtures.staticJSON, stderr: "", exitCode: 0)
        let fixture = try Fixture(useS3: true, profileCLI: fake, exportJSON: ProfileFixtures.staticJSON)
        let original = server("shared")
        try fixture.first.save(registry([original]), replacing: Registry())
        let (firstEngine, secondEngine) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        _ = try await secondEngine.synchronize()

        let sawSignedList = EngineFlagBox()
        await fixture.service.trackAuthorization { request in
            guard request.httpMethod == "GET", request.url?.query?.contains("list-type=2") == true else { return }
            sawSignedList.value = true
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("AKIAFAKESTATIC") ?? false)
        }
        let snapshot = try await firstEngine.createSnapshot(note: nil, sourceDevice: "Mac One")
        let listed = try await firstEngine.listSnapshots()
        XCTAssertEqual(listed.map(\.id), [snapshot.id])
        XCTAssertTrue(sawSignedList.value)
        let preview = try await firstEngine.previewSnapshot(snapshot.id)
        XCTAssertEqual(preview.changes.map(\.id), [original.id])
    }

    func testProfileSecretsDoNotPersistUnderStoreAfterSync() async throws {
        let literals = ProfileFixtures.secretLiterals
        let fake = try FakeAWSCLI()
        try fake.setExportResponse(profile: "static", stdout: ProfileFixtures.staticJSON, stderr: "", exitCode: 0)
        let fixture = try Fixture(useS3: true, profileCLI: fake, exportJSON: ProfileFixtures.staticJSON)
        try fixture.first.save(registry([server("x")]), replacing: Registry())
        let (firstEngine, _) = try await fixture.connect()
        _ = try await firstEngine.synchronize()
        for store in [fixture.first.directory, fixture.second.directory] {
            try assertNoLiterals(in: store, forbidden: literals)
        }

        await fixture.service.failMainRead(after: 0, status: 403)
        var httpFailure: Error?
        do {
            _ = try await firstEngine.synchronize()
            XCTFail("expected remote failure")
        } catch {
            httpFailure = error
        }
        let httpText = (httpFailure as? LocalizedError)?.errorDescription ?? ""
        for literal in literals { XCTAssertFalse(httpText.contains(literal)) }

        let ssoFake = try FakeAWSCLI()
        let ssoStderr = "aws: [ERROR]: Error when retrieving token from sso: Token has expired and refresh failed\n"
        try ssoFake.setExportResponse(profile: "sso-expired", stderr: ssoStderr, exitCode: 255)
        let ssoFixture = try Fixture(useS3: true, profileCLI: ssoFake, profileName: "sso-expired")
        let ssoEngine = ssoFixture.engine(for: ssoFixture.first)
        try await ssoEngine.saveConfiguration(ssoFixture.configuration)
        var cliFailure: Error?
        do {
            _ = try await ssoEngine.synchronize()
            XCTFail("expected CLI failure")
        } catch {
            cliFailure = error
        }
        let cliText = (cliFailure as? LocalizedError)?.errorDescription ?? ""
        for literal in literals { XCTAssertFalse(cliText.contains(literal)) }
    }
}

private enum ProfileFixtures {
    static let staticJSON = """
        {"Version":1,"AccessKeyId":"AKIAFAKESTATIC","SecretAccessKey":"fakesecretstatic"}
        """
    static let tokenJSON = """
        {"Version":1,"AccessKeyId":"ASIAFAKETOKEN","SecretAccessKey":"fakesecrettoken","SessionToken":"faketokenvalue"}
        """
    static let temporaryJSON = """
        {"Version":1,"AccessKeyId":"ASIAFAKEPROC","SecretAccessKey":"fakesecretproc","SessionToken":"faketokenproc","Expiration":"2030-01-01T00:00:00+00:00"}
        """
    static let secretLiterals = [
        "AKIAFAKESTATIC", "fakesecretstatic", "ASIAFAKETOKEN", "fakesecrettoken", "faketokenvalue",
        "ASIAFAKEPROC", "fakesecretproc", "faketokenproc"
    ]
}

private func assertNoLiterals(in root: URL, forbidden: [String]) throws {
    guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
    for case let url as URL in enumerator where url.hasDirectoryPath == false {
        let text = try String(contentsOf: url)
        for literal in forbidden {
            XCTAssertFalse(text.contains(literal), "found \(literal) in \(url.lastPathComponent)")
        }
    }
}

private final class Fixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let service = CloudEngineTestService()
    let configuration: CloudConfiguration

    var first: RegistryStore { RegistryStore(directory: directory.appendingPathComponent("first")) }
    var second: RegistryStore { RegistryStore(directory: directory.appendingPathComponent("second")) }

    init(
        useS3: Bool = false, profileCLI: FakeAWSCLI? = nil,
        profileName: String = "static", exportJSON: String? = nil
    ) throws {
        let target: CloudTarget
        if useS3 {
            if let profileCLI {
                if let exportJSON {
                    try profileCLI.setExportResponse(profile: profileName, stdout: exportJSON, stderr: "", exitCode: 0)
                }
                target = .s3(S3CloudTarget(
                    endpoint: "https://s3.example.invalid", region: "us-east-1", bucket: "panda-bucket",
                    objectKey: "registry.json",
                    authentication: .awsProfile(name: profileName, cliPath: profileCLI.executable.path)
                ))
            } else {
                target = .s3(S3CloudTarget(
                    endpoint: "https://s3.example.invalid", region: "us-east-1", bucket: "panda-bucket", objectKey: "registry.json",
                    accessKeyID: "example-access-key", secretAccessKey: "example-secret"
                ))
            }
        } else {
            target = .webDAV(WebDAVCloudTarget(
                endpoint: "https://dav.example.invalid", objectKey: "registry.json", username: "name", password: "credential"
            ))
        }
        configuration = CloudConfiguration(target: target, encryption: .key(Data(repeating: 7, count: 32).base64EncodedString()))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func engine(for store: RegistryStore) -> CloudSyncEngine {
        CloudSyncEngine(store: store) { [service] request in try await service.execute(request) }
    }

    func connect() async throws -> (CloudSyncEngine, CloudSyncEngine) {
        let firstEngine = engine(for: first)
        let secondEngine = engine(for: second)
        try await firstEngine.saveConfiguration(configuration)
        try await secondEngine.saveConfiguration(configuration)
        return (firstEngine, secondEngine)
    }
}

private final class EngineFlagBox: @unchecked Sendable {
    var value = false
}

private actor CloudEngineTestService {
    private struct StoredObject {
        let data: Data
        let etag: String
    }

    private var authHook: (@Sendable (URLRequest) -> Void)?
    private var objects = [String: StoredObject]()
    private var version = 0
    private var writeHook: (@Sendable () async throws -> Void)?
    private var unsupportedHook: (@Sendable () async throws -> Void)?
    private var mainReadsBeforeFailure: Int?
    private var mainReadFailureStatus = 503
    private var mainObjectPutCount = 0
    private var ignoresWriteConditions = false
    private var readHook: (@Sendable () async throws -> Void)?

    func trackAuthorization(_ hook: @escaping @Sendable (URLRequest) -> Void) { authHook = hook }

    func interceptNextMainWrite(_ hook: @escaping @Sendable () async throws -> Void) { writeHook = hook }

    func rejectNextConditionalWrite(_ hook: @escaping @Sendable () async throws -> Void) { unsupportedHook = hook }

    func failMainRead(after count: Int, status: Int = 503) {
        mainReadsBeforeFailure = count
        mainReadFailureStatus = status
    }

    func resetMainObjectPutCount() { mainObjectPutCount = 0 }

    func recordedMainObjectPuts() -> Int { mainObjectPutCount }

    func ignoreWriteConditionsAndInterceptRead(_ hook: @escaping @Sendable () async throws -> Void) {
        ignoresWriteConditions = true
        readHook = hook
    }

    func snapshotBytes() -> Data? { objects.first { $0.key.contains("/snapshots/") }?.value.data }

    func store(_ data: Data, at path: String) {
        version += 1
        objects[path] = StoredObject(data: data, etag: "\"version-\(version)\"")
    }

    func removeMain() { objects.removeValue(forKey: "/registry.json") }

    func damageMain() { objects["/registry.json"] = StoredObject(data: Data("damaged".utf8), etag: "\"damaged\"") }

    func oversizeMain() {
        objects["/registry.json"] = StoredObject(data: Data(count: 32 * 1024 * 1024 + 1), etag: "\"oversized\"")
    }

    func execute(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        authHook?(request)
        let url = try XCTUnwrap(request.url)
        let path = url.path
        func response(_ status: Int, data: Data = Data(), headers: [String: String] = [:]) throws -> (Data, HTTPURLResponse) {
            (data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)))
        }
        switch request.httpMethod {
        case "GET":
            if let query = url.query, query.contains("list-type=2") {
                let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let prefix = components?.queryItems?.first { $0.name == "prefix" }?.value ?? ""
                let bucketPrefix = path.hasSuffix("/") ? path : path + "/"
                let keys = objects.keys.filter { key in
                    key.hasPrefix(bucketPrefix) && String(key.dropFirst(bucketPrefix.count)).hasPrefix(prefix)
                }
                let body = """
                    <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
                      <IsTruncated>false</IsTruncated>
                    \(keys.map { "<Contents><Key>\(String($0.dropFirst(bucketPrefix.count)))</Key></Contents>" }.joined(separator: "\n"))
                    </ListBucketResult>
                    """
                return try response(200, data: Data(body.utf8))
            }
            if path.hasSuffix("/registry.json"), let count = mainReadsBeforeFailure {
                if count == 0 {
                    mainReadsBeforeFailure = nil
                    return try response(mainReadFailureStatus)
                }
                mainReadsBeforeFailure = count - 1
            }
            guard let object = objects[path] else { return try response(404) }
            if path.hasSuffix("/registry.json"), let hook = readHook {
                readHook = nil
                try await hook()
            }
            return try response(200, data: object.data, headers: ["ETag": object.etag])
        case "HEAD":
            if let object = objects[path] {
                return try response(200, headers: ["ETag": object.etag, "Content-Length": String(object.data.count)])
            }
            if objects.keys.contains(where: { $0.hasPrefix(path + "/") }) {
                return try response(200)
            }
            return try response(404)
        case "PUT":
            if path.hasSuffix("/registry.json") {
                mainObjectPutCount += 1
            }
            if path.hasSuffix("/registry.json"), let hook = writeHook {
                writeHook = nil
                try await hook()
            }
            if path.hasSuffix("/registry.json"), request.value(forHTTPHeaderField: "If-Match") != nil,
               let hook = unsupportedHook {
                unsupportedHook = nil
                try await hook()
                return try response(501)
            }
            if !ignoresWriteConditions, request.value(forHTTPHeaderField: "If-None-Match") == "*", objects[path] != nil {
                return try response(412)
            }
            if !ignoresWriteConditions, let match = request.value(forHTTPHeaderField: "If-Match"), match != objects[path]?.etag {
                return try response(412)
            }
            version += 1
            let etag = "\"version-\(version)\""
            objects[path] = StoredObject(data: try XCTUnwrap(request.httpBody), etag: etag)
            return try response(201, headers: ["ETag": etag])
        case "DELETE":
            return try response(objects.removeValue(forKey: path) == nil ? 404 : 204)
        case "MKCOL":
            return try response(201)
        case "PROPFIND":
            let prefix = path.hasSuffix("/") ? path : path + "/"
            let entries = objects.filter { $0.key.hasPrefix(prefix) }.keys.sorted()
            let elements = entries.map { "<d:response><d:href>\($0)</d:href><d:propstat><d:prop><d:resourcetype/></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>" }
            return try response(207, data: Data(("<d:multistatus xmlns:d=\"DAV:\">" + elements.joined() + "</d:multistatus>").utf8))
        default:
            return try response(405)
        }
    }
}
