#Requires -Version 5.1
<#
.SYNOPSIS
    Install or uninstall the Windows Explorer "Send To -> Drive Safe Sync" shortcut.
#>

param(
    [switch]$Uninstall
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $OutputEncoding = [System.Text.Encoding]::UTF8
} catch { }

$SendToDir    = [Environment]::GetFolderPath('SendTo')
$ShortcutPath = Join-Path $SendToDir 'Drive Safe Sync.lnk'
$TargetBat    = Join-Path $PSScriptRoot 'Add-From-Clipboard.bat'

if ($Uninstall) {
    if (Test-Path -LiteralPath $ShortcutPath -PathType Leaf) {
        Add-Type -AssemblyName Microsoft.VisualBasic
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($ShortcutPath, 'OnlyErrorDialogs', 'SendToRecycleBin')
        Write-Host ("[已移至回收站] {0}" -f $ShortcutPath) -ForegroundColor Green
    } else {
        Write-Host '未找到已安装的「发送到」快捷方式。' -ForegroundColor Yellow
    }
    exit 0
}

if (-not (Test-Path -LiteralPath $TargetBat -PathType Leaf)) {
    Write-Host ("[错误] 未找到启动器：{0}" -f $TargetBat) -ForegroundColor Red
    exit 1
}

$wsh = New-Object -ComObject WScript.Shell
$sc = $wsh.CreateShortcut($ShortcutPath)
$sc.TargetPath = $TargetBat
$sc.WorkingDirectory = $PSScriptRoot
$sc.Description = '将选中的文件/文件夹加入 Drive Safe Sync 同步清单'
$sc.Save()

Write-Host ("[安装成功] {0}" -f $ShortcutPath) -ForegroundColor Green
Write-Host '现在可以在资源管理器右键任意文件/文件夹 -> 发送到 -> Drive Safe Sync！' -ForegroundColor Cyan
