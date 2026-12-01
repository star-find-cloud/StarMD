param(
    [string]$TestTarget = 'integration_test/windows_offline_test.dart',
    [string]$Evidence = 'W01'
)
$ErrorActionPreference = 'Stop'
$appRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$targetPath = [IO.Path]::GetFullPath((Join-Path $appRoot $TestTarget))
if (-not $targetPath.StartsWith((Join-Path $appRoot 'integration_test') + [IO.Path]::DirectorySeparatorChar) -or
    -not $targetPath.EndsWith('.dart') -or -not (Test-Path -LiteralPath $targetPath) -or
    $Evidence -notmatch '^W[0-9]{2}$') { throw 'Invalid Windows test target or evidence name' }
$evidenceRoot = Join-Path $appRoot "build/windows-debug-acceptance/$Evidence"
$logPath = Join-Path $evidenceRoot (([IO.Path]::GetFileNameWithoutExtension($TestTarget)) + '.log')
$settingsRoot = Join-Path $appRoot 'build/windows-debug-test-settings'
New-Item -ItemType Directory -Path $evidenceRoot,$settingsRoot -Force | Out-Null
# Use the same SDK and project. Only this process's Flutter settings location
# changes, so the normal Debug binary and the user's Flutter config stay intact.
$originalAppData = $env:APPDATA
$originalEvidence = $env:STARMDS_EVIDENCE
$settings = @{}
$originalSettings = Join-Path $originalAppData '.flutter_settings'
if (Test-Path -LiteralPath $originalSettings) {
    $settings = Get-Content -Raw -LiteralPath $originalSettings | ConvertFrom-Json -AsHashtable
}
$settings['build-dir'] = 'build/windows-debug-tests'
$settings | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $settingsRoot '.flutter_settings')
Push-Location $appRoot
try {
    $env:APPDATA = $settingsRoot
    $env:STARMDS_EVIDENCE = $evidenceRoot
    # Flutter test forces BuildMode.debug and does not accept a --debug flag.
    flutter --suppress-analytics test $TestTarget -d windows --no-pub --reporter expanded *> $logPath
    $testExit = $LASTEXITCODE
    Get-Content -LiteralPath $logPath -Tail 16
} finally {
    $env:APPDATA = $originalAppData
    $env:STARMDS_EVIDENCE = $originalEvidence
    Pop-Location
}
exit $testExit
