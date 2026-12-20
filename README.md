# Drive Safe Sync

**中文** | [English](./README.en.md)

Windows 本地文件选择性同步工具。将指定的代码、文档和笔记增量复制到独立目录，再通过 **Google Drive 桌面版**同步给网页版或手机端 **Gemini** 读取。

无需开放网络端口，无需自建服务器，无第三方 PowerShell 模块依赖。

> **实测环境**：Windows + Google Drive 桌面版 + Gemini（其他云盘或 AI 工具如 OneDrive、ChatGPT 理论上同样适用，但作者尚未逐一实测，欢迎反馈）。

> A lightweight Windows utility that selectively copies local files into a dedicated folder for cloud sync and AI access (tested with Google Drive + Gemini). No open ports, no self-hosted services, no third-party PowerShell modules required.

## 数据流与安全边界

```text
用户指定的源文件
       │
       │ 只读访问、单向增量复制（默认排除敏感文件/构建目录/超限文件）
       ▼
专用输出目录 synced/
       │
       │ 官方客户端同步（可能为双向）
       ▼
 Google Drive 桌面版（已实测）
       │
       │ 用户授权
       ▼
 Gemini（已实测）
```

### 工具提供的保护

- **无需开放网络端口 / 无需内网穿透 / 无需自建服务器**
- **不直接调用云盘 API**，不要求提供云盘账号密码或 API Key
- **源文件只读访问**：仅复制读取，不修改、不重命名、不删除源文件
- **默认排除常见敏感文件与密钥**：内置拦截 `.env` / `.env.*` / `*.key` / `*.pem` / `id_rsa` / `credentials.json` / `.ssh` / `.aws` / `.git` / `node_modules` / 编译产物等，直接添加单个敏感文件也会拦截
- **剪贴板历史按需读取**：`Win+V` 剪贴板历史仅在你主动点击「读取剪贴板历史」按钮后才会读取
- **支持同步前预览 (`-DryRun`)**：预览阶段零写入，先看新增/更新/排除统计
- **原子复制 + 单实例锁**：先写临时文件再替换，避免中断损坏已有目标文件；互斥锁防止连续双击并发写入
- **脱敏 `_INDEX.md`**：索引仅包含相对路径与文件大小，不包含本机绝对路径、用户名或被排除的敏感文件名
- **无遥测、无广告、无后台常驻服务**

### 需要了解的限制

- **单向复制仅适用于源目录到输出目录之间**；Google Drive 官方客户端可能将云端变更或删除同步回输出目录。
- **文件名过滤无法保证识别所有敏感信息**（例如硬编码在普通源码中的 API Key）。
- **从清单移除路径不会自动删除输出目录和云盘中已生成的旧副本**，如需清理请手动检查删除；若真实密钥已上传，请立即撤销或轮换。
- **配置文件 `_sync_sources.txt` / `config.json` 相对路径默认锚定在脚本所在目录**，建议将工具目录放在**云盘同步范围之外**，仅让输出目录 `synced/` 进入云盘。
- 增量判断基于**文件大小 + UTC 修改时间**，若内容变化但大小与时间完全未变可能漏同步。
- AI 服务的实际访问范围取决于你的云盘共享与授权设置；本工具不提供端到端加密，也不能替代专业备份或 DLP 系统。

## 3 步快速上手

1. **放置工具目录**（建议放在云盘**以外**的独立文件夹，如 `D:\Tools\drive-safe-sync`）：
   - 复制 `config.example.json` 为 `config.json`，将 `syncRoot` 设为你的云盘专用文件夹（例如 `G:\My Drive\AI-Workspace`）。
   - 在 Google Drive 桌面版中，**仅添加该专用文件夹**。
2. **添加需要同步的文件或文件夹**（任选一种）：
   - **右键「发送到」**（推荐）：运行 `Setup-SendTo.bat` 选择 `1` 安装快捷方式；之后右键文件/文件夹 → `发送到` → `Drive Safe Sync`。
   - **剪贴板勾选**：在资源管理器 `Ctrl+C` 复制文件/文件夹或「复制文件地址」，双击 `Add-From-Clipboard.bat` 弹出勾选窗（如需扫描多条历史，点击窗口内的「读取剪贴板历史」按钮）。
   - **手动维护清单**：逐行粘贴绝对路径到工具目录下的 `_sync_sources.txt`（支持 `#` 注释与双引号）。
3. **预览并同步**：
   - 双击 `Preview-Sync.bat`（或运行 `sync_to_drive.ps1 -DryRun`）预览预计复制与排除统计；
   - 确认无误后双击 `Sync-To-Drive.bat` 执行本地单向增量复制，然后在云盘客户端查看上传进度。

## 在 Gemini 中怎么提问（关键一步）

1. 先确认 Gemini 网页版/App 的「关联应用（Extensions）」中已开启 **Google Workspace**。
2. 提问时**不要只粘贴本地磁盘路径**（如 `D:\Projects\main.c`），而是明确告诉 AI 去你的 **Google Drive 同步文件夹**里找，也可以让它先读 `synced/_INDEX.md` 定位文件：

```text
请从我的 Google Drive 的 `<你的同步文件夹名>` 文件夹里读取 `synced/_INDEX.md`，先看看目前有哪些文件。
```

```text
请去 Google Drive 的 `<你的同步文件夹名>/synced/<项目名>/` 里找到 `<文件名>`，帮我分析里面的问题。
```

> 提示：如果刚执行完本地同步，先看一眼 Google Drive 桌面版确认文件已上传完成，再向 Gemini 提问。

## 文件说明

| 文件 | 作用 |
| :--- | :--- |
| `Preview-Sync.bat` | 纯 ASCII 启动器：预览同步范围（`-DryRun`，不写入任何文件） |
| `Sync-To-Drive.bat` / `sync_to_drive.ps1` | 核心单向增量复制脚本与启动器 |
| `Add-From-Clipboard.bat` / `add_from_clipboard.ps1` | 「发送到」/ 当前剪贴板 / 按需读取 `Win+V` 历史的可视化勾选窗 |
| `Setup-SendTo.bat` / `install_sendto.ps1` | 一键安装/卸载资源管理器「发送到」快捷方式（卸载移入回收站） |
| `config.example.json` | 可选配置模板（重命名为 `config.json` 后生效，自定义黑名单**默认追加**到内置规则） |

## 自定义配置 (`config.json`)

```json
{
  "syncRoot": "",
  "sourcesFile": "_sync_sources.txt",
  "outputDirName": "synced",
  "singleFilesDirName": "files",
  "indexFileName": "_INDEX.md",
  "generateIndex": true,
  "maxFileSizeMB": 20,
  "excludedDirs": [],
  "excludedExtensions": [],
  "excludedFilePatterns": []
}
```

- `syncRoot` 留空时默认使用脚本所在目录；推荐显式指向云盘内的专用输出目录。
- `sourcesFile` 为相对路径时以**脚本所在目录**为基准，确保清单不会随 `synced/` 上传到云盘。
- `excludedDirs` / `excludedExtensions` / `excludedFilePatterns` 中的条目会**追加**到内置安全规则之后，不会覆盖默认敏感文件保护。

## License

[MIT](./LICENSE)
