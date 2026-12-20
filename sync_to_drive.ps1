#Requires -Version 5.1
<#
.SYNOPSIS
    One-way incremental sync tool that copies local files/folders listed in _sync_sources.txt
    into an isolated sync directory for Google Drive / cloud AI readers (e.g. Gemini).
    Sources are strictly read-only. Supports config.json overrides and generates _INDEX.md.
#>

param(
    [string]$ConfigPath = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $OutputEncoding = [System.Text.Encoding]::UTF8
} catch { }

$ScriptDir = [System.IO.Path]::GetFullPath($PSScriptRoot).TrimEnd('\')
if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $ScriptDir 'config.json'
}

# ==================== 默认配置与 config.json 加载 ====================
$cfg = @{
    syncRoot           = $ScriptDir
    sourcesFile        = '_sync_sources.txt'
    outputDirName      = 'synced'
    singleFilesDirName = 'files'
    indexFileName      = '_INDEX.md'
    generateIndex      = $true
    maxFileSizeMB      = 20
    excludedDirs       = @(
        '.git', '.svn', '.vscode', '.idea', 'node_modules', '__pycache__',
        'build', 'dist', 'out', 'target', 'Objects', 'Listings',
        'DebugConfig', 'RTE', 'venv', '.venv'
    )
    excludedExtensions = @(
        '.exe', '.dll', '.so', '.o', '.obj', '.axf', '.bin', '.hex', '.elf',
        '.zip', '.rar', '.7z', '.mp4', '.mov', '.SLDPRT', '.SLDASM', '.SLDDRW', '.psd'
    )
}

if (Test-Path -LiteralPath $ConfigPath -PathType Leaf) {
    $userCfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($key in @($cfg.Keys)) {
        $prop = $userCfg.PSObject.Properties[$key]
        if ($null -ne $prop -and $null -ne $prop.Value) {
            if ($key -eq 'syncRoot' -and [string]::IsNullOrWhiteSpace([string]$prop.Value)) { continue }
            $cfg[$key] = $prop.Value
        }
    }
}

$SyncRoot = [System.IO.Path]::GetFullPath([string]$cfg.syncRoot).TrimEnd('\')
$SourcesFile = if ([System.IO.Path]::IsPathRooted([string]$cfg.sourcesFile)) {
    [string]$cfg.sourcesFile
} else {
    Join-Path $SyncRoot ([string]$cfg.sourcesFile)
}
$SyncedDir = Join-Path $SyncRoot ([string]$cfg.outputDirName)
$FilesDir  = Join-Path $SyncedDir ([string]$cfg.singleFilesDirName)
$IndexFile = Join-Path $SyncedDir ([string]$cfg.indexFileName)
$MaxFileSizeBytes = [long]([double]$cfg.maxFileSizeMB * 1MB)

$ExcludedDirSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($d in @($cfg.excludedDirs)) {
    if (-not [string]::IsNullOrWhiteSpace([string]$d)) { [void]$ExcludedDirSet.Add([string]$d) }
}

$ExcludedExtSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($e in @($cfg.excludedExtensions)) {
    if (-not [string]::IsNullOrWhiteSpace([string]$e)) { [void]$ExcludedExtSet.Add([string]$e) }
}

# ==================== 统计与辅助函数 ====================
$stats = @{
    Copied        = 0
    Unchanged     = 0
    SkippedSize   = 0
    SkippedExt    = 0
    SkippedDir    = 0
    SkippedSource = 0
}
$sourceRecords = New-Object System.Collections.Generic.List[string]
$usedSingleFileNames = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$usedFolderNames     = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)

function Format-FileSize {
    param([long]$Bytes)
    if ($Bytes -ge 1MB) { return ('{0:N2} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N1} KB' -f ($Bytes / 1KB)) }
    return ('{0} B' -f $Bytes)
}

function Ensure-Directory {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        [void](New-Item -ItemType Directory -LiteralPath $Path -Force)
    }
}

