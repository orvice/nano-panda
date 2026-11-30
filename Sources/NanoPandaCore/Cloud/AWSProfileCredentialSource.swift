import Foundation

protocol S3CredentialProviding: Sendable {
    func credentials() async throws -> AWSCredentials
}

struct StaticS3CredentialSource: S3CredentialProviding {
    let accessKeyID: String
    let secretAccessKey: String

    func credentials() async throws -> AWSCredentials {
        AWSCredentials(
            accessKeyID: accessKeyID, secretAccessKey: secretAccessKey, sessionToken: nil, expiration: nil
        )
    }
}

actor AWSProfileCredentialSource: S3CredentialProviding {
    private let profile: String
    private let cliPath: String?
    private let aws = AWSCLI()
    private var installation: AWSCLI.Installation?
    private var cached: AWSCredentials?
    private var inflight: Task<AWSCredentials, Error>?

    private static let refreshLeadTime: TimeInterval = 5 * 60

    init(profile: String, cliPath: String?) {
        self.profile = profile
        self.cliPath = cliPath
    }

    func credentials() async throws -> AWSCredentials {
        if let cached, Self.isCacheable(cached, at: Date()) {
            return cached
        }
        return try await exportSingleFlight()
    }

    private func exportSingleFlight() async throws -> AWSCredentials {
        if let inflight {
            do {
                return try await inflight.value
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw error
            }
        }
        let task = Task<AWSCredentials, Error> { [profile, cliPath] in
            try await self.performExport(profile: profile, cliPath: cliPath)
        }
        inflight = task
        defer { inflight = nil }
        do {
            let credentials = try await task.value
            if Self.isCacheable(credentials, at: Date()) {
                cached = credentials
            } else {
                cached = nil
            }
            return credentials
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw error
        }
    }

    private func performExport(profile: String, cliPath: String?) async throws -> AWSCredentials {
        let executable: AWSCLI.Installation
        if let installation {
            executable = installation
        } else {
            let located = try await aws.locate(manualPath: cliPath)
            installation = located
            executable = located
        }
        return try await aws.exportCredentials(profile: profile, using: executable)
    }

    private static func isCacheable(_ credentials: AWSCredentials, at now: Date) -> Bool {
        guard let expiration = credentials.expiration else { return true }
        return expiration.addingTimeInterval(-refreshLeadTime) > now
    }
}