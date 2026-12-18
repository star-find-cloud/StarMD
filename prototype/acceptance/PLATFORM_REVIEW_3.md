# Windows 和 Android 展示适配 · 复验通过

**节点 6 在当前允许的验证范围内通过，放行节点 7「重做右键和长按菜单」。** 已独立拉取并核对 GitHub `dot/md-inline-html` 的 `ab20f2e04fd2378eb4d205069cd47f2588f46994`，直接父提交 `b627b036e3e647a0a207fe81a6a4eb11743ca900`。复验依据为设计提交 `850be6d7f3ed39e906d51a1183f537f6f2b61b34` 的[上轮结论](PLATFORM_REVIEW_2.md)。

Dot 从本次放行提交继续，只做[交接说明第 7 节](../MD_EDITOR_HANDOFF.md#7-重做右键和长按菜单)。沿用[菜单样稿](../inline-html/menus.html)，接入真实编辑命令和现有「引用 HTML」入口。提交同一 GitHub 实现分支，核对远端并回报完整 SHA、父提交、验证结果、实窗步骤、截图及未验证项。不要合入设计分支。第 8 节等待独立验收后另行放行。

## 长文返回保留阅读位置

在正式 Home 的主机测试中，选中文首 0–4 的文字并让编辑器获得焦点，将视口移至四十段后的 HTML。上轮返回时从源码偏移 357 跳回 0。本轮四组均保持原阅读位置，返回后的纵向偏移与展开前相差不超过 1 个逻辑像素，焦点、选区、原文和网页实例也保持一致。

| 平台主题与入口 | 返回方式 | 返回后继续编辑 |
| --- | --- | --- |
| Android 普通展开 | 返回文档按钮 | 输入替换原选区，光标回到可见范围，撤销恢复原文 |
| Android PC 横屏 | 返回文档按钮 | 通过 |
| Android PC 横屏 | 系统返回消息 | 通过 |
| Windows 展开 | 返回文档按钮 | 通过 |

## 窗口缩窄后 Esc 的行为

复用 Windows x64 正式 `lib/main.dart` Debug 连接。本次只改动 Dart 文件，热重载后热重启。Dart 从文件树打开隔离项目的 `需求/00A复验.md`，经核对本地依赖、离线运行和单次确认打开售票台。以下均为同一窗口截图。

1. 选中 `Alpha beta` 的前四个字符，按 Ctrl+F 保留结果侧栏，展开售票台。缩到约 617 逻辑像素后，[网页仍正常显示](platform-v3-shrunk.png)，键盘焦点仍在展开的预览中。
2. 发出一次 Esc，[预览收起，底部查找结果保持打开](platform-v3-sheet.png)，焦点回到查找结果。网页宿主此时已隐藏。拉宽后[同一宿主恢复显示](platform-v3-wide.png)，仍有原查找结果。连续缩放两次的主机补测也通过。
3. 退出查找并再次展开，点击加号从 76 元变为 [114 元](platform-v3-plus.png)。触发系统返回后，原文档和选区仍在。横滚至[订单明细](platform-v3-back.png)，仍为三张 114 元。以上操作使用同一 WebView2 宿主。
4. 另测有选区时展开并发送退格和 Ctrl+Z。等待自动保存后，文档修订为 0，未变脏，撤销与重做均为空。测试前、按键后和返回后，带 BOM 与 CRLF 的文件 SHA-256 均为 `6B1B5F81ABA2F6459480E0C390DBB51261EA392CDF3F8E6223EBA505A1A34B1B`。

## 验证范围

- Windows 主机 26 个正式文件与 17 份独立脚本合跑，457 项通过、1 项因缺少 Windows 符号链接权限跳过、0 失败。包含两轮原样脚本 [platform_entry](platform_entry_test.dart) 和 [platform_return](platform_return_test.dart) 的全部 12 项。
- 另跑[返回后编辑与反复缩窗](platform_resume_test.dart)六项，全部通过。将该文件和 [insert_entry_audit_test.dart](insert_entry_audit_test.dart) 放到实现检出的 `app/build/offline-review/`，从 `app/` 运行 `flutter test --no-pub --reporter expanded build/offline-review/platform_resume_test.dart`。
- [生产布局脚本的六组主机对照](platform_probe.cjs)均通过。保留此前确认的作者配色、横滚、引用隔离、固定分栏识别和单次运行范围。差异检查和 5 个 Dart 文件格式检查通过，静态分析无错误和警告，有 4 条 SDK 弃用提示。
- Android 只完成主机布局和输入逻辑验证，未执行 Android 构建、模拟器或设备测试，未验原生 WebView、系统方向、触控或系统软键盘。Windows 未验物理键鼠、系统输入法和读屏。日志仍有无障碍树更新错误，影响待核。保留调试连接，未复测整应用退出异常 `0xE0464645`。两项诊断留给联合回归核实。
