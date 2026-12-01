import Foundation
import XCTest
@testable import NanoPandaCore

final class CloudS3TargetTests: XCTestCase {
    private let legacyCloudConfigurationJSON = """
    {"value":{"target":{"s3":{"_0":{"secretAccessKey":"legacy-secret-value","bucket":"panda-bucket",\
    "objectKey":"registry.json","region":"us-east-1","accessKeyID":"AKIAEXAMPLELEGACY","pathStyle":true,\
    "allowHTTP":false,"endpoint":"https://s3.example.test"}}},"automaticSync":false,\
    "encryption":{"key":{"_0":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc="}}},\
    "id":"11111111-2222-3333-4444-555555555555"}
    """

    private let legacyConfigurationID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let manualAccessKeyID = "AKIAEXAMPLEMANUALKEY"
    private let manualSecret = "manual-secret-distinctive-value"
    private let profileName = "work-sso"
    private let profileCLIPath = "/opt/homebrew/bin/aws"

    func testLegacyCloudConfigurationJSONDecodesToAccessKeyAuthenticationTarget() throws {
        let saved = try JSONDecoder().decode(SavedCloudConfiguration.self, from: Data(legacyCloudConfigurationJSON.utf8))
        XCTAssertEqual(saved.id, legacyConfigurationID)
        guard case let .s3(target) = saved.value.target else {
            return XCTFail("expected S3 target")
        }
        XCTAssertEqual(target.endpoint, "https://s3.example.test")
        XCTAssertEqual(target.region, "us-east-1")
        XCTAssertEqual(target.bucket, "panda-bucket")
        XCTAssertEqual(target.objectKey, "registry.json")
        XCTAssertTrue(target.pathStyle)
        XCTAssertFalse(target.allowHTTP)
        guard case let .accessKey(accessKeyID, secretAccessKey) = target.authentication else {
            return XCTFail("expected access key authentication")
        }
        XCTAssertEqual(accessKeyID, "AKIAEXAMPLELEGACY")
        XCTAssertEqual(secretAccessKey, "legacy-secret-value")
    }

    func testLegacyCloudConfigurationLoadsFromRegistryStore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = RegistryStore(directory: directory)
        try LocalFile.write(Data(legacyCloudConfigurationJSON.utf8), to: directory.appendingPathComponent("cloud-configuration.json"), permissions: 0o600)

