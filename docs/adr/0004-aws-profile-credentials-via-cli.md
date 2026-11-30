# 通过 AWS CLI 导出 Profile 凭证进行 S3 签名

在 [ADR 0003](0003-encrypted-cloud-sync.md) 的 S3 云端同步之上，Profile 模式不在 App 内保存 S3 访问密钥，而是在需要签名时调用用户本机的 AWS CLI v2（`aws configure export-credentials`）导出凭证，再由现有 Swift 客户端完成 SigV4 签名与 HTTP 请求。导出结果只留在进程内存中，不写入配置，也不出现在错误信息里。

## Considered Options

- 自行解析 `~/.aws/*`：无法可靠覆盖 SSO、`credential_process` 与 assume-role 链。
- 嵌入 AWS SDK：引入重型第三方依赖，与本仓库零包依赖原则冲突。
- rclone 传输后端：规格中明确为独立后续项，不在此范围。

## Consequences

- 需要本机安装 AWS CLI 2.9.0 及以上；凭证刷新时启动 CLI 子进程；SSO 登录仍在终端由用户完成。
