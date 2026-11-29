import Foundation

/// 凭据的识别与遮罩。规则只依据键名和常见令牌前缀，不访问网络，也不会修改任何配置。
public enum SecretMask {
    public static let bullets = String(repeating: "•", count: 8)

    private static let knownPrefixes = [
        "github_pat_", "sk-ant-", "sk-proj-", "glpat-", "xoxb-", "xoxp-", "xapp-",
        "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "npm_", "AKIA", "AIza", "sk-"
    ].sorted { $0.count > $1.count }

    private static let sensitiveKeyFragments = [
        "token", "secret", "password", "passwd", "apikey", "api_key", "api-key",
        "accesskey", "access_key", "access-key", "privatekey", "private_key", "private-key",
        "credential", "authorization", "cookie", "bearer"
    ]

    /// 键名是否表明其值是凭据，例如 `GITHUB_TOKEN` 或 `Authorization`。
    public static func isSensitiveKey(_ key: String) -> Bool {
        let lowered = key.lowercased()
        return sensitiveKeyFragments.contains { lowered.contains($0) }
    }

    /// 值是否带有常见服务的令牌前缀。
    public static func looksLikeToken(_ value: String) -> Bool {
        knownPrefixes.contains { value.hasPrefix($0) && value.count > $0.count + 8 }
    }

