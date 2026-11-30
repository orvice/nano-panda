import Foundation
import os

public struct AWSCLI: Sendable {
    public struct Installation: Equatable, Sendable {
        public enum Source: Equatable, Sendable {
            case manual, path, commonDirectory
        }

        public let url: URL
        public let version: String
        public let source: Source
    }

    private let lookup: CLIExecutableLookup
    private let environment: [String: String]
    private let versionTimeout: Duration
    private let exportTimeout: Duration

    public init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.init(
            lookup: CLIExecutableLookup(home: home, environment: ProcessInfo.processInfo.environment),
            environment: ProcessInfo.processInfo.environment,
            versionTimeout: .seconds(10),
            exportTimeout: .seconds(30)
        )
    }

    init(lookup: CLIExecutableLookup, environment: [String: String], versionTimeout: Duration, exportTimeout: Duration) {
        self.lookup = lookup
        self.environment = environment
        self.versionTimeout = versionTimeout
        self.exportTimeout = exportTimeout
    }

    public func locate(manualPath: String?) async throws -> Installation {
        try Task.checkCancellation()
        if let manualPath {
            return try await locateManual(manualPath)
        }
        return try await locateAutomatic()
    }

    public func exportCredentials(profile: String, using installation: Installation) async throws -> AWSCredentials {
        try Task.checkCancellation()
        return try await exportCredentials(profile: profile, executable: installation.url)
    }

    public func exportCredentials(profile: String, manualPath: String?) async throws -> AWSCredentials {
        try Task.checkCancellation()
        let installation = try await locate(manualPath: manualPath)
        return try await exportCredentials(profile: profile, using: installation)
    }

    private func locateManual(_ manualPath: String) async throws -> Installation {
        let expanded = Self.expandTilde(manualPath, home: environment["HOME"])
        guard expanded.hasPrefix("/") else {
            throw AWSCLIError.notExecutable(path: manualPath)
        }
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        let resolved = url.resolvingSymlinksInPath()
        let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
        guard values?.isRegularFile == true, values?.isDirectory != true,
              FileManager.default.isExecutableFile(atPath: url.path) else {
            throw AWSCLIError.notExecutable(path: manualPath)
        }
        guard let version = try await probeVersion(executable: url) else {
            throw AWSCLIError.notExecutable(path: manualPath)
        }
        guard Self.isSupportedVersion(version) else {
            throw AWSCLIError.unsupportedVersion(found: version)
        }
        return Installation(url: url, version: version, source: .manual)
    }

    private func locateAutomatic() async throws -> Installation {
        let matches = lookup.findAll("aws")
        guard !matches.isEmpty else {
            throw AWSCLIError.notFound
        }

        var firstFoundVersion: String?
        for match in matches {
            try Task.checkCancellation()
            guard let version = try await probeVersion(executable: match.url) else { continue }
            if firstFoundVersion == nil { firstFoundVersion = version }
            guard Self.isSupportedVersion(version) else { continue }
            let source: Installation.Source
            switch match.source {
            case .path: source = .path
            case .commonDirectory: source = .commonDirectory
            }
            return Installation(url: match.url, version: version, source: source)
        }
        if let firstFoundVersion {
            throw AWSCLIError.unsupportedVersion(found: firstFoundVersion)
        }
        throw AWSCLIError.notFound
    }

    private func probeVersion(executable: URL) async throws -> String? {
        try Task.checkCancellation()
        let output = await runProcess(
            executable: executable,
            arguments: ["--version"],
            timeout: versionTimeout,
            appendCommonPath: false
        )
        guard let output else {
            try Task.checkCancellation()
            return nil
        }
        return Self.parseVersion(stdout: output.stdout, stderr: output.stderr)
    }

    private func exportCredentials(profile: String, executable: URL) async throws -> AWSCredentials {
        try Task.checkCancellation()
        let argv = ["configure", "export-credentials", "--profile=\(profile)", "--format", "process"]
        let output = await runProcess(
            executable: executable,
            arguments: argv,
            timeout: exportTimeout,
            appendCommonPath: true
        )
        guard let output else {
            try Task.checkCancellation()
            throw AWSCLIError.exportFailed(profile: profile, detail: nil)
        }
        if output.exitCode == 0 {
            return try parseCredentials(stdout: output.stdout, profile: profile)
        }
        throw classifyExportFailure(profile: profile, stderr: output.stderr)
    }

    private func parseCredentials(stdout: Data, profile: String) throws -> AWSCredentials {
        guard let json = try? JSONSerialization.jsonObject(with: stdout) as? [String: Any] else {
            throw AWSCLIError.malformedOutput(profile: profile)
        }
        guard let version = json["Version"] as? Int, version == 1 else {
            throw AWSCLIError.malformedOutput(profile: profile)
        }
        guard let accessKeyID = json["AccessKeyId"] as? String,
              !accessKeyID.isEmpty,
              accessKeyID.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil else {
            throw AWSCLIError.malformedOutput(profile: profile)
        }
        guard let secretAccessKey = json["SecretAccessKey"] as? String,
              !secretAccessKey.isEmpty,
              !secretAccessKey.unicodeScalars.contains(where: { $0.value < 32 }) else {
            throw AWSCLIError.malformedOutput(profile: profile)
        }

        var sessionToken: String?
        if let token = json["SessionToken"] as? String {
            guard !token.isEmpty,
                  !token.unicodeScalars.contains(where: { $0.value < 32 }),
                  token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
                throw AWSCLIError.malformedOutput(profile: profile)
            }
            sessionToken = token
        }

        var expiration: Date?
        if let expirationString = json["Expiration"] as? String {
            guard let parsed = Self.parseISO8601(expirationString) else {
                throw AWSCLIError.malformedOutput(profile: profile)
            }
            expiration = parsed
            if parsed < Date() {
                throw AWSCLIError.credentialsExpired(profile: profile)
            }
        }

        return AWSCredentials(
            accessKeyID: accessKeyID,
            secretAccessKey: secretAccessKey,
            sessionToken: sessionToken,
            expiration: expiration
        )
    }

    private func classifyExportFailure(profile: String, stderr: Data) -> AWSCLIError {
        let text = String(decoding: stderr, as: UTF8.self)
        let lowered = text.lowercased()
        let detail = Self.sanitiseDetail(stderr)

        if lowered.contains("sso"),
           ["token", "expired", "sso login", "session"].contains(where: { lowered.contains($0) }) {
            return .ssoLoginRequired(profile: profile)
        }
        if lowered.contains("profile"), lowered.contains("could not be found") {
            return .profileNotFound(profile: profile)
        }
        if lowered.contains("no credentials found")
            || lowered.contains("unable to locate credentials")
            || lowered.contains("source_profile") {
            return .invalidProfile(profile: profile, detail: detail)
        }
        return .exportFailed(profile: profile, detail: detail)
    }

    private func runProcess(
        executable: URL,
        arguments: [String],
        timeout: Duration,
        appendCommonPath: Bool
    ) async -> CLIStatusCommand.Output? {
        let environment = environment
        let lookup = lookup
        let cancelled = OSAllocatedUnfairLock(initialState: false)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let output = CLIStatusCommand.run(
                        executable: executable,
                        arguments: arguments,
                        timeout: timeout,
                        environmentEdit: { env in
                            Self.applyAWSEnvironment(&env, base: environment, lookup: lookup, appendCommonPath: appendCommonPath)
                        },
                        shouldCancel: { cancelled.withLock { $0 } }
                    )
                    continuation.resume(returning: output)
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private static func applyAWSEnvironment(
        _ environment: inout [String: String],
        base: [String: String],
        lookup: CLIExecutableLookup,
        appendCommonPath: Bool
    ) {
        environment = ProcessInfo.processInfo.environment.merging(base) { _, new in new }
        for key in ["AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN", "AWS_PROFILE", "AWS_DEFAULT_PROFILE"] {
            environment.removeValue(forKey: key)
        }
        environment["AWS_PAGER"] = ""
        environment["AWS_CLI_AUTO_PROMPT"] = "off"
        environment["NO_COLOR"] = "1"
        if appendCommonPath {
            let existing = environment["PATH"] ?? ""
            let extra = lookup.appendedPathDirectories.joined(separator: ":")
            environment["PATH"] = existing.isEmpty ? extra : existing + ":" + extra
        }
    }

    static func expandTilde(_ path: String, home: String?) -> String {
        guard path.hasPrefix("~/") else {
            return (path as NSString).expandingTildeInPath
        }
        let base = home ?? FileManager.default.homeDirectoryForCurrentUser.path
        return base + String(path.dropFirst(1))
    }

    static func parseVersion(stdout: Data, stderr: Data) -> String? {
        for data in [stdout, stderr] {
            if let version = extractVersion(from: String(decoding: data, as: UTF8.self)) {
                return version
            }
        }
        return nil
    }

    static func extractVersion(from text: String) -> String? {
        guard let match = text.range(of: #"aws-cli/(\d+\.\d+\.\d+)"#, options: .regularExpression) else { return nil }
        let snippet = String(text[match])
        return snippet.replacingOccurrences(of: "aws-cli/", with: "")
    }

    static func isSupportedVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".")
        guard parts.count >= 3,
              let major = Int(parts[0]),
              let minor = Int(parts[1]),
              let patch = Int(parts[2]) else { return false }
        guard major == 2 else { return false }
        if minor > 9 { return true }
        if minor == 9 { return patch >= 0 }
        return false
    }

    static func parseISO8601(_ value: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let withoutFraction = ISO8601DateFormatter()
        withoutFraction.formatOptions = [.withInternetDateTime]
        let formatters = [withFraction, withoutFraction]
        var candidates = [value]
        if value.hasSuffix("Z") {
            candidates.append(String(value.dropLast()) + "+00:00")
        }
        for candidate in candidates {
            for formatter in formatters {
                if let date = formatter.date(from: candidate) { return date }
            }
        }
        return nil
    }

    static func sanitiseDetail(_ stderr: Data) -> String? {
        let lines = String(decoding: stderr, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return nil }
        var line = first
        if line.lowercased().hasPrefix("aws: [error]:") {
            line = String(line.dropFirst("aws: [ERROR]:".count)).trimmingCharacters(in: .whitespaces)
        }
        line = line.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 }.map { String($0) }.joined()
        if line.count > 200 {
            line = String(line.prefix(200))
        }
        return line.isEmpty ? nil : line
    }
}