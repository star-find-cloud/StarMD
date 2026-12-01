# Run from PowerShell 7 on Windows after resolving the Flutter package.
param(
    [string] $Device = 'emulator-5554',
    [string] $NdkVersion = '28.2.13676358',
    [string] $AndroidSdk = $env:ANDROID_SDK_ROOT,
    [string] $Headers
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$project = Split-Path -Parent $PSScriptRoot
$build = Join-Path $project 'build/native-smoke'
if (-not $Headers) {
    $Headers = Join-Path $build 'libgit2-1.9.7/include'
}
if (!(Test-Path -LiteralPath (Join-Path $Headers 'git2.h'))) {
    throw 'Supply -Headers <libgit2 v1.9.7 include directory>. See README.md.'
}
$adb = Join-Path $AndroidSdk 'platform-tools/adb.exe'
$clang = Join-Path $AndroidSdk "ndk/$NdkVersion/toolchains/llvm/prebuilt/windows-x86_64/bin/clang.exe"
$configFile = Get-Item -LiteralPath (Join-Path $project '.dart_tool/package_config.json')
$config = Get-Content -LiteralPath $configFile.FullName -Raw | ConvertFrom-Json
$package = $config.packages | Where-Object name -eq git2dart_binaries
if (-not $package) { throw 'Run flutter pub get in poc/git first.' }
$binaryRoot = [Uri]::new([Uri]$configFile.FullName, $package.rootUri).LocalPath
$libs = Join-Path $binaryRoot 'android/src/main/jniLibs/x86_64'
if ((& $adb -s $Device shell getprop ro.product.cpu.abi).Trim() -ne 'x86_64') {
    throw 'This NDK probe is built for x86_64.'
}
New-Item -ItemType Directory -Force -Path $build | Out-Null
$binary = Join-Path $build 'probe'
& $clang --target=x86_64-linux-android24 -DGIT_EXPERIMENTAL_SHA256 -Wall -Wextra -Werror "-I$Headers" (Join-Path $PSScriptRoot 'smoke.c') "-L$libs" -lgit2 '-Wl,--allow-shlib-undefined' -o $binary

$remote = (& $adb -s $Device shell mktemp -d /data/local/tmp/starmd-git-XXXXXXXX).Trim()
if ($remote -notmatch '^/data/local/tmp/starmd-git-[a-zA-Z0-9]+$') {
    throw 'Unexpected adb fixture directory.'
}
& $adb -s $Device push $binary "$remote/probe"
foreach ($name in 'libcrypto.so','libssl.so','libssh2.so') {
    & $adb -s $Device push (Join-Path $libs $name) "$remote/$name"
}
# Match the shipped library's SONAME for the NDK-linked executable.
& $adb -s $Device push (Join-Path $libs 'libgit2.so') "$remote/libgit2-experimental.so"
& $adb -s $Device shell chmod 700 "$remote/probe"
$native = (& $adb -s $Device shell "cd $remote && LD_LIBRARY_PATH=$remote ./probe").Trim()
if ($native -notmatch '^libgit2 1\.9\.7 commit ([a-f0-9]{40})$') { throw "Unexpected native result: $native" }
$expected = $Matches[1]
$hostFixture = Join-Path $build (Split-Path $remote -Leaf)
& $adb -s $Device pull "$remote/clone" $hostFixture
$head = (& git -C $hostFixture rev-parse HEAD).Trim()
if ($head -ne $expected) { throw "Exported HEAD differs from $expected" }
if ((& git -C $hostFixture show 'HEAD:notes.md') -ne 'Android native probe') { throw 'Unexpected content.' }
if (& git -C $hostFixture status --porcelain=v1) { throw 'Exported clone is dirty.' }
& git -C $hostFixture fsck --full
Write-Output "$native, PC Git HEAD/content/status/fsck verified"
