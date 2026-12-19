# Markdown 正文原位渲染复验 · 仍需整改

已从 GitHub `dot/md-inline-html` 拉取并独立检出 `756ac9e04b9cccf6f425b710778963adc8d5e5b3`。直接父提交为 `e687f41624ae9fb8ff5b01794ecaf5483fd29124`。[首次验收](INLINE_REVIEW.md)的五项整改已通过对应复测。本次沿着日常写作和运行场景继续检查，另外确认了下面四个问题。

**Dot 请从本次提交追加修复，在节点 4 重新提验。** 不合入设计分支，不开始插入、跨目录选择、平台适配或菜单改版。提交时回报完整 SHA、复跑结果、Windows 正式入口步骤及未验项。上次放行的实现仍是 `e4dc68ce3ad34cef16784ffec4bfab2938d028a8`。

## 需要修复的四处问题

### 组合输入后撤销一个字，未编辑的页面也被关闭

1. 在[选座流程](../inline-html/需求/选座流程.md)中单次确认并选中 C6。此时合计 114 元。
2. 在引用前的普通正文输入拼音组合串 `ni`，提交为「你」。[提交后页面还在](inline-v2-ime.png)。
3. 撤销这一个字。Markdown 已正确还原，磁盘内容校验一致，但原生子窗口被销毁，[页面退回「核对本地依赖」](inline-v2-ime-undo.png)。用户必须重新确认、重新选座。直接插入同一个「你」的对照用例通过了撤销与重做。

主机测试和正式 Windows Debug 都通过 Dart 向编辑器发送带 composing 区间的输入值，未使用系统中文输入法。主机断言在原文恢复后检查原网页组件，确认其已卸载。

检查 `app/lib/editor/document_source_changes.dart` 的 `_changed`。组合期间的编辑没有记入撤销组，结束时若文字本身不变又会提前返回。撤销遇到没有记录的组，会发布空编辑列表。`inline_html_flow.dart` 的 `_moveSlots` 按全文重载清掉所有实例。核对 Flark 的 `commitComposition` 建组时点，把实际组合变更与最终撤销组对应好，避免重复移动。验证组合更新、取消、提交、撤销、重做，既要保留未触碰的页面，也要避免已改写或删除的引用把确认状态传给新内容。

### 引用前后没有空行时，网页排到了后文后面

按下列顺序写三行，中间不留空行。

```md
下列界面供核对
![[../原型/选座.html]]
操作完成后点击下一步。
```

[待核对时](inline-v2-middle.png)和[运行后](inline-v2-order.png)，用户都会先看到「操作完成后点击下一步。」，之后才看到网页。主机最小样本中卡片底边为 248，后文起始光标纵坐标约为 71.6，单位为逻辑像素。

`inline_html_flow.dart` 的 `_collect` 已经能区分独立行，但 `register` 仍按整段的 `row.sourceStart` 归组。`_paint` 从整段文本后的区域开始摆放卡片。对照 `third_party/flark_flutter/lib/src/surface.dart` 计算宿主区域的位置。请在引用实际所在行留出显示空间，让正文、卡片、光标、点按和滚动位置一致。覆盖前后有文字、相邻两条引用及运行前后高度变化，不要求用户补空行，不改写原文。

### 跨行行内代码里写的引用示例，多出一张核对卡片

```md
示例 `begin
![[../原型/选座.html]]
end` 结束
```

[编辑器已经把示例显示成行内代码](inline-v2-code.png)，下方却多出「核对本地依赖」。图中普通段落之后另有一条真正的引用，只有那一处应该显示卡片。只保留上述三行的主机测试也找到了一个引用组件。未发现脚本自动运行。

`inline_html_flow.dart` 的 `_collect` 逐行匹配段落源码时没有排除行内代码覆盖的区间。按实际 Markdown 语法判断，保留跨行代码、围栏和普通链接原义，同时保留连续独立引用的识别。

### Windows 网页挡住代码块的语言菜单

在宽窗口的短 Dart 代码块内写一行 `int x = 1;`，空一行后引用选座页。先运行页面，再点上方围栏的语言名，让菜单与网页相交。[Flutter 层](inline-v2-language-flutter.png)里 JSON 下方还有 Python、C 等选项。[实际合成的窗口](inline-v2-language.png)里菜单从网页上沿被截断，用户看不到后面的选项。

