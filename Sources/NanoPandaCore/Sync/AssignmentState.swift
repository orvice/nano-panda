import Foundation

/// 一个 MCP 条目在某款 Agent 工具中的同步状态。
public enum AssignmentState: Equatable, Sendable {
    /// 未分配给该工具。
    case disabled
    /// 已分配，且工具配置文件与中央配置库一致。
    case synced
    /// 已分配，等待写入工具配置文件。
    case pending
    /// 已分配，但工具配置文件在上次同步后被外部修改。
    case drift
    /// 已分配，但工具配置文件无法读取。
    case unavailable
}

extension SyncPlan {
    /// 按同步计划判断 `server` 在 `tool` 中的状态。
    public func state(of server: MCPServer, in tool: ToolID) -> AssignmentState {
        guard server.enabledTools.contains(tool) else { return .disabled }
        guard let change = tools.first(where: { $0.tool == tool }) else { return .pending }
        if change.error != nil { return .unavailable }
        if change.changedIDs.contains(server.id) { return .pending }
        guard change.configuredIDs.contains(server.id) else { return .pending }
        return change.status == .drift ? .drift : .synced
    }
}
