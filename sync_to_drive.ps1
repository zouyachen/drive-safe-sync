#Requires -Version 5.1
<#
.SYNOPSIS
    One-way incremental sync tool that copies user-selected local files/folders
    into a dedicated output directory for cloud drive sync (tested with Google Drive).
    Sources are strictly read-only. Includes built-in sensitive file exclusions,
    DryRun preview mode, atomic copy, single-instance lock, and sanitized _INDEX.md.
#>

param(
    [string]$ConfigPath = '',
    [switch]$DryRun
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

# ==================== 内置安全默认值 ====================
$DefaultExcludedDirs = @(
    '.git', '.svn', '.hg', '.vscode', '.idea',
    '.ssh', '.aws', '.azure', '.kube', '.gnupg',
    'node_modules', '__pycache__', 'build', 'dist', 'out', 'target',
    'Objects', 'Listings', 'DebugConfig', 'RTE', 'venv', '.venv'
)

$DefaultExcludedExtensions = @(
    # 密钥、证书、数据库、日志与备份
    '.key', '.pem', '.pfx', '.p12', '.ppk',
    '.db', '.sqlite', '.sqlite3', '.log', '.bak', '.dump',
    # 编译产物、压缩包与大体积媒体/CAD
    '.exe', '.dll', '.so', '.o', '.obj', '.axf', '.bin', '.hex', '.elf',
    '.zip', '.rar', '.7z', '.mp4', '.mov', '.SLDPRT', '.SLDASM', '.SLDDRW', '.psd'
)

$DefaultExcludedFilePatterns = @(
    '.env', '.env.*', '.envrc',
    '.npmrc', '.pypirc', '.netrc',
    'id_rsa', 'id_ed25519', 'id_ecdsa',
    'credentials.json', 'secrets.json', 'token.json'
)

$cfg = @{
    syncRoot             = $ScriptDir
    sourcesFile          = '_sync_sources.txt'
    outputDirName        = 'synced'
    singleFilesDirName   = 'files'
    indexFileName        = '_INDEX.md'
    generateIndex        = $true
    maxFileSizeMB        = 20
    excludedDirs         = @()
    excludedExtensions   = @()
    excludedFilePatterns = @()
}

if (Test-Path -LiteralPath $ConfigPath -PathType Leaf) {
    $rawCfgText = [System.IO.File]::ReadAllText($ConfigPath, [System.Text.Encoding]::UTF8)
    $userCfg = $rawCfgText | ConvertFrom-Json
    foreach ($key in @('syncRoot', 'sourcesFile', 'outputDirName', 'singleFilesDirName', 'indexFileName', 'generateIndex', 'maxFileSizeMB')) {
        $prop = $userCfg.PSObject.Properties[$key]
        if ($null -ne $prop -and $null -ne $prop.Value) {
            if ($key -eq 'syncRoot' -and [string]::IsNullOrWhiteSpace([string]$prop.Value)) { continue }
            $cfg[$key] = $prop.Value
        }
    }
    foreach ($listKey in @('excludedDirs', 'excludedExtensions', 'excludedFilePatterns')) {
        $prop = $userCfg.PSObject.Properties[$listKey]
        if ($null -ne $prop -and $null -ne $prop.Value) {
            $cfg[$listKey] = @($prop.Value)
        }
    }
}

$SyncRoot = [System.IO.Path]::GetFullPath([string]$cfg.syncRoot).TrimEnd('\')
# 相对路径的 sourcesFile 以脚本所在目录为基准，避免清单进入云盘同步目录
$SourcesFile = if ([System.IO.Path]::IsPathRooted([string]$cfg.sourcesFile)) {
    [string]$cfg.sourcesFile
} else {
    Join-Path $ScriptDir ([string]$cfg.sourcesFile)
}
$SyncedDir = [System.IO.Path]::GetFullPath((Join-Path $SyncRoot ([string]$cfg.outputDirName))).TrimEnd('\')
$FilesDir  = Join-Path $SyncedDir ([string]$cfg.singleFilesDirName)
$IndexFile = Join-Path $SyncedDir ([string]$cfg.indexFileName)
$MaxFileSizeBytes = [long]([double]$cfg.maxFileSizeMB * 1MB)

# 内置规则始终生效，用户自定义规则默认追加
$ExcludedDirSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($d in @($DefaultExcludedDirs + @($cfg.excludedDirs))) {
    if (-not [string]::IsNullOrWhiteSpace([string]$d)) { [void]$ExcludedDirSet.Add([string]$d) }
}

$ExcludedExtSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($e in @($DefaultExcludedExtensions + @($cfg.excludedExtensions))) {
    if (-not [string]::IsNullOrWhiteSpace([string]$e)) { [void]$ExcludedExtSet.Add([string]$e) }
}

$ExcludedFilePatterns = @(
    ($DefaultExcludedFilePatterns + @($cfg.excludedFilePatterns)) |
    Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
    Select-Object -Unique
)

# ==================== 统计与辅助函数 ====================
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$stats = @{
    Added         = 0
    Updated       = 0
    Unchanged     = 0
    PlannedBytes  = [long]0
    SkippedSize   = 0
    SkippedSecret = 0
    SkippedExt    = 0
    SkippedDir    = 0
    SkippedLink   = 0
    SkippedSource = 0
    Failed        = 0
}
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
        [void](New-Item -ItemType Directory -Path $Path -Force)
    }
}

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

function Get-MutexName {
    param([string]$Key)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Key.ToLowerInvariant())
        $hash = [System.BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').Substring(0, 16)
        return "Local\DriveSafeSync_$hash"
    } finally {
        $sha.Dispose()
    }
}

