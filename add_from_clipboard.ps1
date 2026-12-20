#Requires -Version 5.1
<#
.SYNOPSIS
    GUI selector to add local file/folder paths into _sync_sources.txt and optionally sync immediately.
    Accepts paths from:
      1) Command-line arguments (used by Windows Explorer "Send To" menu)
      2) Current clipboard (Ctrl+C file drop list or copied text paths)
      3) Windows Win+V clipboard history (when enabled)
#>

param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$ExtraPaths = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $OutputEncoding = [System.Text.Encoding]::UTF8
} catch { }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$ScriptDir  = [System.IO.Path]::GetFullPath($PSScriptRoot).TrimEnd('\')
$ConfigPath = Join-Path $ScriptDir 'config.json'
$SyncScript = Join-Path $ScriptDir 'sync_to_drive.ps1'

# 加载 config.json（若不存在则使用默认配置）
$SyncRoot = $ScriptDir
$SourcesFileName = '_sync_sources.txt'
$OutputDirName = 'synced'

if (Test-Path -LiteralPath $ConfigPath -PathType Leaf) {
    $userCfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($null -ne $userCfg.PSObject.Properties['syncRoot'] -and -not [string]::IsNullOrWhiteSpace([string]$userCfg.syncRoot)) {
        $SyncRoot = [System.IO.Path]::GetFullPath([string]$userCfg.syncRoot).TrimEnd('\')
    }
    if ($null -ne $userCfg.PSObject.Properties['sourcesFile'] -and -not [string]::IsNullOrWhiteSpace([string]$userCfg.sourcesFile)) {
        $SourcesFileName = [string]$userCfg.sourcesFile
    }
    if ($null -ne $userCfg.PSObject.Properties['outputDirName'] -and -not [string]::IsNullOrWhiteSpace([string]$userCfg.outputDirName)) {
        $OutputDirName = [string]$userCfg.outputDirName
    }
}

$ConfigFile = if ([System.IO.Path]::IsPathRooted($SourcesFileName)) {
    $SourcesFileName
} else {
    Join-Path $SyncRoot $SourcesFileName
}
$SyncedDir = Join-Path $SyncRoot $OutputDirName

function Test-IsInsideDir {
    param([string]$FullPath, [string]$BaseDir)
    $norm = [System.IO.Path]::GetFullPath($FullPath).TrimEnd('\')
    $base = [System.IO.Path]::GetFullPath($BaseDir).TrimEnd('\')
    if ($norm.Equals($base, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $norm.StartsWith($base + '\', [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-ExistingSources {
    $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if (Test-Path -LiteralPath $ConfigFile -PathType Leaf) {
        $lines = [System.IO.File]::ReadAllLines($ConfigFile, [System.Text.Encoding]::UTF8)
        foreach ($raw in $lines) {
            $line = $raw.Trim()
            if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('#')) { continue }
            $line = $line.Trim('"').Trim("'").Trim()
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            try {
                $norm = [System.IO.Path]::GetFullPath($line).TrimEnd('\')
                [void]$set.Add($norm)
            } catch {
                [void]$set.Add($line)
            }
        }
    }
    # 前置逗号防止 PowerShell 在返回空 HashSet 时解包成 $null
    return ,$set
}

function Extract-PathsFromText {
    param([string]$Text)
    $results = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrWhiteSpace($Text)) { return ,$results }
    foreach ($raw in ($Text -split "`r?`n")) {
        $line = $raw.Trim().Trim('"').Trim("'").Trim()
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line -match '^[A-Za-z]:\\' -or $line -match '^\\\\[^\\]+\\[^\\]+') {
            $results.Add($line)
        }
    }
    return ,$results
}

function Get-Candidates {
    param(
        [System.Collections.Generic.HashSet[string]]$ExistingSet,
        [string[]]$InitialPaths
    )

    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $items = New-Object System.Collections.Generic.List[psobject]
    $lastError = ''

    $addCandidate = {
        param([string]$RawPath, [string]$SourceLabel)
        $clean = $RawPath.Trim().Trim('"').Trim("'").Trim()
        if ([string]::IsNullOrWhiteSpace($clean)) { return }

        $full = $clean
        try { $full = [System.IO.Path]::GetFullPath($clean).TrimEnd('\') } catch { }
        if (-not $seen.Add($full)) { return }

        $exists = Test-Path -LiteralPath $full
        $isNested = $false
        if ($exists) {
            $isNested = (Test-IsInsideDir -FullPath $full -BaseDir $SyncRoot) -or
                        (Test-IsInsideDir -FullPath $full -BaseDir $SyncedDir)
        }
        $alreadyInList = ($null -ne $ExistingSet -and $ExistingSet.Contains($full))

        $kind = '文件'
        if ($exists -and (Test-Path -LiteralPath $full -PathType Container)) { $kind = '目录' }

        $status = '新增'
        $canCheck = $true
        $defaultCheck = $true
        if (-not $exists) {
            $status = '不存在'
            $canCheck = $false
            $defaultCheck = $false
        } elseif ($isNested) {
            $status = '禁止嵌套'
            $canCheck = $false
            $defaultCheck = $false
        } elseif ($alreadyInList) {
            $status = '已在清单'
            $canCheck = $false
            $defaultCheck = $false
        }

        $items.Add([pscustomobject]@{
            Path         = $full
            Source       = $SourceLabel
            Kind         = $kind
            Status       = $status
            CanCheck     = $canCheck
            DefaultCheck = $defaultCheck
            Display      = ('[{0}][{1}][{2}] {3}' -f $status, $SourceLabel, $kind, $full)
        })
    }

    # 1. 命令行传入（来自资源管理器右键「发送到」）
    foreach ($ep in @($InitialPaths)) {
        if (-not [string]::IsNullOrWhiteSpace($ep)) {
            & $addCandidate $ep '发送到'
        }
    }

    # 2. 当前剪贴板 - 文件/文件夹对象 (Ctrl+C)
    try {
        if ([System.Windows.Forms.Clipboard]::ContainsFileDropList()) {
            foreach ($p in [System.Windows.Forms.Clipboard]::GetFileDropList()) {
                & $addCandidate $p '当前剪贴板-文件'
            }
        }
    } catch { $lastError = $_.Exception.Message }

    # 3. 当前剪贴板 - 文本路径
    try {
        if ([System.Windows.Forms.Clipboard]::ContainsText()) {
            $txt = [System.Windows.Forms.Clipboard]::GetText()
            foreach ($p in (Extract-PathsFromText -Text $txt)) {
                & $addCandidate $p '当前剪贴板-文本'
            }
        }
    } catch { $lastError = $_.Exception.Message }

    # 4. Windows Win+V 剪贴板历史（若系统已开启）
    $historyEnabled = $false
    try {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        [void][Windows.ApplicationModel.DataTransfer.Clipboard, Windows.ApplicationModel.DataTransfer, ContentType = WindowsRuntime]
        $historyEnabled = [Windows.ApplicationModel.DataTransfer.Clipboard]::IsHistoryEnabled()
        if ($historyEnabled) {
            $asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() |
                Where-Object {
                    $_.Name -eq 'AsTask' -and
                    $_.GetParameters().Count -eq 1 -and
                    $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
                })[0]

            $awaitOp = {
                param($WinRtOp, [Type]$ResultType)
                $task = $asTaskGeneric.MakeGenericMethod($ResultType).Invoke($null, @($WinRtOp))
                [void]$task.Wait(3000)
                return $task.Result
            }

            $histResult = & $awaitOp ([Windows.ApplicationModel.DataTransfer.Clipboard]::GetHistoryItemsAsync()) ([Windows.ApplicationModel.DataTransfer.ClipboardHistoryItemsResult])
            if ($histResult.Status -eq [Windows.ApplicationModel.DataTransfer.ClipboardHistoryItemsResultStatus]::Success) {
                foreach ($hItem in $histResult.Items) {
                    $dv = $hItem.Content
                    if ($dv.Contains([Windows.ApplicationModel.DataTransfer.StandardDataFormats]::StorageItems)) {
                        try {
                            $storageList = & $awaitOp ($dv.GetStorageItemsAsync()) ([System.Collections.Generic.IReadOnlyList[Windows.Storage.IStorageItem]])
                            foreach ($si in $storageList) {
                                & $addCandidate $si.Path '历史记录-文件'
                            }
                        } catch { }
                    }
                    if ($dv.Contains([Windows.ApplicationModel.DataTransfer.StandardDataFormats]::Text)) {
                        try {
                            $hText = & $awaitOp ($dv.GetTextAsync()) ([string])
                            foreach ($p in (Extract-PathsFromText -Text $hText)) {
                                & $addCandidate $p '历史记录-文本'
                            }
                        } catch { }
                    }
                }
            }
        }
    } catch { $lastError = $_.Exception.Message }

    return [pscustomobject]@{
        Items          = $items
        HistoryEnabled = $historyEnabled
        LastError      = $lastError
    }
}

# ==================== 构建 WinForms 窗口 ====================
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Drive Safe Sync - 从剪贴板/发送到添加同步路径'
$form.Size = New-Object System.Drawing.Size(780, 500)
$form.MinimumSize = New-Object System.Drawing.Size(640, 400)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9.5)

$lblInfo = New-Object System.Windows.Forms.Label
$lblInfo.Location = New-Object System.Drawing.Point(14, 12)
$lblInfo.Size = New-Object System.Drawing.Size(736, 40)
$lblInfo.Anchor = 'Top,Left,Right'
$lblInfo.Text = "目标清单：$ConfigFile`r`n自动扫描「发送到」传入项、当前剪贴板（Ctrl+C 文件/文件夹或文本路径）与已开启的 Win+V 历史记录。"
$form.Controls.Add($lblInfo)

$checkedList = New-Object System.Windows.Forms.CheckedListBox
$checkedList.Location = New-Object System.Drawing.Point(14, 58)
$checkedList.Size = New-Object System.Drawing.Size(736, 300)
$checkedList.Anchor = 'Top,Bottom,Left,Right'
$checkedList.CheckOnClick = $true
$checkedList.HorizontalScrollbar = $true
$form.Controls.Add($checkedList)

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Location = New-Object System.Drawing.Point(14, 366)
$lblStatus.Size = New-Object System.Drawing.Size(736, 40)
$lblStatus.Anchor = 'Bottom,Left,Right'
$lblStatus.ForeColor = [System.Drawing.Color]::DimGray
$form.Controls.Add($lblStatus)

$btnSelectAll = New-Object System.Windows.Forms.Button
$btnSelectAll.Text = '全选可加项'
$btnSelectAll.Location = New-Object System.Drawing.Point(14, 414)
$btnSelectAll.Size = New-Object System.Drawing.Size(100, 32)
$btnSelectAll.Anchor = 'Bottom,Left'
$form.Controls.Add($btnSelectAll)

$btnSelectNone = New-Object System.Windows.Forms.Button
$btnSelectNone.Text = '全不选'
$btnSelectNone.Location = New-Object System.Drawing.Point(122, 414)
$btnSelectNone.Size = New-Object System.Drawing.Size(80, 32)
$btnSelectNone.Anchor = 'Bottom,Left'
$form.Controls.Add($btnSelectNone)

$btnRefresh = New-Object System.Windows.Forms.Button
$btnRefresh.Text = '重新读取剪贴板'
$btnRefresh.Location = New-Object System.Drawing.Point(210, 414)
$btnRefresh.Size = New-Object System.Drawing.Size(120, 32)
$btnRefresh.Anchor = 'Bottom,Left'
$form.Controls.Add($btnRefresh)

$btnOpenWinV = New-Object System.Windows.Forms.Button
$btnOpenWinV.Text = '弹出 Win+V'
$btnOpenWinV.Location = New-Object System.Drawing.Point(338, 414)
$btnOpenWinV.Size = New-Object System.Drawing.Size(96, 32)
$btnOpenWinV.Anchor = 'Bottom,Left'
$form.Controls.Add($btnOpenWinV)

$btnAddOnly = New-Object System.Windows.Forms.Button
$btnAddOnly.Text = '仅加入清单'
$btnAddOnly.Location = New-Object System.Drawing.Point(494, 414)
$btnAddOnly.Size = New-Object System.Drawing.Size(100, 32)
$btnAddOnly.Anchor = 'Bottom,Right'
$form.Controls.Add($btnAddOnly)

$btnAddAndSync = New-Object System.Windows.Forms.Button
$btnAddAndSync.Text = '加入并立即同步'
$btnAddAndSync.Location = New-Object System.Drawing.Point(602, 414)
$btnAddAndSync.Size = New-Object System.Drawing.Size(148, 32)
$btnAddAndSync.Anchor = 'Bottom,Right'
$btnAddAndSync.BackColor = [System.Drawing.Color]::FromArgb(26, 115, 232)
$btnAddAndSync.ForeColor = [System.Drawing.Color]::White
$btnAddAndSync.FlatStyle = 'Flat'
$form.Controls.Add($btnAddAndSync)

$script:currentCandidates = @()
$script:action = 'cancel'

$reload = {
    $checkedList.Items.Clear()
    $existing = Get-ExistingSources
    $scan = Get-Candidates -ExistingSet $existing -InitialPaths $ExtraPaths
    $script:currentCandidates = @($scan.Items)

    foreach ($it in $script:currentCandidates) {
        [void]$checkedList.Items.Add($it.Display, $it.DefaultCheck)
    }

    $histTip = if ($scan.HistoryEnabled) { 'Win+V 历史记录：已开启' } else { 'Win+V 历史记录：未开启（可点「弹出 Win+V」开启）' }
    if ($script:currentCandidates.Count -eq 0) {
        $cbKind = '空'
        try {
            if ([System.Windows.Forms.Clipboard]::ContainsImage()) { $cbKind = '图片/截图（不是文件或路径）' }
            elseif ([System.Windows.Forms.Clipboard]::ContainsText()) { $cbKind = '普通文本（未包含本地磁盘路径）' }
            elseif ([System.Windows.Forms.Clipboard]::ContainsFileDropList()) { $cbKind = '文件对象' }
        } catch { }
        $errTip = if ([string]::IsNullOrWhiteSpace($scan.LastError)) { '' } else { " | 错误：$($scan.LastError)" }
        $lblStatus.Text = "未检测到本地路径（当前剪贴板为：$cbKind）。`r`n请先在资源管理器按 Ctrl+C 或「复制文件地址」，再点「重新读取剪贴板」。 | $histTip$errTip"
    } else {
        $addableCount = @($script:currentCandidates | Where-Object { $_.CanCheck }).Count
        $lblStatus.Text = "共检测到 $($script:currentCandidates.Count) 条路径，其中 $addableCount 条为可新增项。`r`n$histTip"
    }
}

$btnSelectAll.Add_Click({
    for ($i = 0; $i -lt $script:currentCandidates.Count; $i++) {
        $checkedList.SetItemChecked($i, $script:currentCandidates[$i].CanCheck)
    }
})

$btnSelectNone.Add_Click({
    for ($i = 0; $i -lt $checkedList.Items.Count; $i++) {
        $checkedList.SetItemChecked($i, $false)
    }
})

$btnRefresh.Add_Click($reload)

$btnOpenWinV.Add_Click({
    try {
        if (-not ('WinVHelper' -as [type])) {
            Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class WinVHelper {
    [DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
    public const byte VK_LWIN = 0x5B;
    public const byte VK_V    = 0x56;
    public const uint KEYEVENTF_KEYUP = 0x0002;
    public static void SendWinV() {
        keybd_event(VK_LWIN, 0, 0, UIntPtr.Zero);
        keybd_event(VK_V, 0, 0, UIntPtr.Zero);
        keybd_event(VK_V, 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
        keybd_event(VK_LWIN, 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
    }
}
"@
        }
        [WinVHelper]::SendWinV()
    } catch { }
})

$btnAddOnly.Add_Click({
    $script:action = 'add_only'
    $form.Close()
})

$btnAddAndSync.Add_Click({
    $script:action = 'add_and_sync'
    $form.Close()
})

$form.Add_Shown({
    & $reload
    $form.Activate()
})

[void]$form.ShowDialog()

if ($script:action -eq 'cancel') {
    exit 0
}

$selectedPaths = New-Object System.Collections.Generic.List[string]
for ($i = 0; $i -lt $checkedList.CheckedIndices.Count; $i++) {
    $idx = $checkedList.CheckedIndices[$i]
    $cand = $script:currentCandidates[$idx]
    if ($cand.CanCheck) {
        $selectedPaths.Add($cand.Path)
    }
}

if ($selectedPaths.Count -gt 0) {
    $parentDir = Split-Path -Path $ConfigFile -Parent
    if (-not (Test-Path -LiteralPath $parentDir)) {
        [void](New-Item -ItemType Directory -LiteralPath $parentDir -Force)
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $existingContent = ''
    if (Test-Path -LiteralPath $ConfigFile -PathType Leaf) {
        $existingContent = [System.IO.File]::ReadAllText($ConfigFile, [System.Text.Encoding]::UTF8)
    }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append($existingContent)
    if ($existingContent.Length -gt 0 -and -not $existingContent.EndsWith("`n")) {
        [void]$sb.AppendLine()
    }
    foreach ($p in $selectedPaths) {
        [void]$sb.AppendLine($p)
    }
    [System.IO.File]::WriteAllText($ConfigFile, $sb.ToString(), $utf8NoBom)
    Write-Host ("已追加 {0} 条路径到 {1}" -f $selectedPaths.Count, $ConfigFile) -ForegroundColor Green
} else {
    Write-Host '未勾选新增路径。' -ForegroundColor Yellow
}

if ($script:action -eq 'add_and_sync') {
    if (Test-Path -LiteralPath $SyncScript -PathType Leaf) {
        & $SyncScript -ConfigPath $ConfigPath
        Write-Host ''
        Read-Host '按回车键关闭窗口'
    } else {
        Write-Host "未找到同步脚本：$SyncScript" -ForegroundColor Red
        Read-Host '按回车键关闭窗口'
    }
}