    /// 值是否是对环境变量的引用（`$NAME`、`${NAME}`、`${env:NAME}`、`{env:NAME}`），而不是明文。
    public static func isReference(_ value: String) -> Bool {
        var text = value.trimmingCharacters(in: .whitespaces)
        for scheme in ["Bearer ", "Basic ", "Token "] where text.hasPrefix(scheme) {
            text.removeFirst(scheme.count)
        }
        if text.hasPrefix("${"), text.hasSuffix("}") { return text.count > 3 }
        if text.hasPrefix("{env:"), text.hasSuffix("}") { return text.count > 6 }
        guard text.hasPrefix("$"), text.count > 1 else { return false }
        return text.dropFirst().allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// 值是否以明文形式含有凭据：键名可疑、带令牌前缀，或是带密码的 URL，并且不是变量引用。
    public static func isLiteralSecret(key: String, value: String) -> Bool {
        guard !value.trimmingCharacters(in: .whitespaces).isEmpty, !isReference(value) else { return false }
        return isSensitiveKey(key) || looksLikeToken(value) || urlHasPassword(value)
    }

    /// 遮罩后的值。保留已知令牌前缀和末四位，便于辨认，但不暴露长度。
    public static func masked(_ value: String) -> String {
        guard !value.isEmpty, !isReference(value) else { return value }
        guard value.count >= 16 else { return bullets }
        let prefix = knownPrefixes.first { value.hasPrefix($0) } ?? ""
        return prefix + bullets + String(value.suffix(4))
    }

    /// 遮罩 URL 中的密码和敏感查询参数。直接替换原文，避免重新序列化后把圆点转成百分号编码。
    /// 无法解析时原样返回。
    public static func maskedURL(_ value: String) -> String {
        guard let components = URLComponents(string: value) else { return value }
        var result = value
        if urlHasPassword(value), let password = components.percentEncodedPassword,
           let range = result.range(of: ":" + password + "@") {
            result.replaceSubrange(range, with: ":" + bullets + "@")
        }
        let queryEnd = result.firstIndex(of: "#") ?? result.endIndex
        guard let separator = result[..<queryEnd].firstIndex(of: "?") else { return result }
        let query = result.index(after: separator)..<queryEnd
        let items = result[query].split(separator: "&", omittingEmptySubsequences: false).map { item in
            guard let equals = item.firstIndex(of: "=") else { return String(item) }
            let name = String(item[..<equals])
            let content = String(item[item.index(after: equals)...])
            guard isSensitiveQueryValue(name: name.removingPercentEncoding ?? name,
                                        value: content.removingPercentEncoding ?? content)
            else { return String(item) }
            return name + "=" + bullets
        }
        result.replaceSubrange(query, with: items.joined(separator: "&"))
        return result
    }

    static func isSensitiveQueryValue(name: String, value: String?) -> Bool {
        guard let value else { return false }
        return !value.isEmpty && isSensitiveKey(name) && !isReference(value)
    }

    static func urlHasPassword(_ value: String) -> Bool {
        guard value.contains("://"), let password = URLComponents(string: value)?.password else { return false }
        return !password.isEmpty && !isReference(password)
    }

    // MARK: 命令行参数

    /// 遮罩命令行参数中的凭据：`--token=abc`、紧跟在 `--api-key` 之后的值、`Authorization: Bearer …` 形式的头、
    /// 带令牌前缀的参数和带密码的 URL。其余参数原样保留。
    public static func maskedArguments(_ args: [String]) -> [String] {
        scanArguments(args).masked
    }

    /// 明文含有凭据的参数的名称（选项名、头名称或位置），供审计使用。
    static func literalSecretArgumentLabels(_ args: [String]) -> [String] {
        scanArguments(args).labels
    }

    private static func scanArguments(_ args: [String]) -> (masked: [String], labels: [String]) {
        var masked: [String] = []
        var labels: [String] = []
        // 上一个参数是敏感选项（例如 `--token`）且没有自带值，下一个参数就是它的值。
        var pendingFlag: String?
        for (index, argument) in args.enumerated() {
            var output = argument
            var nextFlag: String?
            if let flag = pendingFlag, !argument.hasPrefix("-") {
                if isSecretArgument(name: flag, value: argument) {
                    output = maskedPreservingScheme(argument)
                    labels.append(flag)
                }
            } else if argument.hasPrefix("-") {
                if let equals = argument.firstIndex(of: "=") {
                    let name = String(argument[..<equals])
                    let value = String(argument[argument.index(after: equals)...])
                    if let header = maskedHeader(value) {
                        output = name + "=" + header.text
                        labels.append(header.name)
                    } else if isSecretArgument(name: name, value: value) {
                        output = name + "=" + maskedPreservingScheme(value)
                        labels.append(name)
                    } else if let url = maskedURLArgument(value) {
                        output = name + "=" + url
                        labels.append(name)
                    }
                } else if isSensitiveKey(argument) {
                    nextFlag = argument
                }
            } else if let url = maskedURLArgument(argument) {
                output = url
                labels.append("第 \(index + 1) 个参数")
            } else if looksLikeToken(argument) {
                output = maskedPreservingScheme(argument)
                labels.append("第 \(index + 1) 个参数")
            } else if let header = maskedHeader(argument) {
                output = header.text
                labels.append(header.name)
            }
            masked.append(output)
            pendingFlag = nextFlag
        }
        return (masked, labels)
    }

    private static func isSecretArgument(name: String, value: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !isReference(text) else { return false }
        if ["--max-tokens", "--min-tokens", "--max-output-tokens"].contains(name.lowercased()), Int(text) != nil {
            return false
        }
        return isSensitiveKey(name) || looksLikeToken(text)
    }

    private static func maskedHeader(_ argument: String) -> (text: String, name: String)? {
        guard let (head, name, value) = headerParts(argument), isSensitiveKey(name),
              isSecretArgument(name: name, value: value) else { return nil }
        return (head + maskedPreservingScheme(value), name)
    }

    private static func maskedURLArgument(_ argument: String) -> String? {
        guard argument.contains("://") else { return nil }
        let text = maskedURL(argument)
        return text == argument ? nil : text
    }

    /// 保留 `Bearer `、`Basic `、`Token ` 前缀，只遮罩其后的凭据。
    private static func maskedPreservingScheme(_ value: String) -> String {
        for scheme in ["Bearer ", "Basic ", "Token "] where value.hasPrefix(scheme) {
            return scheme + masked(String(value.dropFirst(scheme.count)))
        }
        return masked(value)
    }

    /// 把 `Name: value` 或 `NAME=value` 拆成（含分隔符的前半部分、名称、值）。名称必须像标识符，避免误拆普通文本。
    private static func headerParts(_ argument: String) -> (head: String, name: String, value: String)? {
        guard let separator = argument.firstIndex(where: { $0 == ":" || $0 == "=" }) else { return nil }
        let name = argument[..<separator].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.count <= 48,
              name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        var valueStart = argument.index(after: separator)
        while valueStart < argument.endIndex, argument[valueStart] == " " { valueStart = argument.index(after: valueStart) }
        return (String(argument[..<valueStart]), name, String(argument[valueStart...]))
    }
}

extension MCPServer {
    /// 遮罩后的副本，用于展示：环境变量、请求头和 URL 中的凭据只保留可辨认的前后缀。
    public func masked() -> MCPServer {
        var copy = self
        switch transport {
        case let .stdio(command, args, env):
            copy.transport = .stdio(
                command: command, args: SecretMask.maskedArguments(args), env: env.mapValues(SecretMask.masked)
            )
        case let .http(url, headers, bearer):
            copy.transport = .http(
                url: SecretMask.maskedURL(url), headers: headers.mapValues(SecretMask.masked), bearerTokenEnvVar: bearer
            )
        case let .sse(url, headers):
            copy.transport = .sse(url: SecretMask.maskedURL(url), headers: headers.mapValues(SecretMask.masked))
        }
        copy.perToolOverrides = perToolOverrides.mapValues { override in
            ServerOverride(fields: override.fields.reduce(into: [:]) { result, field in
                result[field.key] = Self.maskedField(field.value, key: field.key)
            })
        }
        return copy
    }

    private static func maskedField(_ value: ConfigValue, key: String) -> ConfigValue {
        switch value {
        case let .string(text):
            return SecretMask.isSensitiveKey(key) ? .string(SecretMask.masked(text)) : .string(text)
        case let .object(fields):
            return .object(fields.reduce(into: [:]) { $0[$1.key] = maskedField($1.value, key: $1.key) })
        case let .array(items):
            return .array(items.map { maskedField($0, key: key) })
        case .integer, .number, .bool, .null:
            return value
        }
    }
}
