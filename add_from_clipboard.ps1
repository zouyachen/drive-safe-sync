#Requires -Version 5.1
<#
.SYNOPSIS
    GUI selector to add local file/folder paths into _sync_sources.txt.
    Privacy-first defaults:
      - Automatically reads "Send To" arguments and current clipboard (valid local paths only)
      - Win+V clipboard history is NEVER read automatically; only when user clicks the button
      - Blocks nested paths and flags sensitive files/extensions consistently with sync_to_drive.ps1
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

# 内置敏感规则（与 sync_to_drive.ps1 保持一致）
$DefaultExcludedExtensions = @(
    '.key', '.pem', '.pfx', '.p12', '.ppk',
    '.db', '.sqlite', '.sqlite3', '.log', '.bak', '.dump',
    '.exe', '.dll', '.so', '.o', '.obj', '.axf', '.bin', '.hex', '.elf',
    '.zip', '.rar', '.7z', '.mp4', '.mov', '.SLDPRT', '.SLDASM', '.SLDDRW', '.psd'
)
$DefaultExcludedFilePatterns = @(
    '.env', '.env.*', '.envrc',
    '.npmrc', '.pypirc', '.netrc',
    'id_rsa', 'id_ed25519', 'id_ecdsa',
    'credentials.json', 'secrets.json', 'token.json'
)

$SyncRoot = $ScriptDir
$SourcesFileName = '_sync_sources.txt'
$OutputDirName = 'synced'
$ExtraExcludedExt = @()
$ExtraExcludedPatterns = @()