        let loaded = try XCTUnwrap(try store.loadCloudConfiguration())
        XCTAssertEqual(loaded.id, legacyConfigurationID)
        guard case let .s3(target) = loaded.value.target,
              case let .accessKey(accessKeyID, secret) = target.authentication else {
            return XCTFail("expected manual-key S3 configuration")
        }
        XCTAssertEqual(accessKeyID, "AKIAEXAMPLELEGACY")
        XCTAssertEqual(secret, "legacy-secret-value")
    }

    func testAccessKeyAuthenticationTargetReEncodesWithLegacyJSONKeys() throws {
        let target = S3CloudTarget(
            endpoint: "https://s3.example.test", region: "us-east-1", bucket: "panda-bucket",
            objectKey: "registry.json", accessKeyID: manualAccessKeyID, secretAccessKey: manualSecret,
            pathStyle: true, allowHTTP: false
        )
        let configuration = CloudConfiguration(
            target: .s3(target),
            encryption: .key(Data(repeating: 7, count: 32).base64EncodedString()),
            automaticSync: false
        )
        let saved = SavedCloudConfiguration(id: legacyConfigurationID, value: configuration)
        let data = try JSONEncoder().encode(saved)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let value = try XCTUnwrap(root["value"] as? [String: Any])
        let targetEnvelope = try XCTUnwrap(value["target"] as? [String: Any])
        let s3 = try XCTUnwrap(targetEnvelope["s3"] as? [String: Any])
        let fields = try XCTUnwrap(s3["_0"] as? [String: Any])
        XCTAssertEqual(Set(fields.keys), [
            "accessKeyID", "allowHTTP", "bucket", "endpoint", "objectKey", "pathStyle", "region", "secretAccessKey",
        ])
        XCTAssertFalse(fields.keys.contains("awsProfile"))
        XCTAssertFalse(fields.keys.contains("awsCLIPath"))
    }

    func testAWSProfileAuthenticationTargetRoundTripOmitsKeyMaterial() throws {
        let target = S3CloudTarget(
            endpoint: "https://s3.example.test", region: "us-west-2", bucket: "profile-bucket",
            objectKey: "cloud/registry.json",
            authentication: .awsProfile(name: profileName, cliPath: profileCLIPath),
            pathStyle: false, allowHTTP: false
        )
        let configuration = CloudConfiguration(target: .s3(target), encryption: .password("sync-secret"), automaticSync: true)
        let data = try JSONEncoder().encode(SavedCloudConfiguration(id: UUID(), value: configuration))
        let raw = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(raw.contains(manualAccessKeyID))
        XCTAssertFalse(raw.contains(manualSecret))
        XCTAssertFalse(raw.contains("accessKeyID"))
        XCTAssertFalse(raw.contains("secretAccessKey"))

        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let value = try XCTUnwrap(root["value"] as? [String: Any])
        let fields = try nestedS3Fields(in: value)
        XCTAssertEqual(fields["awsProfile"] as? String, profileName)
        XCTAssertEqual(fields["awsCLIPath"] as? String, profileCLIPath)
        XCTAssertNil(fields["accessKeyID"])
        XCTAssertNil(fields["secretAccessKey"])

        let loaded = try JSONDecoder().decode(SavedCloudConfiguration.self, from: data)
        guard case let .s3(loadedTarget) = loaded.value.target,
              case let .awsProfile(name, cliPath) = loadedTarget.authentication else {
            return XCTFail("expected profile authentication")
        }
        XCTAssertEqual(name, profileName)
        XCTAssertEqual(cliPath, profileCLIPath)
    }

    func testAWSProfileAuthenticationWithoutCLIPathOmitsAwsCLIPathKey() throws {
        let target = S3CloudTarget(
            endpoint: "https://s3.example.test", region: "eu-central-1", bucket: "bucket-a",
            objectKey: "registry.json", authentication: .awsProfile(name: profileName, cliPath: nil)
        )
        let encodedTarget = try JSONEncoder().encode(CloudTarget.s3(target))
        let targetRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: encodedTarget) as? [String: Any])
        let s3 = try XCTUnwrap(targetRoot["s3"] as? [String: Any])
        let fields = try XCTUnwrap(s3["_0"] as? [String: Any])
        XCTAssertEqual(fields["awsProfile"] as? String, profileName)
        XCTAssertNil(fields["awsCLIPath"])
    }

    func testDocumentWithProfileAndKeysThrowsOnDecode() throws {
        let json = """
        {"endpoint":"https://s3.example.test","region":"us-east-1","bucket":"b","objectKey":"k",\
        "accessKeyID":"AKIA","secretAccessKey":"secret","awsProfile":"both","pathStyle":true,"allowHTTP":false}
        """
        XCTAssertThrowsError(try JSONDecoder().decode(S3CloudTarget.self, from: Data(json.utf8))) { error in
            XCTAssertTrue(error is DecodingError)
        }
    }

    func testAWSProfileAuthenticationNameValidation() throws {
        XCTAssertNoThrow(try validProfileTarget(name: "default"))
        XCTAssertNoThrow(try validProfileTarget(name: "work@sso.dev/profile"))
        try assertValidationFails(validProfileTarget(name: ""), containing: "AWS profile 名称")
        try assertValidationFails(validProfileTarget(name: " "), containing: "AWS profile 名称")
        try assertValidationFails(validProfileTarget(name: "-leading"), containing: "AWS profile 名称")
        try assertValidationFails(validProfileTarget(name: "bad\u{0007}name"), containing: "AWS profile 名称")
        let longName = String(repeating: "a", count: 129)
        try assertValidationFails(validProfileTarget(name: longName), containing: "AWS profile 名称")
    }

    func testAWSProfileAuthenticationCLIPathValidation() throws {
        let message = "请输入有效的 AWS CLI 路径（绝对路径，或以 ~/ 开头）。"
        XCTAssertNoThrow(try validProfileTarget(cliPath: "/usr/local/bin/aws"))
        XCTAssertNoThrow(try validProfileTarget(cliPath: "~/aws-cli/aws"))
        try assertValidationFails(validProfileTarget(cliPath: "~"), matching: message)
        try assertValidationFails(validProfileTarget(cliPath: "~root/aws"), matching: message)
        try assertValidationFails(validProfileTarget(cliPath: "bin/aws"), matching: message)
        try assertValidationFails(validProfileTarget(cliPath: "/bin/aws\u{0007}"), matching: message)
        try assertValidationFails(validProfileTarget(cliPath: "/bin/aws\u{0000}"), containing: "AWS CLI 路径")
        let longPath = "/" + String(repeating: "p", count: 1024)
        try assertValidationFails(validProfileTarget(cliPath: longPath), containing: "AWS CLI 路径")
    }

    func testAWSProfileAuthenticationTildeCLIPathRoundTripsThroughEncodeDecode() throws {
        let cliPath = "~/aws-cli/aws"
        let target = S3CloudTarget(
            endpoint: "https://s3.example.test", region: "us-east-1", bucket: "valid-bucket",
            objectKey: "registry.json", authentication: .awsProfile(name: profileName, cliPath: cliPath)
        )
        try CloudConfiguration(target: .s3(target), encryption: .password("valid-password-12")).validate()
        let data = try JSONEncoder().encode(target)
        let loaded = try JSONDecoder().decode(S3CloudTarget.self, from: data)
        guard case let .awsProfile(_, loadedPath) = loaded.authentication else {
            return XCTFail("expected profile authentication")
        }
        XCTAssertEqual(loadedPath, cliPath)
    }

    func testAccessKeyAuthenticationValidationUnchanged() throws {
        let valid = CloudConfiguration(
            target: .s3(S3CloudTarget(
                endpoint: "https://s3.example.test", region: "us-east-1", bucket: "valid-bucket",
                objectKey: "registry.json", accessKeyID: "AKIAIOSFODNN7EXAMPLE", secretAccessKey: "wJalrXUtnFEMI"
            )),
            encryption: .password("valid-password-12")
        )
        XCTAssertNoThrow(try valid.validate())
        try assertValidationFails(
            CloudConfiguration(
                target: .s3(S3CloudTarget(
                    endpoint: "https://s3.example.test", region: "us-east-1", bucket: "valid-bucket",
                    objectKey: "registry.json", accessKeyID: "bad key", secretAccessKey: "secret"
                )),
                encryption: .password("valid-password-12")
            ),
            containing: "S3 访问凭据"
        )
    }

    func testAWSProfileAuthenticationModeStillValidatesConnectionFields() throws {
        try assertValidationFails(
            validProfileTarget(bucket: "INVALID"),
            containing: "S3 Bucket"
        )
    }

    func testRegistryStorePersistsAWSProfileAuthenticationConfiguration() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RegistryStore(directory: directory)
        let value = CloudConfiguration(
            target: .s3(S3CloudTarget(
                endpoint: "https://s3.example.test", region: "ap-southeast-1", bucket: "panda-bucket",
                objectKey: "registry.json",
                authentication: .awsProfile(name: profileName, cliPath: profileCLIPath),
                pathStyle: true, allowHTTP: false
            )),
            encryption: .key(Data(repeating: 9, count: 32).base64EncodedString()),
            automaticSync: false
        )
        try store.saveCloudConfiguration(value)

        let configURL = directory.appendingPathComponent("cloud-configuration.json")
        let onDisk = String(decoding: try Data(contentsOf: configURL), as: UTF8.self)
        XCTAssertFalse(onDisk.contains("accessKeyID"))
        XCTAssertFalse(onDisk.contains("secretAccessKey"))
        XCTAssertEqual(try mode(at: configURL), 0o600)

        let loaded = try XCTUnwrap(try store.loadCloudConfiguration())
        guard case let .s3(target) = loaded.value.target,
              case let .awsProfile(name, cliPath) = target.authentication else {
            return XCTFail("expected profile configuration")
        }
        XCTAssertEqual(name, profileName)
        XCTAssertEqual(cliPath, profileCLIPath)
        XCTAssertEqual(target.endpoint, "https://s3.example.test")
    }

    func testAWSProfileAuthenticationSaveOverAccessKeyAtSameLocationKeepsConfigurationIDAndBaseline() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RegistryStore(directory: directory)
        let shared = CloudConfiguration(
            target: .s3(S3CloudTarget(
                endpoint: "https://s3.example.test", region: "us-east-1", bucket: "panda-bucket",
                objectKey: "registry.json", accessKeyID: manualAccessKeyID, secretAccessKey: manualSecret
            )),
            encryption: .key(Data(repeating: 3, count: 32).base64EncodedString())
        )
        try store.saveCloudConfiguration(shared)
        let firstID = try XCTUnwrap(try store.loadCloudConfiguration()?.id)
        var state = try store.cloudState(configurationID: firstID)
        state.baseline = CloudSyncPayload(
            revision: UUID(), workspace: Registry().cloudWorkspace, tombstones: [:], profileTombstones: [:]
        )
        state.etag = "\"baseline-etag\""
        try store.saveCloudState(state)

        let profile = CloudConfiguration(
            target: .s3(S3CloudTarget(
                endpoint: "https://s3.example.test", region: "us-east-1", bucket: "panda-bucket",
                objectKey: "registry.json",
                authentication: .awsProfile(name: profileName, cliPath: nil)
            )),
            encryption: .key(Data(repeating: 3, count: 32).base64EncodedString())
        )
        try store.saveCloudConfiguration(profile)

        let secondID = try XCTUnwrap(try store.loadCloudConfiguration()?.id)
        XCTAssertEqual(secondID, firstID)
        let restored = try store.cloudState(configurationID: secondID)
        XCTAssertEqual(restored.etag, "\"baseline-etag\"")
        XCTAssertNotNil(restored.baseline)
    }

    func testChangingBucketResetsConfigurationIDAndBaseline() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RegistryStore(directory: directory)
        let first = CloudConfiguration(
            target: .s3(S3CloudTarget(
                endpoint: "https://s3.example.test", region: "us-east-1", bucket: "panda-bucket",
                objectKey: "registry.json",
                authentication: .awsProfile(name: profileName, cliPath: nil)
            )),
            encryption: .key(Data(repeating: 1, count: 32).base64EncodedString())
        )
        try store.saveCloudConfiguration(first)
        let firstID = try XCTUnwrap(try store.loadCloudConfiguration()?.id)
        var state = try store.cloudState(configurationID: firstID)
        state.baseline = CloudSyncPayload(
            revision: UUID(), workspace: Registry().cloudWorkspace, tombstones: [:], profileTombstones: [:]
        )
        state.etag = "\"etag\""
        try store.saveCloudState(state)

        let moved = CloudConfiguration(
            target: .s3(S3CloudTarget(
                endpoint: "https://s3.example.test", region: "us-east-1", bucket: "other-bucket",
                objectKey: "registry.json",
                authentication: .awsProfile(name: profileName, cliPath: nil)
            )),
            encryption: .key(Data(repeating: 1, count: 32).base64EncodedString())
        )
        try store.saveCloudConfiguration(moved)
        let secondID = try XCTUnwrap(try store.loadCloudConfiguration()?.id)
        XCTAssertNotEqual(secondID, firstID)
        let cleared = try store.cloudState(configurationID: secondID)
        XCTAssertNil(cleared.baseline)
        XCTAssertNil(cleared.etag)
    }

    private func validProfileTarget(
        name: String = "default", cliPath: String? = nil, bucket: String = "valid-bucket"
    ) throws -> CloudConfiguration {
        CloudConfiguration(
            target: .s3(S3CloudTarget(
                endpoint: "https://s3.example.test", region: "us-east-1", bucket: bucket,
                objectKey: "registry.json", authentication: .awsProfile(name: name, cliPath: cliPath)
            )),
            encryption: .password("valid-password-12")
        )
    }

    private func assertValidationFails(_ configuration: CloudConfiguration, containing fragment: String) throws {
        do {
            try configuration.validate()
            XCTFail("expected validation failure containing \(fragment)")
        } catch let PandaError.invalid(message) {
            XCTAssertTrue(message.contains(fragment), "message: \(message)")
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    private func assertValidationFails(_ configuration: CloudConfiguration, matching message: String) throws {
        do {
            try configuration.validate()
            XCTFail("expected validation failure: \(message)")
        } catch let PandaError.invalid(actual) {
            XCTAssertEqual(actual, message)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    private func nestedS3Fields(in value: [String: Any]) throws -> [String: Any] {
        let target = try XCTUnwrap(value["target"] as? [String: Any])
        let s3 = try XCTUnwrap(target["s3"] as? [String: Any])
        return try XCTUnwrap(s3["_0"] as? [String: Any])
    }

    private func mode(at url: URL) throws -> Int? {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue
    }
}
