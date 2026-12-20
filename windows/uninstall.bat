@echo off
chcp 65001 >nul
echo 正在停止并卸载 AgentPing...
powershell -NoProfile -Command "Get-CimInstance Win32_Process | Where-Object { ($_.Name -in 'pythonw.exe','python.exe') -and $_.CommandLine -like '*engine.server*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }"
powershell -NoProfile -Command "Get-CimInstance Win32_Process | Where-Object { $_.Name -eq 'powershell.exe' -and $_.CommandLine -like '*AgentPingTray*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }"
del /f /q "%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\AgentPing.lnk" 2>nul
if exist "%LOCALAPPDATA%\AgentPing" rmdir /s /q "%LOCALAPPDATA%\AgentPing"
echo 卸载完成。
pause
