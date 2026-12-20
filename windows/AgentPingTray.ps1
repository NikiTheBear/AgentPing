$ErrorActionPreference = 'SilentlyContinue'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
$Port = 47831
$Url = "http://127.0.0.1:$Port/"

# Single-instance mutex
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, "Global\AgentPingTraySingleton", [ref]$createdNew)
if (-not $createdNew) {
  Start-Process $Url
  exit 0
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Locate Python 3
$PyExe = $null
foreach ($cand in @("pythonw.exe", "python.exe")) {
  $cmd = Get-Command $cand -ErrorAction SilentlyContinue
  if ($cmd) { $PyExe = $cmd.Source; break }
}
if (-not $PyExe) {
  [System.Windows.Forms.MessageBox]::Show("未找到 Python 3，请先从 python.org 安装 Python 3.8+ 并勾选 Add Python to PATH。", "AgentPing")
  exit 1
}

# Start engine in background without console window
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $PyExe
$psi.Arguments = "-m engine.server"
$psi.WorkingDirectory = $RootDir
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true
$psi.EnvironmentVariables["PYTHONPATH"] = $RootDir
$psi.EnvironmentVariables["PYTHONIOENCODING"] = "utf-8"
$engineProc = [System.Diagnostics.Process]::Start($psi)

function Open-Settings {
  $edge = "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"
  if (-not (Test-Path $edge)) { $edge = "${env:ProgramFiles}\Microsoft\Edge\Application\msedge.exe" }
  if (Test-Path $edge) {
    Start-Process -FilePath $edge -ArgumentList "--app=$Url", "--window-size=860,700"
  } else {
    Start-Process $Url
  }
}

$StartupLink = Join-Path ([Environment]::GetFolderPath("Startup")) "AgentPing.lnk"

$notify = New-Object System.Windows.Forms.NotifyIcon
$notify.Icon = [System.Drawing.SystemIcons]::Information
$notify.Text = "AgentPing · AI 任务完成提醒"
$notify.Visible = $true

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$statusItem = $menu.Items.Add("AgentPing · 正在监听 7 个工具")
$statusItem.Enabled = $false
[void]$menu.Items.Add("-")

$openItem = $menu.Items.Add("打开设置与监听面板…")
$openItem.Add_Click({ Open-Settings })

$testItem = $menu.Items.Add("发送测试提醒")
$testItem.Add_Click({
  try {
    Invoke-RestMethod -Method Post -Uri "${Url}api/test" -ContentType "application/json" -Body '{"source":"antigravity","status":"test"}' -TimeoutSec 3 | Out-Null
  } catch {}
})

$muteItem = $menu.Items.Add("静音")
$m0 = $muteItem.DropDownItems.Add("恢复提醒")
$m0.Add_Click({ try { Invoke-RestMethod -Method Post -Uri "${Url}api/mute" -ContentType "application/json" -Body '{"minutes":0}' | Out-Null; $statusItem.Text = "AgentPing · 正在监听 7 个工具" } catch {} })
$m30 = $muteItem.DropDownItems.Add("静音 30 分钟")
$m30.Add_Click({ try { Invoke-RestMethod -Method Post -Uri "${Url}api/mute" -ContentType "application/json" -Body '{"minutes":30}' | Out-Null; $statusItem.Text = "AgentPing · 已静音 (30m)" } catch {} })
$m60 = $muteItem.DropDownItems.Add("静音 1 小时")
$m60.Add_Click({ try { Invoke-RestMethod -Method Post -Uri "${Url}api/mute" -ContentType "application/json" -Body '{"minutes":60}' | Out-Null; $statusItem.Text = "AgentPing · 已静音 (1h)" } catch {} })
$mAll = $muteItem.DropDownItems.Add("长期静音")
$mAll.Add_Click({ try { Invoke-RestMethod -Method Post -Uri "${Url}api/mute" -ContentType "application/json" -Body '{"minutes":-1}' | Out-Null; $statusItem.Text = "AgentPing · 长期静音" } catch {} })

[void]$menu.Items.Add("-")
$autoItem = $menu.Items.Add("开机自动启动")
$autoItem.CheckOnClick = $true
$autoItem.Checked = (Test-Path $StartupLink)
$autoItem.Add_Click({
  $enable = $autoItem.Checked
  try {
    Invoke-RestMethod -Method Post -Uri "${Url}api/autostart" -ContentType "application/json" -Body (@{ enabled = $enable } | ConvertTo-Json) | Out-Null
  } catch {}
})

[void]$menu.Items.Add("-")
$exitItem = $menu.Items.Add("退出 AgentPing")
$exitItem.Add_Click({
  $notify.Visible = $false
  $notify.Dispose()
  if ($engineProc -and -not $engineProc.HasExited) { $engineProc.Kill() }
  [System.Windows.Forms.Application]::Exit()
})

$notify.ContextMenuStrip = $menu
$notify.Add_DoubleClick({ Open-Settings })

[System.Windows.Forms.Application]::Run()
$mutex.ReleaseMutex()
