# Run with Windows PowerShell 5.1. Loads source declarations only: no widget
# startup, file installation, network requests, or real monitor/window changes.
param(
    [string]$SourcePath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'DesktopClock.ps1')
)

$ErrorActionPreference = 'Stop'
$parseErrors = $null
$sourceAst = [Management.Automation.Language.Parser]::ParseFile(
    $SourcePath, [ref]$null, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }

function Assert-Equal($expected, $actual, [string]$because) {
    if ($expected -ne $actual) {
        throw "$because. Expected '$expected', got '$actual'."
    }
}

function Get-SourceAssignment([string]$name) {
    $result = $sourceAst.EndBlock.Statements | Where-Object {
        $_ -is [Management.Automation.Language.AssignmentStatementAst] -and
        $_.Left.Extent.Text -eq $name
    } | Select-Object -First 1
    if ($null -eq $result) { throw "Source assignment not found: $name" }
    return $result
}

$nativeSource = (Get-SourceAssignment '$nativeSource').Right.Expression.Value
function Get-NativeMethod([string]$name) {
    $pattern = '(?ms)^    (?:public )?static [^\r\n(]+ ' +
        [regex]::Escape($name) + '\(.*?^    }'
    $match = [regex]::Match($nativeSource, $pattern)
    if (-not $match.Success) { throw "Native method not found: $name" }
    return $match.Value
}

