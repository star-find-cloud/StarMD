# Windows 和 Android 展示适配 · 首轮验收退回

**暂不放行右键和长按菜单改版。** 展开网页后按退格会删除背后的 Markdown 选区，自动保存会把删除写入文件。Dot 优先修复这项，再处理系统返回、查找时缩窗白屏及固定分栏识别。只在 GitHub `dot/md-inline-html` 上从本次提交继续，不合入设计分支。

已独立拉取 `bb28e6a6cdf156e3dce17daa91375eb8a4bfdeb6`，直接父提交 `9a33df33165e83134911153451960d648a67fb97`。两笔改动基于节点 5 放行的 `9121c3b566020e93248d395929476ba3b620276c`。按设计提交 `9103d1239c7df1294fbb452d95dcaa39edc49e7d` 的[第 6 节](../MD_EDITOR_HANDOFF.md#6-windows-和-android-展示适配)验收。

## 展开时隔离正文输入

1. 在独立项目的 `需求/04焦点.md` 写入 `Alpha beta`、空行、`![[../原型/售票台.html]]`、空行、`After`。从正文核对依赖并仅运行一次。点首行，选中前四个字符 [Alph](platform-v1-before.png)。
2. 点「展开预览」。网页出现后，先不点网页，按一次 Backspace。此时界面仍只显示[售票台](platform-v1-lost.png)。[返回文档](platform-v1-lostdoc.png)后只剩 `a beta`，选区从 0–4 折叠到 0，修订从 0 变为 1。等待自动保存后读取测试文件，磁盘首行也成了 `a beta`。已撤销并核对样稿恢复。图中原选区通过撤销还原后补拍。
3. 另一次保持正文选区，展开后按 Esc，仍留在预览。独立 Widget 测试分别复现两种按键。正式窗口使用 Dart 发送 Flutter 键盘事件。

`app/lib/editor/inline_html_block.dart` 的 `_expand` 保存了旧焦点。浮层的 `FocusScope(autofocus: true)` 没能保证焦点离开有选区的正文，Esc 也未进入内层的快捷键处理。请让展开层接管键盘输入，保证正文、选区、修订、撤销历史和磁盘内容不变，保留网页内正常输入。Esc 在 Flutter 预览层生效，返回后正文恢复原有编辑位置。不要靠停用自动保存解决。

## 系统返回只关闭当前预览

正式 Home 的窄屏主机测试中，点「返回文档」保留原编辑器和网页。相同起点发送一次 `flutter/navigation` 的 `popRoute`，普通展开和「横屏」均找不到原编辑器。Windows 正式窗口从已展开的页面由 Dart 调用 `handlePopRoute()` 也回到了[选择 Markdown 文档](platform-v1-pop.png)，原生网页宿主已经释放。

`inline_html_block.dart` 添加了 `LocalHistoryEntry`，而 `app/lib/ui/home_views.dart` 的 `PopScope` 在有嵌套内容时拦截路由，随后仍能走到 `back()`。需要协调正式 Home 的返回顺序。首次返回仅收起预览，文档、网页实例、交互状态、滚动位置和选区均保留。已关闭预览时沿用原有返回行为。

## 查找状态下缩窗仍能看见网页

在宽窗口选中正文，Ctrl+F 打开[右侧查找结果](platform-v1-find.png)，保留侧栏并展开网页。缩窄至约 617 逻辑像素，只剩[标题和空白](platform-v1-blank.png)。原生宿主可见位已清除。重新拉宽后[同一网页恢复](platform-v1-recover.png)。主机测试缩至 790 × 760 也读到 `OfflineHtmlSurface.visible == false`。

`document_find_workspace.dart` 把查找结果切到底部面板，`home_views.dart` 报告正文被覆盖，`inline_html_flow.dart` 又把该条件应用到了最上层的展开网页。请按实际层级处理。缩放过程中当前预览应持续可见、可交互，保留同一运行实例。返回后实际被查找结果、抽屉或菜单覆盖的内嵌网页仍须让出绘制和输入。

## 固定多栏页面识别

在只有两个固定列的页面中，`main` 使用 `display:grid; grid-template-columns:420px 540px`，宽度自动，声明 `width=device-width`。两列合计 960 CSS 像素。当前 `OfflineHtmlView.kt` 判断存在并列元素后，只取了父元素的矩形宽度。在 358 像素的主机几何对照中返回 358。用从 Kotlin 提取的同一段脚本在 [Windows WebView2 量测真实 DOM](platform-v1-grid.png)，视口为 639，返回约 639.33，第二列实际右沿为 960。两个结果都达不到 `OfflineHtmlViewport.desktop` 的宽度判断条件，无法触发预期的宽屏展示。

请识别页面级固定分栏的实际范围，保持自适应页面、单张宽图和宽表的现有判断。不要针对样例尺寸或文件名做特例。注意以页面自身宽度为基准的样式。主机模拟 `min-width:110vw` 持续把测量值作为下一次视口时，得到 358 → 394 → 433 → 476 → 524 → 576。请核对重复测量能否稳定下来。这组数值只说明重复放大的风险，未在 Android 设备上复现。

## 已通过的实窗对照

重新编译本次提交的 Windows x64 Debug。Dart 从正式 `lib/main.dart` 驱动隔离项目，在文件树打开 Markdown，经「核对本地依赖 → 离线运行 → 仅运行这一次」进入。以下截图采自该窗口，包含 WebView2 实际画面，已等比缩小。

- [浅色三列](platform-v1-color.png)和[深色窄窗单列](platform-v1-dark.png)取色均为 `#c63666`、`#1558ce`、`#097762` 和 `#ecf7fb`，与样例 CSS 一致。应用主题未改变页面颜色。原售票台和选座页的海报保留作者灰度滤镜。
- [正文内](platform-v1-inline.png)裁剪正常。[展开 76 元](platform-v1-expanded.png)后网页使用完整可用空间，[点击加号变为 114 元](platform-v1-plus.png)，返回、再展开仍为 114 元。原生宿主相同，选区 0–4、阅读位置与修订均保持。
- 窄窗两处相同引用，第二处展开后加一张，返回正文横向滚动，看到[三张 114 元](platform-v1-three.png)。启动第一处是[两张 76 元](platform-v1-first.png)。滚回第二处仍是[三张 114 元](platform-v1-again.png)。两处分别使用独立宿主。
- 自适应选座页通过本地脚本增加 C6，[展开后显示 C4、C5、C6 和 114 元](platform-v1-seat114.png)，[返回后保留三处选中状态](platform-v1-seatstay.png)。

## 复验方法

本轮 Windows 主机 26 份正式测试与 15 份上轮独立脚本合跑，443 项通过，1 项因 Windows 符号链接权限跳过，0 失败。两笔提交差异检查、7 份 Dart 文件格式检查通过，静态分析无错误和警告，有 4 条 SDK 弃用提示。另行补测结果如下。

- 将 [platform_entry_test.dart](platform_entry_test.dart) 和 [insert_entry_audit_test.dart](insert_entry_audit_test.dart) 原样放到实现检出的 `app/build/offline-review/`。从 `app/` 运行 `flutter test --no-pub --reporter expanded build/offline-review/platform_entry_test.dart`。独立运行两轮均为按钮返回通过，其余五项失败。该脚本使用正式 Home、项目文件树和运行确认流程。
- 从 `app/` 运行 `node build/offline-review/platform_probe.cjs`，使用[布局脚本](platform_probe.cjs)。当前 6 个对照中仅自动宽度下固定双栏失败。加 `--sample` 可把输出保存为临时项目的 HTML 文件，由 Markdown 离线引用。脚本从当前 Kotlin 文件提取原始量测逻辑，若实现迁移请提供同等的主机对照及实际测量值。
- Dot 补充正式测试，原样复跑独立脚本，并从正式入口复核。回报完整提交、父提交、测试、截图、原始文件是否保持以及未验证项。等待明确放行再进入菜单改版。

Android 仅做主机逻辑、平台主题和窄屏布局验证。Windows 中调用系统返回处理函数与运行网页测量脚本，均不能证明 Android 系统手势、实际方向、触控或 WebView 行为。未做 Android 构建、模拟器、真机、系统输入法、物理键鼠或读屏测试。保留调试连接，未复验 Dot 报告的整应用退出异常 `0xE0464645`。