function Test-IsInsideDir {
    param([string]$FullPath, [string]$BaseDir)
    $norm = [System.IO.Path]::GetFullPath($FullPath).TrimEnd('\')
    $base = [System.IO.Path]::GetFullPath($BaseDir).TrimEnd('\')
    if ($norm.Equals($base, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $norm.StartsWith($base + '\', [System.StringComparison]::OrdinalIgnoreCase)
}

function Copy-SingleFileIfChanged {
    param(
        [System.IO.FileInfo]$SourceFile,
        [string]$DestPath
    )

    if ($ExcludedExtSet.Contains($SourceFile.Extension)) {
        $stats.SkippedExt++
        return 'skipped_ext'
    }

    if ($SourceFile.Length -gt $MaxFileSizeBytes) {
        $stats.SkippedSize++
        Write-Host ("[跳过-超过 {0}MB] {1} ({2})" -f $cfg.maxFileSizeMB, $SourceFile.FullName, (Format-FileSize $SourceFile.Length)) -ForegroundColor Yellow
        return 'skipped_size'
    }

    $destDir = Split-Path -Path $DestPath -Parent
    Ensure-Directory -Path $destDir

    $needCopy = $true
    if (Test-Path -LiteralPath $DestPath -PathType Leaf) {
        $destItem = Get-Item -LiteralPath $DestPath -Force
        if (($destItem.Length -eq $SourceFile.Length) -and
            ([Math]::Abs(($destItem.LastWriteTimeUtc - $SourceFile.LastWriteTimeUtc).TotalSeconds) -lt 2)) {
            $needCopy = $false
        }
    }

    if ($needCopy) {
        Copy-Item -LiteralPath $SourceFile.FullName -Destination $DestPath -Force
        $stats.Copied++
        return 'copied'
    } else {
        $stats.Unchanged++
        return 'unchanged'
    }
}

function Sync-DirectoryRecursive {
    param(
        [string]$SourceDir,
        [string]$DestDir
    )

    Ensure-Directory -Path $DestDir

    $entries = @(Get-ChildItem -LiteralPath $SourceDir -Force -ErrorAction Stop)
    foreach ($entry in $entries) {
        if ($entry.PSIsContainer) {
            if ($ExcludedDirSet.Contains($entry.Name)) {
                $stats.SkippedDir++
                continue
            }
            if ($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                Write-Host ("[跳过-链接目录] {0}" -f $entry.FullName) -ForegroundColor Yellow
                $stats.SkippedDir++
                continue
            }
            if (Test-IsInsideDir -FullPath $entry.FullName -BaseDir $SyncRoot) {
                Write-Host ("[警告-嵌套目录] {0}" -f $entry.FullName) -ForegroundColor Yellow
                $stats.SkippedDir++
                continue
            }
            $childDest = Join-Path $DestDir $entry.Name
            Sync-DirectoryRecursive -SourceDir $entry.FullName -DestDir $childDest
        } else {
            $destFile = Join-Path $DestDir $entry.Name
            [void](Copy-SingleFileIfChanged -SourceFile $entry -DestPath $destFile)
        }
    }
}

# ==================== 主流程 ====================
Write-Host '========================================' -ForegroundColor Cyan
Write-Host '  Drive Safe Sync - 单向增量安全同步工具' -ForegroundColor Cyan
Write-Host "  隔离同步根目录: $SyncRoot" -ForegroundColor Cyan
Write-Host "  路径清单文件:   $SourcesFile" -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan

Ensure-Directory -Path $SyncRoot
Ensure-Directory -Path $SyncedDir

# 首次运行自动创建清单模板
if (-not (Test-Path -LiteralPath $SourcesFile -PathType Leaf)) {
    $template = @(
        '# 每行填写一个需要同步的本地文件或文件夹的绝对路径',
        '# 以 # 开头的行为注释，空行会被忽略',
        '# 支持直接粘贴带双引号的地址（资源管理器「复制文件地址」）'
    ) -join "`r`n"
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($SourcesFile, $template + "`r`n", $utf8NoBom)
    Write-Host ("[提示] 已自动创建路径清单模板：{0}" -f $SourcesFile) -ForegroundColor Yellow
}

$rawLines = [System.IO.File]::ReadAllLines($SourcesFile, [System.Text.Encoding]::UTF8)

foreach ($rawLine in $rawLines) {
    $line = $rawLine.Trim()
    if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('#')) { continue }

    $line = $line.Trim('"').Trim("'").Trim()
    if ([string]::IsNullOrWhiteSpace($line)) { continue }

    if (-not (Test-Path -LiteralPath $line)) {
        Write-Host ("[警告-路径不存在，已跳过] {0}" -f $line) -ForegroundColor Yellow
        $sourceRecords.Add("- [跳过-不存在] ``$line``")
        $stats.SkippedSource++
        continue
    }

    $item = Get-Item -LiteralPath $line -Force
    $fullPath = [System.IO.Path]::GetFullPath($item.FullName).TrimEnd('\')

    if ((Test-IsInsideDir -FullPath $fullPath -BaseDir $SyncRoot) -or
        (Test-IsInsideDir -FullPath $fullPath -BaseDir $SyncedDir)) {
        Write-Host ("[警告-禁止嵌套同步根目录，已跳过] {0}" -f $fullPath) -ForegroundColor Yellow
        $sourceRecords.Add("- [跳过-嵌套目录] ``$fullPath``")
        $stats.SkippedSource++
        continue
    }

    if ($item.PSIsContainer) {
        $folderName = $item.Name
        if ($usedFolderNames.ContainsKey($folderName) -and
            (-not $usedFolderNames[$folderName].Equals($fullPath, [System.StringComparison]::OrdinalIgnoreCase))) {
            $parentName = Split-Path -Path (Split-Path -Path $fullPath -Parent) -Leaf
            if ([string]::IsNullOrWhiteSpace($parentName)) { $parentName = 'dup' }
            $folderName = "${parentName}_${folderName}"
        }
        $usedFolderNames[$folderName] = $fullPath

        $targetDir = Join-Path $SyncedDir $folderName
        Write-Host ("[同步目录] {0} -> {1}\{2}\" -f $fullPath, $cfg.outputDirName, $folderName) -ForegroundColor Green
        Sync-DirectoryRecursive -SourceDir $fullPath -DestDir $targetDir
        $sourceRecords.Add("- [目录] ``$fullPath`` -> ``$($cfg.outputDirName)/$folderName/``")
    } else {
        Ensure-Directory -Path $FilesDir
        $fileName = $item.Name
        if ($usedSingleFileNames.ContainsKey($fileName) -and
            (-not $usedSingleFileNames[$fileName].Equals($fullPath, [System.StringComparison]::OrdinalIgnoreCase))) {
            $parentName = $item.Directory.Name
            if ([string]::IsNullOrWhiteSpace($parentName)) { $parentName = 'dup' }
            $fileName = "${parentName}_${fileName}"
        }
        $usedSingleFileNames[$fileName] = $fullPath

        $targetFile = Join-Path $FilesDir $fileName
        $res = Copy-SingleFileIfChanged -SourceFile $item -DestPath $targetFile
        if ($res -eq 'copied' -or $res -eq 'unchanged') {
            Write-Host ("[同步文件] {0} -> {1}\{2}\{3} ({4})" -f $fullPath, $cfg.outputDirName, $cfg.singleFilesDirName, $fileName, $res) -ForegroundColor Green
            $sourceRecords.Add("- [文件] ``$fullPath`` -> ``$($cfg.outputDirName)/$($cfg.singleFilesDirName)/$fileName``")
        } else {
            $sourceRecords.Add("- [跳过-$res] ``$fullPath``")
        }
    }
}

# ==================== 生成 _INDEX.md ====================
if ([bool]$cfg.generateIndex) {
    $nowStr = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('# Drive Safe Sync 索引 (_INDEX)')
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("- **最后同步时间**: $nowStr")
    [void]$sb.AppendLine("- **隔离同步根目录**: ``$SyncRoot``")
    [void]$sb.AppendLine(('- **本次统计**: 复制/更新 {0} 个文件，未变化 {1} 个，跳过超限(>{2}MB) {3} 个，跳过黑名单扩展名 {4} 个，跳过黑名单/嵌套目录 {5} 个，跳过无效来源 {6} 条' -f $stats.Copied, $stats.Unchanged, $cfg.maxFileSizeMB, $stats.SkippedSize, $stats.SkippedExt, $stats.SkippedDir, $stats.SkippedSource))
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("## 来源清单 (``$($cfg.sourcesFile)``)")
    [void]$sb.AppendLine()
    if ($sourceRecords.Count -eq 0) {
        [void]$sb.AppendLine("_（当前清单暂无启用的同步项，请在 ``$($cfg.sourcesFile)`` 中添加路径或运行 Add-From-Clipboard.bat）_")
    } else {
        foreach ($rec in $sourceRecords) {
            [void]$sb.AppendLine($rec)
        }
    }
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("## ``$($cfg.outputDirName)/`` 文件树")
    [void]$sb.AppendLine()

    $syncedFiles = @(Get-ChildItem -LiteralPath $SyncedDir -Recurse -File -Force |
        Where-Object { -not $_.FullName.Equals($IndexFile, [System.StringComparison]::OrdinalIgnoreCase) } |
        Sort-Object FullName)

    if ($syncedFiles.Count -eq 0) {
        [void]$sb.AppendLine("_（当前 ``$($cfg.outputDirName)/`` 目录为空）_")
    } else {
        [void]$sb.AppendLine('```text')
        foreach ($f in $syncedFiles) {
            $rel = $f.FullName.Substring($SyncedDir.Length + 1).Replace('\', '/')
            [void]$sb.AppendLine(('{0}  ({1})' -f $rel, (Format-FileSize $f.Length)))
        }
        [void]$sb.AppendLine('```')
    }

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($IndexFile, $sb.ToString(), $utf8NoBom)
    Write-Host ("索引已更新: {0}" -f $IndexFile) -ForegroundColor Cyan
}

Write-Host ''
Write-Host ("同步完成！复制/更新: {0} | 未变化: {1} | 跳过(>{2}MB): {3} | 跳过(扩展名): {4} | 跳过(目录): {5}" -f $stats.Copied, $stats.Unchanged, $cfg.maxFileSizeMB, $stats.SkippedSize, $stats.SkippedExt, $stats.SkippedDir) -ForegroundColor Cyan
