import Foundation
import XCTest
@testable import NanoPandaCore

final class CloudS3ProfileTests: XCTestCase {
    private static let staticJSON = """
        {"Version":1,"AccessKeyId":"AKIAFAKESTATIC","SecretAccessKey":"fakesecretstatic"}
        """

    private static let tokenJSON = """
        {"Version":1,"AccessKeyId":"ASIAFAKETOKEN","SecretAccessKey":"fakesecrettoken","SessionToken":"faketokenvalue"}
        """

    private static let temporaryJSON = """
        {"Version":1,"AccessKeyId":"ASIAFAKEPROC","SecretAccessKey":"fakesecretproc","SessionToken":"faketokenproc","Expiration":"2030-01-01T00:00:00+00:00"}
        """

    func testSessionTokenAuthorizationMatchesAWSCLIDebugOracle() throws {
        // aws-cli/2.40.3: aws s3api head-bucket --bucket examplebucket --region us-east-1
        // --endpoint-url https://s3.example.invalid --debug
        let url = try XCTUnwrap(URL(string: "https://s3.example.invalid/examplebucket"))
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = 2026
        components.month = 11
        components.day = 30
        components.hour = 15
        components.minute = 47
        components.second = 51
        let date = try XCTUnwrap(components.date)
        let signed = try S3RequestSigner.sign(
            request, region: "us-east-1", accessKeyID: "AKIDEXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
            sessionToken: "FQoGZXIvYXdzEXAMPLETOKEN+/=", at: date
        )
        let expected =
            "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20261130/us-east-1/s3/aws4_request," +
            "SignedHeaders=host;x-amz-content-sha256;x-amz-date;x-amz-security-token," +
            "Signature=bc112cd9cddb37a5ed5db364d053fd94f326799ebbcb7dd4c70019cbf3981925"
        XCTAssertEqual(signed.value(forHTTPHeaderField: "Authorization"), expected)
        XCTAssertEqual(signed.value(forHTTPHeaderField: "x-amz-security-token"), "FQoGZXIvYXdzEXAMPLETOKEN+/=")
    }

    func testStaticProfileConnectionSignsWithExportedKeyAndConfigRegion() async throws {
        let fake = try configuredFake(stdout: Self.staticJSON)
        let httpCalled = FlagBox()
        let remote = try profileRemote(fake: fake, region: "auto", execute: { request in
            httpCalled.value = true
            XCTAssertEqual(request.httpMethod, "HEAD")
            let authorization = try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertTrue(authorization.contains("Credential=AKIAFAKESTATIC/"))
            XCTAssertTrue(authorization.contains("/auto/s3/aws4_request"))
            XCTAssertTrue(authorization.contains("SignedHeaders=host;x-amz-content-sha256;x-amz-date"))
            XCTAssertNil(request.value(forHTTPHeaderField: "x-amz-security-token"))
            return try s3Response(request, status: 200)
        })
        try await remote.testConnection()
        XCTAssertTrue(httpCalled.value)
        XCTAssertEqual(exportCount(fake), 1)
    }

    func testTemporaryProfileIncludesSessionTokenInSignedHeaders() async throws {
        let fake = try configuredFake(stdout: Self.tokenJSON)
        let remote = try profileRemote(fake: fake, execute: { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-amz-security-token"), "faketokenvalue")
            let authorization = try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertTrue(authorization.contains("x-amz-security-token"))
            return try s3Response(request, status: 200)
        })
        try await remote.testConnection()
    }

    func testCustomEndpointsHonorPathStyleAndVirtualHostedAddressing() async throws {
        let fake = try configuredFake(stdout: Self.staticJSON)
        let pathTarget = S3CloudTarget(
            endpoint: "https://s3.example.test:8443/s3", region: "us-east-1", bucket: "fixture-bucket",
            objectKey: "registry.json", authentication: .awsProfile(name: "static", cliPath: fake.executable.path),
            pathStyle: true
        )
        let pathRemote = try CloudRemote(target: .s3(pathTarget), execute: { request in
            XCTAssertEqual(request.url?.path, "/s3/fixture-bucket/registry.json")
            return try s3Response(request, status: 200, body: "ok", headers: ["ETag": "\"x\""])
        })
        _ = try await pathRemote.read("registry.json")

        let virtualTarget = S3CloudTarget(
            endpoint: "https://s3.example.test:8443/s3", region: "us-east-1", bucket: "fixture-bucket",
            objectKey: "registry.json", authentication: .awsProfile(name: "static", cliPath: fake.executable.path),
            pathStyle: false
        )
        let virtualRemote = try CloudRemote(target: .s3(virtualTarget), execute: { request in
            XCTAssertEqual(request.url?.host, "fixture-bucket.s3.example.test")
            return try s3Response(request, status: 200, body: "ok", headers: ["ETag": "\"x\""])
        })
        _ = try await virtualRemote.read("registry.json")
        XCTAssertEqual(exportCount(fake), 2)
    }

