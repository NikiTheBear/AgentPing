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

$accent = if ($p.accent) { [string]$p.accent } else { "#2EA07B" }
$thickness = [Math]::Max(4, [Math]::Min(28, [int]$p.thicknessPx))
$depth = $thickness * 4.5
$durationSec = [Math]::Max(0.35, [Math]::Min(3.0, [double]$p.durationMs / 1000.0))
$maxIntensity = [Math]::Max(0.25, [Math]::Min(1.0, [double]$p.intensity))
$pulses = [Math]::Max(1, [Math]::Min(3, [int]$p.pulses))

$c = [System.Windows.Media.ColorConverter]::ConvertFromString($accent)
$edgeC = [System.Windows.Media.Color]::FromArgb(158, $c.R, $c.G, $c.B)
$midC = [System.Windows.Media.Color]::FromArgb(46, $c.R, $c.G, $c.B)
$clearC = [System.Windows.Media.Color]::FromArgb(0, $c.R, $c.G, $c.B)

function New-EdgeBrush($sx, $sy, $ex, $ey) {
  $b = New-Object System.Windows.Media.LinearGradientBrush
  $b.StartPoint = New-Object System.Windows.Point($sx, $sy)
  $b.EndPoint = New-Object System.Windows.Point($ex, $ey)
  [void]$b.GradientStops.Add((New-Object System.Windows.Media.GradientStop($edgeC, 0.0)))
  [void]$b.GradientStops.Add((New-Object System.Windows.Media.GradientStop($midC, 0.35)))
  [void]$b.GradientStops.Add((New-Object System.Windows.Media.GradientStop($clearC, 1.0)))
  return $b
}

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

  $grid = New-Object System.Windows.Controls.Grid
  $topR = New-Object System.Windows.Shapes.Rectangle; $topR.Height = $depth; $topR.VerticalAlignment = 'Top'; $topR.Fill = (New-EdgeBrush 0.5 0 0.5 1)
  $botR = New-Object System.Windows.Shapes.Rectangle; $botR.Height = $depth; $botR.VerticalAlignment = 'Bottom'; $botR.Fill = (New-EdgeBrush 0.5 1 0.5 0)
  $leftR = New-Object System.Windows.Shapes.Rectangle; $leftR.Width = $depth; $leftR.HorizontalAlignment = 'Left'; $leftR.Fill = (New-EdgeBrush 0 0.5 1 0.5)
  $rightR = New-Object System.Windows.Shapes.Rectangle; $rightR.Width = $depth; $rightR.HorizontalAlignment = 'Right'; $rightR.Fill = (New-EdgeBrush 1 0.5 0 0.5)
  [void]$grid.Children.Add($topR); [void]$grid.Children.Add($botR); [void]$grid.Children.Add($leftR); [void]$grid.Children.Add($rightR)
  $win.Content = $grid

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
