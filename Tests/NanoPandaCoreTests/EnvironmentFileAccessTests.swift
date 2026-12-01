import Foundation
import XCTest
@testable import NanoPandaCore

final class EnvironmentFileAccessTests: XCTestCase {
    func testLocalPathResolvesAliasesBeforeFileCreation() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = home.appendingPathComponent("configured")
        let link = home.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: directory)

        let access = SystemEnvironmentFileAccess(target: .local, home: home)
        let path = try access.resolvePath("~/configured/absent/config.json", for: .codex)
        XCTAssertEqual(try access.resolvePath("~/alias/absent/config.json", for: .codex), path)
        if try directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames == false {
            let capitalized = try access.resolvePath("~/configured/ABSENT/CONFIG.JSON", for: .codex)
            XCTAssertEqual(access.collisionIdentity(capitalized), access.collisionIdentity(path))
        }
    }

    func testRemotePathsAndAtomicSnapshotReplacements() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = root.appendingPathComponent("remote")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let homePath = try SystemEnvironmentFileAccess.canonicalLocalPath(home)
        let processEnvironment = ["HOME": homePath, "PATH": "/usr/bin:/bin"]
        let access = SystemEnvironmentFileAccess(target: .ssh("nas")) { _, command, input in
            try EnvironmentCommand.run(
                executable: "/bin/sh", arguments: ["-c", command], input: input,
                environment: processEnvironment
            )
        }

        XCTAssertNoThrow(try access.testConnection())
        let path = try access.resolvePath("~/with 'quotes'/config.json", for: .codex)
        XCTAssertEqual(path, homePath + "/with 'quotes'/config.json")
        XCTAssertEqual(try access.resolvePath("", for: .codex), homePath + "/.codex/config.toml")

        let missing = EnvironmentFileSnapshot(data: nil)
        let original = EnvironmentFileSnapshot(data: Data([0, 10, 255]), permissions: 0o640)
        let new = EnvironmentFileSnapshot(data: Data("replaced".utf8), permissions: 0o640)
        XCTAssertEqual(try access.read(path), missing)
        try access.replace(path, expected: missing, with: original)
        XCTAssertEqual(try access.read(path), original)
        XCTAssertThrowsError(try access.replace(path, expected: missing, with: new))
        XCTAssertEqual(try access.read(path), original)
        try access.replace(path, expected: original, with: new)
        XCTAssertEqual(try access.read(path), new)
        try access.replace(path, expected: new, with: missing)
        XCTAssertEqual(try access.read(path), missing)
    }

    func testIncompleteSSHUploadLeavesConfigurationIntact() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let processEnvironment = ["HOME": home.resolvingSymlinksInPath().path, "PATH": "/usr/bin:/bin"]
        let access = SystemEnvironmentFileAccess(target: .ssh("nas")) { _, command, input in
            try EnvironmentCommand.run(
                executable: "/bin/sh", arguments: ["-c", command], input: input.map { Data($0.prefix(1)) },
                environment: processEnvironment
            )
        }

        let path = try access.resolvePath("config.json", for: .codex)
        let contents = Data("existing".utf8)
        try LocalFile.write(contents, to: URL(fileURLWithPath: path), permissions: 0o640)
        let original = try access.read(path)
        XCTAssertThrowsError(try access.replace(
            path, expected: original, with: EnvironmentFileSnapshot(data: Data("new".utf8), permissions: 0o640)
        ))
        XCTAssertEqual(try access.read(path), original)
    }

    func testSSHRejectsInvalidDestinationWithoutLaunchingProcess() {
        let access = SystemEnvironmentFileAccess(target: .ssh("-oProxyCommand=hello")) { _, _, _ in
            XCTFail("SSH must reject invalid destinations before launching a process")
            return Data()
        }
        XCTAssertThrowsError(try access.testConnection())
    }

    func testRemotePreviewRejectsFileAliasesAndConservativelyChecksMissingFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try LocalFile.privateDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = try SystemEnvironmentFileAccess.canonicalLocalPath(root)
        let access = SystemEnvironmentFileAccess(target: .ssh("nas")) { _, command, input in
            try EnvironmentCommand.run(executable: "/bin/sh", arguments: ["-c", command], input: input,
                                       environment: ["HOME": home, "PATH": "/usr/bin:/bin"])
        }
        let store = RegistryStore(directory: root.appendingPathComponent("state"))
        let engine = SyncEngine(store: store, fileAccess: { _ in access })
        let original = Data("{}".utf8)
        let first = root.appendingPathComponent("first.json")
        let second = root.appendingPathComponent("second.json")
        try LocalFile.write(original, to: first)
        try FileManager.default.linkItem(at: first, to: second)
        var registry = Registry()
        let server = MCPServer(id: "shared", transport: .stdio(command: "test", args: [], env: [:]))
        try registry.upsertServer(server)
        registry.profiles[0].serverIDs = [server.id]
        registry.environments[0].target = .ssh("nas")
        registry.environments[0].enabledTools = [.cursor, .geminiCLI]
        registry.environments[0].customPaths = [.cursor: "~/first.json", .geminiCLI: "~/second.json"]
        let environmentID = registry.environments[0].id

        let aliases = try engine.preview(registry, environmentID: environmentID)
        XCTAssertFalse(aliases.canApply)
        XCTAssertEqual(aliases.tools.map(\.status), [.unavailable, .unavailable])
        XCTAssertEqual(try Data(contentsOf: first), original)
        XCTAssertEqual(try Data(contentsOf: second), original)

        try FileManager.default.removeItem(at: second)
        try LocalFile.write(original, to: second)
        XCTAssertTrue(try engine.preview(registry, environmentID: environmentID).canApply)

        registry.environments[0].customPaths = [.cursor: "~/Case.json", .geminiCLI: "~/case.json"]
        let missing = try engine.preview(registry, environmentID: environmentID)
        XCTAssertFalse(missing.canApply)
        XCTAssertEqual(missing.tools.map(\.status), [.unavailable, .unavailable])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Case.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("case.json").path))
    }

    func testSSHFreezesDestinationAndJumpBeforeRunningRemoteCommands() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try LocalFile.privateDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("ssh_config")
        let observed = root.appendingPathComponent("observed")
        func writeConfig(suffix: String, port: Int, jumpPort: Int) throws {
            let contents = """
            Host nas
              HostName nas-\(suffix).example
              User account-\(suffix)
              Port \(port)
              HostKeyAlias known-\(suffix)
              IdentityFile ~/.ssh/nas_key
              ProxyJump bastion
            Host bastion
              HostName jump-\(suffix).example
              User route-\(suffix)
              Port \(jumpPort)
              IdentityFile ~/.ssh/jump_key
            """
            try LocalFile.write(Data(contents.utf8), to: config)
        }
        try writeConfig(suffix: "original", port: 2022, jumpPort: 2202)
        let target = EnvironmentTarget.ssh("nas")
        let runner: SystemEnvironmentFileAccess.SSHProcess = { arguments, _ in
            if arguments.contains("-G") {
                return try EnvironmentCommand.run(executable: "/usr/bin/ssh", arguments: arguments, input: nil)
            }
            let effective = try EnvironmentCommand.run(
                executable: "/usr/bin/ssh", arguments: ["-G"] + arguments, input: nil
            )
            try effective.write(to: observed)
            return Data()
        }
        let access = SystemEnvironmentFileAccess(target: target, sshOptions: ["-F", config.path], runCommand: runner)
        let originalIdentity = try XCTUnwrap(access.connectionIdentity())
        try writeConfig(suffix: "changed", port: 2222, jumpPort: 2220)
        try access.testConnection()

        let effective = try String(contentsOf: observed, encoding: .utf8)
        XCTAssertTrue(effective.contains("\nhostname nas-original.example\n"))
        XCTAssertTrue(effective.contains("\nuser account-original\n"))
        XCTAssertTrue(effective.contains("\nport 2022\n"))
        XCTAssertTrue(effective.contains("\nhostkeyalias known-original\n"))
        XCTAssertTrue(effective.contains("\nidentityfile ~/.ssh/nas_key\n"))
        let route = try XCTUnwrap(effective.split(separator: "\n").first { $0.hasPrefix("proxycommand ") })
        XCTAssertTrue(route.contains("jump-original.example"))
        XCTAssertTrue(route.contains("route-original"))
        XCTAssertTrue(route.contains("2202"))
        XCTAssertEqual(try access.connectionIdentity(), originalIdentity)
        let fresh = SystemEnvironmentFileAccess(target: target, sshOptions: ["-F", config.path], runCommand: runner)
        XCTAssertNotEqual(try fresh.connectionIdentity(), originalIdentity)
    }

    func testSystemSSHAgainstControlledHost() throws {
        let environment = ProcessInfo.processInfo.environment
        let config = try controlledSSHVariable(environment["NANOPANDA_TEST_SSH_CONFIG"])
        let directory = try controlledSSHVariable(environment["NANOPANDA_TEST_SSH_DIRECTORY"])
        let home = try controlledSSHVariable(environment["NANOPANDA_TEST_SSH_HOME"])

        let target = EnvironmentTarget.ssh("nanopanda-test")
        let runner: SystemEnvironmentFileAccess.SSHProcess = { arguments, input in
            try EnvironmentCommand.run(executable: "/usr/bin/ssh", arguments: arguments, input: input)
        }
        let rejected = SystemEnvironmentFileAccess(
            target: target, sshOptions: ["-o", "UserKnownHostsFile=/dev/null", "-F", config], runCommand: runner
        )
        XCTAssertThrowsError(try rejected.testConnection())
        let access = SystemEnvironmentFileAccess(target: target, sshOptions: ["-F", config], runCommand: runner)
        try access.testConnection()
        XCTAssertNotNil(try access.connectionIdentity())
        XCTAssertEqual(try access.resolvePath("", for: .geminiCLI), home + "/.gemini/settings.json")
        let path = try access.resolvePath(directory + "/custom config.json", for: .geminiCLI)
        let absent = EnvironmentFileSnapshot(data: nil)
        let written = EnvironmentFileSnapshot(data: Data("{}".utf8), permissions: 0o640)
        XCTAssertEqual(try access.read(path), absent)
        try access.replace(path, expected: absent, with: written)
        XCTAssertEqual(try access.read(path), written)
        try access.replace(path, expected: written, with: absent)
        XCTAssertEqual(try access.read(path), absent)

        let store = RegistryStore(directory: URL(fileURLWithPath: directory).appendingPathComponent("registry"))
        let engine = SyncEngine(store: store, fileAccess: { _ in access })
        var registry = Registry()
        try registry.upsertServer(MCPServer(id: "remote-test", transport: .stdio(command: "test", args: [], env: [:])))
        registry.profiles[0].serverIDs = ["remote-test"]
        let remote = MCPEnvironment(name: "Remote test", target: target, enabledTools: [.geminiCLI],
                                    customPaths: [.geminiCLI: path])
        registry.environments.append(remote)
        try store.save(registry, replacing: Registry())

        let preview = try engine.preview(registry, environmentID: remote.id)
        XCTAssertEqual(preview.tools.first?.path, path)
        XCTAssertEqual(try access.read(path), absent)
        XCTAssertEqual(try engine.apply(preview).tools.map(\.status), [.applied])
        XCTAssertEqual(try AgentAdapter(.geminiCLI).read(access.read(path).data).map(\.id), ["remote-test"])
        let backup = try XCTUnwrap(engine.backups(environmentID: remote.id).first)
        let restore = try engine.previewRestore(backup, environmentID: remote.id)
        XCTAssertEqual(try engine.restore(restore).tools.map(\.status), [.applied])
        XCTAssertEqual(try access.read(path), absent)
    }

    private func controlledSSHVariable(_ value: String?) throws -> String {
        guard let value else {
            throw XCTSkip("Set NANOPANDA_TEST_SSH_CONFIG, NANOPANDA_TEST_SSH_DIRECTORY, and NANOPANDA_TEST_SSH_HOME for a controlled SSH host.")
        }
        return value
    }
}
