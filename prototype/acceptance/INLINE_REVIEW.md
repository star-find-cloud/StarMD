# Markdown 正文原位渲染 · 首次验收退回

**保留已通过的部分，仍在节点 4。** 已从 GitHub 的 `dot/md-inline-html` 拉取并独立检出 `e687f41624ae9fb8ff5b01794ecaf5483fd29124`。直接父提交为上次放行的 `e4dc68ce3ad34cef16784ffec4bfab2938d028a8`。本次差异 12 个文件，与本地 master 从共同基线新增的两笔提交没有重叠路径。Dot 请在本次提交上修复以下五处，追加提交后回报完整 SHA，暂不开始插入和跨目录选择。

## 优先修复

### Windows 的网页遮住了文件树和大纲

从正式编辑器打开[选座流程.md](../inline-html/需求/选座流程.md)，运行选座页并让它占据视口中部。把测试窗口缩到约 617 逻辑像素宽，分别打开顶栏「文件」和「文档大纲」。

[Flutter 层的抽屉](inline-v1-files-flutter.png)看起来正常。带 WebView2 的真实窗口中，[文件树](inline-v1-files.png)和[大纲](inline-v1-outline.png)均被选座页盖住，连遮罩也被网页穿过。普通编辑区上下沿的裁切有效。

核对 `main.dart` 的工作区 Stack、`document_outline.dart` 的 DrawerController、`offline_html_page.dart` 的 _positionWindows 和 `offline_html_bridge.cpp` 的 Bounds。同一路由内展开抽屉不会使 isCurrent 变为 false。让遮挡时的绘制、鼠标命中和键盘焦点服从前景界面，关闭后恢复选座状态。核对同类的查找结果浮层。复验需提供包含原生网页的窗口画面，不能只截 Flutter 树。

### 新插入的同名引用继承了原位置的运行状态

1. 在示例中核对依赖并单次确认，选 C6 到 114 元。点引用标记所在行，按 Home。在原有标记的起点插入完全相同的标记和两个换行。
2. 本机通过编辑器输入接口一次写入。原标记起点从逻辑偏移 40 移到 60。结果[新插入的第一处沿用 114 元，原来那处反而显示核对入口](inline-v1-prepended.png)。对第二处[重新确认](inline-v1-approval.png)后，它[从 76 元开始](inline-v1-second.png)。没有观察到执行其他文件的情况。
3. 反向用例在主机编辑内核中明确删除首个标记到第二个标记前的范围。先确认源码只剩一处，随后发现已删实例仍挂载。该用例调用 replaceSourceRange，未将它记为 Windows 键盘删除实测。

`inline_html_flow.dart` 的 _collect 只比较新旧全文的公共前后缀。相邻内容相同，单靠最终文本无法判定实际操作的是哪一处。请按真实编辑区间保留原实例及其确认状态，新插入的副本从未确认开始，删除时只释放被删除的实例。不要用文件路径作为唯一身份。

### 批量替换两侧正文会丢掉中间的页面

用空行隔开三个段落，内容依次为 old、`![[seat.html]]`、old。确认运行，查找 old，全部替换为 new。主机补测确认两处命中和替换后的源码均正确，未被编辑的网页组件却被销毁。核对 `document_find.dart` 的批量替换与 _collect 的位置对应。保留未触及引用的实例，覆盖全部替换、撤销及重做。

## 正文完整性

- **连续的独立引用行漏识别。** 标题下直接写两行 `![[seat.html]]` 和 `![[other.html]]`，中间没有空行。正式 markdownReferences 返回两个目标，正文创建零个引用组件。Windows 另测[前后有正文的连续行与空行分段对照](inline-v1-lines.png)，前两行只显示标记。核对 _collect 对段落 lineCount 的限制。按独立行处理，保持普通链接、行内代码和其他语言围栏原意。
- **HTML 片段的顶层文字漏显示。** 单独一段 `<div>Notice</div>Following text` 在预览中只显示 Notice。原文仍在。InlineHtmlFragment 只枚举 fragment.children，漏掉元素以外的文本节点。请按文档顺序保留可见内容，继续阻止脚本执行，补测元素前后有文字的情况。

