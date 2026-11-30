import Darwin
import Foundation

public protocol EnvironmentFileAccess: Sendable {
    func connectionIdentity() throws -> String?
    func resolvePath(_ path: String, for tool: ToolID) throws -> String
    func collisionIdentity(_ path: String) -> String
    func read(_ path: String) throws -> EnvironmentFileSnapshot
    func replace(_ path: String, expected: EnvironmentFileSnapshot, with snapshot: EnvironmentFileSnapshot) throws
}

public extension EnvironmentFileAccess {
    func connectionIdentity() throws -> String? { nil }
    func collisionIdentity(_ path: String) -> String { path }
}

public struct EnvironmentFileSnapshot: Codable, Equatable, Sendable {
    public let data: Data?
    public let permissions: Int?

    public init(data: Data?, permissions: Int? = nil) {
        self.data = data
        self.permissions = data.map { _ in permissions ?? 0o600 }
    }
}

public struct SystemEnvironmentFileAccess: EnvironmentFileAccess {
    typealias SSHRunner = @Sendable (String, String, Data?) throws -> Data

    private let target: EnvironmentTarget
    private let home: URL
    private let sshConfiguration: @Sendable (String) throws -> Data?
    private let runSSH: SSHRunner

    public init(target: EnvironmentTarget, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.init(target: target, home: home, sshConfiguration: { destination in
            try EnvironmentCommand.run(
                executable: "/usr/bin/ssh", arguments: ["-G"] + Self.sshArguments(destination, command: "true"), input: nil
            )
        }) { destination, command, input in
            try EnvironmentCommand.run(
                executable: "/usr/bin/ssh", arguments: Self.sshArguments(destination, command: command), input: input
            )
        }
    }

    init(
        target: EnvironmentTarget, home: URL = FileManager.default.homeDirectoryForCurrentUser,
        sshConfiguration: @escaping @Sendable (String) throws -> Data? = { _ in nil },
        runSSH: @escaping SSHRunner
    ) {
        self.target = target
        self.home = home
        self.sshConfiguration = sshConfiguration
        self.runSSH = runSSH
    }

