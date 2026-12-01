#requires -Version 7.4
param([string]$Device = 'KFHEAI65A6KF5PEM', [string]$TestTarget = 'integration_test/offline_android_test.dart', [ValidateSet('android-x64','android-arm64')][string]$TargetPlatform = 'android-arm64', [string]$NetworkFixture)
$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot -Parent
$env:JAVA_HOME = 'D:\Android Studio\jbr'
$env:GRADLE_USER_HOME = 'E:\starMD\.gradle-local'
$env:FLUTTER_ROOT = 'D:\flutter\flutter-sdk'
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.flutter-io.cn'
$env:TEMP = 'E:\starMD\.gradle-local\temp'
$env:TMP = $env:TEMP
Push-Location $project
try {
    & D:/flutter/flutter-sdk/bin/cache/dart-sdk/bin/dart.exe D:/flutter/flutter-sdk/bin/cache/flutter_tools.snapshot pub get --offline --enforce-lockfile *> build-test-pub.log
    if ($LASTEXITCODE) { throw 'Test dependency resolution failed.' }
} finally { Pop-Location }
Push-Location "$project/android"
try {
    & ./gradlew.bat assembleDebug --offline '-PstarmdIntegration=true' "-Ptarget=$TestTarget" "-Ptarget-platform=$TargetPlatform" '-Psplit-per-abi=false' --console=plain *> "$project/build-test-android.log"
    if ($LASTEXITCODE) { throw 'Test APK build failed.' }
} finally { Pop-Location }
$apk = "$project/build/app/outputs/flutter-apk/app-debug.apk"
$badging = (& D:/Android_Studio_sdk/build-tools/36.0.0/aapt.exe dump badging $apk) -join "`n"
if (!$badging.Contains("name='dev.starmd.app.integration'")) { throw 'Refusing to install a test APK without the isolated application ID.' }
if ($NetworkFixture) {
    & D:/Android_Studio_sdk/platform-tools/adb.exe -s $Device install -r $apk
    if ($LASTEXITCODE) { throw 'Isolated fixture install failed.' }
    & D:/Android_Studio_sdk/platform-tools/adb.exe -s $Device shell run-as dev.starmd.app.integration mkdir -p files
    Get-Content -LiteralPath $NetworkFixture -Raw | & D:/Android_Studio_sdk/platform-tools/adb.exe -s $Device shell run-as dev.starmd.app.integration tee files/network-fixture.json > $null
    if ($LASTEXITCODE) { throw 'Isolated fixture injection failed.' }
}
Push-Location $project
try {
    & D:/flutter/flutter-sdk/bin/cache/dart-sdk/bin/dart.exe D:/flutter/flutter-sdk/bin/cache/flutter_tools.snapshot drive --driver=test_driver/integration_test.dart "--target=$TestTarget" -d $Device --no-pub --use-application-binary=$apk *> build-integration-emulator.log
    if ($LASTEXITCODE) { throw 'Android integration test failed.' }
    if (!(Select-String -LiteralPath build-integration-emulator.log -SimpleMatch 'All tests passed.') -or (Select-String -LiteralPath build-integration-emulator.log -SimpleMatch 'Some tests failed.')) { throw 'Android test driver did not report a passing test result.' }
    Get-Content build-integration-emulator.log -Tail 12
} finally { Pop-Location }
