param(
    [string]$AndroidSdk = 'D:/Android_Studio_sdk',
    [string]$GitDirectory = 'D:/Git',
    [int]$Jobs = 2,
    [switch]$ResumeLibraries
)
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../build/16k'))
$ndk = Join-Path $AndroidSdk 'ndk/28.2.13676358'
$cmake = Join-Path $AndroidSdk 'cmake/3.22.1/bin/cmake.exe'
$ninja = Join-Path $AndroidSdk 'cmake/3.22.1/bin/ninja.exe'
$openssl = Join-Path $root 'openssl-openssl-3.0.15'
$ssh = Join-Path $root 'libssh2-libssh2-1.11.1'
$git = Join-Path $root 'libgit2-1.9.7'

New-Item -ItemType Directory -Force $root | Out-Null
foreach ($source in (Get-Content -Raw "$PSScriptRoot/sources-16k.json" | ConvertFrom-Json)) {
    $archive = Join-Path $root $source.file
    if (!(Test-Path -LiteralPath $archive)) {
        Invoke-WebRequest -Uri $source.url -OutFile $archive
    }
    if ((Get-FileHash $archive).Hash -ne $source.sha256) { throw "Source checksum mismatch: $archive" }
    # libgit2's test fixtures contain symlinks that need Windows privileges.
    # Production compilation has no dependency on those test fixtures.
    if (!$ResumeLibraries) {
        & tar -xf $archive -C $root --exclude '*/tests/resources/*'
        if ($LASTEXITCODE) { throw "Source extraction failed: $archive" }
    }
}

# Sources and local Perl modules are documented in PAGE_SIZE.md. All outputs
# remain in this experiment. No global Perl, NDK or Pub cache is modified.
foreach ($inputPath in @($cmake, $ninja, "$GitDirectory/usr/bin/bash.exe", "$openssl/Configure", "$ssh/CMakeLists.txt", "$git/CMakeLists.txt")) {
    if (!(Test-Path -LiteralPath $inputPath)) { throw "Missing input: $inputPath" }
}
function MsysPath([string]$path) {
    $path = $path.Replace('\', '/')
    return '/' + $path.Substring(0, 1).ToLowerInvariant() + $path.Substring(2)
}
$msysRoot = MsysPath $root
$msysNdk = MsysPath $ndk
$build = @'
set -euo pipefail
export MSYS2_ENV_CONV_EXCL=PERL5LIB
export PERL5LIB=$(find __ROOT__ -mindepth 2 -maxdepth 2 -type d -name lib | paste -sd:)
export ANDROID_NDK_ROOT=__NDK__
export PATH="$ANDROID_NDK_ROOT/toolchains/llvm/prebuilt/windows-x86_64/bin:$ANDROID_NDK_ROOT/prebuilt/windows-x86_64/bin:$PATH"
cd __ROOT__/openssl-openssl-3.0.15
perl Configure android-arm64 -D__ANDROID_API__=24 --prefix=__ROOT__/openssl-install no-tests shared
perl '-I.' -Mconfigdata util/dofile.pl -oMakefile include/crypto/bn_conf.h.in > include/crypto/bn_conf.h
perl '-I.' -Mconfigdata util/dofile.pl -oMakefile include/crypto/dso_conf.h.in > include/crypto/dso_conf.h
make -j__JOBS__ SHELL=__GIT__/usr/bin/sh.exe 'CC=clang --target=aarch64-linux-android24'
'@
$build = $build.Replace('__ROOT__', $msysRoot).Replace('__NDK__', $msysNdk).Replace('__JOBS__', "$Jobs").Replace('__GIT__', $GitDirectory.Replace('\', '/'))
if (!$ResumeLibraries) {
    & "$GitDirectory/usr/bin/bash.exe" -lc $build *> "$root/openssl-build.log"
    if ($LASTEXITCODE) { throw "OpenSSL build failed. See $root/openssl-build.log" }
}
$common = @('-G', 'Ninja', "-DCMAKE_MAKE_PROGRAM=$ninja", "-DCMAKE_TOOLCHAIN_FILE=$ndk/build/cmake/android.toolchain.cmake", '-DANDROID_ABI=arm64-v8a', '-DANDROID_PLATFORM=android-24', '-DCMAKE_BUILD_TYPE=Release', '-DBUILD_SHARED_LIBS=ON', "-DOPENSSL_INCLUDE_DIR=$openssl/include", "-DOPENSSL_SSL_LIBRARY=$openssl/libssl.so", "-DOPENSSL_CRYPTO_LIBRARY=$openssl/libcrypto.so")
& $cmake -S $ssh -B "$root/ssh-build" @common -DBUILD_STATIC_LIBS=OFF -DBUILD_TESTING=OFF -DBUILD_EXAMPLES=OFF -DCRYPTO_BACKEND=OpenSSL
if ($LASTEXITCODE) { throw 'libssh2 configure failed' }
& $cmake --build "$root/ssh-build" --parallel $Jobs
if ($LASTEXITCODE) { throw 'libssh2 build failed' }
$sshLibrary = (Get-ChildItem "$root/ssh-build" -Recurse -Filter libssh2.so | Select-Object -First 1).FullName
if (!$sshLibrary) { throw 'libssh2.so was not produced' }
& $cmake -S $git -B "$root/git-build" @common -DBUILD_TESTS=OFF -DBUILD_CLI=OFF -DUSE_HTTPS=OpenSSL -DUSE_SSH=libssh2 -DEXPERIMENTAL_SHA256=ON "-DLIBSSH2_INCLUDE_DIR=$ssh/include" "-DLIBSSH2_LIBRARY=$sshLibrary"
if ($LASTEXITCODE) { throw 'libgit2 configure failed' }
& $cmake --build "$root/git-build" --parallel $Jobs
if ($LASTEXITCODE) { throw 'libgit2 build failed' }
$gitLibrary = (Get-ChildItem "$root/git-build" -Recurse -Filter libgit2-experimental.so | Select-Object -First 1).FullName
if (!$gitLibrary) { throw 'libgit2-experimental.so was not produced' }
$out = New-Item -ItemType Directory -Force "$root/export-arm64-v8a"
Copy-Item "$openssl/libssl.so", "$openssl/libcrypto.so", $sshLibrary -Destination $out
Copy-Item $gitLibrary -Destination "$out/libgit2.so"
foreach ($library in Get-ChildItem $out -Filter '*.so') {
    $loads = & "$ndk/toolchains/llvm/prebuilt/windows-x86_64/bin/llvm-readelf.exe" -lW $library.FullName | Select-String '^\s+LOAD\s'
    if ($LASTEXITCODE) { throw 'ELF inspection failed' }
    if (!$loads -or ($loads | Where-Object { $_.Line -notmatch '0x4000\s*$' })) {
        throw "16 KiB alignment failed: $($library.Name)"
    }
    $loads
    & "$ndk/toolchains/llvm/prebuilt/windows-x86_64/bin/llvm-readelf.exe" -d $library.FullName | Select-String 'SONAME|NEEDED'
    Get-FileHash $library.FullName
}
