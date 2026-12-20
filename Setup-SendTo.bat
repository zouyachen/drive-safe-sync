@echo off
chcp 65001 >nul
echo [1] Install Explorer "Send To -> Drive Safe Sync"
echo [2] Uninstall Explorer "Send To -> Drive Safe Sync"
echo.
set /p choice=Select 1 or 2: 
if "%choice%"=="1" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install_sendto.ps1"
) else if "%choice%"=="2" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install_sendto.ps1" -Uninstall
) else (
  echo Cancelled.
)
echo.
pause