# The tested resolution methods are unmodified source. Enumeration and window
# positioning are in-memory substitutes so these tests cannot move real windows.
$nativeHarness = @'
using System;
public static class DesktopClockNative {
    public struct RECT { public int Left, Top, Right, Bottom; }
    public struct MONITORINFOEX {
        public string Device;
        public RECT Monitor, Work;
        public uint Flags;
    }
    public static string PreferredDevice = "", CurrentDevice = "";
    public static RECT PreferredRect, CurrentBounds, CurrentWork;
    public static bool HasPreferredRect, OnPreferred, ClampEnabled;
    public static MONITORINFOEX[] TestMonitors;
    public static MONITORINFOEX[] Monitors() { return TestMonitors; }
    public static void KeepInside(IntPtr hwnd) { }
    public static void PlaceAt(IntPtr hwnd, int x, int y, int width, int height) { }
'@
$nativeHarness += "`n" + (Get-NativeMethod 'SameRect')
$nativeHarness += "`n" + (Get-NativeMethod 'SetPreferred')
$nativeHarness += "`n" + (Get-NativeMethod 'Resolve') + "`n}"
Add-Type -TypeDefinition $nativeHarness

function New-TestMonitor([string]$device, [int]$left, [int]$width, [int]$height,
    [bool]$primary = $false) {
    $rect = New-Object DesktopClockNative+RECT
    $rect.Left = $left
    $rect.Right = $left + $width
    $rect.Bottom = $height
    $monitor = New-Object DesktopClockNative+MONITORINFOEX
    $monitor.Device = $device
    $monitor.Monitor = $rect
    $monitor.Work = $rect
    if ($primary) { $monitor.Flags = 1 }
    return $monitor
}

# Display names stay the same when equally sized displays exchange positions.
[DesktopClockNative]::SetPreferred('DISPLAY2', 1920, 0, 3840, 1080, $true)
[DesktopClockNative]::TestMonitors = @(
    (New-TestMonitor 'DISPLAY1' 1920 1920 1080 $true),
    (New-TestMonitor 'DISPLAY2' 0 1920 1080)
)
Assert-Equal $true ([DesktopClockNative]::Resolve()) 'The preferred monitor is still connected'
Assert-Equal 'DISPLAY2' ([DesktopClockNative]::CurrentDevice) 'Rearranging displays keeps the chosen device'
Assert-Equal 0 ([DesktopClockNative]::PreferredRect.Left) 'The chosen device can change position'

# Removing that monitor lets another display occupy its old rectangle. This
# must remain a fallback; reconnecting the original must restore it.
[DesktopClockNative]::TestMonitors = @((New-TestMonitor 'DISPLAY1' 0 1920 1080 $true))
Assert-Equal $false ([DesktopClockNative]::Resolve()) 'A different monitor at the old position is temporary'
Assert-Equal 'DISPLAY1' ([DesktopClockNative]::CurrentDevice) 'The fallback remains usable'
Assert-Equal 'DISPLAY2' ([DesktopClockNative]::PreferredDevice) 'Disconnecting preserves the saved device'
Assert-Equal $false ([DesktopClockNative]::OnPreferred) 'The fallback is not the preferred device'
[DesktopClockNative]::TestMonitors = @(
    (New-TestMonitor 'DISPLAY1' 0 1920 1080 $true),
    (New-TestMonitor 'DISPLAY2' 1920 1920 1080)
)
Assert-Equal $true ([DesktopClockNative]::Resolve()) 'The reconnected monitor is recognized'
Assert-Equal 'DISPLAY2' ([DesktopClockNative]::CurrentDevice) 'Reconnecting restores the chosen monitor'

# Exercise the real sizing functions and XAML without ever showing the window.
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
$xamlText = (Get-SourceAssignment '[xml]$xaml').Right.Expression.Value
[xml]$xaml = $xamlText
$reader = New-Object System.Xml.XmlNodeReader $xaml
try { $window = [Windows.Markup.XamlReader]::Load($reader) }
finally { $reader.Close() }
$ui = @{}
foreach ($node in $xaml.SelectNodes('//*[@*[name()="x:Name"]]')) {
    $name = $node.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
    $ui[$name] = $window.FindName($name)
}
$script:resizeGrips = @($ui.ResizeGripTopLeft, $ui.ResizeGripTopRight,
    $ui.ResizeGripBottomLeft, $ui.ResizeGrip)

$stateNames = @(
    'ch','config','lineSpacing','clockBlockWidth','layoutMode',
    'clockWidth','wideMinWidth','narrowMinWidth','weatherMinWidth','controlReserve',
    'dateWidth','timeWidth','padX','padY','footerOutsideHeight','stackedWidth',
    'stackedContentWidth','headerSize','stackedHeaderSize','citySize','stackedCitySize',
    'stackedTimeGap','timeFontWide','timeFontStacked','stackedDateWidth','tempText','weatherOnlyWidth'
)
foreach ($name in $stateNames) {
    $assignment = Get-SourceAssignment ('$script:' + $name)
    . ([scriptblock]::Create($assignment.Extent.Text))
}
$functionNames = @(
    'New-Size','Measure-Height','Get-TimeParts','Test-SplitWeek','Get-HeaderText',
    'Set-CapAlignment','Set-ClockSizing','Get-TimeFontSize','Measure-TimeRow','Update-Metrics',
    'Update-UnitAlignment','Update-ArtSize','Set-WeatherSizing','Update-NegativeStyle',
    'Update-WeatherOnlySize','Update-Layout','Get-WideWidth','Get-StackedContentWidth',
    'Update-ControlReserve','Get-MinimumHeight','Set-WidgetSize','Update-FooterBacking',
    'Sync-Monitor','Select-Monitor'
)
foreach ($name in $functionNames) {
    $function = $sourceAst.Find({
        param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
    }, $false)
    if ($null -eq $function) { throw "Source function not found: $name" }
    . ([scriptblock]::Create($function.Extent.Text))
}

# Replace external effects; all layout selection and WPF measurements stay real.
function Get-Scale { return 1.0 }
function Move-ToSavedPosition { }
function Save-Position { }
function Write-Log([string]$message) { }
function Update-AutoTheme { param([switch]$AllowScreenSample) }
function Set-Appearance { }
$script:hwnd = [IntPtr]1
$script:invariant = [Globalization.CultureInfo]::InvariantCulture
$script:config.Scale = 3.0
$smallMonitor = New-TestMonitor 'DISPLAY1' 0 1366 768 $true
[DesktopClockNative]::TestMonitors = @($smallMonitor)
[DesktopClockNative]::SetPreferred('DISPLAY1', 0, 0, 1366, 768, $true)
[void][DesktopClockNative]::Resolve()
Update-Metrics
Set-WidgetSize ([double]::MaxValue) 0
Assert-Equal 'Wide' $script:layoutMode 'The initial choice is wide'
$wideWidth = $window.Width

# A tray peek calls Sync-Monitor -Force. Its constrained width must not be
# interpreted as a request for stacked layout on the following size pass.
Sync-Monitor -Force
Assert-Equal 'Wide' $script:layoutMode 'A forced monitor refresh preserves wide layout'
Assert-Equal 'Wide' $script:config.BothLayout 'A monitor refresh preserves the saved layout choice'
Assert-Equal $wideWidth $window.Width 'A monitor refresh keeps the constrained wide size'

# Explicitly choosing another monitor uses the same sizing path.
$otherMonitor = New-TestMonitor 'DISPLAY2' 1366 1366 768
[DesktopClockNative]::TestMonitors = @($smallMonitor, $otherMonitor)
Select-Monitor 'DISPLAY2'
Assert-Equal 'DISPLAY2' ([DesktopClockNative]::CurrentDevice) 'The selected monitor changes'
Assert-Equal 'Wide' $script:layoutMode 'Changing monitors preserves wide layout'
Assert-Equal 'Collapsed' ([string]$window.Visibility) 'The test never displays the window'

Write-Output 'PASS: monitor rearrangement, disconnect/reconnect, and constrained layout preservation.'
