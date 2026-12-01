# Nano Panda

Nano Panda 是一款原生 macOS 应用，用于集中管理本机和 SSH 环境中八款 Agent 工具的个人 MCP 配置。支持 Claude Code、Codex、Antigravity、Claude Desktop、Cursor、Gemini CLI、OpenCode 和 Pi。

## 构建与运行

需要 macOS 14 或更新版本，以及支持 Swift 5.9 或更新版本的 Xcode 或 Command Line Tools。项目没有第三方 Swift 包依赖。

```sh
swift build
swift test
./scripts/bundle-app.sh
open dist/NanoPanda.app
```

也可以在 Xcode 中打开 `Package.swift`。打包脚本生成供本机使用的临时签名应用，无需 Mac App Store 沙盒权限。

## 发布

推送 `vX.Y.Z` 标签后，`Release` 工作流会运行测试，构建通用（arm64 与 x86_64）应用，打包成 `NanoPanda-X.Y.Z.dmg`，并连同 SHA-256 校验文件发布到对应的 GitHub Release。

```sh
git tag v0.1.0
git push origin v0.1.0
```

本地可用 `NANOPANDA_VERSION=0.1.0 ./scripts/bundle-app.sh && NANOPANDA_VERSION=0.1.0 ./scripts/make-dmg.sh` 生成 DMG。应用为临时签名，未经公证。首次打开需在访达中右键选择「打开」，或在「系统设置 → 隐私与安全性」中允许。

## 使用

1. 在「MCP 目录」中新建定义，或扫描本机工具并导入选中的 MCP。扫描导入时也可选一个 Profile 来接收条目。
2. 在「MCP Profiles」中将条目加入「默认」Profile，或新建 Profile 为开发服务器、NAS 等环境维护各自的组合。
3. 在「环境」中绑定 Profile、启用要管理的工具并设置配置路径。首次启动时，「本机」已绑定空的「默认」Profile。SSH 目标可填写 `~/.ssh/config` 中的别名、主机名或 `user@host`。保存前会通过系统 SSH 测试连接。SSH 沿用已有的密钥、用户名和跳板配置，需要先在终端中确认目标主机密钥。
4. 选择环境并打开应用预览。检查每款工具的路径和差异。同名冲突默认保留目标定义，可逐条确认覆盖或删除。预览后的配置变更需要重新确认。
5. 应用前会为写入文件保存备份。应用结果逐工具显示。遇到「状态未知」时，请在重新连接后核对文件，再预览恢复或重试。

## 界面

- **侧栏**提供 MCP 目录、Profile、环境、云端同步、CLI 工具和 MCP 服务快捷入口。右键服务可编辑、复制名称或删除。「MCP 服务」旁的「⋯」菜单可按传输类型筛选，也可导入或导出配置。
- **MCP 详情**提供定义、传输参数、源码和安全审计。环境决定 Profile 中的条目会应用到哪些工具。
- **安全审计**只读取配置本身，不会启动命令，也不访问网络。它检查明文凭据（环境变量、请求头、URL 和启动参数）、非回环地址的 HTTP、未固定版本的包、找不到的启动命令，以及已启用工具的兼容性。
- 环境变量、请求头和启动参数里的凭据默认遮罩，变量引用（`$NAME`）原样显示。「JSON 源码」的复制内容与屏幕显示一致，需要完整值时先点「显示完整值」。「环境变量」页的复制按钮复制原始值。

| 快捷键 | 操作 |
| --- | --- |
| ⌘K | 搜索 |
| ⌘N | 新建 MCP |
| ⌘E | 编辑所选 MCP |
| ⌘[ / ⌘] | 后退 / 前进 |
| ⌃⌘S | 收起或展开侧栏 |
| ⌥⌘I | 隐藏或显示检查器 |
| ⇧⌘I | 扫描本机导入 |
| ⇧⌘S | 环境应用预览 |
| ⌘R | 刷新工具状态 |

## CLI 工具

在侧栏打开「CLI 工具」，查看 `gh`、`glab`、Git、运行时和容器工具等本机命令。列表区分 Nano Panda 的 PATH 和常用安装目录，支持搜索、按检测结果筛选和在访达中显示路径。

点「检查登录」可使用本机的 `gh` 和 `glab` 在线验证已配置的账号。详情显示账号、主机与验证结果。`gh` 检查使用 `--no-refresh`。`glab` 使用自身的 OAuth 会话刷新规则。

## 配置导入和导出

在「MCP」菜单或侧栏「MCP 服务」旁的「⋯」菜单中选择导入或导出。导出时可挑选条目，并使用密码、32 字节 Base64 密钥或明文。解密需要原密码或密钥。密码模式使用 PBKDF2-HMAC-SHA256（600,000 次）和随机盐，密码模式和密钥模式都使用 AES-256-GCM。

