import Foundation

public enum ToolID: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case claudeCode, codex, antigravity, claudeDesktop, cursor, geminiCLI, openCode, pi
    /// 已停止支持的 Windsurf。仅为让保存在注册表、云端快照和备份归档中的旧数据仍可解码而保留，
    /// 不会出现在 `allCases` 中，因此不会成为导入、预览或应用的目标，其配置文件也不会被读取或改写。
    case windsurf

    /// 当前支持的工具；不含已停止支持的 Windsurf。
    public static let allCases: [ToolID] = [
        .claudeCode, .codex, .antigravity, .claudeDesktop, .cursor, .geminiCLI, .openCode, .pi
    ]

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        case .claudeDesktop: return "Claude Desktop"
        case .cursor: return "Cursor"
        case .windsurf: return "Windsurf"
        case .geminiCLI: return "Gemini CLI"
        case .openCode: return "OpenCode"
        case .pi: return "Pi"
        }
    }

    public var relativePath: String {
        switch self {
        case .claudeCode: return ".claude.json"
        case .codex: return ".codex/config.toml"
        case .antigravity: return ".gemini/config/mcp_config.json"
        case .claudeDesktop: return "Library/Application Support/Claude/claude_desktop_config.json"
        case .cursor: return ".cursor/mcp.json"
        case .windsurf: return ".codeium/windsurf/mcp_config.json"
        case .geminiCLI: return ".gemini/settings.json"
        case .openCode: return ".config/opencode/opencode.json"
        case .pi: return ".pi/agent/mcp.json"
        }
    }
}

public struct ToolAssignment: Hashable {
    public let serverID: String
    public let tool: ToolID

    public init(serverID: String, tool: ToolID) {
        self.serverID = serverID
        self.tool = tool
    }
}

public enum Transport: Codable, Equatable, Sendable {
    case stdio(command: String, args: [String], env: [String: String])
    case http(url: String, headers: [String: String], bearerTokenEnvVar: String?)
    case sse(url: String, headers: [String: String])

    public var isRemote: Bool {
        if case .stdio = self { return false }
        return true
    }

    public func validate() throws {
        switch self {
        case let .stdio(command, _, _):
            guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PandaError.invalid("请输入启动命令。")
            }
        case let .http(url, _, _), let .sse(url, _):
            guard let address = URLComponents(string: url),
                  let scheme = address.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = address.host, !host.isEmpty else {
                throw PandaError.invalid("请输入有效的 HTTP 或 HTTPS URL。")
            }
        }
    }
}

public enum ConfigValue: Codable, Equatable, Sendable {
    case string(String), integer(Int64), number(Double), bool(Bool)
    case array([ConfigValue]), object([String: ConfigValue]), null

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let item = try? value.decode(Bool.self) { self = .bool(item) }
        else if let item = try? value.decode(Int64.self) { self = .integer(item) }
        else if let item = try? value.decode(Double.self) { self = .number(item) }
        else if let item = try? value.decode(String.self) { self = .string(item) }
        else if let item = try? value.decode([ConfigValue].self) { self = .array(item) }
        else { self = .object(try value.decode([String: ConfigValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case let .string(item): try value.encode(item)
        case let .integer(item): try value.encode(item)
        case let .number(item): try value.encode(item)
        case let .bool(item): try value.encode(item)
        case let .array(item): try value.encode(item)
        case let .object(item): try value.encode(item)
        case .null: try value.encodeNil()
        }
    }

    var string: String? {
        if case let .string(value) = self { return value }
        return nil
    }

    var object: [String: ConfigValue]? {
        if case let .object(value) = self { return value }
        return nil
    }

    var strings: [String]? {
        guard case let .array(values) = self else { return nil }
        let strings = values.compactMap(\.string)
        return strings.count == values.count ? strings : nil
    }

    var stringMap: [String: String]? {
        guard let object else { return nil }
        let strings = object.compactMapValues(\.string)
        return strings.count == object.count ? strings : nil
    }
}

public struct ServerOverride: Codable, Equatable, Sendable {
    public var fields: [String: ConfigValue]

    public init(fields: [String: ConfigValue] = [:]) { self.fields = fields }
}

public struct MCPServer: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var transport: Transport
    public var enabledTools: Set<ToolID>
    public var notes: String?
    public var tags: [String]
    public var updatedAt: Date
    public var perToolOverrides: [ToolID: ServerOverride]

    public init(
        id: String, transport: Transport, enabledTools: Set<ToolID> = [],
        notes: String? = nil, tags: [String] = [], updatedAt: Date = Date(),
        perToolOverrides: [ToolID: ServerOverride] = [:]
    ) {
        self.id = id
        self.transport = transport
        self.enabledTools = enabledTools
        self.notes = notes
        self.tags = tags
        self.updatedAt = updatedAt
        self.perToolOverrides = perToolOverrides
    }

    public func validate() throws {
        guard !id.isEmpty, id == id.trimmingCharacters(in: .whitespacesAndNewlines),
              id.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw PandaError.invalid("MCP 名称不能为空，也不能含有控制字符或首尾空白。")
        }
        try transport.validate()
    }
}

