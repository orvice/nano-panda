import Foundation
import NanoPandaCore

/// 一个 MCP 条目在全部 Agent 工具中的状态汇总，侧栏、拓扑图、检查器和概览页共用。
struct ServerOverview {
    struct ToolEntry: Identifiable, Equatable {
        let tool: ToolID
        let state: AssignmentState
        let isEnabled: Bool
        var id: ToolID { tool }
    }

    enum Health: Equatable {
        /// 尚未分配给任何工具。
        case idle
        case synced
        /// 有工具在等待写入或配置被外部修改。
        case pending
        /// 有工具的配置文件无法读取。
        case error
    }

    let server: MCPServer
    let entries: [ToolEntry]

    func count(_ state: AssignmentState) -> Int { entries.filter { $0.state == state }.count }
    func tools(in state: AssignmentState) -> [ToolID] { entries.filter { $0.state == state }.map(\.tool) }

    var assignedCount: Int { entries.filter(\.isEnabled).count }
    var waitingCount: Int { count(.pending) + count(.drift) }

    /// 已分配的工具占全部工具的比例。
    var coverage: Double { entries.isEmpty ? 0 : Double(assignedCount) / Double(entries.count) }

    var health: Health {
        if count(.unavailable) > 0 { return .error }
        if waitingCount > 0 { return .pending }
        if assignedCount == 0 { return .idle }
        return .synced
    }

    /// 按状态分组的工具，顺序固定为：已同步、待写入、外部修改、无法读取、未启用。空组被省略。
    var groups: [Group] {
        let order: [AssignmentState] = [.synced, .pending, .drift, .unavailable, .disabled]
        return order.compactMap { state in
            let tools = tools(in: state)
            return tools.isEmpty ? nil : Group(state: state, tools: tools)
        }
    }

    struct Group: Identifiable, Equatable {
        let state: AssignmentState
        let tools: [ToolID]
        var id: AssignmentState { state }

        /// 一行内放得下的工具名：两个以内全部列出，更多时折叠。
        var title: String {
            let names = tools.map(\.title)
            switch names.count {
            case 0: return ""
            case 1: return names[0]
            case 2: return names[0] + " & " + names[1]
            default: return names[0] + "、" + names[1] + " 等 \(names.count) 个"
            }
        }

        /// 这一组涉及的配置格式，例如 `TOML / JSON`。
        var formats: String {
            var seen: [String] = []
            for tool in tools where !seen.contains(tool.formatLabel) { seen.append(tool.formatLabel) }
            return seen.joined(separator: " / ")
        }
    }
}

extension AssignmentState {
    var label: String {
        switch self {
        case .disabled: return "未启用"
        case .synced: return "已同步"
        case .pending: return "待写入"
        case .drift: return "外部有修改"
        case .unavailable: return "无法读取"
        }
    }
}