    func testProfileConditionalWritesRemainSignedAndClassifyErrors() async throws {
        let fake = try configuredFake(stdout: Self.staticJSON)
        let target = profileTarget(fake: fake)
        let remote = try CloudRemote(target: .s3(target), execute: { request in
            switch request.httpMethod {
            case "PUT":
                XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
                if request.value(forHTTPHeaderField: "If-Match") == "\"current\"" {
                    return try s3Response(request, status: 501)
                }
                if request.value(forHTTPHeaderField: "If-None-Match") == "*" {
                    return try s3Response(request, status: 412)
                }
                return try s3Response(request, status: 200, headers: ["ETag": "\"new\""])
            default:
                return try s3Response(request, status: 200)
            }
        })
        try await remote.testConnection()
        do {
            _ = try await remote.write(Data("{}".utf8), to: target.objectKey, condition: .matches("\"current\""))
            XCTFail("expected conditionalWriteUnsupported")
        } catch CloudRemoteError.conditionalWriteUnsupported {}
        do {
            _ = try await remote.write(Data("{}".utf8), to: target.objectKey, condition: .missing)
            XCTFail("expected preconditionFailed")
        } catch CloudRemoteError.preconditionFailed {}
    }

    func testStaticCredentialsExportOncePerRemoteLifetime() async throws {
        let fake = try configuredFake(stdout: Self.staticJSON)
        let remote = try profileRemote(fake: fake, execute: { try s3Response($0, status: 200) })
        try await remote.testConnection()
        try await remote.testConnection()
        _ = try await remote.read("registry.json")
        XCTAssertEqual(exportCount(fake), 1)
    }

    func testFarFutureTemporaryCredentialsAlsoExportOnce() async throws {
        let fake = try configuredFake(stdout: Self.temporaryJSON)
        let remote = try profileRemote(fake: fake, execute: { try s3Response($0, status: 200) })
        try await remote.testConnection()
        try await remote.testConnection()
        XCTAssertEqual(exportCount(fake), 1)
    }

    func testExpiringSoonCredentialsReexportOnNextRequest() async throws {
        let soon = ISO8601DateFormatter().string(from: Date().addingTimeInterval(60))
        let json = Self.temporaryJSON.replacingOccurrences(of: "2030-01-01T00:00:00+00:00", with: soon)
        let fake = try configuredFake(stdout: json)
        try fake.setExportSequence([
            (stdout: json, stderr: "", exitCode: 0),
            (stdout: Self.staticJSON, stderr: "", exitCode: 0),
        ])
        let remote = try profileRemote(fake: fake, execute: { try s3Response($0, status: 200) })
        try await remote.testConnection()
        try await remote.testConnection()
        XCTAssertEqual(exportCount(fake), 2)
    }

    func testAlreadyExpiredExportSurfacesCredentialsExpired() async throws {
        let fake = try configuredFake(stdout: Self.temporaryJSON.replacingOccurrences(
            of: "2030-01-01T00:00:00+00:00", with: "2020-01-01T00:00:00+00:00"
        ))
        let remote = try profileRemote(fake: fake, execute: { _ in
            XCTFail("HTTP must not be called")
            return try s3Response(URLRequest(url: URL(string: "https://x")!), status: 500)
        })
        await XCTAssertThrowsErrorAsync(try await remote.testConnection()) { error in
            XCTAssertEqual(error as? AWSCLIError, .credentialsExpired(profile: "static"))
        }
    }

    func testConcurrentRequestsShareSingleExport() async throws {
        let fake = try configuredFake(stdout: Self.staticJSON)
        try fake.setSleepOnExport(seconds: 1)
        let remote = try profileRemote(fake: fake, execute: { try s3Response($0, status: 200) })
        async let first: Void = remote.testConnection()
        async let second: Void = remote.testConnection()
        async let third: Void = remote.testConnection()
        _ = try await (first, second, third)
        XCTAssertEqual(exportCount(fake), 1)
    }

    func testCancelledWaiterDoesNotBreakConcurrentExport() async throws {
        let fake = try configuredFake(stdout: Self.staticJSON)
        try fake.setSleepOnExport(seconds: 2)
        let remote = try profileRemote(fake: fake, execute: { try s3Response($0, status: 200) })
        let slow = Task { try await remote.testConnection() }
        try await Task.sleep(for: .milliseconds(100))
        slow.cancel()
        try await remote.testConnection()
        XCTAssertEqual(exportCount(fake), 1)
    }

