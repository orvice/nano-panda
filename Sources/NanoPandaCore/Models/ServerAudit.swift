import Foundation

/// 对单个 MCP 条目的一项本地检查结果。
public struct AuditFinding: Identifiable, Equatable, Sendable {
    public enum Severity: Int, Comparable, Sendable {
        case info, warning

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public let id: String
    public let severity: Severity
    public let title: String
    public let detail: String
}

/// 针对一个 MCP 条目的本地安全审计。只检查配置本身，不会启动命令，也不访问网络。
public struct ServerAudit: Equatable, Sendable {
    /// 需要注意的发现，警告在前。
    public let findings: [AuditFinding]
    /// 已通过的检查，用于说明审计覆盖了哪些方面。
    public let passed: [String]

    public var warningCount: Int { findings.filter { $0.severity == .warning }.count }
    public var isClean: Bool { findings.isEmpty }

    /// - Parameter executableExists: 判断启动命令能否被找到。默认视为存在，避免调用方不提供时误报。
    public init(_ server: MCPServer, executableExists: (String) -> Bool = { _ in true }) {
        var findings: [AuditFinding] = []
        var passed: [String] = []

        func flag(_ id: String, _ severity: AuditFinding.Severity, _ title: String, _ detail: String) {
            findings.append(AuditFinding(id: id, severity: severity, title: title, detail: detail))
        }

        let entries: [(key: String, value: String)]
        switch server.transport {
        case let .stdio(command, args, env):
            entries = env.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            let program = command.trimmingCharacters(in: .whitespacesAndNewlines)
            if executableExists(program) {
                passed.append("启动命令「\(program)」可用")
            } else {
                flag("command-missing", .warning, "找不到启动命令",
                     "「\(program)」不在 PATH 或常用安装目录中，Agent 工具可能无法启动此 MCP。")
            }
            if let package = Self.packageSpec(command: program, args: args), !Self.isLocalReference(package) {
                if Self.isPinned(package) {
                    passed.append("包版本已固定")
                } else {
                    flag("unpinned-package", .info, "未固定包版本",
                         "「\(package)」每次启动都会解析最新版本。固定版本（例如 \(package)@1.2.3）可避免上游变更直接影响 Agent。")
                }
            }
            let argumentSecrets = SecretMask.literalSecretArgumentLabels(args)
            if !argumentSecrets.isEmpty {
                flag("argument-secret", .warning, "启动参数中含有凭据",
                     "\(Self.list(argumentSecrets)) 直接写在启动参数里，会出现在配置文件、备份和进程列表中。建议改用环境变量引用。")
            } else if !args.isEmpty {
                passed.append("启动参数中未发现凭据")
            }
        case let .http(url, headers, bearer):
            entries = headers.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            Self.auditRemote(url: url, flag: flag, passed: &passed)
            if let bearer, !bearer.isEmpty { passed.append("Bearer Token 通过环境变量引用") }
        case let .sse(url, headers):
            entries = headers.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            Self.auditRemote(url: url, flag: flag, passed: &passed)
        }

        let literals = entries.filter { SecretMask.isLiteralSecret(key: $0.key, value: $0.value) }.map(\.key)
        let references = entries.filter { SecretMask.isSensitiveKey($0.key) && SecretMask.isReference($0.value) }
        let blanks = entries.filter {
            SecretMask.isSensitiveKey($0.key) && $0.value.trimmingCharacters(in: .whitespaces).isEmpty
        }.map(\.key)

        if !literals.isEmpty {
            let destination = server.enabledTools.isEmpty
                ? "启用工具后会写入对应工具的配置文件"
                : "同步后会写入 \(server.enabledTools.count) 个工具的配置文件"
            flag("plaintext-secret", .warning, "明文凭据",
                 "\(Self.list(literals)) 以明文保存。\(destination)，并出现在写入前备份中。")
        } else if !references.isEmpty {
            passed.append("凭据通过变量引用，未以明文保存")
        } else {
            passed.append("未发现明文凭据")
        }
        if !blanks.isEmpty {
            flag("blank-secret", .info, "凭据未填写", "\(Self.list(blanks)) 的值为空，对应服务可能无法完成认证。")
        }

        let compatibility = ToolID.allCases.filter { server.enabledTools.contains($0) }.flatMap { tool in
            AgentAdapter(tool).warnings(for: server).map { (tool, $0) }
        }
        for (index, item) in compatibility.enumerated() {
            flag("compatibility-\(item.0.rawValue)-\(index)", .warning, "\(item.0.title) 兼容性", item.1)
        }
        if compatibility.isEmpty && !server.enabledTools.isEmpty {
            passed.append("已启用的工具均支持此传输配置")
        }

        self.findings = findings.enumerated().sorted { lhs, rhs in
            if lhs.element.severity != rhs.element.severity { return lhs.element.severity > rhs.element.severity }
            return lhs.offset < rhs.offset
        }.map(\.element)
        self.passed = passed
    }

