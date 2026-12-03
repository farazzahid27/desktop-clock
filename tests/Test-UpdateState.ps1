$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http

# Import definitions only. Never start the widget, install it, or use the network.
$source = Join-Path (Split-Path $PSScriptRoot -Parent) 'DesktopClock.ps1'
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$tokens, [ref]$errors)
if ($errors.Count -gt 0) { throw $errors[0].Message }
foreach ($name in @('Start-UpdateCheck', 'Complete-UpdateCheck', 'Install-Update',
        'Complete-UpdateDownload', 'Get-ErrorText')) {
    $definition = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
    }, $true)
    if ($null -eq $definition) { throw "Missing function: $name" }
    . ([scriptblock]::Create($definition.Extent.Text))
}

function Save-Settings {}
function Update-UpdateMenus {}
function Get-UpdatePolicy { return $null }
function Write-Log([string]$message) { [void]$script:logs.Add($message) }
function Show-UpdateBlocked { throw 'Unexpected policy block in update-state test.' }
function Show-AppDialog { $script:dialogs++ }
function Restart-Widget { $script:restarts++ }
function Assert-True([bool]$condition, [string]$message) {
    if (-not $condition) { throw $message }
}

$tempParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
$testFolder = Join-Path $tempParent ('DesktopClock-update-test-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testFolder)
$script:scenario = 0
$script:oldText = '# Original test fixture; never executed.'
$script:newText = "# Desktop Clock and Weather test fixture; never executed.`n#" + ('x' * 20050)
$script:invariant = [Globalization.CultureInfo]::InvariantCulture
$script:AppVersion = [version]'1.1.0'
$script:UpdateRepo = 'example/test-fixture'

function Reset-Test([bool]$automatic) {
    $script:scenario++
    $script:scriptPath = Join-Path $testFolder ("fixture-$($script:scenario).ps1")
    [IO.File]::WriteAllText($script:scriptPath, $script:oldText)
    $script:config = @{ UpdateChecks = $automatic }
    $script:updateTask = $null
    $script:updateDownloadTask = $null
    $script:updateManual = $false
    $script:downloadManual = $false
    $script:updateInfo = $null
    $script:logs = New-Object 'Collections.Generic.List[string]'
    $script:dialogs = 0
    $script:restarts = 0
    $script:checks = 0
    $script:downloads = 0
    $script:checkCompletion = New-Object 'Threading.Tasks.TaskCompletionSource[Net.Http.HttpResponseMessage]'
    $script:downloadCompletion = New-Object 'Threading.Tasks.TaskCompletionSource[string]'
    $script:http = New-Object PSObject
    $script:http | Add-Member ScriptMethod GetAsync {
        param($url, $option)
        $script:checks++
        return $script:checkCompletion.Task
    }
    $script:http | Add-Member ScriptMethod GetStringAsync {
        param($url)
        $script:downloads++
        return $script:downloadCompletion.Task
    }
}

function Set-AvailableRelease {
    $script:updateInfo = @{
        Version = [version]'1.2.0'
        Tag = 'v1.2.0'
        Url = 'https://example.invalid/DesktopClock.ps1'
    }
}

function Finish-Check {
    $response = New-Object Net.Http.HttpResponseMessage -ArgumentList ([Net.HttpStatusCode]::OK)
    $response.RequestMessage = New-Object Net.Http.HttpRequestMessage -ArgumentList @(
        [Net.Http.HttpMethod]::Get, 'https://example.invalid/releases/tag/v1.2.0')
    $script:checkCompletion.SetResult($response)
    Complete-UpdateCheck
    Assert-True ($null -eq $script:updateTask) 'Completed check was not cleared.'
    Assert-True (-not $script:updateManual) 'Completed check retained its manual flag.'
}

function Finish-Download {
    $script:downloadCompletion.SetResult($script:newText)
    Complete-UpdateDownload
    Assert-True ($null -eq $script:updateDownloadTask) 'Completed download was not cleared.'
    Assert-True (-not $script:downloadManual) 'Completed download retained its manual flag.'
}

function Assert-Unchanged {
    Assert-True ([IO.File]::ReadAllText($script:scriptPath) -ceq $script:oldText) 'Disabled update replaced the fixture.'
    Assert-True (-not [IO.File]::Exists("$($script:scriptPath).new")) 'Disabled update staged a replacement.'
    Assert-True (-not [IO.File]::Exists("$($script:scriptPath).bak")) 'Disabled update created a backup.'
    Assert-True ($script:restarts -eq 0) 'Disabled update requested a restart.'
}

function Assert-Installed {
    Assert-True ([IO.File]::ReadAllText($script:scriptPath) -ceq $script:newText) `
        ("Authorized update did not replace the fixture. Logs: " + ($script:logs -join '; '))
    Assert-True ([IO.File]::ReadAllText("$($script:scriptPath).bak") -ceq $script:oldText) 'Update did not preserve the original fixture.'
    Assert-True ($script:restarts -eq 1) 'Authorized update did not request exactly one restart.'
    Assert-True ($script:config.UpdatedTag -eq 'v1.2.0') 'Update lost its release tag.'
}

try {
    Reset-Test $true
    Start-UpdateCheck
    $script:config.UpdateChecks = $false
    Finish-Check
    Assert-True ($script:downloads -eq 0) 'Disabled pending check started a download.'
    Assert-True ($null -ne $script:updateInfo) 'Release should remain available for manual installation.'
    Assert-Unchanged
    Write-Output 'PASS: disabling updates while an automatic check is pending'

    Reset-Test $true
    Set-AvailableRelease
    Install-Update
    $script:config.UpdateChecks = $false
    Finish-Download
    Assert-Unchanged
    Write-Output 'PASS: disabling updates while an automatic download is pending'

    Reset-Test $true
    Start-UpdateCheck
    Finish-Check
    Assert-True ($script:downloads -eq 1) 'Enabled automatic check did not start its download.'
    Finish-Download
    Assert-Installed
    Write-Output 'PASS: enabled automatic updates complete'

    Reset-Test $false
    Start-UpdateCheck -Manual
    Finish-Check
    Assert-True $script:downloadManual 'Manual check lost its authority when starting the download.'
    Finish-Download
    Assert-Installed
    Write-Output 'PASS: manual check can install while automatic updates are disabled'

    Reset-Test $false
    Set-AvailableRelease
    Install-Update -Manual
    Finish-Download
    Assert-Installed
    Write-Output 'PASS: manual installation works while automatic updates are disabled'

    Reset-Test $true
    Start-UpdateCheck
    $script:config.UpdateChecks = $false
    Start-UpdateCheck -Manual
    Assert-True ($script:checks -eq 1) 'Manual check duplicated an existing request.'
    Finish-Check
    Finish-Download
    Assert-Installed
    Write-Output 'PASS: manual check takes ownership of an existing automatic check'

    Reset-Test $true
    Set-AvailableRelease
    Install-Update
    $script:config.UpdateChecks = $false
    Install-Update -Manual
    Assert-True ($script:downloads -eq 1) 'Manual installation duplicated an existing download.'
    Finish-Download
    Assert-Installed
    Write-Output 'PASS: manual installation takes ownership of an existing automatic download'

    Reset-Test $true
    Start-UpdateCheck
    $script:config.UpdateChecks = $false
    $script:checkCompletion.SetException([Exception]::new('check failure fixture'))
    Complete-UpdateCheck
    Assert-True ($null -eq $script:updateTask) 'Failed check task was not cleared.'
    Assert-True ([bool]($script:logs -match 'check failure fixture')) 'Disabled check failure was not observed.'
    Assert-Unchanged
    Write-Output 'PASS: disabled automatic check failures are observed'

    Reset-Test $true
    Set-AvailableRelease
    Install-Update
    $script:config.UpdateChecks = $false
    $script:downloadCompletion.SetException([Exception]::new('download failure fixture'))
    Complete-UpdateDownload
    Assert-True ($null -eq $script:updateDownloadTask) 'Failed download task was not cleared.'
    Assert-True ([bool]($script:logs -match 'download failure fixture')) 'Disabled download failure was not observed.'
    Assert-True ($script:dialogs -eq 0) 'Automatic failure displayed a manual error dialog.'
    Assert-Unchanged
    Write-Output 'PASS: disabled automatic download failures are observed'

    Reset-Test $false
    Set-AvailableRelease
    Install-Update -Manual
    $script:downloadCompletion.SetException([Exception]::new('manual failure fixture'))
    Complete-UpdateDownload
    Assert-True ($script:dialogs -eq 1) 'Manual download failure lost its error dialog.'
    Assert-True (-not $script:downloadManual) 'Failed download retained its manual flag.'
    Assert-Unchanged
    Write-Output 'PASS: manual download failures retain their feedback'
}
finally {
    $resolved = [IO.Path]::GetFullPath($testFolder)
    if (-not $resolved.StartsWith($tempParent, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing cleanup outside the temporary directory: $resolved"
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
