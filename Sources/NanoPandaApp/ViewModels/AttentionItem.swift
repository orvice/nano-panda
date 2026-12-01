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
    var attentionItems: [AttentionItem] {
        var items: [AttentionItem] = []

        for environment in registry.environments {
            if profile(for: environment) == nil {
                items.append(AttentionItem(
                    id: "profile-\(environment.id)", tone: .warning,
                    title: "\(environment.name) 需要重新绑定 Profile", detail: "绑定的 Profile 已删除。",
                    actionTitle: "打开环境", action: { [self] in
                        selectedEnvironmentID = environment.id
                        destination = .environments
                    }
                ))
            }
            if hasUnknownWrites(in: environment) {
                items.append(AttentionItem(
                    id: "unknown-\(environment.id)", tone: .error,
                    title: "\(environment.name) 的写入状态未知", detail: "重新连接并核对工具文件。",
                    actionTitle: "核对状态", action: { [self] in showEnvironmentReconciliation(environment) }
                ))
            }
        }

        if let conflict = cloud.conflict {
            items.append(AttentionItem(
                id: "cloud-conflict", tone: .warning,
                title: "云端同步有 \(conflict.conflicts.count) 项冲突",
                detail: "本地和云端都修改了相同的 MCP 或 Profile，需要选择保留的版本。",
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
