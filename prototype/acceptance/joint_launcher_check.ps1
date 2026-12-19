# Run from the implementation checkout with pwsh -File <path to this script>.
# Exercise only the launcher result handling, using temporary stub runners.
param([string]$Launcher = 'app/tool/html_preview/run_joint_windows_debug.ps1')
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$target = (Resolve-Path -LiteralPath $Launcher).Path
$work = Join-Path ([IO.Path]::GetTempPath()) ('starmd-launcher-check-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$stub = Join-Path $work 'fixture_runner.ps1'
@'
$ErrorActionPreference = 'Stop'
$flag = '--dart-define=STARMDS_DEBUG_WORKSPACE='
$arg = @($args | Where-Object { $_ -like "$flag*" })
if ($arg.Count -ne 1) { throw 'Expected a single debug workspace' }
$root = $arg[0].Substring($flag.Length)
if (-not (Test-Path -LiteralPath (Join-Path $root '.joint-testing-fixture'))) { throw 'Missing fixture marker' }
$report = Join-Path $root 'joint-result.txt'
Write-Output "STUB_RUN $env:QA8_REPORT_CASE"
switch ($env:QA8_REPORT_CASE) {
  'failed' { Set-Content -LiteralPath $report -Value 'FAIL Null check operator used on a null value' }
  'partial' { Set-Content -LiteralPath $report -Value 'StarMD official Windows Debug joint review' }
  'missing' { }
  'complete' { Set-Content -LiteralPath $report -Value 'PASS WINDOWS JOINT EDITOR FLOW' }
  'tool-failed' { exit 1 }
  default { throw 'Unknown stub result' }
}
exit 0
'@ | Set-Content -LiteralPath $stub -Encoding utf8
$oldCase = $env:QA8_REPORT_CASE
$oldTemp = $env:TEMP
$oldTmp = $env:TMP
$errors = 0
try {
  $env:TEMP = $work
  $env:TMP = $work
  foreach ($case in 'failed','partial','missing','complete','tool-failed') {
    $env:QA8_REPORT_CASE = $case
    $lines = & pwsh -NoProfile -File $target -Flutter $stub 2>&1
    $code = $LASTEXITCODE
    $ran = ($lines -join "`n").Contains("STUB_RUN $case")
    $ok = $ran -and (($code -eq 0) -eq ($case -eq 'complete'))
    Write-Output "$case   stub=$ran   exit=$code   expectedResult=$ok"
    if (-not $ok) { $errors++ }
  }
} finally {
  $env:QA8_REPORT_CASE = $oldCase
  $env:TEMP = $oldTemp
  $env:TMP = $oldTmp
}
if ($errors) { exit 1 }
exit 0
