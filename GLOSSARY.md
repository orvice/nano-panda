# Nano Panda

Nano Panda 管理多款 Agent 工具在本机和 SSH 环境中的个人 MCP 配置。

## 术语

### MCP 目录（MCP Catalog）

可在多个 MCP Profile 中复用的 MCP 定义集合。

### MCP Profile

从 MCP 目录选出的具名条目集合。多个环境可以绑定同一个 Profile。

### 环境（Environment）

由当前设备管理的本机或 SSH 目标。环境记录所绑定的 Profile、启用的工具和配置路径。

### 托管条目（Managed Server）

由 Nano Panda 在指定环境的工具文件中成功写入并核实的 MCP 条目。

### 导入冲突（Import Conflict）

本机扫描来源或 MCP 目录中的同名条目具有不同的配置。

### 外部修改（Drift）

工具配置文件中的托管条目相对于 Nano Panda 上次核实成功时发生的外部修改。

### 应用预览（Apply Preview）

针对一个环境及其绑定 Profile 计算的文件差异、移除项和冲突。

### 备份快照（Backup Snapshot）

可以恢复的写入前文件状态，包含文件尚未创建的状态。

### 安全审计（Server Audit）

对一个 MCP 条目配置本身的本地检查，找出明文凭据、未加密传输、未固定版本和找不到的启动命令等风险。审计只读取配置，不启动命令，也不访问网络。

### 云端同步（Cloud Sync）

MCP 目录和 Profile 与加密远端存储目标之间的双向同步。

### 同步基线（Sync Baseline）

本机上次成功云端同步时确认的目录和 Profile 状态，用于判断两端各自做了哪些变更。

### 手动密钥认证（Access Key Authentication）

S3 兼容目标在 App 配置中保存 Access Key ID 与 Secret Access Key 进行服务端认证的方式。

### 本机 AWS Profile 认证（AWS Profile Authentication）

S3 兼容目标复用本机 AWS CLI 指定 profile 的凭证，而不在 App 配置中保存 S3 访问密钥的方式。

### 删除墓碑（Deletion Tombstone）

已删除 MCP 条目或 Profile 的标识及其删除修订，用于向其他设备传播删除。

### 远端版本快照（Remote Version Snapshot）

用户主动保存到远端的一份加密目录和 Profile 历史状态。快照可独立于当前云端同步状态预览和恢复。
