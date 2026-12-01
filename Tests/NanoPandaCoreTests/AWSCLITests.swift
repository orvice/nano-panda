import Foundation
import XCTest
@testable import NanoPandaCore

final class AWSCLITests: XCTestCase {
    private static let staticCredentialsJSON = """
        {
          "Version": 1,
          "AccessKeyId": "AKIAFAKESTATIC",
          "SecretAccessKey": "fakesecretstatic"
        }
        """

    private static let staticTokenJSON = """
        {
          "Version": 1,
          "AccessKeyId": "ASIAFAKETOKEN",
          "SecretAccessKey": "fakesecrettoken",
          "SessionToken": "faketokenvalue"
        }
        """

    private static let temporaryCredentialsJSON = """
        {
          "Version": 1,
          "AccessKeyId": "ASIAFAKEPROC",
          "SecretAccessKey": "fakesecretproc",
          "SessionToken": "faketokenproc",
          "Expiration": "2030-01-01T00:00:00+00:00"
        }
        """

    private static let secrets = ["AKIAFAKESTATIC", "fakesecretstatic", "ASIAFAKETOKEN", "fakesecrettoken",
                                  "faketokenvalue", "ASIAFAKEPROC", "fakesecretproc", "faketokenproc"]

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testLocateFindsAWSOnPATH() async throws {
        let fake = try FakeAWSCLI()
        let bin = try binDirectory("path-bin")
        let link = bin.appendingPathComponent("aws")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fake.executable)
        let cli = fake.awsCLI(pathDirectories: [bin])

