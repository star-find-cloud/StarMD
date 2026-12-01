# Android 组合验证宿主

该 APK 提供真实 Git、两种 Markdown 编辑器和三方合并的实验入口。菜单的 **Git fixture** 会创建全新的合成仓库、执行真实合并和本地克隆，屏幕显示 libgit2 版本、提交 OID 与应用私有缓存路径。**Markdown** 可操作 livemd 原位、源码和阅读模式。**Flark** 可在表格或 100 KiB 原位文档内直接输入。**Merge** 可在示例分叉中编辑 Result、逐块接受和撤销。每次运行 Git 用例都有独立目录。

## 构建与运行

交付调试 APK 使用 `./tool/build_verified.ps1`。脚本读取 Android local.properties 中原有的 flutter.sdk，先执行该 SDK 的 `flutter pub get --offline --enforce-lockfile`，成功后计算源码指纹，使实际解析与插件清单对应现有锁文件。随后从 pubspec.yaml 同步版本到 Android local.properties，复用已安装工具链和 Gradle 缓存，离线强制执行构建任务。可通过 `-JavaHome 'D:/Android Studio/jbr' -GradleUserHome 'E:/starMD/.gradle-local'` 指定本机已有目录。

脚本对源码、锁文件及本地补丁生成 SHA-256 清单，在 Android assets 中临时加入每次构建唯一的标记。两个 APK 均须匹配本次标记、包名、版本和 ABI，包含所需原生库及两份完整的 livemd 补丁源码，并通过 ZIP 对齐检查，才复制到 build/p0 下的唯一版本目录并生成 evidence.json。该记录的 deviceTest 默认为 not_run，设备运行需另行验收。Gradle 输出保存在 build/verified 下。

此前一次 Flutter CLI 返回成功，但输出 APK 与旧包哈希相同，包内输入法配置仍为旧值。现有证据证明旧制品被误交付，尚未定位 Flutter/Gradle 缓存为何误判。新的构建入口通过直接调用 Wrapper、强制执行任务及包内唯一标记阻止旧制品进入交付目录。2026-11-30 已完整运行脚本，两个 ABI 均通过制品检查，记录在 build/p0/0.1.1-2-bc5f97091cc04b20953f64a9b63c7151/evidence.json；该次制品检查不代表设备测试通过。

补充离线锁文件预检后已重新完整运行，离线依赖解析和两个 ABI 的全部制品检查通过，183 个 Gradle 任务实际执行。新证据位于 build/p0/0.1.1-2-b72e388895f343d0a91e2a2d4b38b417/evidence.json；尚未安装该次新包进行设备验收。

## Find X6 真机补验，2026-11-30

使用 OPPO PGFM10 / ColorOS 16.0.5 / Android 16，arm64、4096 字节页，安装 0.1.1（2002）输入法修复调试包。菜单 Git fixture 实际建库、分叉合并及克隆后，导出仓库经 PC Git 独立检查：HEAD 为 `0abbd30497ce86ff7b8e7e80896d2e5979686f5b`，父提交依次为 `7f1380d4c095556add98e5204a4cf5e41a78e584` 和 `dce91824ee56821257176c17a1c31f9ba7c72d58`。内容 `ourstheirs`、父主题 ours/theirs、空冲突 Index、干净工作树与 fsck 均符合预期。记录在 build/findx6-git-6f1e56ff22bb4a52a30e812abdcf5acd/verification.json。

搜狗 OEM 实际键盘下，livemd 原位正文经候选提交两次「你好」，切到源码检查原有 Markdown 与 emoji 保留。Flark 原位标题输入 nihao 后选择「你好」，画面显示「你好标题」。截图分别为 build/findx6-ime-candidate.png、build/findx6-flark-candidate.png 和 build/findx6-flark-committed.png。本轮仅为短句候选提交冒烟，长句、取消 composing、跨模式撤销与真实 emoji 退格仍需补验。

本机使用原安装的 Flutter 3.50.1、Dart 3.14.0、JBR 21.0.8、Android SDK 和项目 Gradle Wrapper 9.5.0。既有 Pub 锁文件支持离线解析；新机器首次构建时，Wrapper、Maven 制品和所需 Android 平台文件需要可用的下载源。以下命令从本目录运行，设备 ID 可用 `adb devices -l` 查询。

```powershell
flutter pub get --offline --enforce-lockfile
flutter test --no-pub -j 1 --reporter expanded test
flutter build apk --debug --no-pub --split-per-abi --target-platform android-arm64,android-x64
adb -s emulator-5554 install -r build/app/outputs/flutter-apk/app-x86_64-debug.apk
adb -s emulator-5554 shell am start -W -n dev.starmd.poc.android_probe/.MainActivity
flutter test --no-pub -d emulator-5554 --reporter expanded integration_test/android_probe_test.dart
flutter test --no-pub -d emulator-5554 --reporter expanded integration_test/flark_android_test.dart
```

Windows 主机测试 **3/3**。一个用例把真实 Index 冲突 blob 送入与界面相同的 MergeSession，再用 PC Git 检查双亲、Result 和仓库完整性。另两个从菜单打开实际组件，切换 livemd 三种模式、修改文本、接受冲突再撤销，以及在 Flark 中改一个词并在两份文档间往返。格式检查通过，宿主静态分析有三处 Material 导入弃用提示。[主机用例](test/) · [设备用例](integration_test/android_probe_test.dart)