    private static func auditRemote(
        url: String,
        flag: (String, AuditFinding.Severity, String, String) -> Void,
        passed: inout [String]
    ) {
        guard let components = URLComponents(string: url), let scheme = components.scheme?.lowercased() else { return }
        let host = components.host?.lowercased() ?? ""
        if scheme == "https" {
            passed.append("使用 HTTPS 加密传输")
        } else if scheme == "http" {
            if isLoopback(host) {
                passed.append("使用本机回环地址，流量不经过网络")
            } else {
                flag("insecure-transport", .warning, "未加密传输",
                     "「\(host)」使用 HTTP，请求头和响应会以明文经过网络。建议改用 HTTPS。")
            }
        }
        let leaksInQuery = (components.queryItems ?? []).contains { item in
            guard let value = item.value, !value.isEmpty else { return false }
            return SecretMask.isSensitiveKey(item.name) && !SecretMask.isReference(value)
        }
        if SecretMask.urlHasPassword(url) || leaksInQuery {
            flag("url-credential", .warning, "URL 中含有凭据",
                 "凭据出现在 URL 中，容易被日志和浏览历史记录。建议改用请求头传递。")
        }
    }

    private static func isLoopback(_ host: String) -> Bool {
        // Foundation 对 IPv6 主机名保留方括号，例如 `[::1]`。
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return bare == "localhost" || bare == "127.0.0.1" || bare == "::1" || bare.hasSuffix(".localhost")
    }

    /// 包运行器（npx、uvx、pnpm dlx 等）启动的包规格，其他命令返回 nil。
    static func packageSpec(command: String, args: [String]) -> String? {
        let runner = URL(fileURLWithPath: command).lastPathComponent
        let rest: [String]
        switch runner {
        case "npx", "bunx", "uvx":
            rest = args
        case "pnpm", "yarn", "npm":
            guard let first = args.first, ["dlx", "exec"].contains(first) else { return nil }
            rest = Array(args.dropFirst())
        case "pipx":
            guard args.first == "run" else { return nil }
            rest = Array(args.dropFirst())
        default:
            return nil
        }
        return rest.first { !$0.hasPrefix("-") }
    }

    /// 本地路径、Git 引用等无法用版本号判断的规格。
    static func isLocalReference(_ spec: String) -> Bool {
        [".", "/", "~"].contains { spec.hasPrefix($0) }
            || spec.contains("://") || ["git+", "github:", "file:", "link:"].contains { spec.hasPrefix($0) }
    }

    /// 形如 `name@1.2.3` 或 `name==1.2.3` 的规格视为已固定。`@latest`、`@next` 和范围不算。
    static func isPinned(_ spec: String) -> Bool {
        if spec.contains("==") { return true }
        let name = spec.hasPrefix("@") ? String(spec.dropFirst()) : spec
        guard let at = name.lastIndex(of: "@") else { return false }
        return name[name.index(after: at)...].first?.isNumber == true
    }

    private static func list(_ names: [String]) -> String {
        let shown = names.prefix(3).map { "「\($0)」" }.joined(separator: "、")
        return names.count > 3 ? shown + " 等 \(names.count) 项" : shown
    }
}