function Copy-SingleFileIfChanged {
    param(
        [System.IO.FileInfo]$SourceFile,
        [string]$DestPath
    )

    if ($SourceFile.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        $stats.SkippedLink++
        Write-Host ("[跳过-文件链接] {0}" -f $SourceFile.Name) -ForegroundColor Yellow
        return 'skipped_link'
    }

    if (Test-MatchesExcludedPattern -FileName $SourceFile.Name) {
        $stats.SkippedSecret++
        return 'skipped_secret'
    }

    if ($ExcludedExtSet.Contains($SourceFile.Extension)) {
        $stats.SkippedExt++
        return 'skipped_ext'
    }

    if ($SourceFile.Length -gt $MaxFileSizeBytes) {
        $stats.SkippedSize++
        Write-Host ("[跳过-超过 {0}MB] {1} ({2})" -f $cfg.maxFileSizeMB, $SourceFile.Name, (Format-FileSize $SourceFile.Length)) -ForegroundColor Yellow
        return 'skipped_size'
    }

    # 校验最终目标路径严格位于输出目录内
    $resolvedDest = [System.IO.Path]::GetFullPath($DestPath)
    if (-not (Test-IsInsideDir -FullPath $resolvedDest -BaseDir $SyncedDir)) {
        $stats.Failed++
        Write-Host '[错误-目标路径越界，已阻止写入]' -ForegroundColor Red
        return 'failed'
    }

    $exists = Test-Path -LiteralPath $resolvedDest -PathType Leaf
    $needCopy = $true
    if ($exists) {
        $destItem = Get-Item -LiteralPath $resolvedDest -Force
        if (($destItem.Length -eq $SourceFile.Length) -and
            ([Math]::Abs(($destItem.LastWriteTimeUtc - $SourceFile.LastWriteTimeUtc).TotalSeconds) -lt 2)) {
            $needCopy = $false
        }
    }

    if (-not $needCopy) {
        $stats.Unchanged++
        return 'unchanged'
    }

    $stats.PlannedBytes += $SourceFile.Length

    if ($DryRun) {
        if ($exists) { $stats.Updated++ } else { $stats.Added++ }
        return $(if ($exists) { 'would_update' } else { 'would_add' })
    }

    try {
        $destDir = Split-Path -Path $resolvedDest -Parent
        Ensure-Directory -Path $destDir
        # 先写入同目录临时文件，完成后替换，防止失败破坏已有文件
        $tmpPath = "$resolvedDest.dss_tmp"
        Copy-Item -LiteralPath $SourceFile.FullName -Destination $tmpPath -Force
        Move-Item -LiteralPath $tmpPath -Destination $resolvedDest -Force
        if ($exists) { $stats.Updated++ } else { $stats.Added++ }
        return $(if ($exists) { 'updated' } else { 'added' })
    } catch {
        $stats.Failed++
        $tmpCleanup = "$resolvedDest.dss_tmp"
        if (Test-Path -LiteralPath $tmpCleanup -PathType Leaf) {
            try { Remove-Item -LiteralPath $tmpCleanup -Force } catch { }
        }
        Write-Host ("[失败] {0}: {1}" -f $SourceFile.Name, $_.Exception.Message) -ForegroundColor Red
        return 'failed'
    }
}

