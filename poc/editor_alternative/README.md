# Flark 原位编辑对照实验

2026-11-27，Windows 11 Pro 22H2 x64（22621），i7-13700H，Flutter 3.50.1 stable、Dart 3.14.0，使用项目配置的 `D:/flutter/flutter-sdk`。运行 Windows 主机 Debug widget 测试，5 项通过。Git 数据、正式客户端和 Android 宿主均未参与本实验。

## 源文件保真

在公开的 `FlarkEditor` 上打开包含混合 CRLF/LF、尾随空格、中文、组合字符、emoji 与围栏内未知语法的 Markdown。测试将 UTF-8 BOM 作为文件元数据保留，解码成编辑文本，保存比较时补回 BOM。源码和原位模式往返后，重新编码所得字节与整个输入逐字节相同。

表格样本含有 `| 编辑 |  待办  |`。在原位模式用控制器选中「待办」，通过控件接入的 Flutter 测试输入法发出「完成」。检查整份字节，唯一变化是这两个汉字，撤销也恢复了原文。本测试覆盖控件的范围替换路径。手指点选带边距的表格、Android 输入法候选窗、磁盘原子写入仍待分别验证。

## 输入与重绘

复用 [主编辑器的密集 Markdown 与中文段落样本](../editor/test/document_size_test.dart)，按 UTF-8 截断或补满指定大小。每组先输入 1 次预热，随后连续输入 20 个 `x`，计时从投递 Flutter 测试输入到一次 widget pump 完成。每次检查整份源码，并用 Flark 编辑控件的公开 `onPaint` 确认已绘制行含有本轮新增文字。p95 为 20 个样本升序排列的第 19 个。

| 文档 | 行数 | 测得模式 | 第一次 p95 | 第二次 p95 |
| --- | ---: | --- | ---: | ---: |
| 10 KiB 密集 | 931 | 默认原位 | 29.5 ms | 35.6 ms |
| 100 KiB 密集 | 9,311 | 默认自动切换到源码 | 23.0 ms | 35.5 ms |
| 100 KiB 密集 | 9,311 | 提高阈值后原位 | 45.5 ms | 56.3 ms |
| 100 KiB 中文段落 | 1,465 | 提高阈值后原位 | 未运行 | 21.3 ms |

Windows 默认原位阈值为 32 KiB，Android 为 16 KiB，文档形状另有 2,048 行、2,048 个块等限制。实验用公开参数将 `syncLimit` 设为 128 KiB，`FlarkLiveLimits` 的行数和块数各设为 12,000，行内片段数设为 32,768，其余保持默认。原位两组在 21 次输入后均保持 `FlarkMode.rendered`。100 KiB 密集文档两次结果跨过产品暂定的 50 ms，普通中文段落更快。以上数据包括主机测试框架与绘制回调，未测 GPU 上屏、真机帧时间或内存。

与主编辑器相比有两处计量差异。主编辑器测试将整份文本作为输入状态发出，Flark 的自定义输入连接仅接收光标附近的文本窗口。初试从源码偏移 0 输入，Flark 在原位模式把光标放到了隐藏的标题标记之后，源码断言失败。正式数据从两个样本首个可编辑的标题文字前输入（UTF-16 偏移 3），保持标题结构。两者可对照交互耗时的数量级，不能据此算出同一操作的精确加速比。

## 依赖与适用范围

