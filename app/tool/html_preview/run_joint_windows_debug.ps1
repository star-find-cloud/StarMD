param(
  [string]$Flutter = 'flutter',
  [string]$DesignRepository
)

$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'This driver is for Windows Debug only.' }
$app = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$run = Join-Path ([IO.Path]::GetTempPath()) ('starmd-joint-' + [Guid]::NewGuid().ToString('N'))
$fixture = Join-Path $run 'fixture'
New-Item -ItemType Directory -Path $fixture | Out-Null
New-Item -ItemType File -Path (Join-Path $fixture '.joint-testing-fixture') | Out-Null

if ($DesignRepository) {
  $pin = '8e4e8863376d6a87922ec9fb8895fe2ef5a41398'
  $path = 'prototype/inline-html/' + [char]0x539F + [char]0x578B
  $archive = Join-Path $run 'design.zip'
  git -C $DesignRepository archive --format=zip "--output=$archive" $pin -- $path
  if ($LASTEXITCODE -ne 0) { throw 'The pinned design samples are unavailable.' }
  $extracted = Join-Path $run 'design'
  Expand-Archive -LiteralPath $archive -DestinationPath $extracted
  $original = Join-Path $extracted $path
  Copy-Item -LiteralPath $original -Destination (Join-Path $fixture 'pinned-design') -Recurse
}

Write-Output "Evidence: $run"
$application = $null
$axErrors = 0
Push-Location $app
try {
  $global:LASTEXITCODE = 0
  & $Flutter run -d windows --debug --no-pub -t tool/html_preview/joint_windows_debug.dart "--dart-define=STARMDS_DEBUG_WORKSPACE=$fixture" 2>&1 |
    ForEach-Object {
      if ($_ -match '^STARMDS_TEST_PID=(\d+)$') {
        $application = Get-Process -Id ([int]$Matches[1])
        # Keep the handle open through native DLL teardown. flutter run can
        # return success even if the application dies during that teardown.
        $null = $application.Handle
      }
      if ($_ -match 'Failed to update ui::AXTree') { $axErrors++ }
      Write-Output $_
    }
  $flutterExit = $LASTEXITCODE
} catch {
  [Console]::Error.WriteLine($_.ToString())
  $flutterExit = if ($LASTEXITCODE -ne 0) { $LASTEXITCODE } else { 1 }
} finally {
  Pop-Location
}

$report = Join-Path $fixture 'joint-result.txt'
$lines = if (Test-Path -LiteralPath $report -PathType Leaf) {
  Get-Content -LiteralPath $report
}
$lines | Write-Output
Write-Output "Flutter runner exit: $flutterExit"
if ($flutterExit -ne 0) { exit $flutterExit }
if ($null -eq $application -or !$application.WaitForExit(6000)) {
  throw 'Could not verify that the Windows application exited.'
}
Write-Output ('StarMD exit: 0x{0:X8}' -f $application.ExitCode)
if ($application.ExitCode -ne 0) { exit 1 }
Write-Output "AXTree errors: $axErrors"
if ($axErrors -ne 0) { exit 1 }
if ($lines -match '^\s*FAIL(?:\s|$)' -or $lines -cnotcontains 'PASS WINDOWS JOINT EDITOR FLOW') {
  [Console]::Error.WriteLine("Joint editor flow failed or did not complete. Report: $report")
  exit 1
}
exit 0
