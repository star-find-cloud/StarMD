# P0 原生 Git 验证

核查日期为 2026-11-27。该包仅操作一次性合成仓库。模块入口是 `runNativeGitProbe({Directory? fixtureDirectory})`。传入已建的空目录会保留 `origin/` 与 `clone/` 供独立核对；省略时自动创建并清理临时目录。

## 实验结论

| 环境 | 已验证 |
| --- | --- |
| Windows x64，Flutter 3.50.1 stable、Dart 3.14.0、Git 2.47.1.windows.2 | `dart analyze lib test` 无问题，`flutter test --no-pub --reporter expanded` 2/2 通过。在 Flutter 测试引擎中通过 FFI、后台 isolate 操作标准仓库。主机 Git 独立验证创建的仓库和本地克隆。 |
| Android API 36 模拟器，x86_64，4 KiB 内存页，NDK 28.2.13676358 | NDK 进程实际加载 Pub 包自带的 libgit2、libssh2、libssl、libcrypto。建库、暂存、提交、本地克隆后，将同一份克隆拉回 PC 验证。实测 libgit2 1.9.7，提交 `1f2c82ae04f68eae67057145b8df9db218385bdb`，主机 HEAD、正文、工作树和 `git fsck --full` 均通过。 |

Android 原生实验在 ADB shell 的临时目录运行。Flutter 插件注册、证书资产读取、应用私有目录及 Dart worker 必须在 [Android 宿主](../android_probe/) 内另测，设备记录见[阶段进度](../../docs/IMPLEMENTATION_STATUS.md)。ARM 真机、16 KiB 设备、私有远端 HTTPS 认证与 Fetch/Push 尚待对应环境验证。

## 候选依赖

| 候选 | 发布、维护与实际采用 | 平台与许可证 |
| --- | --- | --- |
| [git2dart](https://pub.dev/packages/git2dart) | 最新稳定版及实测版均为 0.5.6，2026-09-04 发布。近期版本维护了远端与原生对象接口。最低 Dart 3.7.2、Flutter 3.29.3，原生包范围为 `>=1.14.0 <1.15.0`。 | 声明 Android、iOS、Linux、macOS、Windows。MIT。 |
| [git2dart_binaries](https://pub.dev/packages/git2dart_binaries) | 最新稳定版及锁定版均为 1.14.1，2026-11-01 发布。1.14.0 更新 libgit2，1.14.1 修复 Linux 打包问题。SDK 下限与主包相同。 | 五种原生平台，Dart 插件 MIT。Android 插件指定 minSdk 21、compileSdk 34 并使用 CMake，提供 arm64-v8a、armeabi-v7a、x86、x86_64 四种 ABI。最终应用最低版本还需满足 Flutter 与其他插件约束。 |
| [libgit2](https://github.com/libgit2/libgit2/releases/tag/v1.9.7) | 上游最新稳定版及包内原生版本均为 1.9.7，版本由包内 provenance 与实际运行交叉确认。 | GPLv2 附链接例外，分发时应保留库本身的许可、例外与对应源码义务。[COPYING](https://github.com/libgit2/libgit2/blob/v1.9.7/COPYING) |

包中 `openssl-provenance.json` 记录 OpenSSL 3.0.15 和 libssh2 1.11.1。发布清单须覆盖 Dart 包的 MIT 声明、libgit2、OpenSSL、libssh2 及随附的 CA 资源；应核对实际分发件的许可证文本、版权声明及第三方通知。支持本地 Git 的证据不足以说明传输层已通过认证与安全更新验收。[OpenSSL 许可](https://openssl-library.org/source/license/) · [libssh2 许可](https://libssh2.org/license.html) · [原生包源码](https://github.com/DartGit-dev/git2dart_binaries)

**发布阻塞。** 包内 arm64-v8a `libgit2.so` 的 ELF LOAD 段对齐为 `0x1000`。复核其他原生依赖的对齐并取得支持 16 KiB 的整套原生库后，应重新构建 APK，检查 ELF 和 APK ZIP 对齐，实测 16 KiB 设备。当前 4 KiB 模拟器仅能验证该配置下的行为。[Android 官方页大小指南](https://developer.android.com/guide/practices/page-sizes)

## Windows 复现

在本目录使用开发者配置的 Flutter SDK 运行以下命令。依赖全部已缓存时可给 `flutter pub get` 增加 `--offline`。

```powershell
flutter pub get
dart analyze lib test
flutter test --no-pub --reporter expanded
```

主用例在空仓库暂存 `ours`，将工作树改成 `uncommitted` 后再提交，验证 Index 与工作树分离。在同一文件制造 main/topic 分叉，检查 MERGE_HEAD 与冲突 Index 中的路径、mode、stage 1/2/3 及各 OID 对应的 blob；调用 `Merge.fileFromIndex` 做文件级参考合并。人工给出的合成 Result 为 `both`。写入并暂存后复读 Index，创建两亲提交，验证父节点后清理合并状态并本地克隆。PC Git 独立检查 `rev-list --parents`、`show HEAD:notes.md`、`ls-files -u`、`status --porcelain=v1` 和 `fsck --full`。

补充用例反向使用 Git CLI 制造 add/add 与 delete/modify 冲突，由 Dart 原生绑定读取阶段。初版样本的新增双方分别为空文本和非空文本，标准 Git 自动合入该路径，预期的 add/add 冲突没有产生。修订后先用 `ls-files -u` 断言实际冲突路径，再执行原生核验：`added.md` 缺少 stage 1，stage 2、3 指向不同非空内容；`removed.md` 缺少 stage 2，stage 3 的 blob 存在且长度为零。最终两个用例通过。

## Android 原生层复现

使用已配置的 Android SDK、NDK、已启动的 x86_64 模拟器，以及 libgit2 1.9.7 官方头文件。以下下载仅保存用于此交叉编译实验的头文件归档。实测归档 SHA-256 为 `1a4fbe7589e814777ae76b64734ad80f4ecad22cd33a22682a2aaea4ae5375e7`。

```powershell
New-Item -ItemType Directory -Force build/native-smoke | Out-Null
Invoke-WebRequest 'https://codeload.github.com/libgit2/libgit2/tar.gz/refs/tags/v1.9.7' -OutFile build/native-smoke/v1.9.7.tar.gz
Get-FileHash build/native-smoke/v1.9.7.tar.gz -Algorithm SHA256
tar -xf build/native-smoke/v1.9.7.tar.gz -C build/native-smoke libgit2-1.9.7/include
./android_native/run_smoke.ps1 -Device emulator-5554
```

脚本通过 `.dart_tool/package_config.json` 定位锁定版本的库，依实际打包 ABI 启用 `GIT_EXPERIMENTAL_SHA256`，将 `libgit2.so` 按其 SONAME 提供给 NDK 测试程序。设备上的唯一临时目录和主机 `build/native-smoke/` 中保留合成产物供核对。该命令每次生成新的提交和目录。
