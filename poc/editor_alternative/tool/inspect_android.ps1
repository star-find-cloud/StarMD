# Execute the package's build hook for Android targets without building an APK.
param(
    [string] $Dart = 'D:/flutter/flutter-sdk/bin/cache/dart-sdk/bin/dart.exe',
    [string] $AndroidSdk = $env:ANDROID_SDK_ROOT,
    [string] $NdkVersion = '28.2.13676358'
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$project = Split-Path -Parent $PSScriptRoot
$configFile = Get-Item -LiteralPath (Join-Path $project '.dart_tool/package_config.json')
$packages = Get-Content -LiteralPath $configFile -Raw | ConvertFrom-Json
$package = $packages.packages | Where-Object name -eq flark
$root = [Uri]::new([Uri]$configFile.FullName, $package.rootUri).LocalPath
$manifest = Get-Content -LiteralPath (Join-Path $root 'hook/prebuilt.json') -Raw | ConvertFrom-Json
$shared = Join-Path $project '.dart_tool/hooks_runner/shared/flark/build'
$readElf = Join-Path $AndroidSdk "ndk/$NdkVersion/toolchains/llvm/prebuilt/windows-x86_64/bin/llvm-readelf.exe"
$targets = [ordered]@{
    arm64 = 'aarch64-linux-android'
    x64 = 'x86_64-linux-android'
    arm = 'armv7-linux-androideabi'
}
foreach ($arch in $targets.Keys) {
    $dir = (New-Item -ItemType Directory -Force -Path (Join-Path $project "build/android-native-hook/$arch")).FullName
    $spec = @{
        config = @{
            build_asset_types = @('code_assets/code')
            linking_enabled = $false
            extensions = @{code_assets = @{
                target_os = 'android'
                target_architecture = $arch
                link_mode_preference = 'dynamic'
                android = @{target_ndk_api = 24}
            }}
        }
        package_name = 'flark'
        package_root = $root.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
        out_dir_shared = $shared + [IO.Path]::DirectorySeparatorChar
        out_file = Join-Path $dir 'output.json'
        assets = @{}
        user_defines = @{}
    }
    $inputFile = Join-Path $dir 'input.json'
    $spec | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $inputFile -Encoding utf8
    & $Dart "--packages=$configFile" (Join-Path $root 'hook/build.dart') --config $inputFile
    $output = Get-Content -LiteralPath $spec.out_file -Raw | ConvertFrom-Json
    if ($output.status -ne 'success') { throw "Flark hook failed for $arch" }
    $asset = $output.assets | Where-Object { $_.encoding.id -eq 'package:flark/src/parse/native.dart' }
    if ($asset.encoding.link_mode.type -ne 'dynamic_loading_bundle') { throw "Missing bundled library for $arch" }
    $library = $asset.encoding.file
    $hash = (Get-FileHash -LiteralPath $library).Hash.ToLowerInvariant()
    if ($hash -ne $manifest.files.($targets[$arch]).sha256) { throw "SHA-256 mismatch for $arch" }
    "$arch $hash"
    & $readElf -h -lW -d --dyn-syms $library | Select-String 'Machine:| LOAD |NEEDED| flark_parse(_free|_schema_version)?$'
}
