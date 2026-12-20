$ErrorActionPreference = 'SilentlyContinue'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
$Port = 47831
$Url = "http://127.0.0.1:$Port/"
$DataDir = Join-Path $env:LOCALAPPDATA "AgentPing"
$TokenPath = Join-Path $DataDir "session.token"

# Single-instance mutex
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, "Global\AgentPingTraySingleton", [ref]$createdNew)
if (-not $createdNew) {
  Start-Process $Url
  exit 0
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

function Find-RealPython {
  foreach ($cand in @("pythonw.exe", "python.exe")) {
    $cmds = Get-Command $cand -All -ErrorAction SilentlyContinue
    foreach ($cmd in $cmds) {
      if ($cmd.Source -and $cmd.Source -notlike "*\WindowsApps\*") {
        return $cmd.Source
      }
    }
  }
  return $null
}

$PyExe = Find-RealPython
if (-not $PyExe) {
  [System.Windows.Forms.MessageBox]::Show("未找到可用的 Python 3（已跳过 Windows Store 占位程序），请从 python.org 安装 Python 3.8+ 并勾选 Add Python to PATH。", "AgentPing")
  exit 1
}

function Get-ApiHeaders {
  $h = @{ "Content-Type" = "application/json" }
  if (Test-Path -LiteralPath $TokenPath) {
    $tok = (Get-Content -LiteralPath $TokenPath -Raw -Encoding UTF8).Trim()
    if ($tok) { $h["X-AgentPing-Token"] = $tok }
  }
  return $h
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
    Start-Process -FilePath $edge -ArgumentList "--app=$Url", "--window-size=840,720"
  } else {
    Start-Process $Url
  }
}

$StartupLink = Join-Path ([Environment]::GetFolderPath("Startup")) "AgentPing.lnk"
$IcoPath = Join-Path $ScriptDir "agentping.ico"

$notify = New-Object System.Windows.Forms.NotifyIcon
if (Test-Path -LiteralPath $IcoPath) {
  $notify.Icon = New-Object System.Drawing.Icon($IcoPath)
} else {
  $notify.Icon = [System.Drawing.SystemIcons]::Application
}
$notify.Text = "AgentPing · AI 任务与请求提醒"
$notify.Visible = $true

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$statusItem = $menu.Items.Add("AgentPing · 正在监听 7 个工具")
$statusItem.Enabled = $false

$recentSep = New-Object System.Windows.Forms.ToolStripSeparator
$recentItems = New-Object System.Collections.ArrayList

[void]$menu.Items.Add("-")
$openItem = $menu.Items.Add("打开设置面板…")
$openItem.Add_Click({ Open-Settings })

$testItem = $menu.Items.Add("发送测试提醒")
$testItem.Add_Click({
  try {
    Invoke-RestMethod -Method Post -Uri "${Url}api/test" -Headers (Get-ApiHeaders) -Body '{"source":"antigravity","status":"test"}' -TimeoutSec 3 | Out-Null
  } catch {}
})

$focusItem = $menu.Items.Add("前台应用自动静默")
$focusItem.CheckOnClick = $true
$focusItem.Checked = $true
$focusItem.Add_Click({
  $beh = if ($focusItem.Checked) { "mute" } else { "off" }
  try {
    Invoke-RestMethod -Method Post -Uri "${Url}api/config" -Headers (Get-ApiHeaders) -Body (@{ patch = @{ focusBehavior = $beh } } | ConvertTo-Json -Depth 4) | Out-Null
  } catch {}
})

$muteItem = $menu.Items.Add("静音")
$m0 = $muteItem.DropDownItems.Add("恢复提醒")
$m0.Add_Click({ try { Invoke-RestMethod -Method Post -Uri "${Url}api/mute" -Headers (Get-ApiHeaders) -Body '{"minutes":0}' | Out-Null; $statusItem.Text = "AgentPing · 正在监听 7 个工具" } catch {} })
$m30 = $muteItem.DropDownItems.Add("静音 30 分钟")
$m30.Add_Click({ try { Invoke-RestMethod -Method Post -Uri "${Url}api/mute" -Headers (Get-ApiHeaders) -Body '{"minutes":30}' | Out-Null; $statusItem.Text = "AgentPing · 已静音 (30m)" } catch {} })
$m60 = $muteItem.DropDownItems.Add("静音 1 小时")
$m60.Add_Click({ try { Invoke-RestMethod -Method Post -Uri "${Url}api/mute" -Headers (Get-ApiHeaders) -Body '{"minutes":60}' | Out-Null; $statusItem.Text = "AgentPing · 已静音 (1h)" } catch {} })
$mAll = $muteItem.DropDownItems.Add("长期静音")
$mAll.Add_Click({ try { Invoke-RestMethod -Method Post -Uri "${Url}api/mute" -Headers (Get-ApiHeaders) -Body '{"minutes":-1}' | Out-Null; $statusItem.Text = "AgentPing · 长期静音" } catch {} })

[void]$menu.Items.Add("-")
$autoItem = $menu.Items.Add("开机自动启动")
$autoItem.CheckOnClick = $true
$autoItem.Checked = (Test-Path $StartupLink)
$autoItem.Add_Click({
  $enable = $autoItem.Checked
  try {
    Invoke-RestMethod -Method Post -Uri "${Url}api/autostart" -Headers (Get-ApiHeaders) -Body (@{ enabled = $enable } | ConvertTo-Json) | Out-Null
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

$menu.Add_Opening({
  foreach ($ri in $recentItems) { $menu.Items.Remove($ri) }
  $recentItems.Clear()
  if ($menu.Items.Contains($recentSep)) { $menu.Items.Remove($recentSep) }
  try {
    $res = Invoke-RestMethod -Method Get -Uri "${Url}api/recent" -Headers (Get-ApiHeaders) -TimeoutSec 2
    $hist = @($res.history | Select-Object -First 5)
    if ($hist.Count -gt 0) {
      $menu.Items.Insert(1, $recentSep)
      $idx = 2
      foreach ($h in $hist) {
        $label = [string]$h.title
        if ($label.Length -gt 28) { $label = $label.Substring(0, 27) + "…" }
        $appName = [string]$h.macApp
        $mi = New-Object System.Windows.Forms.ToolStripMenuItem("• $label")
        if ($appName) {
          $mi.Tag = $appName
          $mi.Add_Click({
            param($s, $e)
            try {
              Invoke-RestMethod -Method Post -Uri "${Url}api/open-app" -Headers (Get-ApiHeaders) -Body (@{ app = [string]$s.Tag } | ConvertTo-Json) | Out-Null
            } catch {}
          })
        }
        $menu.Items.Insert($idx, $mi)
        [void]$recentItems.Add($mi)
        $idx++
      }
    }
  } catch {}
})

$notify.ContextMenuStrip = $menu
$notify.Add_DoubleClick({ Open-Settings })

[System.Windows.Forms.Application]::Run()
$mutex.ReleaseMutex()
