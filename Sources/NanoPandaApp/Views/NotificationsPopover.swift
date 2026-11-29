import SwiftUI

/// 带待处理角标的铃铛按钮，点击弹出 `NotificationsPopover`。侧栏里有一个；侧栏收起后头部会放一个。
struct NotificationsButton: View {
    let state: AppState
    /// 角标外圈的颜色，应与按钮所在背景一致。
    var ring = WorkspaceStyle.sidebar
    @State private var showing = false

    var body: some View {
        IconButton(symbol: "bell", label: "通知", badge: !state.attentionItems.isEmpty, badgeRing: ring) {
            showing.toggle()
        }
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            NotificationsPopover(state: state) { showing = false }
        }
    }
}

/// 铃铛弹出的待处理事项列表。
struct NotificationsPopover: View {
    let state: AppState
    let dismiss: () -> Void

    var body: some View {
        let items = state.attentionItems
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("通知").font(WorkspaceStyle.title).accessibilityAddTraits(.isHeader)
                Spacer()
                if !items.isEmpty {
                    Text("\(items.count) 项待处理").font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
                }
            }
            .padding(.horizontal, Gap.lg).padding(.vertical, Gap.md)
            Divider().overlay(WorkspaceStyle.border)
            if items.isEmpty {
                VStack(spacing: Gap.sm) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(WorkspaceStyle.green)
                        .accessibilityHidden(true)
                    Text("一切正常").font(WorkspaceStyle.label)
                    Text("没有待写入的变更，也没有需要处理的问题。")
                        .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Gap.xl).padding(.horizontal, Gap.lg)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            if item.id != items.first?.id { Divider().overlay(WorkspaceStyle.border) }
                            row(item)
                        }
                    }
                }
                .frame(maxHeight: 340)
            }
        }
        .frame(width: 320)
        .background(.white)
        .foregroundStyle(WorkspaceStyle.ink)
    }

    private func row(_ item: AttentionItem) -> some View {
        HStack(alignment: .top, spacing: Gap.md) {
            Image(systemName: item.tone == .error ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(item.tone == .error ? WorkspaceStyle.red : WorkspaceStyle.amber)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Gap.xs) {
                Text(item.title).font(WorkspaceStyle.label).fixedSize(horizontal: false, vertical: true)
                Text(item.detail).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.secondary)
                    .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                if let actionTitle = item.actionTitle, let action = item.action {
                    Button(actionTitle) {
                        dismiss()
                        action()
                    }
                    .buttonStyle(.plain)
                    .font(WorkspaceStyle.smallLabel)
                    .foregroundStyle(WorkspaceStyle.blue)
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Gap.lg).padding(.vertical, Gap.md)
    }
}