## 已核实的行为

- 使用现有 SDK 在隔离构建目录编译 Windows x64 Debug，从 app/lib/main.dart 进入隔离项目，使用 Dart 脚本操作。原始 Markdown、HTML、脚本与 SVG 哈希均与设计样例一致。首次从文件名搜索打开文档，核对本地依赖并确认，实际点击 WebView2 中的座位。
- [初始 76 元](inline-v1-seat.png) → [加 C6 到 114 元](inline-v1-plus.png) → [取消回 76 元](inline-v1-minus.png) → [再选并确认](inline-v1-confirm.png) → [返回改选仍为 114 元](inline-v1-back.png)。滚到[文档末尾](inline-v1-hidden.png)时宿主隐藏，[滚回](inline-v1-shown.png)后选择保留，文档修订仍为 0。
- 切回正文，分别在前后输入，验证 Ctrl+Z、Ctrl+Shift+Z、Ctrl+S。[编辑后页面仍保留状态](inline-v1-edited.png)，撤销临时更改并保存后逐字节比对一致。[退出文档再打开](inline-v1-reopen.png)需重新确认。[票价明细可展开](inline-v1-price.png)，[可切回 HTML 围栏源码](inline-v1-source.png)。原样例的独立提示可见。
- 在另一份预先包含两次相同引用的 BOM + CRLF 文档中分别确认。[第一处选到 114 元](inline-v1-dual-first.png)，[第二处为 76 元](inline-v1-dual-second.png)，[再回第一处](inline-v1-dual-return.png)状态仍独立。编辑后保存保留 BOM 和六个 CRLF，撤销后保存与初始文件 SHA-256 相同。切换至[普通文档](inline-v1-released.png)后，两组浏览器子窗口都已移除。
- 隔离项目的彩色副本只移除原示例的灰度滤镜并改用青色按钮，未改项目样稿。通过应用主题回调切换[浅色](inline-v1-light.png)和[深色](inline-v1-dark.png)，HTML 保留自身配色和 114 元选择。
- [缺页和越界](inline-v1-missing.png)、[保留测试地址被拒绝](inline-v1-denied.png)有原位反馈。单次确认框出现后替换入口，旧确认被拦截并[提示重新核对](inline-v1-changed.png)。未访问真实外站。

## 主机复跑

原回归 284 项通过、1 项因 Windows 符号链接权限跳过。设计分支五份既有验收脚本按 `9c4428e760294fdec4cb2b27c371eb4437cc68ee` 核对内容。另跑[本轮六项独立补测](inline_editor_audit_test.dart)，普通链接、行内代码及其他语言围栏对照通过，其余五项失败。抽屉遮挡由 Windows 原生画面另行复现。十份变更 Dart 文件格式和 git diff --check 通过，分包分析无错误或警告，七条 SDK 弃用提示。

把下列命令列出的验收脚本从设计分支本目录原样复制到实现检出的 app/build/offline-review/，从 app/ 执行。无需合入设计分支。

```powershell
$tests = 'inline_html_flow','mermaid_preview','editor_menu','fence_table_input','document_find_controller','document_find_matcher','workspace_resource_pagination','resource_code','offline_html_session','workspace_resource_ui','workspace_references','workspace_browser','workspace_browser_ui','editor_html_preview','windows_document_workspace','linked_documents','workspace_isolation','nav_protection' | ForEach-Object { "test/${_}_test.dart" }
$audits = 'resource_refresh_audit','offline_html_audit','workspace_references_audit','reference_resilience','resource_confirmation_audit' | ForEach-Object { "build/offline-review/${_}_test.dart" }
flutter test --no-pub --concurrency=3 --reporter expanded @tests @audits
flutter test --no-pub --reporter expanded build/offline-review/inline_editor_audit_test.dart
```

本次仅做主机与 Windows Debug。已核对脚本点击、编辑器输入和快捷键，未实测实体键盘、系统中文输入法、读屏、单文件授权下的正文提示或完整进程退出。调试会话保留，Dot 报告的退出异常 `0xE0464645` 归因待查。未做 Android 构建、模拟器或真机验证。
