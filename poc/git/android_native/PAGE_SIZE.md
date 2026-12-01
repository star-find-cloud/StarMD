# Android Git 原生库的 16 KiB 页验证

2026-11-27。现有 NDK r28c 可为 Android 两种 64 位 ABI 生成 16 KiB 对齐的共享库。已发布的 Git 四库仍需重新链接或更换上游版本。当前执行了原包检查和小型交叉链接对照；Git 四库的重编及 16 KiB Android 设备运行均待验证。

## 已测制品

官方 Pub API 返回 git2dart_binaries 最新稳定版 **1.14.1**，归档 SHA-256 为 `ff0440138a62830982d3298abbaf1acefec5178dba46d337fe8567d19a4b7015`。实测输入取自本机缓存中的此版本。逐个文件的 SHA-256 与该包各 ABI 的 `openssl-provenance.json` 全部一致。清单标注 libgit2 1.9.7、libssh2 1.11.1、OpenSSL 3.0.15。[官方版本](https://pub.dev/packages/git2dart_binaries/versions/1.14.1) · [版本查询](https://pub.dev/api/packages/git2dart_binaries)

| 文件 | arm64-v8a SHA-256 前 16 位 | x86_64 SHA-256 前 16 位 | 两个 ABI 的全部 PT_LOAD 对齐 |
| --- | --- | --- | --- |
| libgit2.so | 33426A81D3427B25 | D3EAE68303873BE6 | 4096 |
| libssh2.so | 9B43FA9655C5938F | 1D9A84EBD93DD027 | 4096 |
| libssl.so | 279DE7D07A16F64D | CEBF380E49668B8E | 4096 |
| libcrypto.so | F9A7CB8261142F2B | C6C993B821B93055 | 4096 |

Android Studio 中的 NDK 为 `28.2.13676358`，Clang 为 19.0.1。分别对 `aarch64-linux-android21` 和 `x86_64-linux-android21` 从同一行 C 源码生成微型共享库，两个 ELF 均有三个 LOAD 段，实测均为 `align 2**14`。对照探针不依赖 Git、OpenSSL、libssh2，也没有运行 Git 业务。临时输出在检查后删除。现场模拟器 `emulator-5554` 的 `adb shell getconf PAGE_SIZE` 返回 **4096**。

复核时使用现有 NDK；下面命令将对照探针输出到新建的临时目录。

```powershell
$bin = Join-Path $env:ANDROID_SDK_ROOT 'ndk/28.2.13676358/toolchains/llvm/prebuilt/windows-x86_64/bin'
$work = New-Item -ItemType Directory -Path (Join-Path $env:TEMP ([guid]::NewGuid().ToString()))
foreach ($target in 'aarch64-linux-android21','x86_64-linux-android21') {
    $elf = Join-Path $work.FullName "$target.so"
    'int alignment_probe(void) { return 16; }' | & "$bin/clang.exe" "--target=$target" -shared -fPIC -x c - -o $elf
    if ($LASTEXITCODE -ne 0) { throw 'clang failed' }
    & "$bin/llvm-objdump.exe" -p $elf | Select-String '^\s+LOAD '
}
```

对包中 `android/src/main/jniLibs/<abi>/<library>.so` 执行相同的 objdump 命令可复核上表。ELF 的 LOAD 对齐和 APK 中 ZIP 条目的对齐须分别检查。外层 Gradle/CMake 会打包已链接的四库，重建 Flutter 宿主只会重复使用其原有 LOAD 段。[Android 官方检查步骤](https://developer.android.com/guide/practices/page-sizes)

## 重编条件与复验顺序

### 2026-11-30 Windows 实编进展

已找到现有 Git for Windows 的 MSYS Perl 5.38.2（D:/Git/usr/bin/perl.exe）与 NDK 内的 GNU Make 4.3。Pub 最新稳定版仍为 1.14.1。上游 Android action 仍固定 r26d。

本轮使用现有 NDK r28c、Git Bash 与 SDK CMake，取得固定版本 OpenSSL 和 libssh2 源码，并复用 libgit2 1.9.7 归档。Git Perl 精简分发缺少 Locale::Maketext::Simple、ExtUtils::MakeMaker 和 Pod 系列模块，已把对应 CPAN 源码解包至实验目录，用局部 PERL5LIB 引用。原料及 SHA-256 记录于 [sources-16k.json](sources-16k.json)。没有修改系统 Perl、SDK 或 Pub 缓存。

真实 Configure 已成功识别 android-arm64 / API 24，生成 Makefile 和配置头。Windows make 调用 MSYS Perl 时会转换 PERL5LIB 分隔符，设置 MSYS2_ENV_CONV_EXCL=PERL5LIB 后完成恢复。首次缺模块留下的空 bn_conf.h/dso_conf.h 导致 DSO_EXTENSION 未定义，显式重新生成这两个头后继续编译。当前完整库构建日志在 ../build/16k/openssl-build.log。

[build_16k.ps1](build_16k.ps1) 固定源码校验、局部 Perl 环境和 HTTPS/SSH 配置，可从本目录执行。该脚本的默认目标为 arm64-v8a、API 24。完整制品产出与设备回归须单列记录。

2026-11-30 已完成 arm64 四库实际编译。OpenSSL 首次链接受 Windows cmd 命令长度限制失败，改用现有 Git MSYS sh 和直接调用 `clang --target=aarch64-linux-android24` 后成功。libssh2 与 libgit2 随后通过现有 CMake/Ninja 完成 Release 构建。缓存明确包含 `USE_HTTPS=OpenSSL`、`USE_SSH=libssh2`、`EXPERIMENTAL_SHA256=ON`。脚本 `-ResumeLibraries` 可复用已完成的 OpenSSL，继续 SSH/Git 构建。

产物在 `../build/16k/export-arm64-v8a/`。下表每个文件的全部 LOAD 段均为 **0x4000**。已执行下述 4 KiB 真机原生加载；网络传输和 16 KiB 设备运行尚未执行。

主任务用同版头文件将 `smoke.c` 编译为 arm64 可执行文件，在 Find X6 的独立 `/data/local/tmp/starmd-git-8I1PdIVX` 中加载上述四库。实际初始化、建库、暂存、提交及本地克隆均成功；克隆导出后经 PC Git 检查 HEAD `dee7782a9686c4f614b50e9e525fb7b4e67f5646`、文件内容、干净工作树和 fsck 均通过。设备 `PAGE_SIZE=4096`，该结果验证新库的 4 KiB 兼容运行，不代表 16 KiB 系统或 Flutter FFI/APK 集成通过。记录为 `../build/16k/findx6-smoke.json`。

| 文件 | SHA-256 | 非系统 NEEDED |
| --- | --- | --- |
| libcrypto.so | F6677D7A60E187103021C1DED24AE7A030CA0EFE331A1EDB3E832C0B6FA0C538 | 无 |
| libssl.so | F004C517CF704FBDE7E2A627DF985B5E350697AF5DC466123BC1EE3AF49E7C0E | libcrypto.so |
| libssh2.so | F3C7F7794D2D0C0C06C90812A1A7C3D1947B75704FAE89A2239BC2CFDB39BA71 | libcrypto.so |
| libgit2.so | 91F56AFAC7F611416FE5F198AFCDED333834D78F096058F85E7F8E8FA41D3D8B | libssl.so、libcrypto.so、libssh2.so |

各库 SONAME 与文件名相同，只有 libgit2 保持上游的 `libgit2-experimental.so` SONAME，按原包约定导出为 `libgit2.so`。其余 NEEDED 为 Android 系统的 libc/libdl/libm/libz。没有 `.so.3` 或桌面库路径依赖。最终 APK 打包、加载及 HTTPS/SSH 行为仍需要验证后才能接入正式依赖。

1. **现有原料。** 本机已装 Windows NDK r28c、CMake 3.22.1 和 Ninja。`poc/git/build/native-smoke/v1.9.7.tar.gz`（本地产物目录）含 libgit2 的 CMakeLists 及源码，SHA-256 为 `1a4fbe7589e814777ae76b64734ad80f4ecad22cd33a22682a2aaea4ae5375e7`。本次检查项目构建目录、Android SDK、Gradle/Pub 常规缓存和临时制品目录，未定位完整的匹配版 OpenSSL、libssh2 源码集或已有 16 KiB 四库。WSL 查询未列出已注册发行版。
2. **上游入口。** 上游构建流水线固定三项源码版本，Android action 在 Linux/macOS 上选择对应宿主 NDK，通过 OpenSSL Configure(shared) → libssh2 CMake → libgit2 CMake 生成四库。action 和缓存指纹中都固定了 r26d。引用为核查当日上游 HEAD，已发布二进制以版本包及其清单为准。[构建输入](https://github.com/DartGit-dev/git2dart_binaries/blob/7bb2b982ffd7b11f24b1c17de773c5960d556175/.github/workflows/build_package.yml) · [Android action](https://github.com/DartGit-dev/git2dart_binaries/blob/7bb2b982ffd7b11f24b1c17de773c5960d556175/.github/actions/build-android/action.yml)
3. **最小适配范围。** 取得完整的匹配源码，并使用已具备相应构建工具的受支持宿主，或先验证 Windows 宿主上的 OpenSSL Configure/Make 路径。复用上游编译与产物收集参数，改用对应宿主的 r28c，同时更新含 r26d 的缓存指纹，使用全新的输出目录。保留 `USE_HTTPS=OpenSSL`、`USE_SSH=libssh2` 和 `EXPERIMENTAL_SHA256=ON`；实测原包 `libgit2.so` 的 SONAME 为 `libgit2-experimental.so`。重建后复查 SONAME/NEEDED、导出 ABI、来源和内容哈希，再把数据送进隔离宿主。
4. **接受条件。** 对每个启用的 64 位 ABI 检查最终 APK 内全部共享库的 LOAD 段和 RELRO 情况，并用 `zipalign -c -P 16 -v 4 app.apk` 核对 ZIP 条目。在 `getconf PAGE_SIZE` 确认为 16384 的 Android 设备或系统镜像上关闭 4 KiB 兼容模式，重新运行 Dart FFI 加载、Git 临时仓库、索引冲突及 HTTPS/TLS 用例。最终还须在 4 KiB 环境回归。
