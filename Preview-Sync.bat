@echo off
chcp 65001 >nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0sync_to_drive.ps1" -DryRun
echo.
pause
