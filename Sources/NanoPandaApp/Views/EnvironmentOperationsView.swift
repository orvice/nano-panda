import NanoPandaCore
import SwiftUI

struct EnvironmentPreviewSheet: View {
    let state: AppState
    let environment: MCPEnvironment
    @State private var plan: EnvironmentSyncPlan?
    @State private var selectedTool: ToolID?
    @State private var confirmed: Set<EnvironmentConflict> = []
    @State private var previewed: Set<EnvironmentConflict> = []
    @State private var result: EnvironmentSyncResult?
    @State private var error: String?
    @State private var busy = false

    private var change: EnvironmentToolChange? {
        plan?.tools.first { $0.tool == selectedTool } ?? plan?.tools.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.md) {
            EnvironmentOperationHeader(title: "预览并应用", environment: environment, profile: plan?.profile ?? state.profile(for: environment))
            if let result {
                ScrollView { EnvironmentResultsList(result: result) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let plan, let change {
                HStack(alignment: .top, spacing: Gap.md) {
                    toolList(plan)
                    VStack(alignment: .leading, spacing: Gap.sm) {
                        Text(change.path).font(WorkspaceStyle.mono).textSelection(.enabled)
                        if let error = change.error { EnvironmentOperationError(message: error) }
                        if !change.removedIDs.isEmpty {
                            Text("将移除 " + change.removedIDs.joined(separator: "、"))
                                .foregroundStyle(WorkspaceStyle.amberInk)
                        }
                        if !change.conflicts.isEmpty {
                            conflictChoices(change.conflicts)
                        }
                        ForEach(Array(change.warnings.enumerated()), id: \.offset) { _, warning in
                            Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(WorkspaceStyle.amberInk)
                        }
                        DiffView(diff: change.diff)
                            .clipShape(RoundedRectangle(cornerRadius: Corner.base))
                            .overlay { RoundedRectangle(cornerRadius: Corner.base).strokeBorder(WorkspaceStyle.border) }
                    }
                }
            } else if busy {
                ProgressView("正在读取环境配置…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("暂无文件预览", systemImage: "doc.text.magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let error { EnvironmentOperationError(message: error) }
            footer
        }
        .padding(Gap.xl)
        .frame(width: 920, height: 640)
        .interactiveDismissDisabled(busy)
        .task { await load(refresh: true) }
    }

    private func toolList(_ plan: EnvironmentSyncPlan) -> some View {
        ScrollView {
            VStack(spacing: Gap.xs) {
                ForEach(plan.tools) { change in
                    WorkspaceSelectionRow(
                        title: change.tool.title, detail: change.status.rawValue,
                        symbol: change.conflicts.isEmpty ? "doc.text" : "exclamationmark.triangle",
                        selected: self.change?.tool == change.tool
                    ) { selectedTool = change.tool }
                }
            }
        }
        .workspaceCard(padding: Gap.sm)
        .frame(width: 190)
    }

    private func conflictChoices(_ conflicts: [EnvironmentConflict]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Gap.xs) {
                ForEach(conflicts) { conflict in
                    Toggle(isOn: Binding(
                        get: { confirmed.contains(conflict) },
                        set: { if $0 { confirmed.insert(conflict) } else { confirmed.remove(conflict) } }
                    )) {
                        Text((conflict.kind == .overwrite ? "覆盖现有配置" : "移除外部修改过的条目") + " · " + conflict.serverID)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: min(116, CGFloat(conflicts.count) * 25 + 2))
        .disabled(busy)
    }

    private var footer: some View {
        HStack(spacing: Gap.sm) {
            if busy { ProgressView().controlSize(.small) }
            if result == nil {
                Text(confirmed != previewed ? "冲突选择已变更。请更新预览。" : "\(plan?.changeCount ?? 0) 个文件有变更")
                    .foregroundStyle(WorkspaceStyle.muted)
            }
            Spacer()
            Button(result == nil ? "关闭" : "完成") { state.sheet = nil }
                .buttonStyle(WorkspaceButton()).keyboardShortcut(.cancelAction).disabled(busy)
            if result?.tools.contains(where: { $0.status == .unknown }) == true ||
                plan?.tools.contains(where: \.requiresReconciliation) == true {
                Button("重新连接并核对", systemImage: "arrow.clockwise") {
                    state.showEnvironmentReconciliation(environment)
                }
                .buttonStyle(WorkspaceButton(kind: .primary))
                .disabled(busy)
            } else if result == nil {
                Button(confirmed == previewed ? "重新预览" : "更新预览") {
                    Task { await load(refresh: confirmed == previewed) }
                }
                .buttonStyle(WorkspaceButton()).disabled(busy)
                Button("备份并应用") { Task { await apply() } }
                    .buttonStyle(WorkspaceButton(kind: .primary))
                    .disabled(busy || confirmed != previewed || plan?.canApply != true)
            }
        }
    }

    private func load(refresh: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        let engine = state.engine
        let registry = state.registry
        let environmentID = environment.id
        let choices = refresh ? [] : confirmed
        do {
            let updated = try await Task.detached(priority: .userInitiated) {
                try engine.preview(registry, environmentID: environmentID, confirmedConflicts: choices)
            }.value
            let currentChoices = choices.intersection(updated.tools.flatMap(\.conflicts))
            plan = updated
            confirmed = currentChoices
            previewed = currentChoices
            if currentChoices != choices {
                error = "目标文件或所选 Profile 已变化。请重新核对冲突。"
            }
            if selectedTool == nil {
                selectedTool = (updated.tools.first { $0.hasChanges || !$0.conflicts.isEmpty || $0.error != nil } ??
                                updated.tools.first)?.tool
            }
        } catch {
            plan = nil
            self.error = error.localizedDescription
        }
    }

    private func apply() async {
        guard !busy, let plan, plan.canApply, confirmed == previewed else { return }
        busy = true
        defer { busy = false }
        let engine = state.engine
        do {
            let applied = try await Task.detached(priority: .userInitiated) { try engine.apply(plan) }.value
            result = applied
            state.record(applied, for: environment)
        } catch {
            self.plan = nil
            confirmed = []
            previewed = []
            self.error = error.localizedDescription
        }
    }
}

struct EnvironmentHistoryView: View {
    let state: AppState
    let environment: MCPEnvironment
    @State private var snapshots: [BackupSnapshot] = []
    @State private var backupError: String?

    private var result: EnvironmentSyncResult? { state.environmentResults[environment.id] }

    var body: some View {
        if let result {
            VStack(alignment: .leading, spacing: Gap.md) {
                CardHeader(symbol: "list.bullet.clipboard", title: "最近一次操作") {
                    if state.hasUnknownWrites(in: environment) {
                        Button("重新连接并核对", action: { state.showEnvironmentReconciliation(environment) })
                            .buttonStyle(WorkspaceButton())
                    }
                }
                EnvironmentResultsList(result: result)
            }
            .workspaceCard()
        }
        VStack(alignment: .leading, spacing: Gap.md) {
            CardHeader(symbol: "clock.arrow.circlepath", title: "环境备份") {
                if result == nil || !state.hasUnknownWrites(in: environment) {
                    Button(state.hasUnknownWrites(in: environment) ? "重新连接并核对" : "核对写入状态") {
                        state.showEnvironmentReconciliation(environment)
                    }
                        .buttonStyle(WorkspaceButton()).disabled(!state.canEdit)
                }
            }
            if let backupError {
                EnvironmentOperationError(message: backupError)
            } else if snapshots.isEmpty {
                Text("此环境尚无备份。").foregroundStyle(WorkspaceStyle.muted)
            }
            ForEach(snapshots) { snapshot in
                HStack(spacing: Gap.md) {
                    VStack(alignment: .leading, spacing: Gap.xs) {
                        Text(snapshot.tool.title + " · " + snapshot.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(WorkspaceStyle.label)
                        Text(snapshot.originalPath).font(WorkspaceStyle.mono).foregroundStyle(WorkspaceStyle.muted)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    Spacer()
                    Button("预览恢复") { state.showEnvironmentRestore(snapshot, in: environment) }
                        .buttonStyle(WorkspaceButton())
                        .disabled(!state.canEdit || snapshot.target != environment.target || state.hasUnknownWrites(in: environment))
                }
                if snapshot.id != snapshots.last?.id { Divider() }
            }
        }
        .workspaceCard()
        .task(id: state.environmentHistoryRevision) {
            do {
                snapshots = try state.engine.backups(environmentID: environment.id)
                backupError = nil
            } catch { backupError = error.localizedDescription }
        }
    }
}

struct EnvironmentRestoreSheet: View {
    let state: AppState
    let environment: MCPEnvironment
    let snapshot: BackupSnapshot
    @State private var plan: EnvironmentRestorePlan?
    @State private var result: EnvironmentSyncResult?
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.md) {
            EnvironmentOperationHeader(title: "预览备份恢复", environment: environment, profile: nil)
            Text("\(snapshot.tool.title) · \(snapshot.originalPath)").font(WorkspaceStyle.mono).textSelection(.enabled)
            Text(snapshot.existed ? "恢复至 " + snapshot.createdAt.formatted() : "此备份记录原文件不存在，恢复会移除该文件。")
                .foregroundStyle(snapshot.existed ? WorkspaceStyle.muted : WorkspaceStyle.amberInk)
            if let result {
                ScrollView { EnvironmentResultsList(result: result) }
            } else if let plan {
                DiffView(diff: plan.diff)
            } else if busy {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
            if let error { EnvironmentOperationError(message: error) }
            HStack(spacing: Gap.sm) {
                Spacer()
                Button(result == nil ? "关闭" : "完成") { state.sheet = nil }
                    .buttonStyle(WorkspaceButton()).keyboardShortcut(.cancelAction).disabled(busy)
                if let result, result.tools.contains(where: { $0.status == .unknown }) {
                    Button("重新连接并核对") { state.showEnvironmentReconciliation(environment) }
                        .buttonStyle(WorkspaceButton(kind: .primary))
                } else if result == nil {
                    if plan == nil {
                        Button("重新预览") { Task { await load() } }
                            .buttonStyle(WorkspaceButton()).disabled(busy)
                    }
                    Button("确认恢复") { Task { await restore() } }
                        .buttonStyle(WorkspaceButton(kind: .danger))
                        .disabled(busy || plan?.hasChanges != true)
                }
            }
        }
        .padding(Gap.xl).frame(width: 820, height: 600)
        .interactiveDismissDisabled(busy)
        .task { await load() }
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        let engine = state.engine
        do {
            plan = try await Task.detached(priority: .userInitiated) {
                try engine.previewRestore(snapshot, environmentID: environment.id)
            }.value
        } catch { self.error = error.localizedDescription }
    }

    private func restore() async {
        guard !busy, let plan, plan.hasChanges else { return }
        busy = true
        defer { busy = false }
        let engine = state.engine
        do {
            let restored = try await Task.detached(priority: .userInitiated) { try engine.restore(plan) }.value
            result = restored
            state.record(restored, for: environment)
        } catch {
            self.plan = nil
            self.error = error.localizedDescription
        }
    }
}

struct EnvironmentResultsList: View {
    let result: EnvironmentSyncResult

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.md) {
            if let error = result.error { EnvironmentOperationError(message: error) }
            ForEach(result.tools) { tool in
                VStack(alignment: .leading, spacing: Gap.xs) {
                    HStack {
                        Text(tool.tool.title).font(WorkspaceStyle.label)
                        Spacer()
                        Label(tool.status.workspaceTitle, systemImage: tool.status.workspaceSymbol)
                            .foregroundStyle(tool.status.workspaceTint)
                    }
                    Text(tool.path).font(WorkspaceStyle.mono).foregroundStyle(WorkspaceStyle.muted).textSelection(.enabled)
                    if let error = tool.error { Text(error).font(WorkspaceStyle.small).textSelection(.enabled) }
                }
                .workspaceCard(padding: Gap.md)
            }
        }
        .padding(1)
    }
}

private extension EnvironmentToolStatus {
    var workspaceTitle: String {
        switch self {
        case .unchanged: return "无变更"
        case .applied: return "写入成功"
        case .failed: return "失败"
        case .rolledBack: return "已回滚"
        case .notAttempted: return "未尝试"
        case .unknown: return "状态未知"
        }
    }

    var workspaceSymbol: String {
        switch self {
        case .unchanged, .notAttempted: return "minus.circle"
        case .applied: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        case .rolledBack: return "arrow.uturn.backward.circle"
        case .unknown: return "questionmark.circle"
        }
    }

    var workspaceTint: Color {
        switch self {
        case .applied: return WorkspaceStyle.greenInk
        case .failed: return WorkspaceStyle.red
        case .rolledBack, .unknown: return WorkspaceStyle.amberInk
        default: return WorkspaceStyle.muted
        }
    }
}

struct EnvironmentReconciliationSheet: View {
    let state: AppState
    let environment: MCPEnvironment
    @State private var result: EnvironmentSyncResult?
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.md) {
            EnvironmentOperationHeader(title: "核对写入状态", environment: environment, profile: nil)
            if busy {
                ProgressView("正在核对目标文件…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let result {
                if result.tools.isEmpty {
                    ContentUnavailableView("没有待核对的文件", systemImage: "checkmark.circle")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView { EnvironmentResultsList(result: result) }
                }
            } else {
                Spacer()
            }
            if let error { EnvironmentOperationError(message: error) }
            HStack {
                Spacer()
                Button("关闭") { state.sheet = nil }
                    .buttonStyle(WorkspaceButton()).keyboardShortcut(.cancelAction).disabled(busy)
                if error != nil || result?.tools.contains(where: { $0.status == .unknown }) == true {
                    Button("重新连接并核对") { Task { await reconcile() } }
                        .buttonStyle(WorkspaceButton(kind: .primary)).disabled(busy)
                }
            }
        }
        .padding(Gap.xl).frame(width: 680, height: 480)
        .interactiveDismissDisabled(busy)
        .task { await reconcile() }
    }

    private func reconcile() async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        let engine = state.engine
        let environmentID = environment.id
        do {
            let checked = try await Task.detached(priority: .userInitiated) {
                try engine.reconcile(environmentID: environmentID)
            }.value
            result = checked
            if !checked.tools.isEmpty || state.environmentResults[environmentID]?.tools.contains(where: { $0.status == .unknown }) == true {
                state.record(checked, for: environment)
            }
        } catch { self.error = error.localizedDescription }
    }
}

struct EnvironmentOperationHeader: View {
    let title: String
    let environment: MCPEnvironment
    let profile: MCPProfile?

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.xs) {
            Text(title).font(WorkspaceStyle.headline)
            HStack(spacing: Gap.md) {
                Label(environment.name, systemImage: environment.target.workspaceSymbol)
                Text(environment.target.workspaceLabel).font(WorkspaceStyle.mono)
                if let profile { Label(profile.name, systemImage: "square.stack") }
            }
            .foregroundStyle(WorkspaceStyle.secondary).textSelection(.enabled)
        }
    }
}

struct EnvironmentOperationError: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.red).textSelection(.enabled)
    }
}
