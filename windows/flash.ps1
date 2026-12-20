param(
  [Parameter(Mandatory=$true)][string]$PayloadPath
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $PayloadPath)) { exit 0 }

$raw = Get-Content -LiteralPath $PayloadPath -Raw -Encoding UTF8
$p = $raw | ConvertFrom-Json

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class AgentPingFlashWin32 {
  public const int GWL_EXSTYLE = -20;
  public const int WS_EX_TRANSPARENT = 0x00000020;
  public const int WS_EX_LAYERED = 0x00080000;
  public const int WS_EX_TOOLWINDOW = 0x00000080;
  public const int WS_EX_NOACTIVATE = 0x08000000;
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
  [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
}
"@

$accent = if ($p.accent) { [string]$p.accent } else { "#10b981" }
$thickness = [Math]::Max(4, [Math]::Min(28, [int]$p.thicknessPx))
$durationSec = [Math]::Max(0.35, [Math]::Min(3.0, [double]$p.durationMs / 1000.0))
$maxIntensity = [Math]::Max(0.25, [Math]::Min(1.0, [double]$p.intensity))
$pulses = [Math]::Max(1, [Math]::Min(3, [int]$p.pulses))

$c = [System.Windows.Media.ColorConverter]::ConvertFromString($accent)
$rimBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(238, $c.R, $c.G, $c.B))
$glowBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(72, $c.R, $c.G, $c.B))

$scaleX = 1.0; $scaleY = 1.0
try {
  $g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
  $scaleX = $g.DpiX / 96.0; $scaleY = $g.DpiY / 96.0
  $g.Dispose()
} catch {}

$windows = New-Object System.Collections.ArrayList
foreach ($scr in [System.Windows.Forms.Screen]::AllScreens) {
  $b = $scr.Bounds
  $win = New-Object System.Windows.Window
  $win.WindowStyle = 'None'; $win.AllowsTransparency = $true
  $win.Background = [System.Windows.Media.Brushes]::Transparent
  $win.Topmost = $true; $win.ShowInTaskbar = $false; $win.ShowActivated = $false; $win.IsHitTestVisible = $false
  $win.Left = $b.Left / $scaleX; $win.Top = $b.Top / $scaleY
  $win.Width = $b.Width / $scaleX; $win.Height = $b.Height / $scaleY
  $win.Opacity = 0.0

  $outer = New-Object System.Windows.Controls.Border
  $outer.BorderBrush = $rimBrush; $outer.BorderThickness = New-Object System.Windows.Thickness($thickness)
  $inner = New-Object System.Windows.Controls.Border
  $inner.BorderBrush = $glowBrush; $inner.BorderThickness = New-Object System.Windows.Thickness([Math]::Round($thickness * 1.6))
  $outer.Child = $inner; $win.Content = $outer

  $win.Add_SourceInitialized({
    param($sender, $e)
    $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($sender)).Handle
    $ex = [AgentPingFlashWin32]::GetWindowLong($hwnd, [AgentPingFlashWin32]::GWL_EXSTYLE)
    [void][AgentPingFlashWin32]::SetWindowLong(
      $hwnd, [AgentPingFlashWin32]::GWL_EXSTYLE,
      ($ex -bor [AgentPingFlashWin32]::WS_EX_TRANSPARENT -bor [AgentPingFlashWin32]::WS_EX_LAYERED -bor [AgentPingFlashWin32]::WS_EX_NOACTIVATE -bor [AgentPingFlashWin32]::WS_EX_TOOLWINDOW)
    )
  })
  $win.Show()
  [void]$windows.Add($win)
}

$script:elapsed = 0.0
$dispatcher = [System.Windows.Threading.Dispatcher]::CurrentDispatcher
$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(25)
$timer.Add_Tick({
  $script:elapsed += 0.025
  if ($script:elapsed -ge $durationSec) {
    $timer.Stop()
    foreach ($w in $windows) { $w.Close() }
    $dispatcher.InvokeShutdown()
    return
  }
  $wave = [Math]::Abs([Math]::Sin(($script:elapsed / $durationSec) * $pulses * [Math]::PI))
  $alpha = $maxIntensity * [Math]::Pow($wave, 0.75)
  foreach ($w in $windows) { $w.Opacity = $alpha }
})
$timer.Start()
[System.Windows.Threading.Dispatcher]::Run()