- 本次查询 pub.dev 的最新 `flark_flutter` 为 0.5.1，发布于 2026-10-07。最低 Flutter 3.44.4、Dart 3.12.2，锁定的编辑内核为 `flark` 0.5.1、代码着色为 `flark_codemirror` 0.5.0。上游将 0.5 标为首个公开预览，0.5.1 修正了输入法取消组合文本的行为，长期维护尚无足够历史可评估。[发布记录](https://pub.dev/packages/flark_flutter/changelog) · [版本元数据](https://pub.dev/api/packages/flark_flutter)
- 三个 Dart 包均附 MIT 许可证。发布时需保留 CodeMirror 移植代码的第三方声明，Roboto Mono 字体附 SIL OFL 1.1。原生解析库还有 Rust 依赖，进入发布候选前需核对完整第三方声明。[Flutter 包](https://pub.dev/packages/flark_flutter/versions/0.5.1) · [代码着色的声明](https://github.com/danReynolds/flark/blob/main/packages/flark_codemirror/THIRD_PARTY_NOTICES.md) · [字体许可证](https://github.com/danReynolds/flark/blob/main/packages/flark_flutter/lib/assets/fonts/OFL.txt)
- 原生目标使用 FFI。本次 Windows x64 运行了构建 hook 从上游发布获取并校验固定 SHA-256 的 `flark_parse-v0.1.1`。上游为 macOS 和桌面 Chrome 提供过 32 KiB 性能数据，在 Pixel 6a 上做过手工验证。iOS、Linux 和 Windows 的上游设备覆盖有限。[内核与平台覆盖](https://pub.dev/packages/flark/versions/0.5.1) · [预编译解析库](https://github.com/danReynolds/flark/releases/tag/flark_parse-v0.1.1)
- 上游编辑内核对有效 UTF-16、孤立 CR 和源码大小有明确的输入约束，默认源码上限为 1 MiB。应用读取文件、验证可编辑性和保存时，仍需对不受支持的输入保留原始字节。此次实验只验证了上述具体样本。

## Android 原生解析库

2026-11-27，在同一 Windows 开发机直接向已锁定 `flark` 包的 `hook/build.dart` 提交三个 Android 目标构建输入，设置原生 API 参数为 24。首次检查时本项目仅缓存 Windows DLL。三次 hook 均成功输出可随应用分发的 `package:flark/src/parse/native.dart` 动态库资产。对每个输出重新计算 SHA-256，与该包 `hook/prebuilt.json` 固定值相符。用现有 NDK 28.2.13676358 的 `llvm-readelf` 检查实际 ELF。

| Android ABI | SHA-256 前 12 位 | Machine | 4 个 PT_LOAD 的 p_align |
| --- | --- | --- | --- |
| arm64-v8a | `726ee481dfc5` | AArch64 | 全部 0x4000（16 KiB） |
| x86_64 | `20419c63f9ca` | X86-64 | 全部 0x4000（16 KiB） |
| armeabi-v7a | `9ee5f68f9546` | ARM | 全部 0x1000（4 KiB） |

三种产物的 `DT_NEEDED` 均仅列出 `libdl.so` 与 `libc.so`，均导出绑定使用的 `flark_parse`、`flark_parse_free`、`flark_parse_schema_version`。发布的 pub 包通过预编译资产完成三个目标，现有 Dart 与 NDK 足够完成本检查。本机未安装额外的 Rust 工具链或 target。后续在 ARM64 宿主打包后需检查 APK 内库的 ZIP 对齐，在 16 KiB 设备检验实际加载与真实解析，再进行键盘、触控、100 KiB 性能和 1 MiB 打开保存验收。本轮直接运行了包 hook，未构建 APK、启动模拟器或运行 Android UI。

另备有[Android 集成用例](../android_probe/integration_test/flark_android_test.dart)，分别检查表格原位替换、100 KiB 输入后的已绘制行，以及 1 MiB 应用私有临时文件经源码模式替换后的完整字节。这些用例的设备执行结果见[项目进度](../../docs/IMPLEMENTATION_STATUS.md)。测试键盘事件与用户在设备上操作 Gboard 分别记录。

## 组合宿主上的 Android 运行

随后在共用 SDK 的 Android 16 / API 36 x86_64 模拟器运行了三个独立设备用例，3/3 通过。表格点位通过控件选区和测试输入连接设定，替换与撤销保持字节一致。放宽公开渲染阈值后，100 KiB 文档输入的新增字符出现在已绘制行。第三项将 1 MiB 源文件写入设备应用目录并重新读取，控制器采用源码模式改词，另存并核对整份字节，包括 BOM、混合换行和尾空格。此处未对屏幕呈现延迟做性能计时。[设备用例](../android_probe/integration_test/flark_android_test.dart) · [组合宿主实测](../android_probe/README.md)

## 复现

在本目录运行。首次解析版本会复用公共 pub 缓存，原生 hook 另按目标平台在本项目的 `.dart_tool` 缓存解析库。如需代理，沿用开发机已有 HTTPS 代理配置。格式检查通过。`analyze --no-pub` 返回 1，唯一诊断为 info：测试与主编辑器实验一样使用了当前 SDK 标记废弃的 `package:flutter/material.dart`，无 warning 或 error。

```powershell
& D:/flutter/flutter-sdk/bin/flutter.bat pub get --enforce-lockfile
& D:/flutter/flutter-sdk/bin/cache/dart-sdk/bin/dart.exe format --output=none --set-exit-if-changed test
& D:/flutter/flutter-sdk/bin/flutter.bat analyze --no-pub
& D:/flutter/flutter-sdk/bin/flutter.bat test --no-pub --reporter expanded
& ./tool/inspect_android.ps1
```
