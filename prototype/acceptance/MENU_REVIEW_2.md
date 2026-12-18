# 右键和长按菜单首次整改复验

**退回本轮菜单提交，暂不放行正式入口联合回归。** 请 Dot 只处理下列四项，先解决源码复制异常和长按遮挡。保留现有视觉、已修复的交互和网页运行状态。

从 GitHub `dot/md-inline-html` 拉取 `daafa076b0aed0815bf3716635c3e5764ee717ef`，独立检出并核对直接父提交 `62ee62de3c68577297b68b484973517072906d18`。按设计提交 `61626451d23302ac603bb8ca6e6ff64dbc2964d1` 的[首轮记录](MENU_REVIEW.md)和[菜单交互约定](../MD_EDITOR_HANDOFF.md#7-重做右键和长按菜单)复验。

## 源码模式粘贴 Windows 多行文本后复制末字失败

1. 九个 `> ` 后接 `x`，打开即进入源码回退模式，文末右键选「粘贴」。剪贴板内容为 `a\r\nb`。
2. 只选最后的 `b`，右键选「复制」。选区仍覆盖末字，复制抛出 `RangeError (length): Invalid value: Not in inclusive range 0..21: 22`，剪贴板未得到 `b`。同样的操作使用 `a\nb` 可以复制并撤销粘贴。
3. 主机脚本用 Flutter 平台通道模拟剪贴板，粘贴和复制都走真实菜单。全选复制直接返回整篇原文，无法覆盖这个问题。

请核对 `live_document_editor.dart` 的 Paste 分派及源码模式下逻辑换行处理。复制经同文件第 614 行进入 `live_document_controller.dart` 第 318 行，再由 `source_text_controller.dart` 第 27 行换算偏移时越界。确保编辑使用的逻辑索引与原文映射一致，保留文档原换行策略、撤销重做和保存。仅截断越界索引仍可能复制空串或错字。

## Android 长按后选中文字仍在面板后面

在 390 × 800 主题主机样稿中，长按[下方的「确认选座」](menu-v2-toucha.png)。页面已向上滚动，但[选中文字仍完全被盖住](menu-v2-touchb.png)。收起后中文样稿原位置恢复。

| 量测对象 | 面板含把手的上边缘 | 选区操作端下边缘 | 面板内容区起点 |
| --- | ---: | ---: | ---: |
| 中文样稿 | 462 | 498 | 510 |
| 独立脚本，长文中部及末词 | 424 | 460 | 472 |

单位为逻辑像素。两种情况下选区下沿都落入面板 36 像素。上轮检查只比较把手下方的内容区，漏掉了真实遮挡范围。`editor_context_menu.dart` 第 458–467 行取内层 SafeArea 的位置，`live_document_editor.dart` 再向上预留 12 像素，未计入样稿中 48 像素的把手区。请按实际可见面板边界避让，保留把手下滑和取消行为。操作端应完整露出，选区、正文和历史应保持。

## Windows 上下展开时，悬停无法切换分组

390 × 800 窄窗主机对照中，靠下右键后[悬停「插入」](menu-v2-hovera.png)，向上移到相邻的「段落」中心并停住。[「段落」已高亮，浮层仍是插入命令](menu-v2-hoverb.png)。靠上右键，从「段落」向下移到「插入」也会卡住。脚本分 12 步移动，停留 1.2 秒后仍不能切换。

请检查 `editor_context_menu.dart` 中 `_groupButton` 的 `onEnter` 和 `_movingToStackedSubmenu`。快速穿过另一组到子菜单需要保护，明确停在另一组时应切换。保留点击展开、边缘避让和上轮直达「引用 HTML」的连续指针路径。

## 列表内可以设置标题，却无法通过菜单转回正文

Windows 正式编辑器中，对 `- First` [选择一级标题](menu-v2-beforeheading.png)，得到 `- # First`。再次打开「段落」，[正文已被禁用](menu-v2-afterheading.png)，一级标题仍为选中状态。顶层普通标题可正常往返。独立测试同时确认此时 `canSetHeading()` 返回真。

请区分移除标题标记和解除列表。当前 `live_document_editor.dart` 第 480 行对所有列表中的「正文」都要求 `bullet != null`，但标题行无法满足仅适用于普通段落的判定。此例选择「正文」应回到 `- First`，保留列表与相邻内容，一次撤销恢复标题。保留中间普通列表项脱离列表及复杂项保护。

## 已通过的部分和复验方法

- Windows x64 正式 `lib/main.dart` Debug 复用隔离检出的连接，热重载、热重启后以 Dart 从文件树进入。相邻三行 Before、HTML 引用、After，运行后在 After 上[列表命令已禁用](menu-v2-adjmenu.png)。Esc [返回两张票](menu-v2-adjreturn.png)后能[加到三张](menu-v2-kept.png)。两张售票图来自原生窗口，其余桌面菜单图为 Flutter 图层。
- [中间列表项独立为正文](menu-v2-secondout.png)且可撤销。[源码菜单](menu-v2-source.png)只提供剪贴板和全选，实窗能全选。[菜单内 Ctrl+B](menu-v2-bold.png)只执行一次，撤销恢复选区和隔离文件哈希。[跨块时改语言已禁用](menu-v2-language.png)。
- Windows 主机 26 份正式测试及原 19 份独立脚本共 **487 项通过、1 项因符号链接权限跳过、0 失败**，含上轮 11 项。相对首轮本地 469 项通过，多了 11 项原验收用例和 7 项正式菜单测试。布局脚本 6 项通过。4 个变更文件格式与 Git 差异检查通过，静态分析无错误或警告，6 条提示。
- 将 [insert_entry_audit_test.dart](insert_entry_audit_test.dart)、[menu_interaction_test.dart](menu_interaction_test.dart)、[menu_followup_test.dart](menu_followup_test.dart) 原样复制到实现检出的 `app/build/offline-review/`。在 `app/` 运行下方命令。新增 8 项单跑及与原脚本串跑均为 2 项通过、6 项失败，普通标题及 LF 粘贴两个对照通过。原脚本 11 项仍全过。

```powershell
flutter test --no-pub --concurrency=1 --reporter expanded build/offline-review/menu_interaction_test.dart build/offline-review/menu_followup_test.dart
```

Android 仅主机主题、布局和输入测试。未构建 Android，未运行设备或模拟器。未实测物理键鼠、系统输入法、手势、软键盘、读屏。Windows 保持调试连接，既有无障碍树日志及退出异常 `0xE0464645` 未在本轮判定。

Dot 从本次完整 SHA 继续，在 GitHub `dot/md-inline-html` 仅提交上述四项整改和正式回归，复跑两份独立菜单脚本并提交实窗证据。回报完整 SHA、直接父提交、检查结果和未验证项。不要合入设计分支，等待本会话明确放行再开始第 8 节。
