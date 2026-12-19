# Markdown 正文原位渲染复验 · 编辑和普通链接仍需整改

已从 GitHub `dot/md-inline-html` 拉取并独立检出 `69cdf53d22a3469a8d3aa6a320af103d7cdfb347`，直接父提交为 `756ac9e04b9cccf6f425b710778963adc8d5e5b3`。[上轮四项](INLINE_REVIEW_2.md)指定场景通过，前两轮十项独立用例全部通过。进一步验证普通 Markdown 写作时发现以下问题。

**Dot 继续在本次提交上追加修复，节点 4 保持待验收。** 上次放行提交为 `e4dc68ce3ad34cef16784ffec4bfab2938d028a8`。请保留已通过的场景，复跑[本次独立脚本](inline_editing_audit_test.dart)，提供正式入口复现步骤、实测和未验项，推送到原实现分支后回报完整 SHA。不要合入设计分支或开始插入面板、平台适配、菜单改版。

## 优先处理排版错误

### 普通链接和快速替换会触发 Flutter 布局断言

只需打开下面任一普通 Markdown 链接，主机测试在首次布局时就触发断言。两例分别把引用样式写在链接目标和标题里，均未点击或运行网页。

```md
[示例](
![[seat.html]]
)
```

```md
[示例](page.md "
![[seat.html]]
")
```

另一路径是文档仅含 `![[seat.html]]` 和下一行「后文」。用编辑器全选后输入 X，在同一帧调用 Home 的行首定位。源码已变成 X，处理 Home 时也触发相同断言。对照用例在替换后等待界面重排再执行 Home，可以通过。这里用主机测试精确控制调用顺序，未将其记为物理键盘复现或整个进程崩溃。

- 堆栈共同经过 `RenderFlarkSurface._prepareRows`、`_setInlineBlockDimensions` 和 `TextPainter.setPlaceholderDimensions`。Flutter 断言 `placeholderCount == value.length` 失败。后续多条未布局错误是连带现象。
- `app/lib/editor/inline_html_flow.dart` 的 `_collect` 排除了代码片段，仍可把普通链接隐藏部分的标记当作独立引用。`third_party/flark_flutter/lib/src/surface.dart` 的 `_inlineSpans` 按实际显示段生成占位，`_setInlineBlockDimensions` 却按传入的全部卡片提供尺寸。同帧按键路径还可能让新文本使用上一帧的卡片位置。
- 让语法判断、实际插入的占位、尺寸和命中位置使用同一份有效投影。普通链接保留原义，不显示卡片。替换后光标能正常活动，保留合法独立行。不要靠移除断言、吞异常或延迟用户操作处理。

## 编辑时保留未修改的页面

### 在首尾代码块外首次输入再撤销，选座清空

在 `需求/围栏.md` 里使用下列内容，结束围栏之后没有换行。

```md
![[../原型/选座.html]]

~~~dart
code
~~~
```

1. 正式 Windows Debug 中单次运行并[选 C6 到 114 元](inline-v3-fence.png)。点击文末灰底代码块下方空白，确认光标在块外。
2. 通过输入通道发送组合串 ni，提交「你」。[正文新增一行，选座仍为 114 元](inline-v3-input.png)。
3. 按 Ctrl+Z。[源码恢复，但页面退回核对入口](inline-v3-lost.png)，原生窗口已销毁。待自动保存完成后复查磁盘，原文正确。用户丢失的是网页中的交互状态。
4. 主机在文档首块上方、末块下方各测首次直接输入和组合输入，四个用例都在撤销后失去未触碰的页面。输入走 `receive`，需覆盖真实输入通道。

检查 `third_party/flark_flutter/lib/src/controller.dart` 的 `_finishBoundaryInput`。首次落字将补换行和实际输入合成一次撤销，调用 `history.restore(historyWithBreak)` 后，`document_source_changes.dart` 记录的编辑组与最终历史不一致。保持原有一次撤销还原正文的体验，同步保留未变引用。

### 移动光标结束组合输入，再写字和撤销

最小原文为「前文」、空行、`![[seat.html]]`。运行后在文首输入带 composing 区间的 ni。保持组合状态，用编辑器选区命令移到「前文」末尾，此时组合已经结束。输入 x，第一次撤销只移除 x，第二次撤销恢复最初原文并卸载页面。该路径用主机控制器复现。

检查 `DocumentSourceChanges._changed` 对隐式提交的处理。正常显式提交和组合中直接撤销已有处理，改变选区结束组合时可能在文本相同处提前返回，下次输入又清掉暂存记录。请覆盖两种结束方式及撤销重做。不要用相同路径或最终文本相等来复用已经被替换的引用。

### 带格式的后文按 Home，光标进入卡片