if (Test-Path -LiteralPath $ConfigPath -PathType Leaf) {
    $userCfg = ([System.IO.File]::ReadAllText($ConfigPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
    if ($null -ne $userCfg.PSObject.Properties['syncRoot'] -and -not [string]::IsNullOrWhiteSpace([string]$userCfg.syncRoot)) {
        $SyncRoot = [System.IO.Path]::GetFullPath([string]$userCfg.syncRoot).TrimEnd('\')
    }
    if ($null -ne $userCfg.PSObject.Properties['sourcesFile'] -and -not [string]::IsNullOrWhiteSpace([string]$userCfg.sourcesFile)) {
        $SourcesFileName = [string]$userCfg.sourcesFile
    }
    if ($null -ne $userCfg.PSObject.Properties['outputDirName'] -and -not [string]::IsNullOrWhiteSpace([string]$userCfg.outputDirName)) {
        $OutputDirName = [string]$userCfg.outputDirName
    }
    if ($null -ne $userCfg.PSObject.Properties['excludedExtensions'] -and $null -ne $userCfg.excludedExtensions) {
        $ExtraExcludedExt = @($userCfg.excludedExtensions)
    }
    if ($null -ne $userCfg.PSObject.Properties['excludedFilePatterns'] -and $null -ne $userCfg.excludedFilePatterns) {
        $ExtraExcludedPatterns = @($userCfg.excludedFilePatterns)
    }
}

$ConfigFile = if ([System.IO.Path]::IsPathRooted($SourcesFileName)) {
    $SourcesFileName
} else {
    Join-Path $ScriptDir $SourcesFileName
}
$SyncedDir = [System.IO.Path]::GetFullPath((Join-Path $SyncRoot $OutputDirName)).TrimEnd('\')

$ExcludedExtSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($e in @($DefaultExcludedExtensions + $ExtraExcludedExt)) {
    if (-not [string]::IsNullOrWhiteSpace([string]$e)) { [void]$ExcludedExtSet.Add([string]$e) }
}
$ExcludedFilePatterns = @(
    ($DefaultExcludedFilePatterns + $ExtraExcludedPatterns) |
    Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
    Select-Object -Unique
)

function Test-IsInsideDir {
    param([string]$FullPath, [string]$BaseDir)
    $norm = [System.IO.Path]::GetFullPath($FullPath).TrimEnd('\')
    $base = [System.IO.Path]::GetFullPath($BaseDir).TrimEnd('\')
    if ($norm.Equals($base, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $norm.StartsWith($base + '\', [System.StringComparison]::OrdinalIgnoreCase)
}

function Test-MatchesExcludedPattern {
    param([string]$FileName)
    foreach ($pat in $ExcludedFilePatterns) {
        if ($FileName -like $pat) { return $true }
    }
    return $false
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
    return ,$set
}

function Extract-PathsFromText {
    param([string]$Text)
    $results = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrWhiteSpace($Text)) { return ,$results }
    foreach ($raw in ($Text -split "`r?`n")) {
        $line = $raw.Trim().Trim('"').Trim("'").Trim()
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        # 仅接受本地盘符绝对路径（默认不接受 UNC 网络共享）
        if ($line -match '^[A-Za-z]:\\') {
            $results.Add($line)
        }
    }
    return ,$results
}

function Get-Candidates {
    param(
        [System.Collections.Generic.HashSet[string]]$ExistingSet,
        [string[]]$InitialPaths,
        [bool]$IncludeClipboardHistory
    )

    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $items = New-Object System.Collections.Generic.List[psobject]
    $lastError = ''
    $historyState = '未读取（点击下方按钮按需读取）'

    $addCandidate = {
        param([string]$RawPath, [string]$SourceLabel)
        $clean = $RawPath.Trim().Trim('"').Trim("'").Trim()
        if ([string]::IsNullOrWhiteSpace($clean)) { return }
        if ($clean -notmatch '^[A-Za-z]:\\') { return }

        $full = $clean
        try { $full = [System.IO.Path]::GetFullPath($clean).TrimEnd('\') } catch { }
        if (-not $seen.Add($full)) { return }

        $exists = Test-Path -LiteralPath $full
        $isDir = $false
        $isNested = $false
        $isReparse = $false
        if ($exists) {
            $itemObj = Get-Item -LiteralPath $full -Force
            $isDir = [bool]$itemObj.PSIsContainer
            $isReparse = [bool]($itemObj.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
            $isNested = (Test-IsInsideDir -FullPath $full -BaseDir $SyncRoot) -or
                        (Test-IsInsideDir -FullPath $full -BaseDir $SyncedDir)
        }
        $alreadyInList = ($null -ne $ExistingSet -and $ExistingSet.Contains($full))

        $kind = if ($isDir) { '目录' } else { '文件' }
        $status = '新增'
        $canCheck = $true
        $defaultCheck = $true

        if (-not $exists) {
            $status = '不存在'; $canCheck = $false; $defaultCheck = $false
        } elseif ($isReparse) {
            $status = '跳过链接'; $canCheck = $false; $defaultCheck = $false
        } elseif ($isNested) {
            $status = '禁止嵌套'; $canCheck = $false; $defaultCheck = $false
        } elseif ($alreadyInList) {
            $status = '已在清单'; $canCheck = $false; $defaultCheck = $false
        } elseif (-not $isDir) {
            $leaf = Split-Path -Path $full -Leaf
            $ext = [System.IO.Path]::GetExtension($leaf)
            if (Test-MatchesExcludedPattern -FileName $leaf) {
                $status = '敏感排除'; $canCheck = $false; $defaultCheck = $false
            } elseif ($ExcludedExtSet.Contains($ext)) {
                $status = '扩展名排除'; $canCheck = $false; $defaultCheck = $false
            }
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

    # 1. 资源管理器「发送到」传入项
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

    # 3. 当前剪贴板 - 纯文本路径（仅提取本地盘符路径，非路径文本直接忽略）
    try {
        if ([System.Windows.Forms.Clipboard]::ContainsText()) {
            $txt = [System.Windows.Forms.Clipboard]::GetText()
            foreach ($p in (Extract-PathsFromText -Text $txt)) {
                & $addCandidate $p '当前剪贴板-文本'
            }
        }
    } catch { $lastError = $_.Exception.Message }

    # 4. Windows Win+V 剪贴板历史（仅在用户主动点击按钮时读取）
    if ($IncludeClipboardHistory) {
        try {
            Add-Type -AssemblyName System.Runtime.WindowsRuntime
            [void][Windows.ApplicationModel.DataTransfer.Clipboard, Windows.ApplicationModel.DataTransfer, ContentType = WindowsRuntime]
            $enabled = [Windows.ApplicationModel.DataTransfer.Clipboard]::IsHistoryEnabled()
            if (-not $enabled) {
                $historyState = '系统 Win+V 历史记录未开启'
            } else {
                $historyState = '已按请求读取 Win+V 历史'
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
        } catch {
            $historyState = 'Win+V 读取失败'
            $lastError = $_.Exception.Message
        }
    }

    return [pscustomobject]@{
        Items        = $items
        HistoryState = $historyState
        LastError    = $lastError
    }
}

# ==================== 构建 WinForms 窗口 ====================
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Drive Safe Sync - 添加同步来源'
$form.Size = New-Object System.Drawing.Size(800, 500)
$form.MinimumSize = New-Object System.Drawing.Size(660, 400)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9.5)

$lblInfo = New-Object System.Windows.Forms.Label
$lblInfo.Location = New-Object System.Drawing.Point(14, 12)
$lblInfo.Size = New-Object System.Drawing.Size(756, 40)
$lblInfo.Anchor = 'Top,Left,Right'
$lblInfo.Text = "目标清单：$ConfigFile`r`n默认仅读取「发送到」与当前剪贴板中的本地路径；Win+V 历史仅在你点击按钮后才会读取。"
$form.Controls.Add($lblInfo)

$checkedList = New-Object System.Windows.Forms.CheckedListBox
$checkedList.Location = New-Object System.Drawing.Point(14, 58)
$checkedList.Size = New-Object System.Drawing.Size(756, 300)
$checkedList.Anchor = 'Top,Bottom,Left,Right'
$checkedList.CheckOnClick = $true
$checkedList.HorizontalScrollbar = $true
$form.Controls.Add($checkedList)

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Location = New-Object System.Drawing.Point(14, 366)
$lblStatus.Size = New-Object System.Drawing.Size(756, 40)
$lblStatus.Anchor = 'Bottom,Left,Right'
$lblStatus.ForeColor = [System.Drawing.Color]::DimGray
$form.Controls.Add($lblStatus)

$btnSelectAll = New-Object System.Windows.Forms.Button
$btnSelectAll.Text = '全选可加项'
$btnSelectAll.Location = New-Object System.Drawing.Point(14, 414)
$btnSelectAll.Size = New-Object System.Drawing.Size(96, 32)
$btnSelectAll.Anchor = 'Bottom,Left'
$form.Controls.Add($btnSelectAll)

$btnSelectNone = New-Object System.Windows.Forms.Button
$btnSelectNone.Text = '全不选'
$btnSelectNone.Location = New-Object System.Drawing.Point(116, 414)
$btnSelectNone.Size = New-Object System.Drawing.Size(72, 32)
$btnSelectNone.Anchor = 'Bottom,Left'
$form.Controls.Add($btnSelectNone)

$btnRefresh = New-Object System.Windows.Forms.Button
$btnRefresh.Text = '读取当前剪贴板'
$btnRefresh.Location = New-Object System.Drawing.Point(194, 414)
$btnRefresh.Size = New-Object System.Drawing.Size(116, 32)
$btnRefresh.Anchor = 'Bottom,Left'
$form.Controls.Add($btnRefresh)

$btnReadHistory = New-Object System.Windows.Forms.Button
$btnReadHistory.Text = '读取剪贴板历史'
$btnReadHistory.Location = New-Object System.Drawing.Point(316, 414)
$btnReadHistory.Size = New-Object System.Drawing.Size(116, 32)
$btnReadHistory.Anchor = 'Bottom,Left'
$form.Controls.Add($btnReadHistory)

$btnAddOnly = New-Object System.Windows.Forms.Button
$btnAddOnly.Text = '仅加入清单'
$btnAddOnly.Location = New-Object System.Drawing.Point(518, 414)
$btnAddOnly.Size = New-Object System.Drawing.Size(100, 32)
$btnAddOnly.Anchor = 'Bottom,Right'
$form.Controls.Add($btnAddOnly)

$btnAddAndSync = New-Object System.Windows.Forms.Button
$btnAddAndSync.Text = '加入并立即复制'
$btnAddAndSync.Location = New-Object System.Drawing.Point(626, 414)
$btnAddAndSync.Size = New-Object System.Drawing.Size(144, 32)
$btnAddAndSync.Anchor = 'Bottom,Right'
$btnAddAndSync.BackColor = [System.Drawing.Color]::FromArgb(26, 115, 232)
$btnAddAndSync.ForeColor = [System.Drawing.Color]::White
$btnAddAndSync.FlatStyle = 'Flat'
$form.Controls.Add($btnAddAndSync)

$script:currentCandidates = @()
$script:action = 'cancel'

$reload = {
    param([bool]$WithHistory = $false)
    $checkedList.Items.Clear()
    $existing = Get-ExistingSources
    $scan = Get-Candidates -ExistingSet $existing -InitialPaths $ExtraPaths -IncludeClipboardHistory $WithHistory
    $script:currentCandidates = @($scan.Items)

    foreach ($it in $script:currentCandidates) {
        [void]$checkedList.Items.Add($it.Display, $it.DefaultCheck)
    }

    $errTip = if ([string]::IsNullOrWhiteSpace($scan.LastError)) { '' } else { " | 错误：$($scan.LastError)" }
    if ($script:currentCandidates.Count -eq 0) {
        $lblStatus.Text = "未检测到有效的本地盘符路径（非路径文本已自动忽略）。`r`nWin+V 历史：$($scan.HistoryState)$errTip"
    } else {
        $addableCount = @($script:currentCandidates | Where-Object { $_.CanCheck }).Count
        $lblStatus.Text = "共检测到 $($script:currentCandidates.Count) 条路径，其中 $addableCount 条为可新增项。`r`nWin+V 历史：$($scan.HistoryState)$errTip"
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

$btnRefresh.Add_Click({ & $reload $false })
$btnReadHistory.Add_Click({ & $reload $true })

$btnAddOnly.Add_Click({
    $script:action = 'add_only'
    $form.Close()
})

$btnAddAndSync.Add_Click({
    $script:action = 'add_and_sync'
    $form.Close()
})

$form.Add_Shown({
    & $reload $false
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
        [void](New-Item -ItemType Directory -Path $parentDir -Force)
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
