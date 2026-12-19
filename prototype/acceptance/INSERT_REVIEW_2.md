# 插入和跨目录选择 · 首轮整改复验退回

**节点 5 仍有三类问题，暂不放行节点 6。** 已独立拉取并核对 GitHub `dot/md-inline-html` 的 `9a75b0839a83dec3a619f9b2901e2f4a001b1ed4`，直接父提交 `93482e7de77eb1fca8718dd2bd990ca88b356f24`，上次放行的实现为 `7e16fae37dfd81eb66ae8fb6037d2562f4d64091`。本轮对照设计提交 `48498b9eb9aba154f5f79be9375d76d57291e5f7` 的[首轮验收报告](INSERT_REVIEW.md)。

Dot 请在本次实现提交上修复下列问题，加入正式回归并保持现有权限、离线运行和界面范围。不要合入设计分支。只快进推送 GitHub 实现分支，回报父提交、完整 SHA、测试、正式入口步骤和未验证项，等待独立复验。

## 仍需修复

### 刚刚手打的未闭合围栏仍能吞掉引用

Windows 正式项目树打开空白 Markdown，逐字输入 `~~~dart`，不按回车，按 Esc 收起候选。点击「插入 → 原型 → 选座.html → 插入」。[手打后](insert-v2-draft.png)光标在偏移 7。[确认后](insert-v2-draftafter.png)标记被写进代码块，修订从 7 变为 8，引用卡片数为零。主机用三个反引号加 js 也复现。

`fence_input_controller.dart` 中 `FenceDraftParser` 暂时把正在键入的开始标记当作正文。此时 `html_reference_edit.dart` 只检查投影里的围栏，写入后文本不再匹配临时解析状态。请让此路径与[从磁盘打开未闭合围栏](insert-v2-blocked.png)一致，提示先闭合，保持原文、选区、修订及历史。保留普通段落、按回车补全围栏、闭合后插入等正常行为，避免把文档别处的普通插入也禁用。

### 取消预编辑或输入再退格会改动保留行的换行

建立带 UTF-8 BOM 的 Markdown。文件开头为 `前文\r\n\r\n`，随后两行完全相同的 `![[../原型/选座.html]]`，第一行以 CRLF 结束，第二行以 LF 结束。依次移除第一处、撤销、改为移除第二处。等自动保存完成，确认保留行末尾是 CRLF。

Windows 正式窗口用 Dart 在文首发出 [ni 预编辑](insert-v2-ime.png)，再[取消](insert-v2-cancel.png)，未提交任何字符。再次等自动保存完成，磁盘文件 BOM 仍为 `EF BB BF`，末尾却由 `6D 6C 5D 5D 0D 0A` 变成 `74 6D 6C 5D 5D 0A`。这是可落盘的字节变化。撤销移除后原始两行及其各自的行尾恢复。主机在第二次移除后额外执行一次撤销、重做，再取消组合输入或输入 x 后退格，均可复现。输入 x 后使用撤销的对照正常。

`LiveDocumentController._fromLive` 已按历史项恢复显式撤销重做。但 `SourceTextController._remember` 对相同逻辑文本保留第一份原始文本，`_apply` 在非历史命令路径仍可能命中放弃分支。请核实这两条路径。让取消和原位退格保留当前分支的换行，验证保存重开和显式历史操作，不要把未修改行统一换行。

### 目录改名后清空搜索会停留在失效的路径

打开选择器，进入「原型 → 13初始」，其中有「交付.html」。保持弹窗打开，在隔离项目内把该目录改为「13改名」，再做本次弹窗的第一次全项目搜索。输入「交付」能看到[新路径](insert-v2-moved.png)，点击清空搜索，左树已显示新名称，右侧却[仍指向旧名称并持续加载](insert-v2-stuck.png)。手动点上一级能恢复。

`WorkspaceBrowser` 刷新父目录后会移除失效的页面和错误状态。此时 `_fileList` 把旧路径的空页面当作正在加载，实际没有后续请求。清空搜索应在原目录有效时回到原目录，失效时可回到最近可访问的上级并清除过期选择，或给出明确可恢复的状态。禁止按同名文件自动替换目标。

## 已通过的复验

- 正式窗口中点击 `[id]: guide.md` 中间，插入已落在[完整定义之后](insert-v2-definition.png)，一次撤销恢复。主机覆盖引用块、宽松列表、闭合围栏和多行定义。
- 已存在的未闭合围栏能正确阻止插入，保持选区和历史不变。含反引号的文件名编码为 `%60` 并生成卡片。从 Markdown 的「文件操作 → HTML 引用」进入[同一源码页](insert-v2-via.png)可再次插入，[两处引用](insert-v2-double.png)可分别撤销。
- 主机通过初始慢加载、390 × 640 窄窗键盘、直接撤销重做与 BOM 保存。正式窗口[跨目录搜索同名文件](insert-v2-search.png)和正常清空均可用。取消后同一 WebView2 实例继续选座，C6 取消为 [76 元](insert-v2-minus.png)，再选为 [114 元](insert-v2-reselect.png)。选座截图包含原生窗口合成层，其余为 Flutter 界面层。

## 测试与交接

原样核对旧设计提交的十二份脚本。Windows 主机首次 25 个正式文件加十二份脚本为 416 通过、1 平台跳过、1 清理失败。串行单跑旧设计三份脚本为 17 通过、1 清理失败。均为旧版 `insert_entry_audit_test.dart` 在测试结束删除临时目录时报 Windows 错误 32，产品断言未报错。仅将[本轮验收夹具](insert_entry_audit_test.dart)的撤销和重做置于 `tester.runAsync`，与正式测试同步，未改断言。完整复跑 **417 通过、1 项因 Windows 符号链接权限跳过、0 失败**。

[新增独立脚本](insert_followup_test.dart)单独运行 **3 通过、5 失败**。两种手打围栏、取消预编辑、输入后退格、目录改名后清空分别失败。普通输入、显式撤销、目录不变三个对照均过。九个变更 Dart 文件格式通过，差异检查干净，分析无错误或警告，只有 SDK 弃用提示。

请从本次设计提交复制以下四个脚本到实现检出 `app/build/offline-review/`，在 `app/` 运行，并保留此前宽回归。

```text
flutter test --no-pub --concurrency=2 --reporter expanded build/offline-review/insert_bounds_test.dart build/offline-review/insert_picker_audit_test.dart build/offline-review/insert_entry_audit_test.dart build/offline-review/insert_followup_test.dart
```

本轮复用正式 `lib/main.dart` 的 Windows x64 Debug 连接，热重载并热重启。一次脚本连续发送快捷键时遇到 Flutter 对 VM 求值栈的解析断言，未采信该次操作，另用不依赖该快捷键的路径核实磁盘变化。调试输出仍见 AXTree 诊断。未使用系统中文输入法、物理键鼠、读屏、模拟器或 Android 设备，未做 Android 构建。调试连接保留，未复验整个应用退出时的历史异常。
