# Nano Panda

Nano Panda 管理多款 Agent 工具的本机 MCP 配置。

## 术语

### 中央配置库（Registry）

Nano Panda 托管的 MCP 条目及其工具分配的集合。

### 工具分配（Tool Assignment）

一个 MCP 条目与一款 Agent 工具之间的启用关系。

### 分配状态（Assignment State）

一个 MCP 条目在某款 Agent 工具里的同步结果：未启用、已同步、待写入、外部修改或无法读取。

### 托管条目（Managed Server）

当前分配给某工具，或由 Nano Panda 上次同步到该工具的 MCP 条目。

### 导入冲突（Import Conflict）

同名来源或中央配置库里的 MCP 条目具有不同的配置。

### 外部修改（Drift）

工具配置文件相对于 Nano Panda 上次成功同步时发生的变化。

### 同步预览（Sync Preview）

针对一组原始配置快照计算出的文件差异和移除清单。

### 备份快照（Backup Snapshot）

可以恢复的写入前文件状态，包含文件尚未创建的状态。

### 安全审计（Server Audit）

对一个 MCP 条目配置本身的本地检查，找出明文凭据、未加密传输、未固定版本和找不到的启动命令等风险。审计只读取配置，不启动命令，也不访问网络。

### 云端同步（Cloud Sync）

中央配置库中的 MCP 条目与一个加密远端存储目标之间的双向同步。

### 同步基线（Sync Baseline）

本机上次成功云端同步时确认的 MCP 条目状态，用于判断两端各自做了哪些变更。

### 手动密钥认证（Access Key Authentication）

S3 兼容目标在 App 配置中保存 Access Key ID 与 Secret Access Key 进行服务端认证的方式。

### 本机 AWS Profile 认证（AWS Profile Authentication）

S3 兼容目标复用本机 AWS CLI 指定 profile 的凭证，而不在 App 配置中保存 S3 访问密钥的方式。

### 删除墓碑（Deletion Tombstone）

已删除 MCP 名称及其删除修订的记录，用于向其他设备传播删除。

### 远端版本快照（Remote Version Snapshot）

用户主动保存到远端的一份加密 MCP 条目历史状态。快照可独立于当前云端同步状态预览和恢复。
