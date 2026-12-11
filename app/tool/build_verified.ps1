#requires -Version 7.4
[CmdletBinding()]
param([ValidateSet('debug', 'release')][string]$BuildMode = 'debug', [switch]$AllowDependencyDownload)
$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot -Parent
$workspace = Split-Path $project -Parent
$env:JAVA_HOME = 'D:\Android Studio\jbr'
$env:GRADLE_USER_HOME = Join-Path $workspace '.gradle-local'
$env:FLUTTER_ROOT = 'D:\flutter\flutter-sdk'
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.flutter-io.cn'
$dart = Join-Path $env:FLUTTER_ROOT 'bin/cache/dart-sdk/bin/dart.exe'
$flutter = Join-Path $env:FLUTTER_ROOT 'bin/cache/flutter_tools.snapshot'
function SourceManifest {
    @(Get-ChildItem "$project/lib","$project/assets","$project/android/app/src","$workspace/third_party/flark_flutter" -File -Recurse |
      Where-Object Name -ne 'starmd-build.json' |
      Sort-Object FullName | ForEach-Object {
        [ordered]@{path=[IO.Path]::GetRelativePath($project,$_.FullName); sha256=(Get-FileHash $_.FullName).Hash}
      }) + @(Get-Item "$project/pubspec.yaml","$project/pubspec.lock","$project/android/app/build.gradle.kts",$PSCommandPath | ForEach-Object {
        [ordered]@{path=[IO.Path]::GetRelativePath($project,$_.FullName); sha256=(Get-FileHash $_.FullName).Hash}
      })
}
Push-Location $project
try {
    & $dart $flutter pub get --offline --enforce-lockfile
    if ($LASTEXITCODE) { throw 'Locked offline dependency resolution failed.' }
    if ($BuildMode -eq 'release') {
        # This configured SDK generates a dev-only registration even though its
        # Gradle plugin excludes dev dependencies in release. Reproducibly filter
        # just this registration, guarded by the generated dependency metadata.
        $plugins = Get-Content .flutter-plugins-dependencies -Raw | ConvertFrom-Json
        $testPlugin = $plugins.plugins.android | Where-Object name -eq 'integration_test'
        if (!$testPlugin.dev_dependency) { throw 'integration_test must remain dev-only.' }
        $registrant = Join-Path $project 'android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java'
        $java = Get-Content $registrant -Raw
        $pattern = '(?ms)    try \{\r?\n      flutterEngine\.getPlugins\(\)\.add\(new dev\.flutter\.plugins\.integration_test\.IntegrationTestPlugin\(\)\);\r?\n    \} catch \(Exception e\) \{\r?\n      Log\.e\(TAG, "Error registering plugin integration_test, dev\.flutter\.plugins\.integration_test\.IntegrationTestPlugin", e\);\r?\n    \}\r?\n'
        $java = [regex]::Replace($java, $pattern, '')
        if ($java.Contains('IntegrationTestPlugin')) { throw 'Unexpected test registration format.' }
        [IO.File]::WriteAllText($registrant, $java)
    }
    $version = [regex]::Match((Get-Content pubspec.yaml -Raw),'(?m)^version:\s*(\S+)\+(\d+)').Groups
    # Direct Gradle builds need the same Dart version defines as flutter build.
    $versionDefines = @("FLUTTER_BUILD_NAME=$($version[1].Value)", "FLUTTER_BUILD_NUMBER=$($version[2].Value)")
    $dartDefines = ($versionDefines | ForEach-Object {
        [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($_))
    }) -join ','
    $propertiesPath = Join-Path $project 'android/local.properties'
    $properties = Get-Content $propertiesPath -Raw
    $properties = [regex]::Replace($properties,'(?m)^flutter.version(Name|Code)=.*\r?\n?','')
    $properties += "`nflutter.versionName=$($version[1].Value)`nflutter.versionCode=$($version[2].Value)`n"
    [IO.File]::WriteAllText($propertiesPath,$properties)
    $manifest = SourceManifest | ConvertTo-Json -Depth 5 -Compress
    $runId = [guid]::NewGuid().ToString('N')
    $evidenceDir = Join-Path $project "build/verified/$runId"
    New-Item -ItemType Directory -Force $evidenceDir,'android/app/src/main/assets' | Out-Null
    $stampPath = Join-Path $project 'android/app/src/main/assets/starmd-build.json'
    $stamp = [ordered]@{runId=$runId; mode=$BuildMode; version=$version[1].Value; buildNumber=$version[2].Value; sourceSha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($manifest)))}
    $stampJson = $stamp | ConvertTo-Json -Compress
    [IO.File]::WriteAllText($stampPath,$stampJson)
    try {
        Push-Location android
        try {
            $assembleTask = if ($BuildMode -eq 'release') { 'assembleRelease' } else { 'assembleDebug' }
            [string[]]$networkArgs = @()
            if (!$AllowDependencyDownload) { $networkArgs += '--offline' }
            & ./gradlew.bat $assembleTask @networkArgs --rerun-tasks '-Ptarget=lib/main.dart' '-Ptarget-platform=android-arm64,android-x64' '-Psplit-per-abi=true' "-Pdart-defines=$dartDefines" --console=plain *> "$evidenceDir/gradle.log"
            if ($LASTEXITCODE) { throw "Build failed; see $evidenceDir/gradle.log" }
        } finally { Pop-Location }
        if ((SourceManifest | ConvertTo-Json -Depth 5 -Compress) -cne $manifest) { throw 'Source changed during build.' }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $artifacts = foreach ($abi in @('x86_64','arm64-v8a')) {
            $apk = Join-Path $project "build/app/outputs/flutter-apk/app-$abi-$BuildMode.apk"
            $badging = (& D:/Android_Studio_sdk/build-tools/36.0.0/aapt.exe dump badging $apk) -join "`n"
            $offset = if ($abi -eq 'x86_64') {4000} else {2000}
            if (!$badging.Contains("name='dev.starmd.app'") -or !$badging.Contains("versionName='$($stamp.version)'") -or !$badging.Contains("versionCode='$($offset + [int]$stamp.buildNumber)'")) { throw 'Unexpected manifest.' }
            if ($BuildMode -eq 'release' -and $badging.Contains('application-debuggable')) { throw 'Release APK is debuggable.' }
            $zip = [IO.Compression.ZipFile]::OpenRead($apk)
            try {
                $reader = [IO.StreamReader]::new($zip.GetEntry('assets/starmd-build.json').Open())
                try { if ($reader.ReadToEnd() -cne $stampJson) { throw 'Build stamp mismatch.' } } finally { $reader.Dispose() }
                foreach ($lib in @('libgit2.so','libflutter.so','libsqlite3.so')) { if (!$zip.GetEntry("lib/$abi/$lib")) { throw "Missing $lib" } }
                if ($BuildMode -eq 'release' -and !$zip.GetEntry("lib/$abi/libapp.so")) { throw 'Missing AOT application.' }
            } finally { $zip.Dispose() }
            & D:/Android_Studio_sdk/build-tools/36.0.0/zipalign.exe -c -P 16 4 $apk *> "$evidenceDir/zipalign-$abi.log"
            if ($LASTEXITCODE) { throw 'APK ZIP alignment failed.' }
            [ordered]@{abi=$abi;path=$apk;sha256=(Get-FileHash $apk).Hash}
        }
        [ordered]@{stamp=$stamp; source=($manifest | ConvertFrom-Json); artifacts=@($artifacts)} | ConvertTo-Json -Depth 8 | Set-Content "$evidenceDir/evidence.json"
        Write-Output "$evidenceDir/evidence.json"
    } finally { if (Test-Path -LiteralPath $stampPath) { Remove-Item -LiteralPath $stampPath } }
} finally { Pop-Location }
