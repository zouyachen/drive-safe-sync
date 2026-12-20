# Drive Safe Sync

零公网暴露、单向隔离的 Windows 本地文件同步小工具：通过**剪贴板勾选 / 右键「发送到」 / 路径清单**，一键将指定源码、文档或笔记增量复制到专用隔离目录，并自动生成 `_INDEX.md` 索引，方便 Google Drive / OneDrive 桌面版同步给网页版或手机端 AI（如 Gemini）安全读取。

> **Zero public exposure · Read-only sources · Automatic junk/size filtering · Win+V clipboard history selector · Explorer Send-To menu**

## 为什么做这个？

云端 AI（网页版 Gemini、ChatGPT 等）无法直接顺着纯文本路径去读本地硬盘文件；而直接把整盘或项目根目录同步到云盘，很容易把 `.git`、`node_modules`、编译产物、大体积模型或隐私文件一并上传。

**Drive Safe Sync** 只做一件事：建立一道干净的「隔离同步闸门」：
- **只读源路径**：严禁对你的原始文件做任何修改、重命名或删除。
- **防循环嵌套**：自动拦截同步目录自身及其子目录。
- **自动过滤垃圾与大文件**：默认跳过 `.git`、`node_modules`、`build`、`dist`、`Objects`、`Listings` 等构建目录，跳过 `.exe`/`.o`/`.axf`/`.zip`/`.mp4` 等二进制和大文件，默认单文件上限 `20 MB`。
- **编码与中文路径安全**：所有 `.ps1` 使用 UTF-8 with BOM + `-LiteralPath`，所有 `.bat` 启动器为纯 ASCII，彻底规避 Windows 中文路径乱码。

## 3 步快速上手

1. **放到你的隔离同步目录**（推荐单独新建一个只放同步内容的文件夹，例如 `D:\GeminiSync`）：
   - 将本仓库文件解压/克隆到该目录，或复制 `config.example.json` 为 `config.json` 并填入你的自定义 `syncRoot`。
   - 在 Google Drive / OneDrive 桌面版中，**仅添加该隔离目录**。
2. **添加要同步的文件或文件夹**（任选一种）：
   - **剪贴板勾选**：在资源管理器 `Ctrl+C` 复制文件/文件夹（或右键「复制文件地址」），双击 `Add-From-Clipboard.bat` 弹出勾选窗（已开启 Windows `Win+V` 历史记录时会自动汇总多条历史）。
   - **右键「发送到」**（推荐）：运行一次 `Setup-SendTo.bat` 选择 `1` 安装快捷方式；之后右键任意文件/文件夹 → `发送到` → `Drive Safe Sync`。
   - **手动维护清单**：直接把绝对路径逐行粘贴进 `_sync_sources.txt`（支持 `#` 注释与双引号）。
3. **一键单向增量同步**：
   - 在弹窗里点 **「加入并立即同步」**，或直接双击 `Sync-To-Drive.bat`。
   - 同步完成后会自动更新 `synced/_INDEX.md`（含时间、来源清单、统计和文件树），方便 AI 快速定位文件。

## 文件说明

| 文件 | 作用 |
| :--- | :--- |
| `Sync-To-Drive.bat` / `sync_to_drive.ps1` | 核心单向增量同步脚本与启动器 |
| `Add-From-Clipboard.bat` / `add_from_clipboard.ps1` | 剪贴板、`Win+V` 历史及「发送到」可视化勾选弹窗 |
| `Setup-SendTo.bat` / `install_sendto.ps1` | 一键安装/卸载资源管理器「发送到」快捷方式（卸载时移入回收站） |
| `config.example.json` | 可选配置模板（重命名为 `config.json` 后生效，已被 `.gitignore` 忽略） |

## 自定义配置 (`config.json`)

复制 `config.example.json` 为 `config.json` 即可按需修改：

- `syncRoot`：隔离同步根目录（留空则默认为脚本所在目录）
- `sourcesFile`：路径清单文件名或绝对路径（默认 `_sync_sources.txt`）
- `outputDirName`：同步镜像输出目录名（默认 `synced`）
- `singleFilesDirName`：单文件存放子目录名（默认 `files`）
- `indexFileName`：自动索引文件名（默认 `_INDEX.md`）
- `generateIndex`：是否生成索引（默认 `true`）
- `maxFileSizeMB`：单文件体积上限，单位 MB（默认 `20`）
- `excludedDirs` / `excludedExtensions`：忽略的目录名与扩展名黑名单

## 隐私与安全边界

- `.gitignore` 已默认排除 `config.json`、`_sync_sources.txt`、`synced/` 与日志，**请勿将自己的私人路径清单或同步内容提交到公开仓库**。
- 本工具不开启任何本地 HTTP 端口、不使用内网穿透、不上传任何遥测数据，完全依赖你自己的云盘官方客户端完成加密同步。

## License

[MIT](./LICENSE)
