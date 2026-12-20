@echo off
chcp 65001 >nul
powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0add_from_clipboard.ps1" %*
if errorlevel 1 pause
