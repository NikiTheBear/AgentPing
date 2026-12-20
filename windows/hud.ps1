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
public static class AgentPingHudWin32 {
  public const int GWL_EXSTYLE = -20;
  public const int WS_EX_TOOLWINDOW = 0x00000080;
  public const int WS_EX_NOACTIVATE = 0x08000000;
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
  [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
}
"@

$title = if ($p.title) { [string]$p.title } else { "任务已完成" }
$message = if ($p.message) { [string]$p.message } else { "" }
$meta = if ($p.meta) { [string]$p.meta } else { "" }
$badge = if ($p.badge) { [string]$p.badge } else { "" }
$accent = if ($p.accent) { [string]$p.accent } else { "#10b981" }
$position = if ($p.position) { [string]$p.position } else { "top-right" }
$durationSec = [Math]::Max(2.0, [double]($p.durationSeconds))
$targetOpacity = [Math]::Max(0.5, [Math]::Min(1.0, [double]($p.opacity)))

$accentColor = [System.Windows.Media.ColorConverter]::ConvertFromString($accent)
$accentBrush = New-Object System.Windows.Media.SolidColorBrush($accentColor)
$badgeBgBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(56, $accentColor.R, $accentColor.G, $accentColor.B))
$borderBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(120, $accentColor.R, $accentColor.G, $accentColor.B))

$scaleX = 1.0; $scaleY = 1.0
try {
  $g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
  $scaleX = $g.DpiX / 96.0; $scaleY = $g.DpiY / 96.0
  $g.Dispose()
} catch {}

$width = 372
$height = if ($message.Length -gt 44) { 114 } else { 96 }
$margin = 18
$wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$waL = $wa.Left / $scaleX; $waT = $wa.Top / $scaleY
$waR = $wa.Right / $scaleX; $waB = $wa.Bottom / $scaleY

$left = if ($position -like "*left*") { $waL + $margin } else { $waR - $width - $margin }
$top = if ($position -like "*bottom*") { $waB - $height - $margin } else { $waT + $margin }

$win = New-Object System.Windows.Window
$win.WindowStyle = 'None'; $win.AllowsTransparency = $true
$win.Background = [System.Windows.Media.Brushes]::Transparent
$win.Topmost = $true; $win.ShowInTaskbar = $false; $win.ShowActivated = $false
$win.Width = $width; $win.Height = $height; $win.Left = $left; $win.Top = $top
$win.Opacity = 0.0; $win.Cursor = [System.Windows.Input.Cursors]::Hand

$root = New-Object System.Windows.Controls.Border
$root.CornerRadius = New-Object System.Windows.CornerRadius(14)
$root.Background = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(240, 20, 24, 34))
$root.BorderBrush = $borderBrush; $root.BorderThickness = New-Object System.Windows.Thickness(1)
$root.ClipToBounds = $true

$grid = New-Object System.Windows.Controls.Grid
$c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = New-Object System.Windows.GridLength(5)
$c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
[void]$grid.ColumnDefinitions.Add($c0); [void]$grid.ColumnDefinitions.Add($c1)

$bar = New-Object System.Windows.Controls.Border; $bar.Background = $accentBrush
[System.Windows.Controls.Grid]::SetColumn($bar, 0); [void]$grid.Children.Add($bar)

$dock = New-Object System.Windows.Controls.DockPanel
[System.Windows.Controls.Grid]::SetColumn($dock, 1)

$prog = New-Object System.Windows.Controls.Border
$prog.Height = 3; $prog.HorizontalAlignment = 'Left'; $prog.Width = $width - 5; $prog.Background = $accentBrush
[System.Windows.Controls.DockPanel]::SetDock($prog, 'Bottom'); [void]$dock.Children.Add($prog)

$stack = New-Object System.Windows.Controls.StackPanel
$stack.Margin = New-Object System.Windows.Thickness(14, 11, 14, 8)

$hdr = New-Object System.Windows.Controls.DockPanel
if ($badge) {
  $bb = New-Object System.Windows.Controls.Border
  $bb.Background = $badgeBgBrush; $bb.BorderBrush = $borderBrush; $bb.BorderThickness = New-Object System.Windows.Thickness(1)
  $bb.CornerRadius = New-Object System.Windows.CornerRadius(9); $bb.Padding = New-Object System.Windows.Thickness(7, 1, 7, 1)
  $bb.Margin = New-Object System.Windows.Thickness(8, 0, 0, 0); $bb.VerticalAlignment = 'Center'
  $bt = New-Object System.Windows.Controls.TextBlock
  $bt.Text = $badge; $bt.FontSize = 10.5; $bt.FontWeight = [System.Windows.FontWeights]::SemiBold; $bt.Foreground = $accentBrush
  $bb.Child = $bt; [System.Windows.Controls.DockPanel]::SetDock($bb, 'Right'); [void]$hdr.Children.Add($bb)
}
$tt = New-Object System.Windows.Controls.TextBlock
$tt.Text = $title; $tt.FontSize = 13.5; $tt.FontWeight = [System.Windows.FontWeights]::Bold
$tt.Foreground = [System.Windows.Media.Brushes]::White; $tt.TextTrimming = 'CharacterEllipsis'
[void]$hdr.Children.Add($tt); [void]$stack.Children.Add($hdr)

$mt = New-Object System.Windows.Controls.TextBlock
$mt.Text = $message; $mt.FontSize = 12; $mt.TextWrapping = 'Wrap'; $mt.Margin = New-Object System.Windows.Thickness(0, 5, 0, 0)
$mt.Foreground = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(222, 224, 229, 238))
[void]$stack.Children.Add($mt)

if ($meta) {
  $ml = New-Object System.Windows.Controls.TextBlock
  $ml.Text = $meta; $ml.FontSize = 10.5; $ml.Margin = New-Object System.Windows.Thickness(0, 5, 0, 0); $ml.TextTrimming = 'CharacterEllipsis'
  $ml.Foreground = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(165, 180, 188, 200))
  [void]$stack.Children.Add($ml)
}

[void]$dock.Children.Add($stack); [void]$grid.Children.Add($dock); $root.Child = $grid; $win.Content = $root

$win.Add_SourceInitialized({
  $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
  $ex = [AgentPingHudWin32]::GetWindowLong($hwnd, [AgentPingHudWin32]::GWL_EXSTYLE)
  [void][AgentPingHudWin32]::SetWindowLong($hwnd, [AgentPingHudWin32]::GWL_EXSTYLE, ($ex -bor [AgentPingHudWin32]::WS_EX_NOACTIVATE -bor [AgentPingHudWin32]::WS_EX_TOOLWINDOW))
})

$script:elapsed = 0.0
$win.Add_MouseLeftButtonDown({ $script:elapsed = [Math]::Max($script:elapsed, $durationSec - 0.24) })

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(35)
$timer.Add_Tick({
  $script:elapsed += 0.035
  if ($script:elapsed -ge $durationSec) { $timer.Stop(); $win.Close(); return }
  $a = $targetOpacity
  if ($script:elapsed -lt 0.16) { $a = $targetOpacity * ($script:elapsed / 0.16) }
  elseif ($script:elapsed -gt ($durationSec - 0.24)) { $a = $targetOpacity * [Math]::Max(0.0, ($durationSec - $script:elapsed) / 0.24) }
  $win.Opacity = $a
  $prog.Width = ($width - 5) * [Math]::Max(0.0, 1.0 - $script:elapsed / $durationSec)
})
$timer.Start()
[void]$win.ShowDialog()
