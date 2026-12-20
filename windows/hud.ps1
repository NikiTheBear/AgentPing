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
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
}
"@

function Focus-TargetApp([string]$name) {
  if (-not $name) { return }
  $proc = Get-Process | Where-Object {
    ($_.MainWindowTitle -like "*$name*" -or $_.ProcessName -like "*$name*") -and $_.MainWindowHandle -ne 0
  } | Select-Object -First 1
  if ($proc) {
    [void][AgentPingHudWin32]::ShowWindow($proc.MainWindowHandle, 9)
    [void][AgentPingHudWin32]::SetForegroundWindow($proc.MainWindowHandle)
  }
}

$isLight = $false
try {
  $reg = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'AppsUseLightTheme' -ErrorAction Stop
  $isLight = ($reg.AppsUseLightTheme -eq 1)
} catch {}

$title = if ($p.title) { [string]$p.title } else { "任务已完成" }
$message = if ($p.message) { [string]$p.message } else { "" }
$meta = if ($p.meta) { [string]$p.meta } else { "" }
$badge = if ($p.badge) { [string]$p.badge } else { "" }
$targetApp = if ($p.macApp) { [string]$p.macApp } else { "" }
$accent = if ($p.accent) { [string]$p.accent } else { "#2EA07B" }
$position = if ($p.position) { [string]$p.position } else { "top-right" }
$durationSec = [Math]::Max(2.0, [double]($p.durationSeconds))
$targetOpacity = [Math]::Max(0.7, [Math]::Min(1.0, [double]($p.opacity)))

$accentColor = [System.Windows.Media.ColorConverter]::ConvertFromString($accent)
$accentBrush = New-Object System.Windows.Media.SolidColorBrush($accentColor)
$pillBgBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(28, $accentColor.R, $accentColor.G, $accentColor.B))
$progBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(145, $accentColor.R, $accentColor.G, $accentColor.B))

if ($isLight) {
  $cardBg = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(245, 255, 255, 255))
  $cardBorder = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(26, 24, 24, 27))
  $titleBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromRgb(24, 24, 27))
  $msgBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromRgb(82, 82, 91))
  $metaBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromRgb(113, 113, 122))
} else {
  $cardBg = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(242, 22, 24, 29))
  $cardBorder = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(30, 255, 255, 255))
  $titleBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromRgb(242, 242, 245))
  $msgBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromRgb(176, 180, 190))
  $metaBrush = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromRgb(124, 129, 141))
}

$scaleX = 1.0; $scaleY = 1.0
try {
  $g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
  $scaleX = $g.DpiX / 96.0; $scaleY = $g.DpiY / 96.0
  $g.Dispose()
} catch {}

$width = 360
$margin = 16
$wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$waL = $wa.Left / $scaleX; $waT = $wa.Top / $scaleY
$waR = $wa.Right / $scaleX; $waB = $wa.Bottom / $scaleY

$win = New-Object System.Windows.Window
$win.WindowStyle = 'None'; $win.AllowsTransparency = $true
$win.Background = [System.Windows.Media.Brushes]::Transparent
$win.Topmost = $true; $win.ShowInTaskbar = $false; $win.ShowActivated = $false
$win.Width = $width; $win.SizeToContent = 'Height'
$win.Opacity = 0.0; $win.Cursor = [System.Windows.Input.Cursors]::Hand

$root = New-Object System.Windows.Controls.Border
$root.CornerRadius = New-Object System.Windows.CornerRadius(14)
$root.Background = $cardBg
$root.BorderBrush = $cardBorder; $root.BorderThickness = New-Object System.Windows.Thickness(1)
$root.ClipToBounds = $true

$dock = New-Object System.Windows.Controls.DockPanel

$prog = New-Object System.Windows.Controls.Border
$prog.Height = 2; $prog.HorizontalAlignment = 'Left'; $prog.Width = $width; $prog.Background = $progBrush
[System.Windows.Controls.DockPanel]::SetDock($prog, 'Bottom'); [void]$dock.Children.Add($prog)

$stack = New-Object System.Windows.Controls.StackPanel
$stack.Margin = New-Object System.Windows.Thickness(16, 12, 16, 10)

