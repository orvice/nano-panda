import NanoPandaCore
import SwiftUI

struct ServerInspectorView: View {
    static let width: CGFloat = 360

    let state: AppState
    let server: MCPServer
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.lg) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: Gap.xs) {
                    Text(server.id).font(WorkspaceStyle.section).lineLimit(1).truncationMode(.middle)
                    Text(server.displaySubtitle).font(WorkspaceStyle.monoLabel).foregroundStyle(WorkspaceStyle.muted)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                IconButton(symbol: "xmark", label: "关闭检查器", action: close)
            }
            HStack(spacing: Gap.sm) {
                StatTile(label: "传输协议", value: server.transport.formatLabel)
                StatTile(label: "引用的 Profiles", value: "\(state.registry.profiles.filter { $0.serverIDs.contains(server.id) }.count)")
                StatTile(label: "云端同步", value: state.cloud.status, tint: state.cloud.ink)
            }
            Divider()
            KeyValueRow(label: server.transport.isRemote ? "地址" : "命令", value: server.displayEndpoint)
            if !server.tags.isEmpty {
                KeyValueRow(label: "标签", value: server.tags.joined(separator: ", "))
            }
            if !server.variables.isEmpty {
                Button {
                    state.serverTab = .environment
                } label: {
                    Label(ServerTab.environment.title(remote: server.transport.isRemote), systemImage: "key")
                }
                .buttonStyle(WorkspaceButton())
            }
        }
        .padding(Gap.lg)
        .frame(width: Self.width)
        .workspaceSurface(RoundedRectangle(cornerRadius: Corner.lg), shadow: .large)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("MCP 检查器")
    }
}
