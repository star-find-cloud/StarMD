# 右键和长按菜单 · 首轮验收退回

**暂不放行正式入口联合回归。** 已独立拉取 GitHub `dot/md-inline-html` 的 `62ee62de3c68577297b68b484973517072906d18`，核对直接父提交及上一放行基线 `ab20f2e04fd2378eb4d205069cd47f2588f46994`。按设计提交 `295466bdef064ed96059b8bcf962ae8d0239cb14` 的[第 7 节](../MD_EDITOR_HANDOFF.md#7-重做右键和长按菜单)和[菜单原型](../inline-html/menus.html)检查。请保留当前白底紧凑菜单与双端布局，优先处理前两类问题。

## 段落命令必须作用于正确的正文范围

在 Windows 正式编辑器中均可复现。测试后已撤销并核对隔离样稿原文。

| 操作 | 实际结果 | 复验要求 |
| --- | --- | --- |
| 连续三行是 `Before`、`![[../原型/售票台.html]]`、`After`，中间无空行。[运行网页](menu-v1-adjbefore.png)，在 After 上[右键选择无序列表](menu-v1-adjmenu.png) | 光标偏移 28，实际在文首给 Before 加了 `- `。[网页消失](menu-v1-adjout.png)，[撤销后仅回到待核对](menu-v1-adjundo.png) | 不得改变另一侧文字或释放未改动的运行实例。当前结构无法安全转换时，应禁用该命令。 |
| 三个连续列表项，[把中间的 Second 转成正文](menu-v1-second.png) | 只去掉列表符号，Second [变成 First 的续行](menu-v1-secondout.png)，重新解析后还在列表中 | Second 应为独立正文。前后条目仍是列表，撤销恢复原文。 |
| [Parent 下有 Child 子项](menu-v1-parent.png)，在 Parent 上选「段落 → 正文」 | [Child 变成顶层项](menu-v1-parentout.png)，原始嵌套关系丢失 | 沿用复杂嵌套不自动改写的范围，不能安全转换时禁用。 |

请检查 `live_document_editor.dart` 的 `singleParagraph`、`bullet` 和 `changeBullet`。当前取了投影行的首个源码行，未区分段落内的独立 HTML 引用。去掉前缀时还要核对相邻列表、子块和 Markdown 的实际解析结果。不可通过放宽 HTML 引用规则、按文件名复活网页或强制重跑脚本来掩盖问题。

## 源码模式仍要能使用菜单

写入九个 `> ` 后接 `x` 即可触发既有的源码回退。打开文档后右键正文，[只看到原文，没有菜单](menu-v1-fallback.png)。Windows Debug 与 Windows、Android 主题主机测试均报 `FlarkEditor has no parsed document in source mode`。调用点为 `live_document_editor.dart` 第 357 行，在源码模式判断之前访问了 `engine.document.rowAt`。

源码模式下保留剪切、复制、粘贴、全选与取消，依据实际可用性显示禁用状态。需要解析文档的操作及高亮判断不要访问不存在的投影。正常编辑与自动回退两条路径都要复验。

## Windows 窄窗应能用鼠标到达子菜单

390 × 800 主机窗口靠下右键，鼠标悬停「插入」。[此时子菜单在上方](menu-v1-hovera.png)。从「插入」中心朝「引用 HTML」中心直线移动，每次约 4 个逻辑像素。途经「段落」和剪贴板按钮时菜单切换、[目标在到达前消失](menu-v1-hoverb.png)。宽窗对照能够打开选择器。

请调整 `editor_context_menu.dart` 的悬停切换与上下排布逻辑，让用户无需绕路即可点到目标。保留点击展开、左右避让和窄窗可滚动。复验必须包含连续指针移动，也检查反方向展开。

## Android 长按后应能看见正在编辑的文字

在 390 × 800 的长文中长按[接近下沿的「确认选座」](menu-v1-toucha.png)。[底部面板完全挡住了选区](menu-v1-touchb.png)。中文主机对照中选区中心约在 y=648，菜单内容自 y=510 开始。原样测试中的选区中心为 591，面板内容从 472 开始。

参考原型 `editor-menu.js` 中选区与面板的避让。弹出时让当前词或选区的操作端留在面板上方，避免更改选区、原文和撤销历史。下滑或取消后能继续阅读。附图为同一 Home 的中文主机 Widget 对照，使用项目浅色主题及本机字体，不代表设备实测。窄窗连续鼠标图片也来自该主机对照。

## 可用命令与快捷键应有实际效果

- Windows 选中 `Alpha` 打开菜单，点击加粗能得到 `**Alpha**`，撤销正常。相同起点按提示的 Ctrl+B 没有效果。[正式窗口](menu-v1-ctrl.png)中选中 `Alph` 也复现。先按 Esc 退出菜单，再按 Ctrl+B 立即生效。请按原型接入菜单提示的现有快捷键，保证只执行一次，并沿用禁用和选区规则。
- 正文、代码围栏、正文组成的文档，Ctrl+A 全选，在代码中右键。[「代码块语言」可点](menu-v1-language.png)，点后[菜单消失，语言编辑未打开](menu-v1-languageresult.png)。检查 Flark 的 `_secondaryMenu` 分派和 `_updateHeader` 对当前选区的要求。跨块操作无效时不应提供可点的空操作，保留正常块内改语言和 HTML 围栏预览。

## 已通过与复验方法

Windows x64 正式 `lib/main.dart` Debug 复用连接，热重载后热重启。Dart 驱动文件树进入隔离样稿。深色正文中的[右键菜单](menu-v1-menu.png)为白底，打开[插入子菜单](menu-v1-insert.png)及[跨目录选择器](menu-v1-picker.png)时原生页面让出绘制和输入。取消返回后原文、选区、修订和磁盘哈希保持，仍为同一 WebView2 宿主，可以继续[加票至 114 元](menu-v1-plus.png)。菜单等部分截图仅记录 Flutter 层，网页运行和原生可见性另由实际窗口核对。

- Windows 主机 26 份正式测试与 18 份上轮独立脚本合跑，469 项通过、1 项符号链接权限跳过、0 失败。原布局对照 6 项通过。差异及 8 份 Dart 文件格式检查通过，分析无错误和警告，9 条提示。
- 将 [menu_interaction_test.dart](menu_interaction_test.dart) 与 [insert_entry_audit_test.dart](insert_entry_audit_test.dart) 原样放入实现检出的 `app/build/offline-review/`，在 `app/` 执行 `flutter test --no-pub --reporter expanded build/offline-review/menu_interaction_test.dart`。这 11 项单独计数，连续两轮均为 2 项通过、9 项失败。点击加粗和宽窗连续鼠标移入是通过的两项对照。
- 只做主机及 Dart 驱动的 Windows Debug。未构建 Android，未运行设备或模拟器，未实测系统手势、软键盘、物理键鼠、系统输入法和读屏。保留调试连接。无障碍树日志和整应用退出异常仍待核实。

Dot 只在 GitHub `dot/md-inline-html` 上从本次提交继续处理这五类问题，补充正式回归，复跑独立脚本。回报完整 SHA、父提交、测试结果、实窗步骤与截图、未验证项。不合入设计分支。第 8 节等待明确放行。
