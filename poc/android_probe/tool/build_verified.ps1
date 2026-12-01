#requires -Version 7.4
[CmdletBinding()]
param(
    [string]$JavaHome = $env:JAVA_HOME,
    [string]$GradleUserHome = $env:GRADLE_USER_HOME
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$project = Split-Path $PSScriptRoot -Parent
$workspace = [IO.Path]::GetFullPath((Join-Path $project '../..'))
$android = Join-Path $project 'android'
$propertiesPath = Join-Path $android 'local.properties'
$properties = [IO.File]::ReadAllText($propertiesPath)
$sdkMatch = [regex]::Match($properties, '(?m)^sdk.dir=(.+)$')
if (!$sdkMatch.Success) { throw 'Android SDK missing from local.properties.' }
$sdk = $sdkMatch.Groups[1].Value.Trim().Replace('\\', '\').Replace('\:', ':')
$flutterMatch = [regex]::Match($properties, '(?m)^flutter.sdk=(.+)$')
if (!$flutterMatch.Success) { throw 'Flutter SDK missing from local.properties.' }
$flutterSdk = $flutterMatch.Groups[1].Value.Trim().Replace('\\', '\').Replace('\:', ':')
$flutter = Join-Path $flutterSdk 'bin/flutter.bat'
if (!(Test-Path -LiteralPath $flutter -PathType Leaf)) { throw 'Configured Flutter SDK is unavailable.' }
$versionMatch = [regex]::Match([IO.File]::ReadAllText((Join-Path $project 'pubspec.yaml')), '(?m)^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$')
if (!$versionMatch.Success) { throw 'pubspec.yaml must contain a numeric version and build number.' }
$version = $versionMatch.Groups[1].Value
$buildNumber = [int]$versionMatch.Groups[2].Value
$tools = Get-ChildItem (Join-Path $sdk 'build-tools') -Directory |
    Where-Object { $_.Name -match '^\d+\.\d+\.\d+$' } |
    Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
if (!$tools) { throw 'No installed Android build tools found.' }
$aapt = Join-Path $tools.FullName 'aapt.exe'
$zipalign = Join-Path $tools.FullName 'zipalign.exe'
if ($JavaHome) { $env:JAVA_HOME = $JavaHome }
if ($GradleUserHome) { $env:GRADLE_USER_HOME = $GradleUserHome }

function Get-SourceManifest {
    $roots = @('poc/android_probe/lib', 'poc/android_probe/assets', 'poc/android_probe/android', 'poc/editor/lib', 'poc/git/lib', 'poc/merge/lib', 'third_party/livemd_flutter')
    $files = foreach ($root in $roots) {
        Get-ChildItem (Join-Path $workspace $root) -File -Recurse |
            Where-Object { $_.FullName -notmatch '[\\/](build|\.gradle|\.kotlin|\.dart_tool|\.idea)[\\/]' -and $_.Name -notin @('local.properties', 'starmd-build.json') }
    }
    foreach ($package in @('android_probe', 'editor', 'git', 'merge')) {
        $files += Get-Item (Join-Path $workspace "poc/$package/pubspec.yaml"), (Join-Path $workspace "poc/$package/pubspec.lock")
    }
    $files += Get-Item $PSCommandPath
    @($files | Sort-Object FullName -Unique | ForEach-Object {
        [ordered]@{ path = [IO.Path]::GetRelativePath($workspace, $_.FullName).Replace('\', '/'); sha256 = (Get-FileHash $_.FullName).Hash }
    })
}

# Refresh package_config and plugin metadata from the enforced existing lock
# before recording the source snapshot that Gradle will consume.
Push-Location $project
try {
    & $flutter pub get --offline --enforce-lockfile
    if ($LASTEXITCODE -ne 0) { throw "Locked offline dependency resolution failed with exit code $LASTEXITCODE." }
} finally { Pop-Location }
$manifest = Get-SourceManifest
$manifestJson = ConvertTo-Json -InputObject $manifest -Depth 4 -Compress
$fingerprint = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($manifestJson)))
$runId = [guid]::NewGuid().ToString('N')
$stamp = [ordered]@{ runId = $runId; sourceSha256 = $fingerprint; version = $version; buildNumber = $buildNumber }
$stampJson = $stamp | ConvertTo-Json -Compress
$stampDir = Join-Path $android 'app/src/main/assets'
$stampPath = Join-Path $stampDir 'starmd-build.json'
if (Test-Path -LiteralPath $stampPath) { throw 'An existing build stamp must be reviewed before starting another build.' }
$runDirectory = Join-Path $project "build/verified/$runId"
New-Item -ItemType Directory -Force -Path $runDirectory, $stampDir | Out-Null
$updated = [regex]::Replace($properties, '(?m)^flutter.version(Name|Code)=.*\r?\n?', '')
$updated += "`nflutter.versionName=$version`nflutter.versionCode=$buildNumber`n"
[IO.File]::WriteAllText($propertiesPath, $updated)
[IO.File]::WriteAllText($stampPath, $stampJson)
$artifacts = @()
try {
    Push-Location $android
    try {
        & ./gradlew.bat assembleDebug --offline --rerun-tasks '-Ptarget=lib/main.dart' '-Ptarget-platform=android-arm64,android-x64' '-Psplit-per-abi=true' --console=plain 2>&1 |
            Tee-Object -FilePath (Join-Path $runDirectory 'gradle.log')
        if ($LASTEXITCODE -ne 0) { throw "Gradle failed with exit code $LASTEXITCODE." }
    } finally { Pop-Location }
    if ((ConvertTo-Json -InputObject (Get-SourceManifest) -Depth 4 -Compress) -cne $manifestJson) {
        throw 'Source changed during build. Rebuild a stable source snapshot.'
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    foreach ($abi in @('arm64-v8a', 'x86_64')) {
        $apk = Join-Path $project "build/app/outputs/apk/debug/app-$abi-debug.apk"
        $badging = (& $aapt dump badging $apk) -join "`n"
        if ($LASTEXITCODE -ne 0) { throw 'aapt failed.' }
        $offset = if ($abi -eq 'arm64-v8a') { 2000 } else { 4000 }
        $expectedCode = $offset + $buildNumber
        if (!$badging.Contains("versionName='$version'") -or !$badging.Contains("versionCode='$expectedCode'") -or !$badging.Contains("native-code: '$abi'")) {
            throw "Manifest version or ABI mismatch in $apk."
        }
        if (!$badging.Contains("name='dev.starmd.poc.android_probe'")) { throw 'Unexpected application ID.' }
        $zip = [IO.Compression.ZipFile]::OpenRead($apk)
        try {
            foreach ($library in @('libflutter.so', 'libgit2.so', 'libflark_parse.so')) {
                if (!$zip.GetEntry("lib/$abi/$library")) { throw "Missing $library in $abi." }
            }
            $entry = $zip.GetEntry('assets/starmd-build.json')
            if (!$entry) { throw 'Fresh build stamp missing from APK.' }
            $reader = [IO.StreamReader]::new($entry.Open())
            try { if ($reader.ReadToEnd() -cne $stampJson) { throw 'APK contains a stale build stamp.' } } finally { $reader.Dispose() }
            $entry = $zip.GetEntry('assets/flutter_assets/kernel_blob.bin')
            if (!$entry) { throw 'Debug kernel missing.' }
            $reader = [IO.StreamReader]::new($entry.Open())
            try { $kernel = $reader.ReadToEnd() } finally { $reader.Dispose() }
            # Debug kernels retain source text. Validate the exact local files,
            # not a token that may appear in another editor or comment.
            foreach ($file in @('live_markdown_editor.dart', 'document_markdown_editing_controller.dart')) {
                $source = [IO.File]::ReadAllText((Join-Path $workspace "third_party/livemd_flutter/lib/src/$file"))
                if (!$kernel.Contains($source)) { throw "Packaged source differs from patched $file." }
            }
        } finally { $zip.Dispose() }
        & $zipalign -c -P 16 4 $apk
        if ($LASTEXITCODE -ne 0) { throw 'APK ZIP alignment failed.' }
        $artifacts += [ordered]@{ abi = $abi; source = $apk; sha256 = (Get-FileHash $apk).Hash; versionCode = $expectedCode }
    }
    $destination = Join-Path $project "build/p0/$version-$buildNumber-$runId"
    New-Item -ItemType Directory -Path $destination | Out-Null
    foreach ($artifact in $artifacts) {
        $name = "starmd-$version-$($artifact.abi)-debug.apk"
        Copy-Item -LiteralPath $artifact.source -Destination (Join-Path $destination $name)
        if ((Get-FileHash (Join-Path $destination $name)).Hash -ne $artifact.sha256) { throw 'Published copy hash mismatch.' }
        $artifact.Remove('source')
        $artifact['file'] = $name
    }
    [ordered]@{ build = $stamp; sources = $manifest; artifacts = $artifacts; deviceTest = 'not_run'; utc = [DateTime]::UtcNow.ToString('o') } |
        ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $destination 'evidence.json') -Encoding utf8
    Write-Output "Verified artifacts: $destination"
} finally {
    Remove-Item -LiteralPath $stampPath -ErrorAction SilentlyContinue
}
