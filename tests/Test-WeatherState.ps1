# Run with Windows PowerShell 5.1. Only the weather-state functions are loaded;
# the widget, self-installation, real HTTP client and settings writes never run.
$ErrorActionPreference = 'Stop'

$sourcePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'DesktopClock.ps1'
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile(
    $sourcePath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -gt 0) { throw ($parseErrors | Out-String) }

foreach ($name in @('Set-City', 'Set-DailyForecast', 'Get-OpenMeteoDailyUrl',
                   'Start-FmiDailyForecast', 'Complete-FmiDailyForecast',
                   'Test-UseFmi', 'Get-CountryCode')) {
    $definition = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $node.Name -eq $name
    }, $true)
    if ($null -eq $definition) { throw "Missing function: $name" }
    . ([scriptblock]::Create($definition.Extent.Text))
}

# UI and persistence are outside this regression's scope.
foreach ($name in @('Set-TemperatureDisplay', 'Set-WindHumidityDisplay',
                   'Set-FeelsDisplay', 'Set-LocationDisplay', 'Set-WeatherArt',
                   'Set-WeatherTooltip', 'Save-Settings', 'Update-WeatherStatus',
                   'Update-SizeToContent', 'Update-DailyForecastDisplay')) {
    Set-Item -Path ('Function:' + $name) -Value {}
}
function Write-Log([string]$message) {}
function Get-ErrorText($exception) { return $exception.GetBaseException().Message }

function Assert-True([bool]$condition, [string]$message) {
    if (-not $condition) { throw $message }
}

$helsinki = [pscustomobject]@{
    Name = 'Helsinki'; Label = 'Helsinki, Finland'
    Latitude = 60.1695; Longitude = 24.9354; CountryCode = 'FI'
}
$tampere = [pscustomobject]@{
    Name = 'Tampere'; Label = 'Tampere, Finland'
    Latitude = 61.4991; Longitude = 23.7871; CountryCode = 'FI'
}
$forecastJson = '{"daily":{"temperature_2m_max":[10],"temperature_2m_min":[3],"sunrise":["2026-12-03T09:00"],"sunset":["2026-12-03T15:00"]}}'

function Reset-WeatherState {
    $script:config = @{ City = $helsinki }
    $script:ch = @{ Ellipsis = '...' }
    $script:ui = @{ ConditionText = [pscustomobject]@{ Text = 'Clear' } }
    $script:invariant = [Globalization.CultureInfo]::InvariantCulture
    $script:fmiPausedUntil = [DateTime]::MinValue
    $script:dailyTask = $null
    $script:dailyTaskCity = $null
    $script:dailyRetryCity = $null
    $script:dailyNextTry = [DateTime]::MinValue
    $script:requests = New-Object System.Collections.ArrayList
    $script:pending = New-Object System.Collections.ArrayList
    $script:http = New-Object PSObject
    $script:http | Add-Member ScriptMethod GetStringAsync {
        param($url)
        [void]$script:requests.Add($url)
        $completion = New-Object 'System.Threading.Tasks.TaskCompletionSource[string]'
        [void]$script:pending.Add($completion)
        return $completion.Task
    }
    Set-DailyForecast $null
}

function Load-HelsinkiForecast {
    Start-FmiDailyForecast $helsinki '60.1695' '24.9354'
    $script:pending[0].SetResult($forecastJson)
    Complete-FmiDailyForecast
    Assert-True ($script:dailyHigh -eq 10 -and $script:sunrise -eq '2026-12-03T09:00') 'Initial forecast did not load.'
}

# Normal refreshes must continue to respect the successful-request cooldown.
Reset-WeatherState
Load-HelsinkiForecast
Start-FmiDailyForecast $helsinki '60.1695' '24.9354'
Assert-True ($script:requests.Count -eq 1) 'A routine refresh bypassed the cooldown.'
$script:dailyNextTry = (Get-Date).AddSeconds(-1)
Start-FmiDailyForecast $helsinki '60.1695' '24.9354'
Assert-True ($script:requests.Count -eq 2) 'An expired cooldown prevented a new request.'

# Choosing the same city clears the display, so a replacement request is needed.
Reset-WeatherState
Load-HelsinkiForecast
Set-City $helsinki
Assert-True ($null -eq $script:dailyHigh -and $null -eq $script:sunrise) 'Reselecting the city did not clear its daily data.'
Start-FmiDailyForecast $script:config.City '60.1695' '24.9354'
Assert-True ($script:requests.Count -eq 2) 'Reselecting the same city retained the old cooldown.'
$script:pending[1].SetResult($forecastJson)
Complete-FmiDailyForecast
Assert-True ($script:dailyHigh -eq 10 -and $script:dailyLow -eq 3 -and
    $script:sunrise -eq '2026-12-03T09:00' -and $script:sunset -eq '2026-12-03T15:00') 'Daily fields did not return after reselection.'

# Returning to a recently loaded city also needs a new request after clearing.
Reset-WeatherState
Load-HelsinkiForecast
Set-City $tampere
Set-City $helsinki
Start-FmiDailyForecast $script:config.City '60.1695' '24.9354'
Assert-True ($script:requests.Count -eq 2) 'Returning to a previous city retained its old cooldown.'

# An in-flight request for the selected city is reused, without duplicates.
Reset-WeatherState
Start-FmiDailyForecast $helsinki '60.1695' '24.9354'
$originalTask = $script:dailyTask
Set-City $helsinki
Start-FmiDailyForecast $script:config.City '60.1695' '24.9354'
Assert-True ([object]::ReferenceEquals($originalTask, $script:dailyTask)) 'Reselection discarded the usable in-flight request.'
Assert-True ($script:requests.Count -eq 1) 'Reselection duplicated an in-flight request.'
$script:pending[0].SetResult($forecastJson)
Complete-FmiDailyForecast
Assert-True ($script:dailyHigh -eq 10) 'The reused request did not populate the forecast.'

# A previous city's result must not populate the new city; completion starts
# its replacement, preserving the one-request-at-a-time behavior.
Reset-WeatherState
Start-FmiDailyForecast $helsinki '60.1695' '24.9354'
Set-City $tampere
Start-FmiDailyForecast $script:config.City '61.4991' '23.7871'
Assert-True ($script:requests.Count -eq 1) 'A city switch overlapped daily requests.'
$script:pending[0].SetResult($forecastJson)
Complete-FmiDailyForecast
Assert-True ($null -eq $script:dailyHigh) 'The previous city populated the selected city forecast.'
Assert-True ($script:requests.Count -eq 2 -and $script:dailyTaskCity.Name -eq 'Tampere') 'The selected city was not requested after discarding the old result.'
Assert-True ($script:requests[1] -match 'latitude=61\.4991&longitude=23\.7871') 'The replacement request used the old coordinates.'
$script:pending[1].SetResult($forecastJson)
Complete-FmiDailyForecast
Assert-True ($script:dailyHigh -eq 10) 'The replacement request did not populate the forecast.'

# A failure still backs off during ordinary refreshes.
Reset-WeatherState
Start-FmiDailyForecast $helsinki '60.1695' '24.9354'
$script:pending[0].SetException((New-Object System.Exception -ArgumentList 'Simulated network failure'))
Complete-FmiDailyForecast
Start-FmiDailyForecast $helsinki '60.1695' '24.9354'
Assert-True ($script:requests.Count -eq 1) 'A failed request no longer respects its retry cooldown.'

Write-Output 'PASS: 6 weather-state regression scenarios (mocked HTTP; no widget or settings writes).'
