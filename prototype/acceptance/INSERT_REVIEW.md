# 插入和跨目录选择 · 首次提验退回

**节点 5 需要整改，节点 6 尚未放行。** 独立检出 GitHub `dot/md-inline-html` 的 `93482e7de77eb1fca8718dd2bd990ca88b356f24`，直接父提交为已通过的 `7e16fae37dfd81eb66ae8fb6037d2562f4d64091`。依据设计提交 `8d61814ed1991299cd8e3da6c98f6e4ad4e6d00b` 的[插入和跨目录选择](../MD_EDITOR_HANDOFF.md#5-插入和跨目录选择)。

Dot 在本次实现提交上继续，只修下列问题，保留已经通过的交互和权限边界。请在实现分支加正式回归，不合入设计分支。快进推送原 GitHub 协作分支后，回报完整 SHA、父提交、测试和 Windows 正式入口复现结果，等本会话独立复验。

## 需要修复的行为

### 插入应保留完整的 Markdown 块

Windows 正式入口用以下文档，点第二段 `guide.md` 的 `gu` 后面，点「插入」，从「原型」选择「选座.html」并确认。

```md
[Guide][id]

[id]: guide.md

After
```

[插入前](insert-v1-defbefore.png)光标在偏移 21。[插入后](insert-v1-defafter.png)定义被截成 `[id]: gu` 和 `ide.md`，引用卡片夹在中间。自动保存会把断开的路径写入文档。一次撤销可还原。主机对照还复现了点 `> Head\n>\n> Last` 中间的 `>` 后、点 `- Head\n\n- Last` 中的空行会把引用块或同一个宽松列表拆开。

检查 `html_reference_edit.dart` 的 `rowAt(anchor).block` 与负值时直接取光标的分支。没有对应叶块的行也可能属于完整结构。应在整个定义、引用块或列表后加入独立引用，保留原始内容和后文。普通空行及空文档仍应允许插入。拖入、工具栏和查看页共用这个规则。

### 确认成功时必须出现可用的引用

- 在只有 `~~~dart` 和下一行 `code` 的未闭合围栏中插入。[实际画面](insert-v1-fence.png)显示标记被追加到代码里，卡片数为零。若没有安全的块后位置，请明确提示先闭合代码块，保持原文、选区和撤销历史。不要擅自补闭合符、自动执行或在代码里渲染示例。正常闭合围栏的对照已通过。
- 从空白 Markdown 选择文件名为 ``a`VIP`.html`` 的本地文件。权限和路径解析均成功，但[文件名的一部分变成了行内代码](insert-v1-vip.png)，没有引用卡片。生成相对路径时同时处理 Markdown 分隔符，例如将反引号编码为 `%60`。验证预览、落盘、重开和更换均指向原文件。保留包含空格、井号、百分号和方括号的路径支持，以及对正文代码示例的排除。

### 保留用户最后选中的文件

HTML 查看页打开带预选项的选择器，先让 `prototype/seat.html` 所在目录的刷新暂缓。用户切到 `mobile`，选中 `mobile/seat.html`，预览已正确。初始读取完成后预览却变回 `![[../prototype/seat.html]]`，确认会指向旧文件。正常读取顺序通过。见 `html_reference_picker.dart` 的 `_open`、`_browse` 和 `_filter`。

过期加载可以更新目录缓存，但不能夺回选择或目录。覆盖初始导航、主动切目录和搜索交错的情形，确认返回值与最后一次有效选择一致。

### 在两种查看入口都能插入

同一份可编辑 Markdown 保持打开。从[项目文件树](insert-v1-inspect.png)点 HTML，右上角有加号，能预选并插入。从 Markdown 的「文件操作 → HTML 引用 → 原型/选座.html」进入[同一份源码](insert-v1-via.png)，右上角少了插入操作。正式窗口和主机测试均复现。

检查 `file_actions.dart` 的 `run` 等待路由退出期间，`documentFindCanEdit` 因 `busy` 为假，查看页未获得 `onInsertHtml`。统一正常可编辑路径的入口，回到原文档后只插入一次。保留真正繁忙、锁定、只读、单文件及会话改变时的限制。

### 移除和重做保留未触及的行尾

用两条相同引用，第一行以 CRLF 结束，第二行以 LF 结束。移除第一条，撤销，移除第二条，撤销，重做。第二次移除后保留的第一行仍是 CRLF，最后一次重做却变成 LF。检查 `SourceTextController._remember` 和 `_apply`，相同的归一化文本可能来自不同的原始字节。应能恢复本次操作对应的原文，不要让已放弃的重做分支替换留下的换行。补充保存重开和原有撤销、组合输入回归。

### 搜索时留出键盘和可点击的结果区域

主机 Widget 使用 390 × 640 逻辑像素、底部键盘占 320，输入 `seat`。键盘出现前有可点击结果，出现后选择器底部溢出 26 像素。让紧凑布局在这个尺寸下能查看并选择结果、核对路径和确认，取消仍不修改正文。保留宽窄切换行为。此证据只来自主机模拟窗口和键盘边距。

## 可重复验证

Windows 主机按提验的 25 个正式测试文件和 9 份先前验收脚本执行，385 通过、1 项因 Windows 符号链接权限跳过、6 项失败。六项均在 `html_reference_picker_test.dart`。Windows 通过 `initialDocumentPath` 直接打开文件会以其父目录 `requirements` 为工作区，选择器看不到同级的 `prototype`。只调整测试项目打开方式，从已授权项目树进入 Markdown，六个原场景全部通过。请修正正式测试的夹具，不要为测试扩大单文件或目录权限。

将下列三份脚本放到实现检出的 `app/build/offline-review/`。在 `app/` 下运行。

```text
flutter test --no-pub --concurrency=2 --reporter expanded build/offline-review/insert_bounds_test.dart build/offline-review/insert_picker_audit_test.dart build/offline-review/insert_entry_audit_test.dart
```

| 脚本 | 通过 | 失败 | 覆盖 |
| --- | ---: | ---: | --- |
| [编辑与原文](insert_bounds_test.dart) | 2 | 6 | 三处结构、未闭合围栏、文件名、混合换行，含两个正向对照 |
| [选择与键盘](insert_picker_audit_test.dart) | 1 | 2 | 即时与延迟目录读取、窄屏键盘 |
| [正式入口](insert_entry_audit_test.dart) | 6 | 1 | 从项目树进入的六个既有场景和文件菜单入口 |

三份脚本合跑 9 通过、9 失败。与宽回归存在重叠，不累加。提交差异和 Dart 格式通过，改动文件及验收脚本分析无错误或警告，只有 SDK 弃用提示。

## 已通过的 Windows 操作

保持 `lib/main.dart` 的 Windows x64 Debug 连接。对同一隔离检出热重载并热重启，由 Dart 脚本驱动真实窗口和项目树。图片均仅包含测试项目。

- 「插入 → 引用 HTML」从授权项目根开始，显示当前 Markdown。从「原型 → 订单」搜索「选座」，[宽窗](insert-v1-wide.png)和[窄窗](insert-v1-narrow.png)都显示两个同名文件的完整路径。切换尺寸保留选择。清空返回订单目录，上一级、左树和[票根预览](insert-v1-receipt.png)可用，JS 不可选。
- 先在真实选座页选择 C6，打开选择器时网页让出画面。取消后原文、修订、选区和历史未变。同一 WebView2 还能取消 C6 到 [76 元](insert-v1-minus.png)，再选到 [114 元](insert-v1-restored.png)。插入票根，撤销、重做再撤销后[仍保留 114 元](insert-v1-kept.png)。这一组宽窄窗和选座证据取自含原生层的窗口。
- 缺失引用从原路径「重新选择」到票根，能更换、移除和分别撤销重做。原票根和选座文件哈希未改变。从文件树进入查看页可插入并撤销。
- 旧光标在尾段，用 Dart 向正式 Flutter 视图发送鼠标拖动事件，从项目树把选座页拖到首段，[落点在首段之后](insert-v1-drag.png)。撤销和重做正确，磁盘有相对引用。单独用 Windows 窗口消息模拟拖动只移动了光标，不能据此确认原生鼠标拖入。编辑与源码界面图取自 Flutter 图层。

未使用物理键鼠、系统中文输入法、读屏、Android、模拟器或其他平台构建。保持调试连接，未复验 Dot 提到的整进程退出异常。调试输出有既往 AXTree 诊断，本轮没有读屏结论。