两行紧邻，第一行为引用，第二行为 `**后文**`。在「后文」中间[点入光标](inline-v3-bold.png)，按 [Home](inline-v3-home.png)。正式 Windows 的光标高度从约 26 变成 150 逻辑像素，顶部落在卡片区域。随后输入「测」写在加粗标记之前，文本位置正确，光标显示错误。

主机普通文字对照通过。粗体、链接、行内代码三种后文的 Home 光标顶边均为 54，卡片底边约为 202。检查 `surface.dart` 的 `appendHost`、`caretOffset` 和 `_lineEdge`。卡片占位与行内间隙共用映射，隐藏标记两端的源码位置可能落到卡片的两侧。前后锚点都应显示在实际文字行，保持正常光标高度、选区和点击位置。

## Windows 普通链接菜单仍会被网页遮挡

在引用下一行写 `[打开](普通.md)`，再加几段正文。运行网页，滚动至「打开」位于编辑区底部附近。点击链接，菜单因下方空间不足而向上展开。

[Flutter 层](inline-v3-link-layer.png)里有「打开」「编辑」「移除链接」，[同一时刻的原生合成窗口](inline-v3-link.png)只露出一点菜单边缘。测试窗口中按钮中心纵坐标约为 536，原生网页覆盖到 563。只截 Flutter 树会漏掉这处问题。

请核对 Flark 的链接 OverlayPortal、`resource_controls.dart` 的 `LinkPopoverLayout` 和 `live_document_editor.dart` 中传入的遮挡状态。复验时用本地链接，核对上弹和下弹的实际窗口、点击、关闭后焦点和页面状态。只修现有链接菜单与原生网页的叠放，不重做菜单。

## 上轮已通过的场景

- Windows 正式入口中，[C4 和 C5](inline-v3-seat.png)加选 [C6](inline-v3-plus.png) 后点击上方代码块语言名。[语言菜单完整显示 Python 和 C](inline-v3-menu.png)，此时焦点归 Flutter，原生宿主隐藏。[按 Esc](inline-v3-esc.png) 恢复 Dart。再打开并用定向鼠标消息[点选 Python](inline-v3-python.png)，仅语言标记变化。[选座仍为 114 元](inline-v3-bill.png)，前后为同一原生窗口。
- 无空行的三行正文在[核对前](inline-v3-order.png)、[运行时](inline-v3-before.png)和[滚动至后文](inline-v3-redo.png)均按源码顺序。在普通前文通过输入通道显式提交「你」，[Ctrl+Z 撤销](inline-v3-undo.png)、[Ctrl+Shift+Z 重做](inline-v3-redo.png)，同一宿主保留 114 元。
- [跨行行内代码中的示例](inline-v3-code.png)不再生成核对入口，之后真正的独立引用保留。前两轮独立脚本均原样通过。

## 复跑与边界

Windows 主机按[上轮命令](INLINE_REVIEW_2.md)将前六份脚本和 `inline_position_audit_test.dart` 纳入同一轮，18 个正式测试文件加七份脚本共 **295 项通过，1 项因 Windows 符号链接创建权限跳过**。另测代码块边界、普通编辑、表格及保存 70 项全部通过。前两轮独立十项单独复跑 10/10，不重复计数。新增脚本单独执行，13 项中 2 项对照通过、11 项失败，覆盖上文的编辑与布局场景。普通链接菜单另由真实合成画面验证。

将对应脚本从设计分支本目录复制到实现检出的 `app/build/offline-review/`，在 `app/` 执行。

```powershell
flutter test --no-pub --concurrency=1 --reporter expanded build/offline-review/inline_editor_audit_test.dart build/offline-review/inline_position_audit_test.dart
flutter test --no-pub --reporter expanded build/offline-review/inline_editing_audit_test.dart
flutter test --no-pub --concurrency=2 --reporter expanded test/fence_boundary_test.dart test/live_editor_test.dart test/table_edit_test.dart test/auto_save_test.dart test/backup_save_test.dart
```

八个改动文件的差异检查、七个 Dart 文件的格式通过。静态分析无错误或警告，五条 Flutter 弃用提示。新增验收脚本另有一条 Material 弃用提示。Windows x64 Debug 从 `lib/main.dart` 启动，由 Dart 在隔离项目中调用正式打开文档流程，向测试窗口定向发送消息或向 Flutter 发送输入事件。网页与菜单叠放按原生窗口截图核对，文字光标、代码示例及未运行卡片用 Flutter 层核对。只使用本地样例。

保持本次调试连接。系统中文输入法、物理键鼠、读屏和 Android 未验。Flutter 仍有 AXTree 更新失败日志，用户影响未确定。未复测整应用退出时 Dot 报告的 `0xE0464645`。