$hdr = New-Object System.Windows.Controls.DockPanel
if ($badge) {
  $bb = New-Object System.Windows.Controls.Border
  $bb.Background = $pillBgBrush; $bb.CornerRadius = New-Object System.Windows.CornerRadius(9)
  $bb.Padding = New-Object System.Windows.Thickness(8, 2, 8, 2)
  $bb.Margin = New-Object System.Windows.Thickness(8, 0, 0, 0); $bb.VerticalAlignment = 'Center'
  $bt = New-Object System.Windows.Controls.TextBlock
  $bt.Text = $badge; $bt.FontSize = 10.5; $bt.FontWeight = [System.Windows.FontWeights]::SemiBold; $bt.Foreground = $accentBrush
  $bb.Child = $bt; [System.Windows.Controls.DockPanel]::SetDock($bb, 'Right'); [void]$hdr.Children.Add($bb)
}
$titleRow = New-Object System.Windows.Controls.StackPanel
$titleRow.Orientation = 'Horizontal'
$dot = New-Object System.Windows.Shapes.Ellipse
$dot.Width = 7.5; $dot.Height = 7.5; $dot.Fill = $accentBrush
$dot.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0); $dot.VerticalAlignment = 'Center'
[void]$titleRow.Children.Add($dot)
$tt = New-Object System.Windows.Controls.TextBlock
$tt.Text = $title; $tt.FontSize = 13; $tt.FontWeight = [System.Windows.FontWeights]::SemiBold
$tt.Foreground = $titleBrush; $tt.TextTrimming = 'CharacterEllipsis'
[void]$titleRow.Children.Add($tt)
[void]$hdr.Children.Add($titleRow); [void]$stack.Children.Add($hdr)

if ($message) {
  $mt = New-Object System.Windows.Controls.TextBlock
  $mt.Text = $message; $mt.FontSize = 12; $mt.TextWrapping = 'Wrap'; $mt.Margin = New-Object System.Windows.Thickness(0, 6, 0, 0)
  $mt.Foreground = $msgBrush; $mt.MaxHeight = 92
  [void]$stack.Children.Add($mt)
}

if ($meta) {
  $ml = New-Object System.Windows.Controls.TextBlock
  $ml.Text = $meta; $ml.FontSize = 10.5; $ml.Margin = New-Object System.Windows.Thickness(0, 5, 0, 0); $ml.TextTrimming = 'CharacterEllipsis'
  $ml.Foreground = $metaBrush
  [void]$stack.Children.Add($ml)
}

[void]$dock.Children.Add($stack); $root.Child = $dock; $win.Content = $root

$win.Add_SourceInitialized({
  $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
  $ex = [AgentPingHudWin32]::GetWindowLong($hwnd, [AgentPingHudWin32]::GWL_EXSTYLE)
  [void][AgentPingHudWin32]::SetWindowLong($hwnd, [AgentPingHudWin32]::GWL_EXSTYLE, ($ex -bor [AgentPingHudWin32]::WS_EX_NOACTIVATE -bor [AgentPingHudWin32]::WS_EX_TOOLWINDOW))
})

$win.Add_Loaded({
  $win.Left = if ($position -like "*left*") { $waL + $margin } else { $waR - $width - $margin }
  $win.Top = if ($position -like "*bottom*") { $waB - $win.ActualHeight - $margin } else { $waT + $margin }
})

$script:elapsed = 0.0
$script:hovered = $false
$script:closing = $false

$win.Add_MouseEnter({ $script:hovered = $true; $prog.Opacity = 0.3 })
$win.Add_MouseLeave({ $script:hovered = $false; $prog.Opacity = 1.0 })
$win.Add_MouseLeftButtonDown({
  Focus-TargetApp $targetApp
  $script:closing = $true
  $script:elapsed = [Math]::Max($script:elapsed, $durationSec - 0.22)
})

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(35)
$timer.Add_Tick({
  if ($script:hovered -and -not $script:closing -and $script:elapsed -ge 0.16) { return }
  $script:elapsed += 0.035
  if ($script:elapsed -ge $durationSec) { $timer.Stop(); $win.Close(); return }
  $a = $targetOpacity
  if ($script:elapsed -lt 0.16) { $a = $targetOpacity * ($script:elapsed / 0.16) }
  elseif ($script:elapsed -gt ($durationSec - 0.22)) { $a = $targetOpacity * [Math]::Max(0.0, ($durationSec - $script:elapsed) / 0.22) }
  $win.Opacity = $a
  $prog.Width = $width * [Math]::Max(0.0, 1.0 - $script:elapsed / $durationSec)
})
$timer.Start()
[void]$win.ShowDialog()
