@echo off
chcp 65001 >nul
echo =========================================
echo   AgentPing Windows 安装与开机自启配置
echo =========================================

set "SRC=%~dp0.."
set "DEST=%LOCALAPPDATA%\AgentPing"

where python >nul 2>nul
if %ERRORLEVEL% NEQ 0 (
  where py >nul 2>nul
  if %ERRORLEVEL% NEQ 0 (
    echo [ERROR] 未检测到 Python 3，请先安装 Python 3.8+ 并勾选 Add Python to PATH。
    pause
    exit /b 1
  )
)

echo [1/3] 正在复制文件到 %DEST% ...
if exist "%DEST%" rmdir /s /q "%DEST%"
mkdir "%DEST%"
xcopy /E /I /Y "%SRC%\engine" "%DEST%\engine" >nul
xcopy /E /I /Y "%SRC%\windows" "%DEST%\windows" >nul
copy /Y "%SRC%\README.md" "%DEST%\README.md" >nul

echo [2/3] 正在创建开机自启动快捷方式...
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$ws = New-Object -ComObject WScript.Shell; " ^
  "$s = $ws.CreateShortcut([Environment]::GetFolderPath('Startup') + '\AgentPing.lnk'); " ^
  "$s.TargetPath = 'wscript.exe'; " ^
  "$s.Arguments = '\"%DEST%\windows\launch.vbs\"'; " ^
  "$s.WorkingDirectory = '%DEST%'; " ^
  "$s.Save()"

echo [3/3] 正在后台启动 AgentPing 并打开系统托盘...
start "" wscript.exe "%DEST%\windows\launch.vbs"
timeout /t 2 /nobreak >nul
powershell -NoProfile -Command "try { Invoke-RestMethod -Method Post -Uri 'http://127.0.0.1:47831/api/test' -ContentType 'application/json' -Body '{\"source\":\"antigravity\",\"status\":\"test\"}' | Out-Null } catch {}"

echo.
echo 安装完成！右下角系统托盘已出现 AgentPing 图标，双击可打开设置面板。
pause
