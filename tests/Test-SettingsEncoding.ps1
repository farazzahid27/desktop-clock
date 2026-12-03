# Exercises the actual settings writer and reader without starting the widget.
$ErrorActionPreference = 'Stop'
$sourcePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'DesktopClock.ps1'
$tokens = $null
$parseErrors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($sourcePath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw $parseErrors[0].Message }

$saveFunction = $ast.Find({
    param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -eq 'Save-Settings'
}, $true)
$loadAssignment = $ast.Find({
    param($node)
    $node -is [Management.Automation.Language.AssignmentStatementAst] -and
        $node.Left.Extent.Text -eq '$saved' -and
        $node.Right.Extent.Text -match 'Get-Content \$script:settingsFile'
}, $true)
if ($null -eq $saveFunction -or $null -eq $loadAssignment) {
    throw 'Could not locate the settings writer and reader.'
}
. ([scriptblock]::Create($saveFunction.Extent.Text))
function Write-Log([string]$message) { throw $message }

$script:settingsFolder = Join-Path ([IO.Path]::GetTempPath()) ('DesktopClock-settings-test-' + [guid]::NewGuid().ToString('N'))
$script:settingsFile = Join-Path $script:settingsFolder 'settings.json'
$script:uninstalling = $false
# Keep the test source ASCII so PowerShell 5.1 can read it without a BOM.
$cityName = 'Jyv' + [char]0x00E4 + 'skyl' + [char]0x00E4
$cityLabel = $cityName + ', ' + [char]0x6771 + [char]0x4EAC
$script:config = @{
    City = @{ Name = $cityName; Label = $cityLabel; Latitude = 62.24; Longitude = 25.74; CountryCode = 'FI' }
    UpdateChecks = $false
    Scale = 1.25
}
try {
    # Repeat the round trip to catch corruption that accumulates on restart.
    for ($iteration = 0; $iteration -lt 3; $iteration++) {
        Save-Settings
        . ([scriptblock]::Create($loadAssignment.Extent.Text))
        if ($saved.City.Name -cne $cityName -or $saved.City.Label -cne $cityLabel) {
            throw "City text changed during settings round trip $iteration."
        }
        if ($saved.UpdateChecks -ne $false -or $saved.Scale -ne 1.25 -or $saved.City.Latitude -ne 62.24) {
            throw 'Settings types or values changed during the round trip.'
        }
        $script:config.City = $saved.City
    }
    Write-Output 'PASS: Unicode settings survive repeated save/load cycles.'
}
finally {
    # Delete only files created by this test and its now-empty directory.
    foreach ($testFile in @($script:settingsFile, "$($script:settingsFile).tmp")) {
        if ([IO.File]::Exists($testFile)) { [IO.File]::Delete($testFile) }
    }
    if ([IO.Directory]::Exists($script:settingsFolder)) { [IO.Directory]::Delete($script:settingsFolder) }
}
