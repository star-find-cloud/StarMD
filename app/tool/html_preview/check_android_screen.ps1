#requires -Version 7.4
# Start this observer before the driver announces FIRST READY for the new run.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Adb,
    [Parameter(Mandatory)][string]$Serial,
    [Parameter(Mandatory)][string]$DriveLog,
    [Parameter(Mandatory)][string]$Evidence,
    [ValidateRange(1, 3600)][int]$TimeoutSeconds = 300
)
$ErrorActionPreference = 'Stop'
$package = 'dev.starmd.app.integration'
$prefix = @('-s', $Serial)
$directory = [IO.Directory]::CreateDirectory($Evidence).FullName
$logPath = [IO.Path]::GetFullPath($DriveLog)
$signalRoot = "/data/(?:data|user/0)/$([regex]::Escape($package))/files/workspace"
$marker = [regex]("HTML_PREVIEW_DEVICE (?<phase>FIRST|COUNT1|COUNT2|SECOND) READY signal=" +
    "(?<root>$signalRoot/preview-[0-9]+)/\k<phase>\.done(?: tap=(?<x>[0-9]+),(?<y>[0-9]+))?")
function Read-Markers {
    if (Test-Path -LiteralPath $logPath -PathType Leaf) {
        $log = Get-Content -LiteralPath $logPath -Raw
        if ($log) { $marker.Matches($log) }
    }
}
$oldRoots = @(Read-Markers | ForEach-Object { $_.Groups['root'].Value })
Write-Output "Waiting for a new FIRST marker in $logPath"
function Assert-Foreground {
    $windows = & $Adb @prefix shell dumpsys window
    $focus = ($windows -match 'mCurrentFocus=') -join ' '
    if ($LASTEXITCODE -or $focus -notmatch "\s$([regex]::Escape($package))/") {
        throw "Expected the isolated test application in the foreground. Current focus: $focus"
    }
}
& $Adb @prefix shell input keyevent KEYCODE_WAKEUP
if ($LASTEXITCODE) { throw 'Could not wake the selected device.' }

$runRoot = $null
$names = [ordered]@{
    FIRST = 'first-count0'
    COUNT1 = 'first-count1'
    COUNT2 = 'first-count2'
    SECOND = 'second-bravo'
}
foreach ($phase in $names.Keys) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $match = $null
    $needsTap = $phase -in 'FIRST', 'COUNT1'
    while (!$match -and $clock.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        $match = Read-Markers | Where-Object {
            $path = $_.Groups['root'].Value
            $_.Groups['phase'].Value -eq $phase -and $path -notin $oldRoots -and
                (!$runRoot -or $runRoot -eq $path) -and
                (!$needsTap -or $_.Groups['x'].Success)
        } | Select-Object -Last 1
        if (!$match) { Start-Sleep -Milliseconds 250 }
    }
    if (!$match) { throw "Timed out waiting for a new $phase READY in $logPath" }
    $runRoot = $match.Groups['root'].Value
    $signal = "$runRoot/$phase.done"
    Assert-Foreground
    $path = Join-Path $directory ($names[$phase] + '.png')
    # PowerShell 7.4+ redirects the native PNG byte stream without re-encoding.
    & $Adb @prefix exec-out screencap -p > $path
    if ($LASTEXITCODE) { throw "Failed to capture $phase" }
    $frame = [Drawing.Image]::FromFile($path)
    try {
        $width = $frame.Width
        $height = $frame.Height
    } finally { $frame.Dispose() }
    if ($needsTap) {
        $x = [int]$match.Groups['x'].Value
        $y = [int]$match.Groups['y'].Value
        if ($x -ge $width -or $y -ge $height) { throw "Tap ($x,$y) outside image ${width}x$height" }
        Assert-Foreground
        & $Adb @prefix shell input tap $x $y
        if ($LASTEXITCODE) { throw "Android touch input failed at ($x,$y)." }
        Write-Output "$phase touched ($x,$y)"
    }
    & $Adb @prefix shell run-as $package touch $signal
    if ($LASTEXITCODE) { throw "Could not acknowledge $phase" }
    Write-Output "$phase captured $path and acknowledged $signal"
}