        let installation = try await cli.locate(manualPath: nil)
        XCTAssertEqual(installation.source, .path)
        XCTAssertEqual(installation.version, "2.40.3")
    }

    func testLocateFindsAWSInCommonDirectoryWhenNotOnPATH() async throws {
        let fake = try FakeAWSCLI()
        let common = try binDirectory("common-bin")
        let link = common.appendingPathComponent("aws")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fake.executable)
        let cli = fake.awsCLI(pathDirectories: [], commonDirectories: [common])

        let installation = try await cli.locate(manualPath: nil)
        XCTAssertEqual(installation.source, .commonDirectory)
    }

    func testManualPathWinsOverPATH() async throws {
        let pathFake = try FakeAWSCLI()
        try pathFake.setVersionLine("aws-cli/1.29.0 Python/3.11.2")
        let manualFake = try FakeAWSCLI()
        let bin = try binDirectory("path-bin")
        try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("aws"), withDestinationURL: pathFake.executable)
        let cli = manualFake.awsCLI(pathDirectories: [bin])

        let installation = try await cli.locate(manualPath: manualFake.executable.path)
        XCTAssertEqual(installation.url, manualFake.executable)
        XCTAssertEqual(installation.source, .manual)
    }

    func testLocateSkipsV1AndSelectsLaterV2() async throws {
        let v1 = try makeVersionedFake("aws-cli/1.29.0")
        let v2 = try makeVersionedFake("aws-cli/2.40.3")
        let first = try binDirectory("first")
        let second = try binDirectory("second")
        try FileManager.default.createSymbolicLink(at: first.appendingPathComponent("aws"), withDestinationURL: v1.executable)
        try FileManager.default.createSymbolicLink(at: second.appendingPathComponent("aws"), withDestinationURL: v2.executable)
        let cli = v2.awsCLI(pathDirectories: [first, second])

        let installation = try await cli.locate(manualPath: nil)
        XCTAssertEqual(installation.version, "2.40.3")
        XCTAssertEqual(installation.url, second.appendingPathComponent("aws"))
    }

    func testLocateUnsupportedWhenOnlyV1Exists() async throws {
        let v1 = try makeVersionedFake("aws-cli/1.29.0")
        let bin = try binDirectory("bin")
        try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("aws"), withDestinationURL: v1.executable)
        let cli = v1.awsCLI(pathDirectories: [bin])

        do {
            _ = try await cli.locate(manualPath: nil)
            XCTFail("expected unsupportedVersion")
        } catch let error as AWSCLIError {
            XCTAssertEqual(error, .unsupportedVersion(found: "1.29.0"))
        }
    }

    func testLocateAcceptsV290() async throws {
        let v29 = try makeVersionedFake("aws-cli/2.9.0")
        let cli = v29.awsCLI(pathDirectories: [try installLink(v29, in: "bin")])
        let installation = try await cli.locate(manualPath: nil)
        XCTAssertEqual(installation.version, "2.9.0")
    }

    func testLocateUnsupportedV28() async throws {
        let old = try makeVersionedFake("aws-cli/2.8.9")
        let cli = old.awsCLI(pathDirectories: [try installLink(old, in: "bin")])

        await XCTAssertThrowsErrorAsync(try await cli.locate(manualPath: nil)) { error in
            XCTAssertEqual(error as? AWSCLIError, .unsupportedVersion(found: "2.8.9"))
        }
    }

    func testLocateNotFoundWhenNoCandidates() async throws {
        let fake = try FakeAWSCLI()
        let cli = fake.awsCLI(pathDirectories: [try binDirectory("empty")])
        await XCTAssertThrowsErrorAsync(try await cli.locate(manualPath: nil)) { error in
            XCTAssertEqual(error as? AWSCLIError, .notFound)
        }
    }

    func testLocateDeduplicatesSymlinksToSameExecutable() async throws {
        let fake = try FakeAWSCLI()
        let first = try binDirectory("first")
        let second = try binDirectory("second")
        try FileManager.default.createSymbolicLink(at: first.appendingPathComponent("aws"), withDestinationURL: fake.executable)
        try FileManager.default.createSymbolicLink(at: second.appendingPathComponent("aws"), withDestinationURL: fake.executable)
        let cli = fake.awsCLI(pathDirectories: [first, second])
        _ = try await cli.locate(manualPath: nil)
        XCTAssertEqual(fake.invocationCount(), 1)
    }

    func testManualPathMissingNotExecutableDirectoryAndFakeCLI() async throws {
        let fake = try FakeAWSCLI()
        let cli = fake.awsCLI(pathDirectories: [])
        let missing = root.appendingPathComponent("missing-aws")
        let directory = try binDirectory("dir-aws")
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("aws"), withIntermediateDirectories: true)
        let plain = directory.appendingPathComponent("notes.txt")
        try "x".write(to: plain, atomically: true, encoding: .utf8)

        let notAWS = try binDirectory("fake-cli")
        let script = notAWS.appendingPathComponent("aws")
        try "#!/bin/sh\necho hello\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        for path in [missing.path, plain.path, directory.appendingPathComponent("aws").path, script.path] {
            await XCTAssertThrowsErrorAsync(try await cli.locate(manualPath: path)) { error in
                XCTAssertEqual(error as? AWSCLIError, .notExecutable(path: path))
            }
        }
    }

    func testManualPathKeepsUserSymlinkWithoutResolvingTarget() async throws {
        let fake = try FakeAWSCLI()
        let link = root.appendingPathComponent("aws-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fake.executable)
        let cli = fake.awsCLI(pathDirectories: [])
        let installation = try await cli.locate(manualPath: link.path)
        XCTAssertEqual(installation.url.standardizedFileURL.path, link.standardizedFileURL.path)
        XCTAssertEqual(installation.version, "2.40.3")
        XCTAssertEqual(installation.source, .manual)
        try fake.setExportResponse(profile: "static", stdout: Self.staticCredentialsJSON, stderr: "", exitCode: 0)
        _ = try await cli.exportCredentials(profile: "static", using: installation)
    }

    func testManualPathExpandsTilde() async throws {
        let fake = try FakeAWSCLI()
        let homeAWS = root.appendingPathComponent("home/aws-cli/aws")
        try FileManager.default.createDirectory(at: homeAWS.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: homeAWS, withDestinationURL: fake.executable)
        let cli = fake.awsCLI(pathDirectories: [], environment: ["HOME": root.appendingPathComponent("home").path])
        let installation = try await cli.locate(manualPath: "~/aws-cli/aws")
        XCTAssertEqual(installation.source, .manual)
    }

    func testExportStaticCredentials() async throws {
        let fake = try configuredFake()
        try fake.setExportResponse(profile: "static", stdout: Self.staticCredentialsJSON, stderr: "", exitCode: 0)
        let creds = try await fake.awsCLI(pathDirectories: [fake.directory]).exportCredentials(
            profile: "static",
            manualPath: fake.executable.path
        )
        XCTAssertEqual(creds.accessKeyID, "AKIAFAKESTATIC")
        XCTAssertNil(creds.sessionToken)
        XCTAssertNil(creds.expiration)
    }

    func testExportStaticWithSessionToken() async throws {
        let fake = try configuredFake()
        try fake.setExportResponse(profile: "token", stdout: Self.staticTokenJSON, stderr: "", exitCode: 0)
        let creds = try await fake.exportUsingManual(fake, profile: "token")
        XCTAssertEqual(creds.sessionToken, "faketokenvalue")
        XCTAssertNil(creds.expiration)
    }

    func testExportTemporaryCredentialsParsesExpirationVariants() async throws {
        let fake = try configuredFake()
        let zJSON = Self.temporaryCredentialsJSON.replacingOccurrences(
            of: "2030-01-01T00:00:00+00:00",
            with: "2030-01-01T00:00:00Z"
        )
        let fractionalJSON = Self.temporaryCredentialsJSON.replacingOccurrences(
            of: "2030-01-01T00:00:00+00:00",
            with: "2030-01-01T00:00:00.123+00:00"
        )
        for (profile, json) in [("plus", Self.temporaryCredentialsJSON), ("z", zJSON), ("fraction", fractionalJSON)] {
            try fake.setExportResponse(profile: profile, stdout: json, stderr: "", exitCode: 0)
            let creds = try await fake.exportUsingManual(fake, profile: profile)
            XCTAssertNotNil(creds.expiration)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            let parts = calendar.dateComponents([.year], from: creds.expiration!)
            XCTAssertEqual(parts.year, 2030)
        }
    }

    func testExportFailureFixturesMatchTypedErrors() async throws {
        let fixtures: [(String, String, Int32, AWSCLIError)] = [
            ("sso-legacy", """
                aws: [ERROR]: Error loading SSO Token: Token for https://example.awsapps.com/start does not exist
                """, 255, .ssoLoginRequired(profile: "sso-legacy")),
            ("sso-session", """
                aws: [ERROR]: Error loading SSO Token: Token for mysess does not exist
                """, 255, .ssoLoginRequired(profile: "sso-session")),
            ("sso-expired", """
                aws: [ERROR]: Error when retrieving token from sso: Token has expired and refresh failed
                """, 255, .ssoLoginRequired(profile: "sso-expired")),
            ("sso-legacy-expired", """
                aws: [ERROR]: The SSO session associated with this profile has expired or is otherwise invalid. To refresh this SSO session run aws sso login with the corresponding profile.
                """, 255, .ssoLoginRequired(profile: "sso-legacy-expired")),
            ("missingprofile", """
                aws: [ERROR]: Unable to retrieve credentials: The config profile (missingprofile) could not be found
                """, 253, .profileNotFound(profile: "missingprofile")),
            ("no-creds", """
                aws: [ERROR]: An error occurred (Configuration): Unable to retrieve credentials: no credentials found
                """, 253, .invalidProfile(profile: "no-creds", detail: "An error occurred (Configuration): Unable to retrieve credentials: no credentials found")),
            ("assume", """
                aws: [ERROR]: An error occurred (Configuration): Unable to retrieve credentials: The source_profile "nonexistent-source" referenced in the profile "assume" does not exist.
                """, 253, .invalidProfile(profile: "assume", detail: "An error occurred (Configuration): Unable to retrieve credentials: The source_profile \"nonexistent-source\" referenced in the profile \"assume\" does not exist.")),
            ("proc", """
                aws: [ERROR]: An error occurred (Configuration): Unable to retrieve credentials: Error when retrieving credentials from custom-process: boom from helper
                """, 253, .exportFailed(profile: "proc", detail: "An error occurred (Configuration): Unable to retrieve credentials: Error when retrieving credentials from custom-process: boom from helper"))
        ]

        for fixture in fixtures {
            let fake = try configuredFake()
            try fake.setExportResponse(profile: fixture.0, stderr: fixture.1, exitCode: fixture.2)
            await XCTAssertThrowsErrorAsync(try await fake.exportUsingManual(fake, profile: fixture.0)) { error in
                XCTAssertEqual(error as? AWSCLIError, fixture.3)
            }
        }
    }

    func testMalformedOutputAndExpiredCredentials() async throws {
        let cases: [(String, String)] = [
            ("bad-json", "not json"),
            ("bad-version", #"{"Version":2,"AccessKeyId":"AKIA","SecretAccessKey":"secret"}"#),
            ("bad-key", #"{"Version":1,"AccessKeyId":"bad key","SecretAccessKey":"secret"}"#),
            ("bad-token", #"{"Version":1,"AccessKeyId":"AKIA","SecretAccessKey":"secret","SessionToken":"bad\n"}"#)
        ]
        for (profile, stdout) in cases {
            let fake = try configuredFake()
            try fake.setExportResponse(profile: profile, stdout: stdout, stderr: "", exitCode: 0)
            await XCTAssertThrowsErrorAsync(try await fake.exportUsingManual(fake, profile: profile)) { error in
                guard let awsError = error as? AWSCLIError else {
                    return XCTFail("expected AWSCLIError")
                }
                if case .malformedOutput(let name) = awsError {
                    XCTAssertEqual(name, profile)
                    XCTAssertFalse(awsError.localizedDescription.contains(stdout))
                } else {
                    XCTFail("expected malformedOutput")
                }
            }
        }

        let expired = try configuredFake()
        let expiredJSON = Self.temporaryCredentialsJSON.replacingOccurrences(
            of: "2030-01-01T00:00:00+00:00",
            with: "2020-01-01T00:00:00+00:00"
        )
        try expired.setExportResponse(profile: "expired", stdout: expiredJSON, stderr: "", exitCode: 0)
        await XCTAssertThrowsErrorAsync(try await expired.exportUsingManual(expired, profile: "expired")) { error in
            XCTAssertEqual(error as? AWSCLIError, .credentialsExpired(profile: "expired"))
        }
    }

    func testSanitisedDetailTruncatesAndStripsControlCharacters() async throws {
        let fake = try configuredFake()
        let longLine = String(repeating: "x", count: 5_000)
        let stderr = "\naws: [ERROR]:\(longLine)\nsecond"
        try fake.setExportResponse(profile: "detail", stderr: stderr, exitCode: 255)
        await XCTAssertThrowsErrorAsync(try await fake.exportUsingManual(fake, profile: "detail")) { error in
            guard case .exportFailed(let profile, let detail) = error as? AWSCLIError else {
                return XCTFail("expected exportFailed")
            }
            XCTAssertEqual(profile, "detail")
            guard let detail else { return XCTFail("missing detail") }
            XCTAssertEqual(detail.count, 200)
            XCTAssertFalse(detail.contains("\n"))
        }
    }

    func testExportChildEnvironmentIsSanitised() async throws {
        let fake = try configuredFake()
        let common = try binDirectory("common-extra")
        try fake.setExportResponse(profile: "static", stdout: Self.staticCredentialsJSON, stderr: "", exitCode: 0)
        let cli = fake.awsCLI(
            pathDirectories: [fake.directory],
            commonDirectories: [common],
            environment: [
                "AWS_ACCESS_KEY_ID": "parent-key",
                "AWS_SECRET_ACCESS_KEY": "parent-secret",
                "AWS_SESSION_TOKEN": "parent-token",
                "AWS_PROFILE": "parent-profile",
                "AWS_DEFAULT_PROFILE": "parent-default",
                "PATH": "/usr/bin:/bin"
            ]
        )
        let installation = try await cli.locate(manualPath: fake.executable.path)
        _ = try await cli.exportCredentials(profile: "static", using: installation)
        let invocation = try XCTUnwrap(fake.invocations().last(where: { $0.arguments.contains("export-credentials") }))
        XCTAssertNil(invocation.environment["AWS_ACCESS_KEY_ID"])
        XCTAssertNil(invocation.environment["AWS_SECRET_ACCESS_KEY"])
        XCTAssertNil(invocation.environment["AWS_SESSION_TOKEN"])
        XCTAssertNil(invocation.environment["AWS_PROFILE"])
        XCTAssertNil(invocation.environment["AWS_DEFAULT_PROFILE"])
        XCTAssertEqual(invocation.environment["AWS_PAGER"], "")
        XCTAssertEqual(invocation.environment["AWS_CLI_AUTO_PROMPT"], "off")
        XCTAssertEqual(invocation.environment["PATH"], "/usr/bin:/bin:\(common.path)")
    }

    func testHostileProfileNamesReachChildAsSingleArgvElement() async throws {
        let fake = try configuredFake()
        try fake.setExportResponse(profile: "--debug", stdout: Self.staticCredentialsJSON, stderr: "", exitCode: 0)
        try fake.setExportResponse(profile: "a b", stdout: Self.staticCredentialsJSON, stderr: "", exitCode: 0)
        try fake.setExportResponse(profile: "配置", stdout: Self.staticCredentialsJSON, stderr: "", exitCode: 0)
        let cli = fake.awsCLI(pathDirectories: [fake.directory])
        for profile in ["--debug", "a b", "配置"] {
            _ = try await cli.exportCredentials(profile: profile, manualPath: fake.executable.path)
            let invocation = try XCTUnwrap(fake.invocations().last)
            XCTAssertTrue(invocation.arguments.contains("--profile=\(profile)"))
        }
    }

    func testCredentialsAndErrorsNeverLeakSecrets() async throws {
        let fake = try configuredFake()
        try fake.setExportResponse(profile: "static", stdout: Self.staticCredentialsJSON, stderr: "", exitCode: 0)
        let creds = try await fake.exportUsingManual(fake, profile: "static")
        for text in [String(describing: creds), String(reflecting: creds), dumpString(creds)] {
            for secret in Self.secrets {
                XCTAssertFalse(text.contains(secret), "leaked \(secret)")
            }
        }
    }

    func testExportFailureWithCredentialsOnStdoutDoesNotLeakSecrets() async throws {
        let leakAccessKey = "AKIALEAKONSTDOUT001"
        let leakSecret = "leak-secret-on-stdout-value"
        let stdout = """
            {"Version":1,"AccessKeyId":"\(leakAccessKey)","SecretAccessKey":"\(leakSecret)"}
            """
        let fake = try configuredFake()
        try fake.setExportResponse(
            profile: "leak-stderr",
            stdout: stdout,
            stderr: "aws: [ERROR]: boom",
            exitCode: 255
        )
        await XCTAssertThrowsErrorAsync(try await fake.exportUsingManual(fake, profile: "leak-stderr")) { error in
            guard case .exportFailed(let profile, let detail) = error as? AWSCLIError else {
                return XCTFail("expected exportFailed")
            }
            XCTAssertEqual(profile, "leak-stderr")
            XCTAssertEqual(detail, "boom")
            let texts = [
                error.localizedDescription,
                String(describing: error),
                String(reflecting: error)
            ]
            for text in texts {
                XCTAssertFalse(text.contains(leakAccessKey))
                XCTAssertFalse(text.contains(leakSecret))
            }
        }
    }

    func testMalformedOutputWithSecretsOnStdoutDoesNotLeakSecrets() async throws {
        let leakAccessKey = "AKIALEAKMALFORMED1"
        let leakSecret = "leak-malformed-secret-value"
        let stdout = #"{"Version":2,"AccessKeyId":"\#(leakAccessKey)","SecretAccessKey":"\#(leakSecret)"}"#
        let fake = try configuredFake()
        try fake.setExportResponse(profile: "leak-malformed", stdout: stdout, stderr: "", exitCode: 0)
        await XCTAssertThrowsErrorAsync(try await fake.exportUsingManual(fake, profile: "leak-malformed")) { error in
            guard case .malformedOutput(let profile) = error as? AWSCLIError else {
                return XCTFail("expected malformedOutput")
            }
            XCTAssertEqual(profile, "leak-malformed")
            let texts = [
                error.localizedDescription,
                String(describing: error),
                String(reflecting: error)
            ]
            for text in texts {
                XCTAssertFalse(text.contains(leakAccessKey))
                XCTAssertFalse(text.contains(leakSecret))
            }
        }
    }

    func testExportTimesOutQuickly() async throws {
        let fake = try configuredFake()
        try fake.setSleepOnExport(seconds: 30)
        try fake.setExportResponse(profile: "slow", stdout: Self.staticCredentialsJSON, stderr: "", exitCode: 0)
        let cli = fake.awsCLI(pathDirectories: [fake.directory], exportTimeout: .milliseconds(200))
        let clock = ContinuousClock()
        let started = clock.now
        await XCTAssertThrowsErrorAsync(try await cli.exportCredentials(profile: "slow", manualPath: fake.executable.path)) { error in
            XCTAssertEqual(error as? AWSCLIError, .exportFailed(profile: "slow", detail: nil))
        }
        XCTAssertLessThan(clock.now - started, .seconds(3))
    }

    func testVersionProbeTimesOutForManualPath() async throws {
        let fake = try configuredFake()
        try fake.setSleepOnVersion(seconds: 30)
        let cli = fake.awsCLI(pathDirectories: [], versionTimeout: .milliseconds(200))
        let clock = ContinuousClock()
        let started = clock.now
        await XCTAssertThrowsErrorAsync(try await cli.locate(manualPath: fake.executable.path)) { error in
            XCTAssertEqual(error as? AWSCLIError, .notExecutable(path: fake.executable.path))
        }
        XCTAssertLessThan(clock.now - started, .seconds(5))
    }

    func testCancellingExportTaskTerminatesChild() async throws {
        let fake = try configuredFake()
        try fake.setSleepOnExport(seconds: 120)
        try fake.setExportResponse(profile: "hang", stdout: Self.staticCredentialsJSON, stderr: "", exitCode: 0)
        let cli = fake.awsCLI(pathDirectories: [fake.directory])
        let installation = try await cli.locate(manualPath: fake.executable.path)
        let clock = ContinuousClock()
        let started = clock.now
        let task = Task {
            try await cli.exportCredentials(profile: "hang", using: installation)
        }
        try await Task.sleep(for: .milliseconds(250))
        task.cancel()
        let result = await task.result
        guard case .failure(let error) = result else {
            return XCTFail("expected cancellation to fail the export")
        }
        XCTAssertTrue(error is CancellationError)
        XCTAssertLessThan(clock.now - started, .seconds(5))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThanOrEqual(fake.invocationCount(), 1)
    }

    func testCancellingAutomaticLocateDuringFirstVersionProbe() async throws {
        let slow = try FakeAWSCLI()
        try slow.setSleepOnVersion(seconds: 120)
        let fast = try FakeAWSCLI()
        let first = try binDirectory("first")
        let second = try binDirectory("second")
        try FileManager.default.createSymbolicLink(at: first.appendingPathComponent("aws"), withDestinationURL: slow.executable)
        try FileManager.default.createSymbolicLink(at: second.appendingPathComponent("aws"), withDestinationURL: fast.executable)
        let cli = slow.awsCLI(pathDirectories: [first, second])
        let clock = ContinuousClock()
        let started = clock.now
        let task = Task {
            try await cli.locate(manualPath: nil)
        }
        try await Task.sleep(for: .milliseconds(250))
        task.cancel()
        let result = await task.result
        guard case .failure(let error) = result else {
            return XCTFail("expected cancellation")
        }
        XCTAssertTrue(error is CancellationError)
        XCTAssertLessThan(clock.now - started, .seconds(5))
        XCTAssertEqual(fast.invocationCount(), 0)
    }

    func testCancellingManualLocateDuringVersionProbe() async throws {
        let fake = try configuredFake()
        try fake.setSleepOnVersion(seconds: 120)
        let cli = fake.awsCLI(pathDirectories: [fake.directory])
        let clock = ContinuousClock()
        let started = clock.now
        let task = Task {
            try await cli.locate(manualPath: fake.executable.path)
        }
        try await Task.sleep(for: .milliseconds(250))
        task.cancel()
        let result = await task.result
        guard case .failure(let error) = result else {
            return XCTFail("expected cancellation")
        }
        XCTAssertTrue(error is CancellationError)
        XCTAssertLessThan(clock.now - started, .seconds(5))
    }

    func testExportCredentialsThrowsCancellationWhenTaskAlreadyCancelled() async throws {
        let fake = try configuredFake()
        try fake.setExportResponse(profile: "static", stdout: Self.staticCredentialsJSON, stderr: "", exitCode: 0)
        let cli = fake.awsCLI(pathDirectories: [fake.directory])
        let installation = AWSCLI.Installation(url: fake.executable, version: "2.40.3", source: .manual)
        let task = Task {
            try await cli.exportCredentials(profile: "static", using: installation)
        }
        task.cancel()
        let result = await task.result
        guard case .failure(let error) = result else {
            return XCTFail("expected cancellation")
        }
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(fake.invocationCount(), 0)
    }

    // MARK: - Helpers

    private func configuredFake() throws -> FakeAWSCLI {
        let fake = try FakeAWSCLI()
        return fake
    }

    private func makeVersionedFake(_ versionLine: String) throws -> FakeAWSCLI {
        let fake = try FakeAWSCLI()
        try fake.setVersionLine(versionLine)
        return fake
    }

    private func binDirectory(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func installLink(_ fake: FakeAWSCLI, in name: String) throws -> URL {
        let bin = try binDirectory(name)
        try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("aws"), withDestinationURL: fake.executable)
        return bin
    }

    private func dumpString(_ value: AWSCredentials) -> String {
        var output = ""
        dump(value, to: &output)
        return output
    }
}

private extension FakeAWSCLI {
    func exportUsingManual(_ fake: FakeAWSCLI, profile: String) async throws -> AWSCredentials {
        try await fake.awsCLI(pathDirectories: [fake.directory]).exportCredentials(
            profile: profile,
            manualPath: fake.executable.path
        )
    }
}

func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line,
    _ errorHandler: (_ error: Error) -> Void = { _ in }
) async {
    do {
        _ = try await expression()
        XCTFail(message(), file: file, line: line)
    } catch {
        errorHandler(error)
    }
}
