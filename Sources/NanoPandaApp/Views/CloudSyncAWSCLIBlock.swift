import AppKit
import NanoPandaCore
import SwiftUI

struct CloudSyncAWSCLIBlock: View {
    @Binding var manualCLIPath: String
    @State private var status: LocateStatus = .idle
    @State private var locateGeneration = 0

    private enum LocateStatus: Equatable {
        case idle
        case locating
        case found(AWSCLI.Installation)
        case failed(String)
    }

    private var taskKey: String {
        let path = manualCLIPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(locateGeneration)|\(path)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("AWS CLI").font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.secondary)
                .accessibilityHidden(true)
            locateStatusView
            if !trimmedManualPath.isEmpty {
                Text(trimmedManualPath)
                    .font(WorkspaceStyle.mono).foregroundStyle(WorkspaceStyle.muted)
                    .textSelection(.enabled)
                    .accessibilityLabel("手动指定的 AWS CLI 路径")
            }
            HStack(spacing: 8) {
                Button("重新查找") { locateGeneration &+= 1 }
                    .buttonStyle(WorkspaceButton())
                    .accessibilityLabel("重新查找 AWS CLI")
                Button("选择可执行文件…", action: pickExecutable)
                    .buttonStyle(WorkspaceButton())
                    .accessibilityLabel("选择 AWS CLI 可执行文件")
                if !trimmedManualPath.isEmpty {
                    Button("恢复自动查找") {
                        manualCLIPath = ""
                        locateGeneration &+= 1
                    }
                    .buttonStyle(WorkspaceButton())
                    .accessibilityLabel("恢复自动查找 AWS CLI")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("AWS CLI 查找")
        .task(id: taskKey) {
            status = .locating
            let path = trimmedManualPath
            let manual = path.isEmpty ? nil : path
            do {
                let installation = try await AWSCLI().locate(manualPath: manual)
                guard !Task.isCancelled else { return }
                status = .found(installation)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                if let localized = error as? LocalizedError, let text = localized.errorDescription {
                    status = .failed(text)
                } else {
                    status = .failed(error.localizedDescription)
                }
            }
        }
    }

    private var trimmedManualPath: String {
        manualCLIPath.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder
    private var locateStatusView: some View {
        switch status {
        case .idle, .locating:
            CloudProgressLabel(title: "正在查找 AWS CLI")
        case let .found(installation):
            let suffix = installation.source == .manual ? "（手动指定）" : ""
            Label(
                "已找到 AWS CLI v\(installation.version) · \(installation.url.path)\(suffix)",
                systemImage: "checkmark.circle.fill"
            )
            .font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.greenInk)
            .accessibilityLabel("已找到 AWS CLI 版本 \(installation.version)")
        case let .failed(message):
            CloudErrorLabel(message: message)
        }
    }

    private func pickExecutable() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "选择 AWS CLI 可执行文件"
        if FileManager.default.fileExists(atPath: "/opt/homebrew/bin") {
            panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        manualCLIPath = url.path
        locateGeneration &+= 1
    }
}
