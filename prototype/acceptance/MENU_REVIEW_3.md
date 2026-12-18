# 右键和长按菜单第二次整改复验通过

**菜单验收通过。放行 [Markdown 编辑器正式入口联合回归](../MD_EDITOR_HANDOFF.md#8-正式入口联合回归)。** 本结论仅覆盖本次菜单交付，最终联合验收待开始。

已从 GitHub `dot/md-inline-html` 拉取并独立检出 `6348336dd85da9b2ad0cfeb145ee046ac55be58e`。直接父提交 `daafa076b0aed0815bf3716635c3e5764ee717ef`，上次放行的展示适配基线为 `ab20f2e04fd2378eb4d205069cd47f2588f46994`。依据设计提交 `8fdeecc7133da7a1c490329a05d7e1db22837a77` 的[整改记录](MENU_REVIEW_2.md)复验。

## 四项整改

| 检查 | 独立复验结果 |
| --- | --- |
| 源码模式粘贴和复制 | 九层引用触发源码回退，文末粘贴 `a\r\nb` 后[选中末字](menu-v3-crlf.png)。Windows 实窗的编辑命令将文长从 19 改为 22，复制结果为 `b`，撤销、重做、再撤销分别为 19、22、19。主机中通过真实菜单和模拟剪贴板检查 LF、CRLF，另测单 CR 及 CRLF 混合中文和表情，复制末字「票」及撤销重做通过。实窗没有改写系统剪贴板。 |
| 长按时选区可见 | 390 × 800 Android 主题主机中文样稿中，[选区下沿在 450，面板含把手的上缘在 462](menu-v3-touchb.png)，留有 12 个逻辑像素。[取消后](menu-v3-touchc.png)恢复到原纵坐标 648.2，选区和原文保持。独立脚本的中段和末词也均为 412 与 424。 |
| 窄窗悬停 | Windows 正式深色窄窗约 381 个逻辑像素。下方右键后指针从「插入」上移，[停在段落切换成功](menu-v3-darkhover.png)。上方右键后反向移动，[停在插入显示引用 HTML](menu-v3-darklower.png)。中文主机对照从[插入](menu-v3-hovera.png)切到[段落](menu-v3-hoverb.png)。直接穿过相邻组到达原子菜单仍通过。 |
| 列表标题恢复正文 | Windows 正式窗口把 `- First` 设为 `- # First`，再次打开菜单[正文可用](menu-v3-before.png)。点击后[仍有三个列表项](menu-v3-back.png)。Ctrl+Z 恢复标题，Ctrl+Shift+Z 重做后只移除标题标记，后两项保持原样。 |

## 正文中的网页

从项目树进入连续三行 Before、HTML 引用、After。核对依赖并仅运行一次，[在实际网页加到三张票](menu-v3-ticket.png)。右键 After 进入[段落菜单](menu-v3-page.png)，混合段落仍禁用不安全转换。Esc 后[保留三张](menu-v3-kept.png)，继续操作[减为两张](menu-v3-minus.png)。前后核对为同一 WebView2 宿主和渲染窗口，正文偏移 28，修订号 0，文档未变脏。

售票画面为目标窗口原生截图。Windows 其余菜单及文本为 Flutter 层，底部面板及中文悬停对照为主机 Widget 截图。售票台样稿自带灰度滤镜。

## 核查范围

- Windows 主机使用 26 份正式测试和 20 份已核对哈希的独立脚本，**499 项通过、1 项因 Windows 符号链接权限跳过、0 失败**。布局探针 6 项通过。单独串行复跑两轮菜单脚本 19 项全过，已计入上述主机回归。中文画面和附加换行对照另各 2 项通过。
- 按[上轮复跑说明](MENU_REVIEW_2.md)将三份脚本放到 `app/build/offline-review/`，在 `app/` 执行 `flutter test --no-pub --concurrency=1 --reporter expanded build/offline-review/menu_interaction_test.dart build/offline-review/menu_followup_test.dart`。
- 4 个变更文件差异及格式检查通过，静态分析无错误和警告，6 条提示。本轮与本机主线新增提交没有同文件改动。从共同基线起两边交集为 `app/pubspec.yaml`，主线改版本号，协作分支声明解析依赖。只核对差异，未合并。
- 复用正式 `lib/main.dart` 的 Windows x64 Debug 连接，热重载后核对 3 个产品 Dart 文件的运行时脚本，Dart 驱动隔离项目。首次紧接截屏注入撤销时调试器解析 Eval 栈帧触发断言，随后单独重走菜单、撤销和重做，逐步核对文字、修订及保存状态通过。调试连接保留，既有无障碍日志与整应用退出码 `0xE0464645` 未在本轮判定。
- 未构建或运行 Android，未使用模拟器、真机。未验证实际系统手势、软键盘、Android WebView、物理键鼠、系统输入法和读屏。

Dot 只从本次通过的完整 SHA 继续第 8 节，提交正式入口联合回归与交接记录，按完整 SHA 重新提验。保留两条协作分支的分工，未授权合入主线或发布。
