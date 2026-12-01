# P0 原位 Markdown 编辑实验

`EditorProbePage` 在原位模式直接使用 livemd_flutter 的编辑面与控制器，源码模式把 Flutter 文本输入值送回同一控制器，阅读模式由 flutter_markdown_plus 渲染其原文。原位输入、选区和 undo 调用均进入真实组件。图像解析使用本地占位，样本内容不会触发网络图片请求。实验内的同步文件写入仅用于一次性测试目录；正式应用的安全替换、外部修改检测与恢复仍属后续实现。

## 依赖核查

核查日期 2026-11-27。表内版本、发布日期与 SDK 下限来自 pub.dev 各包的发布元数据和发布方文档。四项均标示支持 Android、iOS、Windows、macOS、Linux、Web。维护观察采用已发布版本数和最近发布日期，平台声明与实际运行范围分别记录。

| 候选 / 最新稳定版 | 发布情况、许可证 | SDK 要求与适用性 |
| --- | --- | --- |
| [livemd_flutter 0.6.0](https://pub.dev/packages/livemd_flutter/versions/0.6.0) | 5 个公开版本，最近 2026-09-07，MIT | Dart ^3.13.1，Flutter ≥3.35。以原文为中心，向一个原生编辑面映射渲染；首选实测。主包纯 Dart/Flutter，未增加独立 Android 原生库。 |
| [live_markdown_editor 0.11.0](https://pub.dev/packages/live_markdown_editor/versions/0.11.0) | 15 个公开版本，最近 2026-09-10，MIT | Dart ≥3.13 且 <4，Flutter ≥3.47。自有编辑引擎与三模式，依赖 native_adaptive_toolbox。发布方标注 Android、Linux、Web 手测，其他平台的手测待完成。本实验保留为备选。 |
| [flark_flutter 0.5.1](https://pub.dev/packages/flark_flutter/versions/0.5.1) | 2 个公开版本，最近 2026-10-07，MIT，捆绑字体另有 SIL OFL | Dart ^3.12.2，Flutter ≥3.44.4。预览阶段，Rust 解析、Dart 编辑内核；原生构建 hook 和目标 ABI 待单独验。发布方报告 Android 手测，iOS、Windows、Linux 仍待设备验收。 |
| [markdown 7.3.1](https://pub.dev/packages/markdown/versions/7.3.1) | 55 个公开版本，最近 2026-03-18，Dart 团队维护，BSD-3-Clause | Dart ^3.9。经阅读器传递引入，公开 AST 的基础 Node、Element、Text 不含通用源码区间。仅承担解析。 |

实验锁定 livemd_flutter 0.6.0、flutter_markdown_plus 1.0.12（BSD-3-Clause）和 markdown 7.3.1。交付二进制前应随包保留 MIT、BSD 版权声明、许可条件与免责声明；若试用 flark_flutter，须另检查其解析器、原生打包和字体许可。版本解析结果见 [pubspec.lock](pubspec.lock)。

## 复现

使用项目原有 SDK，Flutter 3.50.1 stable、Dart 3.14.0、Windows x64。从实验目录执行以下 PowerShell 命令。本机 Pub 缓存已具有锁定包，首条命令离线刷新 SDK 路径，并强制核对锁文件。

```powershell
$env:FLUTTER_ROOT = 'D:/flutter/flutter-sdk'
$env:PUB_HOSTED_URL = 'https://pub.dev'
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.flutter-io.cn'
$env:NO_PROXY = 'storage.flutter-io.cn,localhost,127.0.0.1'
$dart = "$env:FLUTTER_ROOT/bin/cache/dart-sdk/bin/dart.exe"
$flutter = "$env:FLUTTER_ROOT/bin/flutter.bat"
& $dart pub get --offline --enforce-lockfile
& $dart analyze
& $flutter test --no-pub --concurrency=1 -r expanded
# 单独运行未经适配的上游网格写入用例；0.6.0 在保真断言处退出 1。
& $flutter test --no-pub -r expanded upstream/table_padding_test.dart
```

离线解析前后，`pubspec.lock` 的 SHA-256 均为 `B670613563E47ABDA1C507FE9B3AEA92E5736D64F67DCD4E6AAA69918E9BF2B9`。升级后的 Flutter CLI 第一次运行时补齐了同一 SDK 的宿主引擎缓存；上述镜像设置只用于 Flutter 引擎产物。实验依赖继续使用既有 Pub 缓存。

Windows 用例在临时仓库中对合成文件设置 `-text` 保留原始换行，同时对比原始字节、`git diff` 及 `git diff --numstat`。测量 10 / 100 KiB 时，每次发送新的输入值，等待一次 Widget pump，再读实际 RenderEditable 检查正文；丢弃首个样本，取后续 20 次耗时的第 19 个顺序统计值。这个测试适合在相同宿主上比较版本。设备帧率、显示器呈现、输入法延迟及内存仍需另外取样。

## Windows 实测

2026-11-27，首次使用 0.6.0 默认配置时，9 个用例中 8 项通过、1 项失败。采用公开接口适配后，重新运行默认测试套件（含三项文档大小样本）9/9 通过，退出码 0。另跑原生网格严格复现 0/1，退出码 1，仍能复现上游缺陷。

- 适配后 `flutter test --no-pub -r expanded test/editor_test.dart` 运行 6 项，全部通过。单一 RenderEditable 中取得粗体字重，光标进入粗体后同一绘制面的分隔符从收拢尺寸恢复。模拟输入法通过 Flutter 测试输入连接发出拼音组合区、中文候选上屏、标点与删除事件，控制器保留对应 UTF-16 文本、选区和组合区；另验证撤销重做，以及硬件退格逐个删除 ZWJ emoji 和组合音标。
- 带 UTF-8 BOM、混合换行、尾随双空格、自定义语法、无末尾换行的文件切换三个视图后，完整字节与原始样本相等，Git Diff 为空。通过原位输入将“目标”改为“完成”后，文件逐字节等于预期，并由独立 Git CLI 确认恰有一行删除和一行新增。
- 严格解码拦截非法 UTF-8。1 MiB 源文本走控制器和字节编码往返成功；该样例仅验证内存中的保存载荷，没有测量 1 MiB 原位绘制或移动设备文件替换。
- `dart analyze` 在四个 Dart 文件各报一处 Flutter 3.50 Material 导入弃用信息，无 error 或 warning。格式检查通过，项目依赖锁哈希保持原样。

### 原生单元格写入与公开接口适配

**上游原样复现。** 原始单元格为 `|  待办  |`。独立用例直接挂载默认 `LiveMarkdownEditor`，定位渲染单元格后仅替换“待办”二字，保留单元格编辑器返回的其他字符。预期得到 `|  完成  |`，实际得到 `| 完成 |`。0.6.0 的私有方法 `_handleTableCellEditInteraction` 以固定单个空格包裹新文字并替换整个单元格，随后才通知控制器和 `onChanged`。公开构造参数没有写入前的单元格编辑回调。事后修补需要自行反推用户原始修改，还会干扰选区、IME 和历史，本实验没有采用。[上游严格断言](upstream/table_padding_test.dart)

**公开接口验证。** `EditorProbePage` 传入自定义 `LiveMarkdownEditor.parser`。解析器调用上游 `MarkdownBlockParser.parse` 完成识别，仅把表格块的展示类型设为普通文本块，完整沿用其 `source`、`sourceStart` 和 `sourceEnd`。文档始终由原组件的一个原位编辑面负责；表格以可编辑 Markdown 行出现，其他 Markdown 保留原位渲染；需要查看表格网格时切换阅读模式。该路径不进入有缺陷的单元格写入方法，也不操作 Pub 缓存或导入私有实现。[实验适配与入口](lib/editor_probe.dart)

**适配器回归。** 通过原位编辑面的 Flutter 输入连接，把同样的双空格单元格从“待办”替换为“完成”。整份 UTF-8 字节与预期相等，包含 BOM、CRLF 和混合换行；该表以外的粗体仍由同一编辑面渲染。undo/redo 恢复正确，切入阅读模式出现真正的 Table，返回后原文一致。独立的整页源码模式覆盖 CRLF 与非标准间距。此路径验证基线 §4.2 的表格保真与源码编辑；**网格内的逐单元格无损编辑仍未实现**。[应用侧严格断言](test/editor_test.dart)

### 文档大小与输入延迟

Windows 11 22H2 / x64，Core i7-13700H，Flutter 宿主测试引擎、debug。每个样本用 UTF-8 字节数校验尺寸。以下三组均成功在原位编辑面连续输入并保持文档正确。

| 样本 | 行数 | 首轮 p95 | 表格适配后复测 p95 |
| --- | ---: | ---: | ---: |
| 10 KiB，密集英文短标题、空行、粗体和行内代码 | 931 | 115.0 ms | 89.8 ms |
| 100 KiB，相同密集结构 | 9,311 | 7859.0 ms | 9195.0 ms |
| 100 KiB，中文长段落、标题、任务项 | 1,465 | 624.7 ms | 365.7 ms |

表列密集样本首轮数据，第二轮分别为 94.3 ms、7826.4 ms。中文样本以 `flutter test --no-pub -r expanded test/document_size_test.dart --plain-name 'edit a rendered 100 KiB prose Markdown document'` 另行实测。测量覆盖测试机负载和 Widget pump 阶段；100 KiB 真机可见更新的 p95 ≤ 50 ms 仍待验证。三组结果均提示需要分析布局与重新解析的成本。

## 选型结论

**表格原文编辑可用于下阶段验证，原生网格编辑继续阻塞。** 已有公开解析入口足以避开默认的破坏性写入。要提供按格编辑并保留空白，上游需要提供可定制的写入前变换，或修订私有实现为仅替换已有内容区间，再用未经适配的严格用例验收。项目进入生产写盘前仍须检验安全替换、外部修改及真机输入和性能。

下一步在 Android 中端真机以 profile/release 复测普通长段落与密集样本，分别记录 10 / 100 KiB 的可见输入 p95、内存及机型，并核验 1 MiB 打开、保存与降级条件。Flark 已使用相同文档在 Windows 完成对照，另见[样本、编辑位置与计时口径](../editor_alternative/README.md)。live_markdown_editor 保留为未实测候选。物理键盘模拟退格和 TestTextInput composing 用例仍需真实 Android 中文输入法检查候选窗、连续输入、切换与撤销。
