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
Push-Location $app
try {
  & $Flutter run -d windows --debug --no-pub -t tool/html_preview/joint_windows_debug.dart "--dart-define=STARMDS_DEBUG_WORKSPACE=$fixture"
  $flutterExit = $LASTEXITCODE
} finally {
  Pop-Location
}
$report = Join-Path $fixture 'joint-result.txt'
if (Test-Path -LiteralPath $report) { Get-Content -LiteralPath $report }
Write-Output "Flutter runner exit: $flutterExit"
exit $flutterExit