检查 `live_document_editor.dart` 的 `_headerPopup`、`_languagePopup` 和传入 `InlineHtmlFlow` 的 `covered`。工作区的三个遮罩已经处理，编辑器自身的 OverlayPortal 也要能在网页前景操作。保持现有菜单设计，核对点选下半部分、键盘选择和 Esc 关闭，确认焦点与命中区域正确，网页恢复时保留原实例及选座。下次复验需看包含原生网页的合成窗口。

## 已通过的部分

- 正式 Windows Debug 的隔离窗口缩至约 617 逻辑像素。选 C6 从 76 到 114 后，分别打开[文件树](inline-v2-files.png)、[大纲](inline-v2-outline.png)和[查找结果](inline-v2-results.png)。三者均完整可见。[文件树关闭](inline-v2-files-back.png)、[大纲关闭](inline-v2-outline-back.png)、[结果关闭](inline-v2-results-back.png)后仍是同一原生窗口，选座保持 114 元。
- 单独用本地表单验证焦点。定向给测试窗口的输入消息让[网页输入框收到 C6](inline-v2-input.png)，Markdown 修订不变。[打开文件树](inline-v2-input-drawer.png)后焦点回到 Flutter，[关闭后](inline-v2-input-return.png)网页仍保留 C6。正文可输入「测」并撤销。
- 在原引用起点[前插相同引用](inline-v2-insert.png)后新副本待核对，原实例从 UTF-16 偏移 40 移到 60，[原处保持 114](inline-v2-moved.png)。[撤销](inline-v2-undo.png)后原实例回到 40。删除同名实例另有主机测试。
- 引用两侧两处 old [全部换为 changedText](inline-v2-swap.png)，再[撤销](inline-v2-swap-undo.png)、[重做](inline-v2-swap-redo.png)，同一原生窗口一直保持 114 元。
- [相邻两行](inline-v2-lines.png)都能创建独立实例。[混合 HTML 片段](inline-v2-frag.png)保留元素前后文字，脚本内容不展示。独立脚本中六项均通过。
- 原选座样稿自行指定灰度滤镜。用临时彩色副本对照[浅色](inline-v2-color.png)和[深色](inline-v2-dark.png)主题，网页颜色和选座状态均保留。没有改写设计样稿或用户文件，没有访问外部网站。

## 独立验证方法与边界

Windows 主机对 15 个改动文件执行差异检查，对其中 11 个 Dart 文件检查格式并分析。无错误和警告，六条 Flutter 弃用提示和一条初始化写法提示。18 个正式测试文件加设计提交 `6c4c583bbecc44997a6e56dcf520fd4ee9dac18f` 的六份原脚本共 **290 项通过，1 项因 Windows 符号链接创建权限跳过**。其中[首次六项](inline_editor_audit_test.dart)另行原样复跑 6/6，不重复计数。[本次新增脚本](inline_position_audit_test.dart)另跑，直接输入对照通过，组合输入撤销、跨行行内代码、后文位置三项失败。菜单问题由 Windows 合成画面复现。

将本目录列出的脚本原样复制到实现检出的 `app/build/offline-review/`，在 `app/` 运行。

```powershell
$tests = 'inline_html_flow','mermaid_preview','editor_menu','fence_table_input','document_find_controller','document_find_matcher','workspace_resource_pagination','resource_code','offline_html_session','workspace_resource_ui','workspace_references','workspace_browser','workspace_browser_ui','editor_html_preview','windows_document_workspace','linked_documents','workspace_isolation','nav_protection' | ForEach-Object { "test/${_}_test.dart" }
$audits = 'inline_editor_audit','resource_confirmation_audit','resource_refresh_audit','offline_html_audit','workspace_references_audit','reference_resilience' | ForEach-Object { "build/offline-review/${_}_test.dart" }
flutter test --no-pub --concurrency=3 --reporter expanded @tests @audits
flutter test --no-pub --reporter expanded build/offline-review/inline_position_audit_test.dart
```

Windows x64 Debug 从 `app/` 的 `lib/main.dart` 启动，首次编译失败，详细日志重试成功。由 Dart 驱动隔离项目里的正式编辑器，脚本调用应用的打开文档流程，未把它计为文件搜索操作。原生截图只取隔离应用窗口并等比缩小。片段、相邻行、行内代码、待核对顺序和语言菜单对照图取自 Flutter 层，网页可见性按原生窗口判断。

未做物理键鼠、系统中文输入法、读屏或 Android 验证。调试中出现 Flutter 的 AXTree 更新失败日志，未确定来源及用户影响。按约定保留调试连接，未复测 Dot 报告的整应用退出异常 `0xE0464645`。