    public func testConnection() throws {
        guard case let .ssh(destination) = target else { return }
        try run(destination, script: #"case "$HOME" in /*) cd "$HOME" ;; *) exit 1 ;; esac"#, arguments: [])
    }

    public func connectionIdentity() throws -> String? {
        guard case let .ssh(destination) = target else { return nil }
        try Self.validate(destination)
        guard let configuration = try sshConfiguration(destination) else { return nil }
        let endpointOptions: Set<String> = ["hostname", "user", "port", "hostkeyalias", "proxycommand", "proxyjump"]
        let endpoint = String(decoding: configuration, as: UTF8.self).split(separator: "\n").filter { line in
            let key = line.prefix { $0 != " " }
            return endpointOptions.contains(String(key))
        }
        return SyncEngine.digest(Data(endpoint.sorted().joined(separator: "\n").utf8))
    }

    public func resolvePath(_ path: String, for tool: ToolID) throws -> String {
        guard path.rangeOfCharacter(from: .controlCharacters) == nil, !path.hasSuffix("/") else {
            throw PandaError.invalid("工具配置路径无效。")
        }
        switch target {
        case .local:
            let configured = path.isEmpty ? tool.relativePath : path
            let expanded = configured.hasPrefix("~/") ? String(configured.dropFirst(2)) : configured
            let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : home.appendingPathComponent(expanded)
            return try Self.canonicalLocalPath(url)
        case let .ssh(destination):
            return try remotePath(destination, path: path, tool: tool)
        }
    }

    public func collisionIdentity(_ path: String) -> String {
        guard case .local = target else { return path }
        var location = URL(fileURLWithPath: path)
        while true {
            if let values = try? location.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]),
               let sensitive = values.volumeSupportsCaseSensitiveNames {
                return sensitive ? path : path.lowercased().precomposedStringWithCanonicalMapping
            }
            guard location.path != "/" else { return path }
            location.deleteLastPathComponent()
        }
    }

    static func canonicalLocalPath(_ url: URL) throws -> String {
        let url = url.standardizedFileURL
        if let resolved = realpath(url.path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        guard errno == ENOENT else { throw LocalFile.posixError(url.path) }
        var attributes = stat()
        if lstat(url.path, &attributes) == 0 {
            throw PandaError.invalid("无法解析配置路径：\(url.path)")
        }
        let parent = try canonicalLocalPath(url.deletingLastPathComponent())
        return URL(fileURLWithPath: parent).appendingPathComponent(url.lastPathComponent).path
    }

    public func read(_ path: String) throws -> EnvironmentFileSnapshot {
        switch target {
        case .local:
            let url = URL(fileURLWithPath: path)
            guard let attributes = try LocalFile.attributes(url) else {
                return EnvironmentFileSnapshot(data: nil)
            }
            let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
            return try EnvironmentFileSnapshot(data: Data(contentsOf: url), permissions: permissions)
        case let .ssh(destination):
            let output = try run(destination, script: Self.readScript, arguments: [path])
            if output == Data("missing\n".utf8) {
                return EnvironmentFileSnapshot(data: nil)
            }
            guard let newline = output.firstIndex(of: 10),
                  let mode = String(data: output[..<newline], encoding: .utf8),
                  let permissions = Int(mode, radix: 8), (0...0o7777).contains(permissions) else {
                throw PandaError.invalid("SSH 返回的文件状态无效。")
            }
            return EnvironmentFileSnapshot(data: Data(output.dropFirst(newline + 1)), permissions: permissions)
        }
    }

    public func replace(_ path: String, expected: EnvironmentFileSnapshot, with snapshot: EnvironmentFileSnapshot) throws {
        switch target {
        case .local:
            let url = URL(fileURLWithPath: path)
            guard try Self.canonicalLocalPath(url) == path,
                  try read(path) == expected else {
                throw PandaError.stale("配置已更改，请重新预览。")
            }
            try LocalFile.restore(snapshot.data, to: url, permissions: snapshot.permissions)
        case let .ssh(destination):
            _ = try run(destination, script: Self.replaceScript, arguments: [
                path, SyncEngine.digest(expected.data) ?? "", octal(expected.permissions),
                SyncEngine.digest(snapshot.data) ?? "", octal(snapshot.permissions)
            ], input: snapshot.data)
        }
    }

    private func octal(_ mode: Int?) -> String {
        mode.map { String($0, radix: 8) } ?? ""
    }

    private func remotePath(_ destination: String, path: String, tool: ToolID) throws -> String {
        let output = try run(destination, script: Self.resolveScript, arguments: [path, tool.rawValue, tool.relativePath])
        guard let line = String(data: output, encoding: .utf8), line.last == "\n" else {
            throw PandaError.invalid("无法读取 SSH 登录用户的配置路径。")
        }
        let result = String(line.dropLast())
        guard result.hasPrefix("/"), result.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw PandaError.invalid("SSH 返回的配置路径无效。")
        }
        return result
    }

    @discardableResult
    private func run(_ destination: String, script: String, arguments: [String], input: Data? = nil) throws -> Data {
        try Self.validate(destination)
        func quote(_ argument: String) -> String { "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command = "sh -c " + ([script, "nanopanda"] + arguments).map(quote).joined(separator: " ")
        return try runSSH(destination, command, input)
    }

    private static func validate(_ destination: String) throws {
        let parts = destination.split(separator: "@", omittingEmptySubsequences: false)
        let hostCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-:[]%")
        let userCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")
        guard parts.count <= 2, !destination.hasPrefix("-"),
              let host = parts.last, !host.isEmpty, !host.hasPrefix("-"),
              host.unicodeScalars.allSatisfy(hostCharacters.contains),
              parts.count == 1 || (!parts[0].isEmpty && parts[0].unicodeScalars.allSatisfy(userCharacters.contains)) else {
            throw PandaError.invalid("请输入 SSH 配置别名、主机名或 user@host。")
        }
    }

    static func sshArguments(_ destination: String, command: String) -> [String] {
        [
            "-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
            "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
            "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no", "-o", "ForwardX11=no",
            "-o", "PermitLocalCommand=no", "-o", "ControlPath=none", "-o", "RemoteCommand=none",
            "--", destination, command
        ]
    }
}

