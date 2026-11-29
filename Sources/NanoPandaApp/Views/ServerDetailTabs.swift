import AppKit
import NanoPandaCore
import SwiftUI

// MARK: 环境变量 / 请求头

struct EnvironmentCard: View {
    let state: AppState
    let server: MCPServer
    @State private var revealed: Set<String> = []
    @State private var revealAll = false
    @State private var copiedKey: String?

    var body: some View {
        let remote = server.transport.isRemote
        let variables = server.variables
        VStack(alignment: .leading, spacing: Gap.md) {
            CardHeader(symbol: "key", title: remote ? "请求头" : "环境变量") {
                HStack(spacing: Gap.md) {
                    Text("\(variables.count) 项").font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
                    if !variables.isEmpty {
                        linkButton(revealAll ? "隐藏全部" : "显示全部") {
                            revealAll.toggle()
                            revealed.removeAll()
                        }
                    }
                    linkButton("编辑") { state.edit(server.id) }.disabled(!state.canEdit)
                }
            }
            if variables.isEmpty {
                VStack(spacing: Gap.xs) {
                    Text(remote ? "没有请求头" : "没有环境变量").font(WorkspaceStyle.label)
                    Text("需要为这个 MCP 传入令牌或配置项时，点击「编辑」添加。")
                        .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Gap.xl)
                .background(WorkspaceStyle.inset, in: RoundedRectangle(cornerRadius: Corner.sm))
                .overlay { RoundedRectangle(cornerRadius: Corner.sm).strokeBorder(WorkspaceStyle.border) }
            } else {
                let keyWidth = Self.keyColumnWidth(variables)
                VStack(spacing: 0) {
                    ForEach(Array(variables.enumerated()), id: \.element.key) { index, variable in
                        if index > 0 { Divider().overlay(WorkspaceStyle.border) }
                        row(variable, keyWidth: keyWidth)
                    }
                }
                .background(WorkspaceStyle.inset, in: RoundedRectangle(cornerRadius: Corner.sm))
                .overlay { RoundedRectangle(cornerRadius: Corner.sm).strokeBorder(WorkspaceStyle.border) }
            }
            if case let .http(_, _, bearer?) = server.transport, !bearer.isEmpty {
                KeyValueRow(label: "Bearer Token 环境变量", value: bearer)
            }
            Label(
                "值默认以圆点遮罩。复制按钮会复制完整的原始值。",
                systemImage: "lock"
            )
            .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
        }
        .workspaceCard()
    }

    /// 键名列的宽度：按最长的键名计算（键名用等宽字体），让各行的值左对齐；设上下限，避免挤掉值。
    private static func keyColumnWidth(_ variables: [(key: String, value: String)]) -> CGFloat {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        let advance = ("M" as NSString).size(withAttributes: [.font: font]).width
        let longest = variables.map(\.key.count).max() ?? 0
        return min(max(CGFloat(longest) * advance + 2, 96), 280)
    }

    private func row(_ variable: (key: String, value: String), keyWidth: CGFloat) -> some View {
        let isReference = SecretMask.isReference(variable.value)
        let visible = isReference || revealAll || revealed.contains(variable.key)
        let literal = SecretMask.isLiteralSecret(key: variable.key, value: variable.value)
        return HStack(spacing: Gap.md) {
            Text(variable.key)
                .font(WorkspaceStyle.monoLabel)
                .lineLimit(1).truncationMode(.middle)
                .frame(width: keyWidth, alignment: .leading)
                .help(variable.key)
                .textSelection(.enabled)
            Text(visible ? variable.value : SecretMask.masked(variable.value))
                .font(WorkspaceStyle.mono)
                .foregroundStyle(visible ? WorkspaceStyle.ink : WorkspaceStyle.secondary)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            if isReference {
                badge("变量引用", fill: WorkspaceStyle.greenTint, ink: WorkspaceStyle.greenInk)
            } else if literal {
                badge("明文", fill: WorkspaceStyle.amberTint, ink: WorkspaceStyle.amberInk)
            }
            if !isReference, !variable.value.isEmpty {
                iconButton(visible ? "eye.slash" : "eye", label: visible ? "隐藏值" : "显示值") {
                    if revealed.contains(variable.key) { revealed.remove(variable.key) } else { revealed.insert(variable.key) }
                }
                .disabled(revealAll)
            }
            iconButton(copiedKey == variable.key ? "checkmark" : "doc.on.doc", label: "复制值") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(variable.value, forType: .string)
                copiedKey = variable.key
                Task {
                    try? await Task.sleep(for: .seconds(1.4))
                    if copiedKey == variable.key { copiedKey = nil }
                }
            }
        }
        .padding(.horizontal, Gap.md).padding(.vertical, Gap.sm)
        .accessibilityElement(children: .contain)
    }

    private func badge(_ text: String, fill: Color, ink: Color) -> some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(ink)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(fill, in: Capsule())
            .fixedSize()
    }
}

