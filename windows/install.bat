@echo off
chcp 65001 >nul
echo =========================================
echo   AgentPing Windows 安装与开机自启配置
echo =========================================

set "SRC=%~dp0.."
set "DEST=%LOCALAPPDATA%\AgentPing"

set "PYEXE="
for /f "delims=" %%i in ('where python 2^>nul') do (
  echo %%i | findstr /i "WindowsApps" >nul
  if errorlevel 1 (
    "%%i" -c "import sys; raise SystemExit(0 if sys.version_info >= (3,8) else 1)" >nul 2>nul
    if not errorlevel 1 (
      set "PYEXE=%%i"
      goto found_py
    )
  )
)
for /f "delims=" %%i in ('where py 2^>nul') do (
  "%%i" -3 -c "import sys; raise SystemExit(0 if sys.version_info >= (3,8) else 1)" >nul 2>nul
  if not errorlevel 1 (
    set "PYEXE=%%i"
    goto found_py
  )
)
echo [ERROR] 未检测到可用的 Python 3.8+（已忽略 Windows Store 占位符）。
echo 请前往 https://www.python.org/downloads/ 安装并勾选 Add Python to PATH。
pause
exit /b 1

:found_py
echo 使用 Python: %PYEXE%
echo [1/4] 正在复制文件到 %DEST% ...
if exist "%DEST%" rmdir /s /q "%DEST%"
mkdir "%DEST%"
xcopy /E /I /Y "%SRC%\engine" "%DEST%\engine" >nul
xcopy /E /I /Y "%SRC%\windows" "%DEST%\windows" >nul
copy /Y "%SRC%\README.md" "%DEST%\README.md" >nul

echo [2/4] 正在生成托盘图标...
"%PYEXE%" "%DEST%\engine\icon_gen.py" "%DEST%\windows\agentping.ico" >nul 2>nul

echo [3/4] 正在创建开机自启动快捷方式...
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$ws = New-Object -ComObject WScript.Shell; " ^
  "$s = $ws.CreateShortcut([Environment]::GetFolderPath('Startup') + '\AgentPing.lnk'); " ^
  "$s.TargetPath = 'wscript.exe'; " ^
  "$s.Arguments = '\"%DEST%\windows\launch.vbs\"'; " ^
  "$s.WorkingDirectory = '%DEST%'; " ^
  "if (Test-Path '%DEST%\windows\agentping.ico') { $s.IconLocation = '%DEST%\windows\agentping.ico' }; " ^
  "$s.Save()"

echo [4/4] 正在后台启动 AgentPing...
start "" wscript.exe "%DEST%\windows\launch.vbs"
timeout /t 2 /nobreak >nul
powershell -NoProfile -Command "$tok=(Get-Content '%DEST%\session.token' -Raw).Trim(); try { Invoke-RestMethod -Method Post -Uri 'http://127.0.0.1:47831/api/test' -Headers @{ 'Content-Type'='application/json'; 'X-AgentPing-Token'=$tok } -Body '{\"source\":\"antigravity\",\"status\":\"test\"}' | Out-Null } catch {}"

echo.
echo 安装完成！右下角系统托盘已出现 AgentPing 图标，双击可打开设置面板。
pause
