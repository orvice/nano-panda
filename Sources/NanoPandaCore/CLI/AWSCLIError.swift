import Foundation

public enum AWSCLIError: LocalizedError, Equatable, Sendable {
    case notFound
    case notExecutable(path: String)
    case unsupportedVersion(found: String)
    case profileNotFound(profile: String)
    case invalidProfile(profile: String, detail: String?)
    case ssoLoginRequired(profile: String)
    case exportFailed(profile: String, detail: String?)
    case malformedOutput(profile: String)
    case credentialsExpired(profile: String)

    public var errorDescription: String? {
        switch self {
        case .notFound:
            return "未找到 AWS CLI。请安装 AWS CLI v2（例如 brew install awscli），或在设置中手动指定可执行文件。"
        case .notExecutable(let path):
            return "无法执行 \(path)。请确认路径指向可运行的 AWS CLI v2 可执行文件。"
        case .unsupportedVersion(let found):
            return "AWS CLI 版本 \(found) 过旧，需要 2.9.0 或更高版本。请升级 CLI 或选择其他可执行文件。"
        case .profileNotFound(let profile):
            return "未找到 AWS profile「\(profile)」。请在终端检查 ~/.aws/config 中的 profile 名称。"
        case .invalidProfile(let profile, let detail):
            return Self.profileGuidanceMessage(
                profile: profile,
                prefix: "AWS profile「\(profile)」无法提供有效凭证。",
                detail: detail
            )
        case .ssoLoginRequired(let profile):
            return "AWS SSO 会话未登录或已过期。请在终端运行 aws sso login --profile \(profile)，然后重试。"
        case .exportFailed(let profile, let detail):
            return Self.profileGuidanceMessage(
                profile: profile,
                prefix: "无法从 AWS profile「\(profile)」导出凭证。",
                detail: detail
            )
        case .malformedOutput(let profile):
            return "AWS CLI 为 profile「\(profile)」返回了无效的凭证数据。请检查 profile 配置或更换 CLI 版本。"
        case .credentialsExpired(let profile):
            return "AWS profile「\(profile)」的临时凭证已过期。请刷新凭证后重试。"
        }
    }

    private static func profileGuidanceMessage(profile: String, prefix: String, detail: String?) -> String {
        var message =
            prefix + "请在终端运行 aws sts get-caller-identity --profile \(profile) 检查配置。"
        if let detail, !detail.isEmpty {
            message += " " + detail
        }
        return message
    }
}