// MARK: JSON 源码

struct SourceCard: View {
    let state: AppState
    let server: MCPServer
    let overview: ServerOverview
    @State private var selectedTool: ToolID?
    @State private var revealed = false
    @State private var copied = false

    private var tool: ToolID {
        selectedTool ?? overview.entries.first { $0.state != .disabled }?.tool ?? ToolID.workspaceOrder[0]
    }

    var body: some View {
        let tool = self.tool
        let snippet = Result { try AgentAdapter(tool).snippet(for: revealed ? server : server.masked()) }
        VStack(alignment: .leading, spacing: Gap.md) {
            CardHeader(symbol: "curlybraces", title: "配置源码") {
                HStack(spacing: Gap.md) {
                    if !server.variables.isEmpty {
                        linkButton(revealed ? "隐藏密钥" : "显示完整值") { revealed.toggle() }
                    }
                    if case let .success(text) = snippet {
                        linkButton(copied ? "已复制" : "复制") { copy(text) }
                    }
                }
            }
            toolChips
            switch snippet {
            case let .success(text):
                ScrollView(.horizontal) {
                    Text(text)
                        .font(WorkspaceStyle.mono)
                        .fixedSize()
                        .padding(Gap.md)
                        .textSelection(.enabled)
                }
                .scrollIndicators(.automatic)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(WorkspaceStyle.inset, in: RoundedRectangle(cornerRadius: Corner.sm))
                .overlay { RoundedRectangle(cornerRadius: Corner.sm).strokeBorder(WorkspaceStyle.border) }
            case let .failure(error):
                Label(error.localizedDescription, systemImage: "exclamationmark.circle")
                    .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.red)
            }
            footer(for: tool)
        }
        .workspaceCard()
    }

    private var toolChips: some View {
        FlowLayout(spacing: Gap.xs, lineSpacing: Gap.xs) {
            ForEach(overview.entries) { entry in
                let selected = entry.tool == tool
                Button {
                    selectedTool = entry.tool
                    copied = false
                } label: {
                    HStack(spacing: 5) {
                        if entry.state != .disabled { StatusDot(color: entry.state.dot, size: 6) }
                        Text(entry.tool.title).font(WorkspaceStyle.smallLabel)
                    }
                    .foregroundStyle(selected ? WorkspaceStyle.ink : WorkspaceStyle.secondary)
                    .padding(.horizontal, Gap.md).frame(height: 28)
                    .background(selected ? WorkspaceStyle.neutral : .clear, in: RoundedRectangle(cornerRadius: Corner.sm))
                    .overlay { RoundedRectangle(cornerRadius: Corner.sm).strokeBorder(selected ? WorkspaceStyle.strongBorder : WorkspaceStyle.border) }
                    .contentShape(RoundedRectangle(cornerRadius: Corner.sm))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func footer(for tool: ToolID) -> some View {
        let path = state.engine.path(for: tool, in: state.registry).path
        let warnings = AgentAdapter(tool).warnings(for: server)
        return VStack(alignment: .leading, spacing: Gap.xs) {
            HStack(spacing: Gap.sm) {
                Text("写入位置").font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
                Text(Self.abbreviated(path, home: state.engine.home))
                    .font(WorkspaceStyle.mono).foregroundStyle(WorkspaceStyle.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                FormatBadge(label: tool.formatLabel)
            }
            ForEach(warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.amberInk)
            }
            if !revealed, !server.variables.isEmpty {
                Label("环境变量和请求头的值已遮罩。复制的内容与此处显示一致。", systemImage: "lock")
                    .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            copied = false
        }
    }

    static func abbreviated(_ path: String, home: URL) -> String {
        let prefix = home.standardizedFileURL.path
        guard path == prefix || path.hasPrefix(prefix + "/") else { return path }
        return "~" + String(path.dropFirst(prefix.count))
    }
}

// MARK: 安全审计

struct AuditCard: View {
    let server: MCPServer
    let audit: ServerAudit?
    let edit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.md) {
            CardHeader(symbol: "checkmark.shield", title: "安全审计") {
                if let audit, !audit.isClean { linkButton("编辑参数", action: edit) }
            }
            if let audit {
                summary(audit)
                ForEach(audit.findings) { finding in findingRow(finding) }
                if !audit.passed.isEmpty { passedList(audit.passed) }
            } else {
                HStack(spacing: Gap.sm) {
                    ProgressView().controlSize(.small)
                    Text("正在检查…").font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
                }
                .padding(.vertical, Gap.md)
            }
            Label("审计只检查配置本身：不会启动命令，也不会访问网络。", systemImage: "info.circle")
                .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
        }
        .workspaceCard()
    }

    private func summary(_ audit: ServerAudit) -> some View {
        let clean = audit.isClean
        let warnings = audit.warningCount
        let title = clean ? "未发现风险" : warnings > 0 ? "\(warnings) 项需要注意" : "\(audit.findings.count) 条建议"
        let detail = clean ? "已通过 \(audit.passed.count) 项检查。" : "已通过 \(audit.passed.count) 项检查，其余见下方。"
        let ink = clean ? WorkspaceStyle.greenInk : warnings > 0 ? WorkspaceStyle.amberInk : WorkspaceStyle.secondary
        let fill = clean ? WorkspaceStyle.greenTint : warnings > 0 ? WorkspaceStyle.amberTint : WorkspaceStyle.inset
        let stroke = clean ? WorkspaceStyle.green.opacity(0.3) : warnings > 0 ? WorkspaceStyle.amber.opacity(0.3) : WorkspaceStyle.border
        return HStack(spacing: Gap.md) {
            Image(systemName: clean ? "checkmark.shield.fill" : warnings > 0 ? "exclamationmark.shield.fill" : "info.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(clean ? WorkspaceStyle.green : warnings > 0 ? WorkspaceStyle.amber : WorkspaceStyle.muted)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(WorkspaceStyle.title)
                Text(detail).font(WorkspaceStyle.small)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(ink)
        .padding(Gap.md)
        .background(fill, in: RoundedRectangle(cornerRadius: Corner.md))
        .overlay { RoundedRectangle(cornerRadius: Corner.md).strokeBorder(stroke) }
        .accessibilityElement(children: .combine)
    }

    private func findingRow(_ finding: AuditFinding) -> some View {
        let warning = finding.severity == .warning
        return HStack(alignment: .top, spacing: Gap.md) {
            Image(systemName: warning ? "exclamationmark.triangle.fill" : "lightbulb.fill")
                .font(.system(size: 12))
                .foregroundStyle(warning ? WorkspaceStyle.amber : WorkspaceStyle.muted)
                .frame(width: 16).padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.title).font(WorkspaceStyle.label)
                Text(finding.detail).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Gap.md)
        .background(.white, in: RoundedRectangle(cornerRadius: Corner.md))
        .overlay { RoundedRectangle(cornerRadius: Corner.md).strokeBorder(warning ? WorkspaceStyle.amber.opacity(0.4) : WorkspaceStyle.border) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel((warning ? "警告：" : "建议：") + finding.title)
        .accessibilityValue(finding.detail)
    }

    private func passedList(_ passed: [String]) -> some View {
        VStack(alignment: .leading, spacing: Gap.sm) {
            Text("已通过").font(WorkspaceStyle.caption).foregroundStyle(WorkspaceStyle.muted)
                .accessibilityAddTraits(.isHeader)
            ForEach(passed, id: \.self) { item in
                Label {
                    Text(item).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.secondary)
                } icon: {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.green)
                }
            }
        }
        .padding(.top, Gap.xs)
    }
}

// MARK: 共享的小控件

private func linkButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(title, action: action)
        .buttonStyle(.plain)
        .font(WorkspaceStyle.smallLabel)
        .foregroundStyle(WorkspaceStyle.blue)
}

private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: symbol)
            .font(.system(size: 12))
            .foregroundStyle(WorkspaceStyle.muted)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(label)
    .accessibilityLabel(label)
}