## Android 启动图标，2026-12-01

[新版小熊猫原图](../../assets/branding/red-panda-icon.png)已接入 Android 启动器。应用列表中的 `android_probe` 已在 Pixel_9_Pro 模拟器验证圆形裁切。查看[构建与设备记录](../../docs/IMPLEMENTATION_STATUS.md#手机原型与启动图标)。

## Android 调试包，2026-11-30

当日调试包按 ABI 分开构建，minSdk 24、targetSdk 36。两个分包都经 AAPT 核对当时的启动图标引用、背景色与自适应 XML，包内五档传统图标和自适应前景与当时的工程资源像素一致，ZIP 对齐检查通过。该批制品的设备验收未运行。

| 文件 | SHA-256 | 已执行的验证 |
| --- | --- | --- |
| [arm64-v8a 调试 APK](build/p0/starmd-p0-arm64-v8a-debug.apk) | `868B6E0B6FC2EAD8163BCFE8ADB1C524A6D853EFCF5CD493395F7B4E458AFC15` | 构建及包内图标检查通过。 |
| [x86_64 调试 APK](build/p0/starmd-p0-x86_64-debug.apk) | `2953FD889A1F0702AB6E534C2EE34FFDB67B0A6E240A0FD3C8FC2743A988E85B` | 构建及包内图标检查通过。 |

## Android 实测，2026-11-27

- 当日分包均含对应 ABI 的 Flutter 引擎、libgit2 与 Flark 解析库。x86_64 分包在模拟器重新安装、冷启动，检查四个菜单入口。通过系统点击进入 Flark，再点 100 KiB，设备报告该样本已选中。
- Pixel_9_Pro AVD，Android 16 / API 36，x86_64，页大小 4096。调试 APK 的 manifest 为 minSdk 24、targetSdk 36、compileSdk 36。用 `adb install -r` 安装成功，`am start -W` 返回 `Status: ok`，前台 Activity 为 `dev.starmd.poc.android_probe/.MainActivity`。
- 从实际 APK 菜单触发 Git 用例，应用报告 libgit2 1.9.7。PC 导出克隆仓库后逐项核对：HEAD 为 `c4c8fd6ccf6ba05b699feb85d27cc5c639767cfc`，第一父节点 `d908268a287c0d9fed1b6daa7ceb4c17c8f05399`，第二父节点 `72c1bb37ccb4a6b7320f31194d1701aee39a42e2`。主题为 ours、theirs；HEAD 中 notes.md 的大小为 10 字节，内容为 `ourstheirs`，未合并条目和工作树状态均为空，`git fsck --full` 成功。
- 在同一模拟器运行上述 Android 集成测试，**2/2 通过**。设备在另一个临时目录完成 Dart FFI 仓库测试，编辑模式切换、文字修改、接受 Theirs 与撤销均完成。[本机构建日志](build/p0-device.log)
- 纳入 Flark 后复跑完整设备集 **5/5 通过**。三条追加用例覆盖渲染表格中的定点替换及撤销、100 KiB 密集原位编辑后的实际绘制行、1 MiB 真实文件的源码改词与保存。逐字节比对保留 BOM、混合换行和尾空格。测试通过控件的输入连接发送事件，仍须通过实际中文输入法验证候选窗。[完整设备日志](build/p0-device-combined.log)
- 对调试 APK 执行 `zipalign -c -P 16 4` 通过。归档 ZIP 条目的对齐与内部原生库各有条件，当前 Git 库的 ELF LOAD 对齐为 4 KiB。[原生库核查](../git/android_native/PAGE_SIZE.md)

## 在 PC 上复核 Android 仓库

仅对本调试应用生成的合成仓库使用以下命令。使用 PowerShell 7.4 或更新版本以保留原生命令输出的二进制 tar 字节。将 `$fixture` 设为菜单报告或测试输出中 `STARMD_P0_FIXTURE` 对应的路径。解包到新目录，保留完整的 `.git` 对象、Index 和引用。

```powershell
$out = New-Item -ItemType Directory -Path (Join-Path 'build' ([guid]::NewGuid().ToString()))
adb -s emulator-5554 exec-out run-as dev.starmd.poc.android_probe tar -cf - -C $fixture clone > "$out/fixture.tar"
tar -xf "$out/fixture.tar" -C $out
git -C "$out/clone" show HEAD:notes.md
git -C "$out/clone" log -1 --format="%H %P"
git -C "$out/clone" log -1 --format="%s" HEAD^1
git -C "$out/clone" log -1 --format="%s" HEAD^2
git -C "$out/clone" ls-files -u
git -C "$out/clone" status --porcelain
git -C "$out/clone" fsck --full
```

本样本的两侧内容均无末尾换行。选择「先我方，后对方」时 Result 为 `ourstheirs`，父提交主题依次为 `ours`、`theirs`，未合并 Index 与工作树状态应为空。独立 NDK 程序的 Android 冒烟及其不同的提交记录见 [Git 实验](../git/README.md)。发行用 APK、真实 arm64 手机、中文输入法和远程通信另行验收。