function Sync-DirectoryRecursive {
    param(
        [string]$SourceDir,
        [string]$DestDir
    )

    if (-not $DryRun) {
        Ensure-Directory -Path $DestDir
    }

    $entries = @(Get-ChildItem -LiteralPath $SourceDir -Force -ErrorAction Stop)
    foreach ($entry in $entries) {
        if ($entry.PSIsContainer) {
            if ($ExcludedDirSet.Contains($entry.Name)) {
                $stats.SkippedDir++
                continue
            }
            if ($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                $stats.SkippedLink++
                Write-Host ("[跳过-目录链接] {0}" -f $entry.Name) -ForegroundColor Yellow
                continue
            }
            if ((Test-IsInsideDir -FullPath $entry.FullName -BaseDir $SyncRoot) -or
                (Test-IsInsideDir -FullPath $entry.FullName -BaseDir $SyncedDir)) {
                $stats.SkippedDir++
                Write-Host ("[警告-嵌套目录] {0}" -f $entry.Name) -ForegroundColor Yellow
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

# ==================== 单实例互斥锁 ====================
$mutex = New-Object System.Threading.Mutex($false, (Get-MutexName -Key $SyncedDir))
$lockAcquired = $false
try {
    $lockAcquired = $mutex.WaitOne(0, $false)
    if (-not $lockAcquired) {
        Write-Host '已有同步任务正在运行，请等待当前任务完成。' -ForegroundColor Yellow
        exit 2
    }

    $modeLabel = if ($DryRun) { '[预览模式 DryRun - 不会写入任何文件]' } else { '[正式单向增量复制]' }
    Write-Host '========================================' -ForegroundColor Cyan
    Write-Host "  Drive Safe Sync $modeLabel" -ForegroundColor Cyan
    Write-Host "  输出目录: $SyncedDir" -ForegroundColor Cyan
    Write-Host "  来源清单: $SourcesFile" -ForegroundColor Cyan
    Write-Host '========================================' -ForegroundColor Cyan

    if (-not $DryRun) {
        Ensure-Directory -Path $SyncRoot
        Ensure-Directory -Path $SyncedDir
    }

    if (-not (Test-Path -LiteralPath $SourcesFile -PathType Leaf)) {
        if (-not $DryRun) {
            $template = @(
                '# 每行填写一个需要同步的本地文件或文件夹的绝对路径',
                '# 以 # 开头的行为注释，空行会被忽略',
                '# 支持直接粘贴带双引号的地址（资源管理器「复制文件地址」）'
            ) -join "`r`n"
            $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
            [System.IO.File]::WriteAllText($SourcesFile, $template + "`r`n", $utf8NoBom)
        }
        Write-Host ("[提示] 尚未找到路径清单：{0}（请先通过 Add-From-Clipboard.bat 添加或手动填写）" -f $SourcesFile) -ForegroundColor Yellow
        exit 0
    }

    $rawLines = [System.IO.File]::ReadAllLines($SourcesFile, [System.Text.Encoding]::UTF8)

    foreach ($rawLine in $rawLines) {
        $line = $rawLine.Trim()
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('#')) { continue }
        $line = $line.Trim('"').Trim("'").Trim()
        if ([string]::IsNullOrWhiteSpace($line)) { continue }

        if (-not (Test-Path -LiteralPath $line)) {
            Write-Host ("[警告-路径不存在，已跳过] {0}" -f $line) -ForegroundColor Yellow
            $stats.SkippedSource++
            continue
        }

        $item = Get-Item -LiteralPath $line -Force
        $fullPath = [System.IO.Path]::GetFullPath($item.FullName).TrimEnd('\')

        if ((Test-IsInsideDir -FullPath $fullPath -BaseDir $SyncRoot) -or
            (Test-IsInsideDir -FullPath $fullPath -BaseDir $SyncedDir)) {
            Write-Host ("[警告-禁止嵌套同步根目录，已跳过] {0}" -f $fullPath) -ForegroundColor Yellow
            $stats.SkippedSource++
            continue
        }

        if ($item.PSIsContainer) {
            $folderName = $item.Name
            if ($usedFolderNames.ContainsKey($folderName) -and
                (-not $usedFolderNames[$folderName].Equals($fullPath, [System.StringComparison]::OrdinalIgnoreCase))) {
                $parentName = Split-Path -Path (Split-Path -Path $fullPath -Parent) -Leaf
                if ([string]::IsNullOrWhiteSpace($parentName)) { $parentName = 'dup' }
                $folderName = "${parentName}-${folderName}"
            }
            $usedFolderNames[$folderName] = $fullPath

            $targetDir = Join-Path $SyncedDir $folderName
            Write-Host ("[目录] {0} -> {1}\{2}\" -f $item.Name, $cfg.outputDirName, $folderName) -ForegroundColor Green
            Sync-DirectoryRecursive -SourceDir $fullPath -DestDir $targetDir
        } else {
            if (-not $DryRun) { Ensure-Directory -Path $FilesDir }
            $fileName = $item.Name
            if ($usedSingleFileNames.ContainsKey($fileName) -and
                (-not $usedSingleFileNames[$fileName].Equals($fullPath, [System.StringComparison]::OrdinalIgnoreCase))) {
                $parentName = $item.Directory.Name
                if ([string]::IsNullOrWhiteSpace($parentName)) { $parentName = 'dup' }
                $fileName = "${parentName}-${fileName}"
            }
            $usedSingleFileNames[$fileName] = $fullPath

            $targetFile = Join-Path $FilesDir $fileName
            $res = Copy-SingleFileIfChanged -SourceFile $item -DestPath $targetFile
            if ($res -eq 'skipped_secret' -or $res -eq 'skipped_ext') {
                Write-Host ("[跳过-规则排除] {0} ({1})" -f $item.Name, $res) -ForegroundColor Yellow
            } else {
                Write-Host ("[文件] {0} -> {1}\{2}\{3} ({4})" -f $item.Name, $cfg.outputDirName, $cfg.singleFilesDirName, $fileName, $res) -ForegroundColor Green
            }
        }
    }

    # ==================== 生成脱敏 _INDEX.md（仅含相对路径） ====================
    if ((-not $DryRun) -and [bool]$cfg.generateIndex) {
        $nowStr = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        $syncedFiles = @(Get-ChildItem -LiteralPath $SyncedDir -Recurse -File -Force |
            Where-Object {
                (-not $_.FullName.Equals($IndexFile, [System.StringComparison]::OrdinalIgnoreCase)) -and
                (-not $_.Name.EndsWith('.dss_tmp', [System.StringComparison]::OrdinalIgnoreCase))
            } |
            Sort-Object FullName)

        $sb = New-Object System.Text.StringBuilder
        [void]$sb.AppendLine('# Synced Workspace')
        [void]$sb.AppendLine()
        [void]$sb.AppendLine("- Updated: $nowStr")
        [void]$sb.AppendLine("- Files: $($syncedFiles.Count)")
        [void]$sb.AppendLine()

        if ($syncedFiles.Count -eq 0) {
            [void]$sb.AppendLine('_(Empty)_')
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
    }

    $sw.Stop()
    Write-Host ''
    if ($DryRun) {
        Write-Host ("预览完成（未写入任何文件） | 预计新增: {0} | 预计更新: {1} | 无需更新: {2} | 预计复制: {3}" -f $stats.Added, $stats.Updated, $stats.Unchanged, (Format-FileSize $stats.PlannedBytes)) -ForegroundColor Cyan
    } else {
        Write-Host ("本地复制完成 | 新增: {0} | 更新: {1} | 未变化: {2} | 失败: {3} | 耗时: {4:N2}s" -f $stats.Added, $stats.Updated, $stats.Unchanged, $stats.Failed, $sw.Elapsed.TotalSeconds) -ForegroundColor Cyan
        Write-Host '提示：云端上传进度请在云盘客户端中查看。移除清单来源不会自动删除已生成的旧副本。' -ForegroundColor DarkGray
    }
    Write-Host ("排除统计 | 敏感文件: {0} | 扩展名: {1} | 超过 {2}MB: {3} | 目录: {4} | 链接: {5} | 无效来源: {6}" -f $stats.SkippedSecret, $stats.SkippedExt, $cfg.maxFileSizeMB, $stats.SkippedSize, $stats.SkippedDir, $stats.SkippedLink, $stats.SkippedSource) -ForegroundColor Gray

    if ($stats.Failed -gt 0) { exit 1 }
    exit 0
} finally {
    if ($lockAcquired) {
        $mutex.ReleaseMutex()
    }
    $mutex.Dispose()
}
