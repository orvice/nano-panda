import Foundation

public struct CLIExecutableLookup: Sendable {
    public struct Match: Equatable, Sendable {
        public enum Source: Sendable {
            case path, commonDirectory
        }

        public let url: URL
        public let source: Source
    }

    private let pathDirectories: [URL]
    private let commonDirectories: [URL]

    public init(home: URL, environment: [String: String] = ProcessInfo.processInfo.environment) {
        let systemDirectories = [
            "/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin", "/bin",
            "/usr/local/aws-cli"
        ]
        let userDirectories = [
            ".local/bin", ".bun/bin", ".cargo/bin", ".opencode/bin", "go/bin",
            ".volta/bin", ".npm-global/bin", "Library/pnpm", ".local/share/pnpm",
            "aws-cli"
        ].map { home.appendingPathComponent($0, isDirectory: true) }
        let configuredDirectories = ["PNPM_HOME", "NVM_BIN"].compactMap { environment[$0] }
            .compactMap(Self.absoluteDirectory)
        let toolHomes = ["BUN_INSTALL", "CARGO_HOME", "GOPATH", "VOLTA_HOME", "NPM_CONFIG_PREFIX"]
            .compactMap { environment[$0] }.compactMap(Self.absoluteDirectory)
            .map { $0.appendingPathComponent("bin", isDirectory: true) }

        self.init(
            path: environment["PATH"] ?? "",
            commonDirectories: userDirectories + configuredDirectories + toolHomes
                + systemDirectories.compactMap(Self.absoluteDirectory)
        )
    }

    init(path: String, commonDirectories: [URL]) {
        pathDirectories = Self.unique(path.split(separator: ":").compactMap { Self.absoluteDirectory(String($0)) })
        let onPath = Set(pathDirectories)
        self.commonDirectories = Self.unique(commonDirectories).filter { !onPath.contains($0) }
    }

    public func find(_ command: String) -> Match? {
        findAll(command).first
    }

    func findAll(_ command: String) -> [Match] {
        guard !command.isEmpty, command != ".", command != "..", !command.contains("/"), !command.utf8.contains(0) else {
            return []
        }
        var matches: [Match] = []
        var seen: Set<URL> = []
        for url in executables(named: command, in: pathDirectories) {
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard seen.insert(resolved).inserted else { continue }
            matches.append(Match(url: url, source: .path))
        }
        for url in executables(named: command, in: commonDirectories) {
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard seen.insert(resolved).inserted else { continue }
            matches.append(Match(url: url, source: .commonDirectory))
        }
        return matches
    }

    var appendedPathDirectories: [String] {
        commonDirectories.map(\.path)
    }

    /// 判断 MCP 的启动命令能否被找到。
    ///
    /// 裸命令按 PATH 与常用目录查找；绝对路径和 `~/` 路径直接检查；其他带斜杠的相对路径取决于
    /// Agent 工具启动时的工作目录，无法在这里判断，按存在处理以避免误报。
    public func canLaunch(_ command: String) -> Bool {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, !command.utf8.contains(0) else { return false }
        if command.hasPrefix("/") || command.hasPrefix("~/") {
            let path = (command as NSString).expandingTildeInPath
            let target = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            let values = try? target.resourceValues(forKeys: [.isRegularFileKey])
            return values?.isRegularFile == true && FileManager.default.isExecutableFile(atPath: path)
        }
        if command.contains("/") { return true }
        return find(command) != nil
    }

    private func executables(named command: String, in directories: [URL]) -> [URL] {
        directories.compactMap { directory in
            let candidate = directory.appendingPathComponent(command, isDirectory: false)
            let target = candidate.resolvingSymlinksInPath()
            let values = try? target.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true, FileManager.default.isExecutableFile(atPath: candidate.path) else {
                return nil
            }
            return candidate
        }
    }

    private static func absoluteDirectory(_ path: String) -> URL? {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private static func unique(_ directories: [URL]) -> [URL] {
        var seen: Set<URL> = []
        return directories.map(\.standardizedFileURL).filter { seen.insert($0).inserted }
    }
}