public struct SyncReceipt: Codable, Equatable {
    public let path: String
    public let digest: String?
    public let managedIDs: Set<String>
}

public struct MCPProfile: Codable, Equatable, Identifiable, Sendable {
    public static let defaultID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
    static let defaultProfile = MCPProfile(id: defaultID, name: "默认")

    public let id: UUID
    public var name: String
    public var serverIDs: Set<String>

    public init(id: UUID = UUID(), name: String, serverIDs: Set<String> = []) {
        self.id = id
        self.name = name
        self.serverIDs = serverIDs
    }
}

public enum EnvironmentTarget: Codable, Equatable, Sendable {
    case local
    case ssh(String)
}

public struct MCPEnvironment: Codable, Equatable, Identifiable, Sendable {
    public static let localID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2))

    public let id: UUID
    public var name: String
    public var target: EnvironmentTarget
    public var profileID: UUID
    public var enabledTools: Set<ToolID>
    public var customPaths: [ToolID: String]

    public init(
        id: UUID = UUID(), name: String, target: EnvironmentTarget = .local,
        profileID: UUID = MCPProfile.defaultID, enabledTools: Set<ToolID> = [],
        customPaths: [ToolID: String] = [:]
    ) {
        self.id = id
        self.name = name
        self.target = target
        self.profileID = profileID
        self.enabledTools = enabledTools
        self.customPaths = customPaths
    }
}

public struct Registry: Codable, Equatable {
    public var servers: [MCPServer] = []
    public var profiles: [MCPProfile] = [.defaultProfile]
    public var environments: [MCPEnvironment] = [MCPEnvironment(id: MCPEnvironment.localID, name: "本机")]
    public var customPaths: [ToolID: String] = [:]
    public var receipts: [ToolID: SyncReceipt] = [:]
    var cloudRestorationID: UUID?
    private var agentWriteHistory: [ToolID: [Date]]?
    public var agentWrites: [ToolID: [Date]] { agentWriteHistory ?? [:] }
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case servers, profiles, environments, customPaths, receipts, cloudRestorationID, agentWriteHistory
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        servers = try values.decodeIfPresent([MCPServer].self, forKey: .servers) ?? []
        profiles = try values.decodeIfPresent([MCPProfile].self, forKey: .profiles) ?? profiles
        environments = try values.decodeIfPresent([MCPEnvironment].self, forKey: .environments) ?? environments
        customPaths = try values.decodeIfPresent([ToolID: String].self, forKey: .customPaths) ?? [:]
        receipts = try values.decodeIfPresent([ToolID: SyncReceipt].self, forKey: .receipts) ?? [:]
        cloudRestorationID = try values.decodeIfPresent(UUID.self, forKey: .cloudRestorationID)
        agentWriteHistory = try values.decodeIfPresent([ToolID: [Date]].self, forKey: .agentWriteHistory)
    }

    public mutating func upsertServer(_ server: MCPServer, replacing originalID: String? = nil) throws {
        try server.validate()
        if let originalID, originalID != server.id, servers.contains(where: { $0.id == server.id }) {
            throw PandaError.invalid("已有相同名称的 MCP 条目。")
        }
        if let index = servers.firstIndex(where: { $0.id == (originalID ?? server.id) }) {
            servers[index] = server
            if let originalID, originalID != server.id {
                for profileIndex in profiles.indices where profiles[profileIndex].serverIDs.contains(originalID) {
                    profiles[profileIndex].serverIDs.remove(originalID)
                    profiles[profileIndex].serverIDs.insert(server.id)
                }
            }
        } else {
            servers.append(server)
        }
    }

    public mutating func removeServer(id: String) {
        servers.removeAll { $0.id == id }
        for index in profiles.indices { profiles[index].serverIDs.remove(id) }
    }

    public mutating func removeProfile(id: UUID) throws {
        guard !environments.contains(where: { $0.profileID == id }) else {
            throw PandaError.invalid("请先为绑定此 Profile 的环境选择其他 Profile。")
        }
        profiles.removeAll { $0.id == id }
    }

    mutating func recordAgentWrites(_ tools: [ToolID], at date: Date) {
        guard !tools.isEmpty else { return }
        let cutoff = Calendar.current.date(byAdding: .day, value: -14, to: date) ?? date
        var history = agentWrites
        for tool in tools {
            var dates = history[tool, default: []].filter { $0 >= cutoff }
            dates.append(date)
            history[tool] = dates
        }
        agentWriteHistory = history
    }

    public mutating func set(_ assignment: ToolAssignment, enabled: Bool) {
        guard let index = servers.firstIndex(where: { $0.id == assignment.serverID }) else { return }
        if enabled {
            servers[index].enabledTools.insert(assignment.tool)
        } else {
            servers[index].enabledTools.remove(assignment.tool)
        }
        servers[index].updatedAt = Date()
    }
}

public enum PandaError: LocalizedError {
    case invalid(String)
    case stale(String)
    case transaction(String)

    public var errorDescription: String? {
        switch self {
        case let .invalid(message), let .stale(message), let .transaction(message): return message
        }
    }
}