private extension SystemEnvironmentFileAccess {
    static let pathFunctions = #"""
    fail() { printf '%s\n' "$*" >&2; exit 1; }
    stale() { printf '%s\n' '配置已更改，请重新预览。' >&2; exit 44; }
    canonical_dir() (
        directory=$1
        case "$directory" in
            '') printf '/\n'; return ;;
            /) printf '/\n'; return ;;
        esac
        if [ -d "$directory" ]; then
            CDPATH= cd -P "$directory" && pwd -P
            return
        fi
        [ ! -e "$directory" ] && [ ! -L "$directory" ] || fail '配置的上级路径不是目录。'
        parent=$(canonical_dir "${directory%/*}") || exit 1
        case "${directory##*/}" in
            .|'') printf '%s\n' "$parent" ;;
            ..) ancestor=${parent%/*}; printf '%s\n' "${ancestor:-/}" ;;
            *) printf '%s/%s\n' "${parent%/}" "${directory##*/}" ;;
        esac
    )
    canonical_file() (
        case "$1" in
            /*/..|/..|*/.|/|*/) fail '工具配置路径无效。' ;;
        esac
        parent=$(canonical_dir "${1%/*}") || exit 1
        file="${parent%/}/${1##*/}"
        [ ! -L "$file" ] || fail '配置文件不能是符号链接，请填写实际路径。'
        printf '%s\n' "$file"
    )
    file_mode() {
        stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
    }
    """#

    static let resolveScript = pathFunctions + "\n" + #"""
    case "$HOME" in /*) ;; *) fail 'SSH 登录用户的家目录无效。' ;; esac
    file=$1
    if [ -z "$file" ]; then
        file="$HOME/$3"
        case "$2" in
            codex)
                case "${CODEX_HOME:-}" in /*) file="$CODEX_HOME/config.toml" ;; esac
                ;;
            openCode)
                case "${XDG_CONFIG_HOME:-}" in
                    /*) config="$XDG_CONFIG_HOME/opencode" ;;
                    *) config="$HOME/.config/opencode" ;;
                esac
                file="$config/opencode.json"
                if [ -e "$config/opencode.jsonc" ]; then file="$config/opencode.jsonc"; fi
                case "${OPENCODE_CONFIG:-}" in /*) file="$OPENCODE_CONFIG" ;; esac
                ;;
            claudeDesktop)
                [ "$(uname -s)" = Darwin ] || fail '请为远程 Claude Desktop 指定配置路径。'
                ;;
        esac
    fi
    case "$file" in
        /*) ;;
        '~/'*) file="$HOME/${file#??}" ;;
        *) file="$HOME/$file" ;;
    esac
    canonical_file "$file"
    """#

    static let readScript = pathFunctions + "\n" + #"""
    [ "$(canonical_file "$1")" = "$1" ] || stale
    if [ -f "$1" ]; then
        mode=$(file_mode "$1") || fail '无法读取配置文件权限。'
        printf '%s\n' "$mode"
        cat "$1"
    elif [ ! -e "$1" ]; then
        printf 'missing\n'
    else
        fail '目标路径不是普通文件。'
    fi
    """#

    static let replaceScript = pathFunctions + "\n" + #"""
    umask 077
    [ "$(canonical_file "$1")" = "$1" ] || stale
    parent=${1%/*}
    parent=${parent:-/}
    file="./${1##*/}"
    digest() {
        if command -v sha256sum >/dev/null 2>&1; then
            result=$(sha256sum < "$1") || return 1
        else
            result=$(shasum -a 256 < "$1") || return 1
        fi
        printf '%s\n' "${result%% *}"
    }
    matches() {
        [ ! -L "$file" ] || return 1
        if [ -z "$2" ]; then
            [ ! -e "$file" ]
        else
            [ -f "$file" ] && [ "$(file_mode "$file")" = "$3" ] && [ "$(digest "$file")" = "$2" ]
        fi
    }
    if [ -z "$4" ] && [ ! -d "$parent" ] && [ -z "$2" ]; then exit 0; fi
    if [ -n "$4" ]; then mkdir -p "$parent" || exit 1; fi
    CDPATH= cd -P "$parent" || exit 1
    [ "$(pwd -P)" = "$parent" ] || stale
    matches "$@" || stale
    if [ -z "$4" ]; then
        rm -f "$file"
    else
        temporary=$(mktemp .nanopanda-XXXXXXXX) || exit 1
        trap 'rm -f "$temporary"' 0
        trap 'exit 1' 1 2 15
        cat > "$temporary" || exit 1
        [ "$(digest "$temporary")" = "$4" ] || fail 'SSH 上传未完成，未替换配置。'
        chmod "$5" "$temporary" || exit 1
        matches "$@" || stale
        mv -f "$temporary" "$file"
    fi
    """#
}

enum EnvironmentCommand {
    static func run(
        executable: String, arguments: [String], input: Data?, environment: [String: String]? = nil
    ) throws -> Data {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nanopanda-ssh-" + UUID().uuidString)
        try LocalFile.privateDirectory(directory)
        defer { try? FileManager.default.removeItem(at: directory) }

        let outputURL = directory.appendingPathComponent("stdout")
        let errorURL = directory.appendingPathComponent("stderr")
        try LocalFile.write(Data(), to: outputURL, permissions: 0o600)
        try LocalFile.write(Data(), to: errorURL, permissions: 0o600)
        let outputHandle = try FileHandle(forWritingTo: outputURL)
        let errorHandle = try FileHandle(forWritingTo: errorURL)
        defer {
            try? outputHandle.close()
            try? errorHandle.close()
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardOutput = outputHandle
        process.standardError = errorHandle
        let inputHandle: FileHandle
        if let input {
            let inputURL = directory.appendingPathComponent("stdin")
            try LocalFile.write(input, to: inputURL, permissions: 0o600)
            inputHandle = try FileHandle(forReadingFrom: inputURL)
        } else {
            inputHandle = FileHandle.nullDevice
        }
        process.standardInput = inputHandle
        defer { if input != nil { try? inputHandle.close() } }
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
        process.waitUntilExit()
        timeout.cancel()

        let status = process.terminationStatus
        guard status == 0 else {
            let diagnostics = (try? String(contentsOf: errorURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if status == 44 { throw PandaError.stale(diagnostics) }
            let message = process.terminationReason == .uncaughtSignal ? "SSH 操作中断。" : "SSH 操作失败（\(status)）。"
            throw PandaError.transaction(diagnostics.isEmpty ? message : "\(message)\n\(diagnostics)")
        }
        return try Data(contentsOf: outputURL)
    }
}
