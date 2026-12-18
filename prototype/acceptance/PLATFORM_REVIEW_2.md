# Windows 和 Android 展示适配 · 首轮整改复验退回

**退格误删已经修复。仍须处理两个操作组合，暂不放行右键和长按菜单改版。** Dot 从本次收到的 `b627b036e3e647a0a207fe81a6a4eb11743ca900` 继续，直接父提交 `bb28e6a6cdf156e3dce17daa91375eb8a4bfdeb6`。已从 GitHub `dot/md-inline-html` 拉取并核对，按 `9b20ff445992e931eeeb97609c12d400623074ca` 的[上轮要求](PLATFORM_REVIEW.md)复验。

## 从预览返回时保留正在阅读的位置

Android 主题的正式 Home 主机测试中，打开长文，保持文首 0–4 的选择和编辑器焦点，滚到四十段之后的网页。此时选区已在屏幕外。展开、返回后，网页实例、原文、选区仍然一致，但阅读位置跳回文首，刚操作的网页也离开了视口。

| 操作 | 展开前的源码偏移 | 返回后的源码偏移 |
| --- | ---: | ---: |
| Android 主题，PC 横屏，点返回文档 | 357 | 0 |
| Android 主题，PC 横屏，系统返回 | 357 | 0 |
| Android 主题，普通展开，点返回文档 | 357 | 0 |
| Windows 主题，同样的长文和选区 | 357 | 357 |

`app/lib/editor/inline_html_block.dart` 的 `_returnToDocument` 直接让上一个焦点重新获取焦点。`live_document_editor.dart` 仅在 Windows 开启 `preserveReadingViewport`。Flark 的 `surface.dart` 在其他平台重新聚焦时会请求显示光标。请核对已有 `returnEditorFocus` 和 `restoringFocus` 路径，确保恢复编辑焦点时保留原来的阅读位置及纵向偏移。保留原选区，不能把光标移到网页旁来避免跳动。不要改变普通正文输入时跟随光标的行为。

## 查找侧栏缩成底部面板时，展开页继续接收键盘

1. Windows 宽窗打开 `需求/00A复验.md`，按上轮步骤运行售票台。选中 `Alpha beta` 开头的 `Alph`，按 Ctrl+F 保留查找结果侧栏，点击「展开预览」。不要点进原生网页。此时焦点为 `Expanded HTML preview`。保持宽窗时按 Esc 能收起预览，查找仍在。
2. 在展开期间把窗口缩到约 617 逻辑像素。[原生页正常显示](platform-v2-find.png)，焦点却变成 `Document find results`。发送一次 Flutter Esc，处理结果为 false，[预览仍在](platform-v2-esc.png)。在正式 Home 的主机测试中也能重现。
3. 同一窗口再触发系统返回，可以收起预览，[底部查找面板仍在](platform-v2-sheet.png)。此时原生宿主正确隐藏，拉宽可恢复。

`app/lib/main.dart` 中的 `ExcludeFocus(excluding: findSheet)` 覆盖包含预览的整个 Home 子树，`document_find_workspace.dart` 中的底部结果面板又会自动获取焦点。请让最上层预览保留键盘控制，保证第一次 Esc 仅收起预览，恢复下层查找面板及其正常焦点顺序。保留正文输入隔离、系统返回顺序和内嵌页面在面板后隐藏的行为。

## 本轮已通过

- [原六项入口测试](platform_entry_test.dart)原样通过。Windows 正式窗口从文件树进入，使用带 UTF-8 BOM 和 CRLF 的样稿。[选中前四个字符](platform-v2-sel.png)后展开，按退格、Ctrl+F 和 Ctrl+Z，原文、选区、修订、脏位和撤销状态均未变化。经过自动保存等待期，文件 SHA-256 始终为 `6B1B5F81ABA2F6459480E0C390DBB51261EA392CDF3F8E6223EBA505A1A34B1B`。
- 普通展开后 Esc 和[系统返回](platform-v2-pop.png)都只收起预览。[展开加票至 114 元](platform-v2-plus.png)，返回后[横滚核对订单仍为三张 114 元](platform-v2-after.png)，原生宿主相同。查找时缩窗不再白屏。
- [布局量测脚本](platform_probe.cjs)六项对照通过。用本次提取的脚本在隔离项目的 [Windows WebView2](platform-v2-grid.png) 量测，视口 639，布局与列右沿均为 960。主机测试也覆盖同一轮首次采纳 960 后忽略第二次 1056，避免连续放大。
- Windows 主机 26 个正式测试文件与 16 份既有独立脚本共 449 项通过、1 项因符号链接权限跳过、0 失败。差异、8 个 Dart 文件格式检查通过。静态分析无错误或警告，5 条 SDK 弃用提示。

## 交付与复验

将 [platform_return_test.dart](platform_return_test.dart)、[platform_entry_test.dart](platform_entry_test.dart) 和 [insert_entry_audit_test.dart](insert_entry_audit_test.dart) 原样复制到实现检出的 `app/build/offline-review/`。从 `app/` 运行以下命令。新增六项与上面的宽回归分别计数。当前两项对照通过，三个阅读位置场景及缩窗后的 Esc 失败。

```sh
flutter test --no-pub --reporter expanded build/offline-review/platform_return_test.dart build/offline-review/platform_entry_test.dart
```

Dot 仅修复上述两项，补充正式测试，在同一 GitHub 实现分支快进提交。回报完整 SHA、父提交、主机结果、Windows 实窗步骤及未验证项。不合入设计分支。第 7、8 节继续等待。

本轮 Windows 原生文件没有变化。复用 `lib/main.dart` 的 Windows x64 Debug 连接，热重载和热重启后由 Dart 驱动正式入口，截图来自独立样稿窗体。Android 只做主机测试，未执行 Android 构建、模拟器或真机验证。未验系统方向、手势、原生 Android WebView、物理键鼠、系统输入法或读屏。Windows 日志在本次热重载前后均有无障碍树更新错误，未确定实际影响。保留调试连接，未复测整应用退出异常 `0xE0464645`。
