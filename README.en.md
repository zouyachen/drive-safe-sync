# Drive Safe Sync

[中文](./README.md) | **English**

A lightweight Windows utility that selectively copies local code, documents, and notes into a dedicated folder for cloud sync (**Google Drive for Desktop**) so web or mobile AI (**Gemini**) can read them safely.

No open ports, no self-hosted services, no third-party PowerShell modules required.

> **Tested environment**: Windows + Google Drive for Desktop + Gemini. Other cloud drives or AI tools (e.g., OneDrive, ChatGPT) should work in theory with the same approach, but have not been individually tested yet — feedback is welcome.

## Data Flow & Security Boundaries

```text
User-selected source files
       │
       │ Read-only access, one-way incremental copy
       │ (default exclusions for secrets / build dirs / oversized files)
       ▼
Dedicated output folder: synced/
       │
       │ Official cloud client sync (may be two-way)
       ▼
 Google Drive for Desktop (tested)
       │
       │ User-granted access
       ▼
 Gemini (tested)
```

### Protections Provided

- **No open network ports / no tunneling / no self-hosted server**
- **No direct cloud drive API calls** — does not ask for your account password or API keys
- **Read-only source access**: only reads and copies; never modifies, renames, or deletes source files
- **Built-in sensitive file & directory exclusions**: skips `.env` / `.env.*` / `*.key` / `*.pem` / `id_rsa` / `credentials.json` / `.ssh` / `.aws` / `.git` / `node_modules` / build outputs by default, including when a sensitive file is added individually
- **Opt-in clipboard history**: Windows `Win+V` clipboard history is **never** read automatically; only when you click the **Read Clipboard History** button
- **Preview before copying (`-DryRun`)**: zero writes during preview; inspect counts of added, updated, unchanged, and excluded files first
- **Atomic copy + single-instance lock**: writes to a `.dss_tmp` file first and replaces on completion to avoid corrupting existing files; named `Mutex` prevents concurrent runs
- **Sanitized `_INDEX.md`**: contains only updated time, file count, relative paths, and file sizes (no absolute local paths, usernames, or excluded filenames)
- **No telemetry, no ads, no background daemon**

### Known Limitations

- **One-way copy applies only from source folders to the output folder**; Google Drive for Desktop may sync cloud-side edits or deletions back into the output folder.
- **Filename filtering cannot detect all sensitive content** (e.g., API keys hardcoded inside regular source files).
- **Removing a path from the list does not automatically delete previously copied files** in the output folder or cloud drive. Clean them up manually if needed, and rotate any real keys that were ever uploaded.
- **Relative `sourcesFile` paths resolve against the script directory**, so keep the tool directory **outside** your cloud-synced folder and let only `synced/` be uploaded.
- Incremental checks compare **file size + UTC modification time**; edits that keep both identical may be missed.
- Actual AI access depends on your cloud sharing and extension permissions. This tool does not provide end-to-end encryption and does not replace dedicated backup or DLP software.

## 3-Step Quick Start

1. **Place the tool outside your cloud drive** (e.g., `D:\Tools\drive-safe-sync`):
   - Copy `config.example.json` to `config.json` and set `syncRoot` to your dedicated cloud-synced folder (e.g., `G:\My Drive\AI-Workspace`).
   - In Google Drive for Desktop, sync **only** that dedicated folder.
2. **Add files or folders** (pick any method):
   - **Explorer "Send To" menu** (recommended): run `Setup-SendTo.bat` and choose `1`. Then right-click any file/folder → `Send to` → `Drive Safe Sync`.
   - **Clipboard selector**: copy files/folders (`Ctrl+C`) or copy their paths in Explorer, then double-click `Add-From-Clipboard.bat` (click the clipboard history button inside the window if you want to pull from `Win+V` history).
   - **Manual list**: paste absolute paths line by line into `_sync_sources.txt` in the tool directory (`#` comments and surrounding quotes are supported).
3. **Preview & copy**:
   - Double-click `Preview-Sync.bat` (or run `sync_to_drive.ps1 -DryRun`) to preview copy counts and exclusions with zero writes.
   - Double-click `Sync-To-Drive.bat` to perform the local one-way incremental copy, then check upload status in Google Drive for Desktop.

## Prompting Gemini (Important Step)

1. Make sure the **Google Workspace** extension is enabled in Gemini (web or mobile app).
2. **Do not paste only a local disk path** (like `D:\Projects\main.c`). Tell Gemini which Google Drive folder to search, and optionally ask it to read `synced/_INDEX.md` first:

```text
Read `synced/_INDEX.md` inside my Google Drive folder `<your-sync-folder-name>` to see what files are available.
```

```text
Find `<filename>` inside `<your-sync-folder-name>/synced/<project-name>/` on Google Drive and help me review it.
```

> Tip: After running a local copy, confirm in Google Drive for Desktop that uploading has finished before asking Gemini.

## Files

| File | Purpose |
| :--- | :--- |
| `Preview-Sync.bat` | Pure-ASCII launcher for zero-write preview (`-DryRun`) |
| `Sync-To-Drive.bat` / `sync_to_drive.ps1` | Core one-way incremental copy script & launcher |
| `Add-From-Clipboard.bat` / `add_from_clipboard.ps1` | GUI selector for Send To, current clipboard, and opt-in `Win+V` history |
| `Setup-SendTo.bat` / `install_sendto.ps1` | Install/uninstall Explorer "Send To" shortcut (uninstall moves it to the Recycle Bin) |
| `config.example.json` | Optional config template (copy to `config.json`; custom exclusions **append** to built-in rules) |

## Configuration (`config.json`)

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

- Leave `syncRoot` empty to default to the script directory; pointing it to a dedicated cloud-synced folder is recommended.
- A relative `sourcesFile` is anchored to the **script directory** so your path list stays out of the cloud-synced output folder.
- Entries in `excludedDirs`, `excludedExtensions`, and `excludedFilePatterns` are **appended** to built-in defaults and never disable default secret exclusions.

## License

[MIT](./LICENSE)
