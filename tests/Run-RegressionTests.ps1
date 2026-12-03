# Run each isolated test in Windows PowerShell 5.1, the supported app runtime.
$ErrorActionPreference = 'Stop'
$enginePath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$testFiles = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter 'Test-*.ps1' | Sort-Object Name)
if ($testFiles.Count -eq 0) { throw 'No regression tests found.' }
foreach ($testFile in $testFiles) {
    Write-Output "Running $($testFile.Name)"
    & $enginePath -NoProfile -NonInteractive -File $testFile.FullName
    if ($LASTEXITCODE -ne 0) { throw "$($testFile.Name) failed with exit code $LASTEXITCODE." }
}
Write-Output "PASS: All $($testFiles.Count) regression test scripts completed."
