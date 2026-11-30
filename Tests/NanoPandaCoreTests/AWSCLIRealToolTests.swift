import Foundation
import XCTest
@testable import NanoPandaCore

final class AWSCLIRealToolTests: XCTestCase {
    func testRealAWSCLIContractWhenAvailable() async throws {
        let discovery = AWSCLI()
        let installation: AWSCLI.Installation
        do {
            installation = try await discovery.locate(manualPath: nil)
        } catch {
            throw XCTSkip("未安装 AWS CLI v2.9+：\(error)")
        }
        guard AWSCLI.isSupportedVersion(installation.version) else {
            throw XCTSkip("AWS CLI 版本过旧：\(installation.version)")
        }

        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let config = home.appendingPathComponent("config")
        let credentials = home.appendingPathComponent("credentials")
        try writeOfflineAWSFiles(config: config, credentials: credentials, home: home)

        let environment: [String: String] = [
            "HOME": home.path,
            "AWS_CONFIG_FILE": config.path,
            "AWS_SHARED_CREDENTIALS_FILE": credentials.path,
            "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        ]
        let cli = AWSCLI(
            lookup: CLIExecutableLookup(home: home, environment: environment),
            environment: environment,
            versionTimeout: .seconds(10),
            exportTimeout: .seconds(30)
        )

        let staticProfile = try await cli.exportCredentials(profile: "static", using: installation)
        XCTAssertEqual(staticProfile.accessKeyID, "AKIAREALSTATIC")
        XCTAssertNil(staticProfile.sessionToken)

        let tokenProfile = try await cli.exportCredentials(profile: "token", using: installation)
        XCTAssertEqual(tokenProfile.sessionToken, "real-token-value")

        await XCTAssertThrowsErrorAsync(try await cli.exportCredentials(profile: "missingprofile", using: installation)) { error in
            XCTAssertEqual(error as? AWSCLIError, .profileNotFound(profile: "missingprofile"))
        }

        await XCTAssertThrowsErrorAsync(try await cli.exportCredentials(profile: "empty", using: installation)) { error in
            guard case .invalidProfile(let profile, _) = error as? AWSCLIError else {
                return XCTFail("expected invalidProfile")
            }
            XCTAssertEqual(profile, "empty")
        }

        await XCTAssertThrowsErrorAsync(try await cli.exportCredentials(profile: "sso-expired", using: installation)) { error in
            XCTAssertEqual(error as? AWSCLIError, .ssoLoginRequired(profile: "sso-expired"))
        }
    }

    private func writeOfflineAWSFiles(config: URL, credentials: URL, home: URL) throws {
        try """
        [profile static]
        region = us-east-1
        [profile token]
        region = us-east-1
        [profile empty]
        region = us-east-1
        [profile sso-expired]
        sso_session = offline
        sso_account_id = 123456789012
        sso_role_name = Reader
        sso_region = us-east-1
        [sso-session offline]
        sso_start_url = https://example.awsapps.com/start
        sso_region = us-east-1
        """.write(to: config, atomically: true, encoding: .utf8)

        try """
        [static]
        aws_access_key_id = AKIAREALSTATIC
        aws_secret_access_key = real-secret-static
        [token]
        aws_access_key_id = ASIAREALTOKEN
        aws_secret_access_key = real-secret-token
        aws_session_token = real-token-value
        """.write(to: credentials, atomically: true, encoding: .utf8)

        let cache = home.appendingPathComponent(".aws/sso/cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let cacheFile = cache.appendingPathComponent("d1ffda5dc9903c9a42d66636aea9405e311c6f85.json")
        try """
        {"accessToken":"x","expiresAt":"2020-01-01T00:00:00Z"}
        """.write(to: cacheFile, atomically: true, encoding: .utf8)
    }
}
