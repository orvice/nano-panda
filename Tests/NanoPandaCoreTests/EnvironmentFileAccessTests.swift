import Foundation
import XCTest
@testable import NanoPandaCore

final class EnvironmentFileAccessTests: XCTestCase {
    func testRemotePathsAndAtomicSnapshotReplacements() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = root.appendingPathComponent("remote")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let processEnvironment = ["HOME": home.resolvingSymlinksInPath().path, "PATH": "/usr/bin:/bin"]
        let access = SystemEnvironmentFileAccess(target: .ssh("nas")) { _, command, input in
            try EnvironmentCommand.run(
                executable: "/bin/sh", arguments: ["-c", command], input: input,
                environment: processEnvironment
            )
        }

        XCTAssertNoThrow(try access.testConnection())
        let path = try access.resolvePath("~/with 'quotes'/config.json", for: .codex)
        XCTAssertEqual(path, home.resolvingSymlinksInPath().path + "/with 'quotes'/config.json")
        XCTAssertEqual(try access.resolvePath("", for: .codex), home.resolvingSymlinksInPath().path + "/.codex/config.toml")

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

    func testSystemSSHAgainstControlledHost() throws {
        let environment = ProcessInfo.processInfo.environment
        let config = try XCTUnwrapOrSkip(environment["NANOPANDA_TEST_SSH_CONFIG"])
        let directory = try XCTUnwrapOrSkip(environment["NANOPANDA_TEST_SSH_DIRECTORY"])
        let home = try XCTUnwrapOrSkip(environment["NANOPANDA_TEST_SSH_HOME"])

        let target = EnvironmentTarget.ssh("nanopanda-test")
        let rejected = SystemEnvironmentFileAccess(target: target) { destination, command, input in
            try EnvironmentCommand.run(
                executable: "/usr/bin/ssh",
                arguments: ["-o", "UserKnownHostsFile=/dev/null", "-F", config] +
                    SystemEnvironmentFileAccess.sshArguments(destination, command: command),
                input: input
            )
        }
        XCTAssertThrowsError(try rejected.testConnection())
        let access = SystemEnvironmentFileAccess(target: target) { destination, command, input in
            try EnvironmentCommand.run(
                executable: "/usr/bin/ssh",
                arguments: ["-F", config] + SystemEnvironmentFileAccess.sshArguments(destination, command: command),
                input: input
            )
        }
        try access.testConnection()
        XCTAssertEqual(try access.resolvePath("", for: .geminiCLI), home + "/.gemini/settings.json")
        let path = try access.resolvePath(directory + "/custom config.json", for: .geminiCLI)
        let absent = EnvironmentFileSnapshot(data: nil)
        let written = EnvironmentFileSnapshot(data: Data("{}".utf8), permissions: 0o640)
        XCTAssertEqual(try access.read(path), absent)
        try access.replace(path, expected: absent, with: written)
        XCTAssertEqual(try access.read(path), written)
        try access.replace(path, expected: written, with: absent)
        XCTAssertEqual(try access.read(path), absent)
    }

    private func XCTUnwrapOrSkip(_ value: String?) throws -> String {
        guard let value else {
            throw XCTSkip("Set NANOPANDA_TEST_SSH_CONFIG, NANOPANDA_TEST_SSH_DIRECTORY, and NANOPANDA_TEST_SSH_HOME for a controlled SSH host.")
        }
        return value
    }
}