归档保留 MCP 配置、备注、标签和工具覆盖字段。导入前可预览和选择条目。同名条目默认保留本地版本，也可确认用归档替换。导入保存到 MCP 目录，写入 Agent 配置需要在环境中确认应用。

## 云端同步

在侧栏打开「云端同步」，配置一个 S3 兼容服务或 WebDAV 目标。为多台设备填入同一远端文件和同一同步密码或 32 字节 Base64 密钥。连接默认使用 HTTPS，自建局域网服务可显式允许 HTTP。保存后可手动同步，也可在设置中开启自动同步。两端编辑发生冲突时，界面会暂停提交并让你逐项选择。

S3 目标可选「手动密钥」或「本机 AWS Profile」。Profile 模式需要本机 AWS CLI v2.9.0 及以上（`aws configure export-credentials`）。App 会按 PATH 与常见安装目录（如 Homebrew、`/usr/local/aws-cli`、`~/aws-cli` 等）自动查找 `aws`，也可手动指定可执行文件。SSO 会话过期时请在终端运行 `aws sso login --profile <名称>`。凭证在每次连接时导出且仅在内存中使用；Endpoint、Region、Bucket、Object Key 与寻址方式（含自定义 S3 endpoint）仍在 App 中配置。从已保存的手动密钥切换到 Profile 时，保存前会先测试连接，成功后才移除已保存的 Access Key；失败则原配置不变。切回手动认证需重新输入密钥。

云端同步在设备间共享 MCP 目录和 Profile。环境、SSH 目标、工具路径及应用记录分别保存在各台 Mac 上。本机删除 Profile 前需先处理绑定。收到云端删除后，可从环境中重新绑定 Profile。

「创建版本快照」会在同一远端的 `snapshots/` 目录内按主对象路径保存加密历史版本。可先预览目录和 Profile 的差异，再选择恢复内容。拉取和恢复会先备份本机目录和 Profile。写入 Agent 配置需要在环境中确认应用。

中央配置库和备份保存在 `~/Library/Application Support/NanoPanda/`。手动密钥、WebDAV 密码与端到端加密凭据保存在本机私有配置文件中（权限 0600）；AWS Profile 模式不在此保存 S3 密钥。原始配置文件、预览和备份仍可能包含 MCP 配置中的其他凭据。中央配置库和备份文件仅对当前用户开放。

Pi（[pi.dev](https://pi.dev/docs/latest/mcp)）自 0.99 起内置 MCP 支持，无需安装扩展。Nano Panda 读写用户级配置 `~/.pi/agent/mcp.json`（已设置 `PI_CODING_AGENT_DIR` 时为 `$PI_CODING_AGENT_DIR/mcp.json`），根对象为 `mcpServers`，格式与 Claude Code、Cursor 等客户端相同：stdio 使用 `command`、`args`、`env`，远程使用 `url`、`headers`。Pi 仅支持 stdio 和 Streamable HTTP，不支持 SSE；SSE 条目无法导入，应用 SSE 条目时会写成 HTTP 并在预览中提示。Nano Panda 管理 `type`（可省略，不写入）、`command`、`args`、`env`、`url`、`headers` 和 `enabled`，`cwd`、`timeout`、`oauth`、`exposure`、`toolExposure`、`description` 等其他字段，以及 `mcpServers` 以外的设置，导入后保留并在应用时原样写回。Nano Panda 不会写入项目级 `.pi/mcp.json`，该文件只在受信任的项目中生效，且应避免存放凭据。如果安装了 `pi-mcp-adapter` 等替换内置 `/mcp` 的扩展，它同样会读取这份文件。应用后在 Pi 会话中运行 `/reload`，或用 `pi mcp list` 检查连接。

Windsurf 已不再受支持：它不会出现在工具列表中，也不再是导入、预览或应用 Profile 的目标。Nano Panda 不会读取、修改或删除已有的 Windsurf 配置文件（`~/.codeium/windsurf/mcp_config.json`）。中央配置库、环境、云端快照和备份归档中引用 Windsurf 的旧数据仍可正常加载并原样保留，不会再同步到任何文件。

OpenCode 兼容 V1 的 `mcp` 和 V2 的 `mcp.servers`。新文件使用 V2 结构，已有文件沿用检测到的结构。Codex 适配器操作 `mcp_servers` TOML 表及其子表。同步预览会提示无法保留的传输类型、无法映射的 Bearer Token 环境变量，以及 Claude Desktop 的远程 MCP 兼容性。
