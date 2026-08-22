@echo off
setlocal
chcp 65001 >nul
set "APP_ROOT=%~dp0"
set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
cd /d "%APP_ROOT%"

if not exist "%PS_EXE%" (
  echo Windows PowerShell not found: %PS_EXE%
  pause
  exit /b 1
)

"%PS_EXE%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%APP_ROOT%app\Start-WebUI.ps1"
if errorlevel 1 (
  echo.
  echo TG下载器 WebUI 启动失败，请查看上面的错误信息。
  pause
  exit /b 1
)

echo.
echo 启动成功；后台只在本机运行。此窗口将在 2 秒后关闭。
timeout /t 2 /nobreak >nul

endlocal
exit /b 0
