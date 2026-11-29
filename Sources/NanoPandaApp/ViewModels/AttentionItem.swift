import Foundation
import NanoPandaCore

/// 需要用户留意的事项，显示在通知弹层和概览页中。
struct AttentionItem: Identifiable {
    enum Tone { case warning, error }

    let id: String
    let tone: Tone
    let title: String
    let detail: String
    var actionTitle: String?
    var action: (() -> Void)?
}

extension AppState {
    /// 从同步计划、暂存修改、云端同步和备份状态汇总出的待处理事项，错误在前。
    var attentionItems: [AttentionItem] {
        var items: [AttentionItem] = []

        for tool in ToolID.workspaceOrder {
            guard let change = plan.tools.first(where: { $0.tool == tool }) else { continue }
            if let error = change.error {
                items.append(AttentionItem(
                    id: "tool-error-\(tool.rawValue)", tone: .error,
                    title: "\(tool.title) 配置无法读取", detail: error,
                    actionTitle: "查看", action: { [self] in inspect(tool) }
                ))
            } else if change.status == .drift {
                items.append(AttentionItem(
                    id: "tool-drift-\(tool.rawValue)", tone: .warning,
                    title: "\(tool.title) 配置被外部修改",
                    detail: "上次同步后文件内容发生了变化。同步预览会列出差异，确认后才会写入。",
                    actionTitle: "同步预览", action: { [self] in preview() }
                ))
            } else if change.hasChanges {
                let count = change.changedIDs.count + change.removedIDs.count
                items.append(AttentionItem(
                    id: "tool-pending-\(tool.rawValue)", tone: .warning,
                    title: "\(tool.title) 有待写入变更",
                    detail: count > 0 ? "涉及 \(count) 个 MCP 条目，确认预览后写入配置文件。" : "确认预览后写入配置文件。",
                    actionTitle: "同步预览", action: { [self] in preview() }
                ))
            }
        }

        if !matrixEdits.isEmpty {
            items.append(AttentionItem(
                id: "staged-assignments", tone: .warning,
                title: "\(matrixEdits.count) 项工具分配修改待确认",
                detail: "在检查器或工具矩阵中修改的分配尚未写入任何配置文件。",
                actionTitle: "同步预览", action: { [self] in preview() }
            ))
        }

        if let conflict = cloud.conflict {
            items.append(AttentionItem(
                id: "cloud-conflict", tone: .warning,
                title: "云端同步有 \(conflict.conflicts.count) 项冲突",
                detail: "本地和云端都修改了同一个 MCP，需要选择保留哪一份。",
                actionTitle: "解决冲突", action: { [self] in presentCloudConflicts() }
            ))
        }
        if let error = cloud.syncError {
            items.append(AttentionItem(
                id: "cloud-error", tone: .error, title: "云端同步失败", detail: error,
                actionTitle: "打开云端同步", action: { [self] in openCloud() }
            ))
        } else if let error = cloud.configurationError, cloud.configuration == nil {
            items.append(AttentionItem(
                id: "cloud-configuration", tone: .error, title: "云端同步配置不可用", detail: error,
                actionTitle: "打开云端同步", action: { [self] in openCloud() }
            ))
        }

        if let issue = backupIssue {
            items.append(AttentionItem(id: "backup-issue", tone: .warning, title: "无法读取备份历史", detail: issue))
        }

        return items.filter { $0.tone == .error } + items.filter { $0.tone == .warning }
    }
}
