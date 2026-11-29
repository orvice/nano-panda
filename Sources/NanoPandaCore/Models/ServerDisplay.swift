import Foundation

extension MCPServer {
    /// 展示用的一行启动命令（stdio）或地址（远程）。参数和 URL 中的凭据已遮罩，可以安全地显示在界面上。
    public var displayCommand: String {
        switch transport {
        case let .stdio(command, args, _):
            return ([command] + SecretMask.maskedArguments(args)).map(Self.shellQuoted).joined(separator: " ")
        case let .http(url, _, _), let .sse(url, _):
            return SecretMask.maskedURL(url)
        }
    }

    /// 简短的副标题：npx、uvx 等启动的包规格，其次是命令名；远程服务是主机名。
    public var displaySubtitle: String {
        if case let .stdio(command, args, _) = transport,
           let package = ServerAudit.packageSpec(command: command, args: args) {
            return package
        }
        return displayEndpoint
    }

    /// 命令名（不含目录）或远程服务的主机名。
    public var displayEndpoint: String {
        switch transport {
        case let .stdio(command, _, _):
            return (command as NSString).lastPathComponent
        case let .http(url, _, _), let .sse(url, _):
            return URLComponents(string: url)?.host ?? url
        }
    }

    /// 环境变量（stdio）或请求头（远程），按键名排序。值是原文，展示前需要经过 `SecretMask`。
    public var variables: [(key: String, value: String)] {
        let values: [String: String]
        switch transport {
        case let .stdio(_, _, env): values = env
        case let .http(_, headers, _), let .sse(_, headers): values = headers
        }
        return values.sorted { $0.key < $1.key }.map { (key: $0.key, value: $0.value) }
    }

    /// 仅用于显示的 shell 风格引用：含空格或特殊字符的参数加单引号，方便看清参数边界。
    private static func shellQuoted(_ argument: String) -> String {
        guard !argument.isEmpty else { return "''" }
        let plain = argument.allSatisfy { $0.isLetter || $0.isNumber || "-_./:@=+,%~^$•".contains($0) }
        return plain ? argument : "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
