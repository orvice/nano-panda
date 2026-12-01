import Foundation
@testable import NanoPandaCore

final class FakeAWSCLI {
    struct Invocation: Equatable, Sendable {
        let arguments: [String]
        let environment: [String: String]
    }

    let directory: URL
    private(set) var executable: URL!
    private let stateURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("fake-aws-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        stateURL = directory.appendingPathComponent("state")
        try FileManager.default.createDirectory(at: stateURL, withIntermediateDirectories: true)
        executable = directory.appendingPathComponent("aws")
        try writeScript()
        try setVersionLine("aws-cli/2.40.3 Python/3.15.2 Darwin/27.2.0 source/arm64")
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    func setVersionLine(_ line: String) throws {
        try line.write(to: stateURL.appendingPathComponent("version.txt"), atomically: true, encoding: .utf8)
    }

    func setExportResponse(
        profile: String,
        stdout: String = "",
        stderr: String = "",
        exitCode: Int32 = 0
    ) throws {
        let folder = profileFolder(profile)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try stdout.write(to: folder.appendingPathComponent("stdout.txt"), atomically: true, encoding: .utf8)
        try stderr.write(to: folder.appendingPathComponent("stderr.txt"), atomically: true, encoding: .utf8)
        try String(exitCode).write(to: folder.appendingPathComponent("exit.txt"), atomically: true, encoding: .utf8)
    }

    func setExportSequence(_ responses: [(stdout: String, stderr: String, exitCode: Int32)]) throws {
        let folder = stateURL.appendingPathComponent("sequence", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (index, response) in responses.enumerated() {
            let slot = folder.appendingPathComponent(String(index + 1), isDirectory: true)
            try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
            try response.stdout.write(to: slot.appendingPathComponent("stdout.txt"), atomically: true, encoding: .utf8)
            try response.stderr.write(to: slot.appendingPathComponent("stderr.txt"), atomically: true, encoding: .utf8)
            try String(response.exitCode).write(to: slot.appendingPathComponent("exit.txt"), atomically: true, encoding: .utf8)
        }
        try "0".write(to: stateURL.appendingPathComponent("sequence-count.txt"), atomically: true, encoding: .utf8)
    }

    func setSleepOnExport(seconds: Int) throws {
        try String(seconds).write(to: stateURL.appendingPathComponent("sleep.txt"), atomically: true, encoding: .utf8)
    }

    func setSleepOnVersion(seconds: Int) throws {
        try String(seconds).write(to: stateURL.appendingPathComponent("sleep-version.txt"), atomically: true, encoding: .utf8)
    }

    func clearSleepOnExport() throws {
        try? FileManager.default.removeItem(at: stateURL.appendingPathComponent("sleep.txt"))
    }

    func invocationCount() -> Int {
        let log = stateURL.appendingPathComponent("invocations", isDirectory: true)
        return (try? FileManager.default.contentsOfDirectory(atPath: log.path).filter { $0.hasSuffix(".args") }.count) ?? 0
    }

    func invocations() -> [Invocation] {
        let log = stateURL.appendingPathComponent("invocations", isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: log.path) else { return [] }
        return names.filter { $0.hasSuffix(".args") }
            .map { $0.dropLast(5) }
            .sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
            .compactMap { index in
                guard let argData = try? String(contentsOf: log.appendingPathComponent("\(index).args")),
                      let envData = try? String(contentsOf: log.appendingPathComponent("\(index).env")) else {
                    return nil
                }
                let arguments = argData.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                var environment: [String: String] = [:]
                for line in envData.split(whereSeparator: \.isNewline) {
                    let line = String(line)
                    guard let eq = line.firstIndex(of: "=") else { continue }
                    let key = String(line[..<eq])
                    let value = String(line[line.index(after: eq)...])
                    environment[key] = value
                }
                return Invocation(arguments: arguments, environment: environment)
            }
    }

    func lookup(pathDirectories: [URL], commonDirectories: [URL] = []) -> CLIExecutableLookup {
        CLIExecutableLookup(path: pathDirectories.map(\.path).joined(separator: ":"), commonDirectories: commonDirectories)
    }

    func awsCLI(
        pathDirectories: [URL],
        commonDirectories: [URL] = [],
        environment: [String: String] = [:],
        versionTimeout: Duration = .seconds(10),
        exportTimeout: Duration = .seconds(30)
    ) -> AWSCLI {
        AWSCLI(
            lookup: lookup(pathDirectories: pathDirectories, commonDirectories: commonDirectories),
            environment: environment,
            versionTimeout: versionTimeout,
            exportTimeout: exportTimeout
        )
    }

    private func profileFolder(_ profile: String) -> URL {
        let encoded = Data(profile.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        return stateURL.appendingPathComponent("profiles/\(encoded)", isDirectory: true)
    }

    private func writeScript() throws {
        let state = stateURL.path
        let script = #"""
        #!/bin/sh
        STATE='STATE_PATH'
        mkdir -p "$STATE/invocations"
        COUNT=$(ls "$STATE/invocations" 2>/dev/null | grep -c '\.args$' || true)
        COUNT=$((COUNT + 1))
        INV="$STATE/invocations/$COUNT"
        printf '%s\n' "$@" > "$INV.args"
        {
          env | awk -F= '$1 ~ /^AWS_/ || $1 == "PATH" { print $0 }'
          printf 'AWS_PAGER=%s\n' "$AWS_PAGER"
          printf 'AWS_CLI_AUTO_PROMPT=%s\n' "$AWS_CLI_AUTO_PROMPT"
        } > "$INV.env" 2>/dev/null || true

        if [ "$1" = "--version" ]; then
          if [ -f "$STATE/sleep-version.txt" ]; then
            /bin/sleep "$(cat "$STATE/sleep-version.txt")"
          fi
          cat "$STATE/version.txt"
          exit 0
        fi

        if [ "$1" = "configure" ] && [ "$2" = "export-credentials" ]; then
          if [ -f "$STATE/sleep.txt" ]; then
            /bin/sleep "$(cat "$STATE/sleep.txt")"
          fi
          PROFILE=""
          for ARG in "$@"; do
            case "$ARG" in
              --profile=*) PROFILE="${ARG#--profile=}" ;;
            esac
          done
          SLOT=""
          if [ -d "$STATE/sequence" ]; then
            SEQ=$(cat "$STATE/sequence-count.txt" 2>/dev/null || echo 0)
            SEQ=$((SEQ + 1))
            echo "$SEQ" > "$STATE/sequence-count.txt"
            if [ -d "$STATE/sequence/$SEQ" ]; then
              SLOT="$STATE/sequence/$SEQ"
            else
              LAST=$(ls "$STATE/sequence" | sort -n | tail -1)
              SLOT="$STATE/sequence/$LAST"
            fi
          fi
          if [ -z "$SLOT" ] && [ -n "$PROFILE" ]; then
            ENC=$(printf '%s' "$PROFILE" | base64 | tr -d '\n' | tr '/' '_')
            SLOT="$STATE/profiles/$ENC"
          fi
          if [ -n "$SLOT" ] && [ -d "$SLOT" ]; then
            [ -f "$SLOT/stdout.txt" ] && cat "$SLOT/stdout.txt"
            [ -f "$SLOT/stderr.txt" ] && cat "$SLOT/stderr.txt" >&2
            EXIT=$(cat "$SLOT/exit.txt" 2>/dev/null || echo 0)
            exit "$EXIT"
          fi
          echo "aws: [ERROR]: missing fixture" >&2
          exit 253
        fi

        echo "not-aws-cli" >&2
        exit 1
        """#.replacingOccurrences(of: "STATE_PATH", with: state)
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    }
}