    func testCLIFailuresSurfaceTypedErrorsWithoutHTTP() async throws {
        let ssoFixture = (
            "sso-expired",
            "aws: [ERROR]: Error when retrieving token from sso: Token has expired and refresh failed\n",
            Int32(255)
        )
        let ssoFake = try FakeAWSCLI()
        try ssoFake.setExportResponse(profile: ssoFixture.0, stderr: ssoFixture.1, exitCode: ssoFixture.2)
        let ssoHttpCalled = FlagBox()
        let ssoTarget = profileTarget(fake: ssoFake, profile: ssoFixture.0)
        let ssoRemote = try CloudRemote(target: .s3(ssoTarget), execute: { _ in
            ssoHttpCalled.value = true
            fatalError()
        })
        await XCTAssertThrowsErrorAsync(try await ssoRemote.testConnection()) { error in
            XCTAssertEqual(error as? AWSCLIError, .ssoLoginRequired(profile: "sso-expired"))
            XCTAssertTrue(error.localizedDescription.contains("aws sso login --profile sso-expired"))
        }
        XCTAssertFalse(ssoHttpCalled.value)

        let missingFake = try FakeAWSCLI()
        try missingFake.setExportResponse(
            profile: "missingprofile",
            stderr: "aws: [ERROR]: Unable to retrieve credentials: The config profile (missingprofile) could not be found\n",
            exitCode: 253
        )
        let missingHttpCalled = FlagBox()
        let missingTarget = profileTarget(fake: missingFake, profile: "missingprofile")
        let missingRemote = try CloudRemote(target: .s3(missingTarget), execute: { _ in
            missingHttpCalled.value = true
            fatalError()
        })
        await XCTAssertThrowsErrorAsync(try await missingRemote.testConnection()) { error in
            XCTAssertEqual(error as? AWSCLIError, .profileNotFound(profile: "missingprofile"))
        }
        XCTAssertFalse(missingHttpCalled.value)

        let bogusPath = "/no/such/aws"
        let bogusHttpCalled = FlagBox()
        let bogusTarget = S3CloudTarget(
            endpoint: "https://s3.example.invalid", region: "us-east-1", bucket: "panda-bucket",
            objectKey: "registry.json",
            authentication: .awsProfile(name: "static", cliPath: bogusPath), pathStyle: true
        )
        let bogusRemote = try CloudRemote(target: .s3(bogusTarget), execute: { _ in
            bogusHttpCalled.value = true
            fatalError()
        })
        await XCTAssertThrowsErrorAsync(try await bogusRemote.testConnection()) { error in
            XCTAssertEqual(error as? AWSCLIError, .notExecutable(path: bogusPath))
        }
        XCTAssertFalse(bogusHttpCalled.value)
    }

    func testManualKeyRemoteDoesNotInvokeAWSCLI() async throws {
        let fake = try configuredFake(stdout: Self.staticJSON)
        let target = S3CloudTarget(
            endpoint: "https://s3.example.invalid", region: "us-east-1", bucket: "panda-bucket",
            objectKey: "registry.json", accessKeyID: "manual-key", secretAccessKey: "manual-secret"
        )
        let remote = try CloudRemote(target: .s3(target), execute: { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "x-amz-security-token"))
            return try s3Response(request, status: 200)
        })
        try await remote.testConnection()
        XCTAssertEqual(exportCount(fake), 0)
    }

    private func configuredFake(stdout: String, profile: String = "static") throws -> FakeAWSCLI {
        let fake = try FakeAWSCLI()
        try fake.setExportResponse(profile: profile, stdout: stdout, stderr: "", exitCode: 0)
        return fake
    }

    private func profileTarget(fake: FakeAWSCLI, profile: String = "static", region: String = "us-east-1") -> S3CloudTarget {
        S3CloudTarget(
            endpoint: "https://s3.example.invalid", region: region, bucket: "panda-bucket", objectKey: "registry.json",
            authentication: .awsProfile(name: profile, cliPath: fake.executable.path), pathStyle: true
        )
    }

    private func profileRemote(
        fake: FakeAWSCLI, region: String = "us-east-1",
        execute: @escaping CloudHTTPExecutor
    ) throws -> CloudRemote {
        try CloudRemote(target: .s3(profileTarget(fake: fake, region: region)), execute: execute)
    }

    private func exportCount(_ fake: FakeAWSCLI) -> Int {
        fake.invocations().filter { $0.arguments.contains("export-credentials") }.count
    }
}

private final class FlagBox: @unchecked Sendable {
    var value = false
}

private func s3Response(
    _ request: URLRequest, status: Int, body: String = "", headers: [String: String] = [:]
) throws -> (Data, HTTPURLResponse) {
    let url = try XCTUnwrap(request.url)
    return (
        Data(body.utf8),
        try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
    )
}
