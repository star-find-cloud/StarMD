# Markdown 编辑器正式入口联合复验

**本轮功能验收通过。** GitHub `dot/md-inline-html` 的 `e130953b38d56d503eeea4c7728f9fbea99a6b64` 已解决[首次退回的三项问题](JOINT_REVIEW.md)。[八项工作](../MD_EDITOR_HANDOFF.md)及自动保存补充项到此结束。Dot 保留当前实现提交，停止本轮开发。没有合入主线、打包或发布。

复验日期为 2026-12-19。直接父提交为 `5ee49478af55dcf489fbe5a6d89010b01b40a806`，菜单验收基线为 `6348336dd85da9b2ad0cfeb145ee046ac55be58e`，复验依据为设计提交 `347bb16498bc9e30b5b429207b2a3d9fe420883b`。本次从 GitHub 拉取并独立检出，差异共五个文件。正式产品仅为引用卡片入口指定了所在主题的次前景色，其余为测试、驱动和说明。为保留常驻调试窗口，另用同一提交的隔离副本运行联合脚本，核对了应用、测试、驱动、Windows、依赖清单及第三方目录共 623 个文件的 Git 对象哈希。

## 深色卡片能看清「更多」，页面配色和操作状态保持

在正式 `lib/main.dart` 的 Windows x64 Debug 窗口用 Dart 驱动操作。先后检查[待核对](joint-v2-pending.png)、[已核对](joint-v2-checked.png)和[运行中](joint-v2-running.png)三个状态。两轮联合实窗各阶段的图标对比度均为浅色 7.17∶1、深色 9.13∶1。另取未缩放的原生窗口像素核对，深色底为 `#21242A`，图标由 `#171717` 变为 `#C4C6D0`，原先为 1.15∶1。浅色底为 `#F5F5F5`，图标为 `#525252`。

本地彩色页面加至 3 张 114 元，打开[白底更换与移除菜单](joint-v2-menu.png)，按 Esc [返回仍为 114 元](joint-v2-returned.png)。同一个 WebView2 窗口可继续[加至 4 张 152 元](joint-v2-four.png)，[切回浅色](joint-v2-light.png)保持票数与作者配色，文档修订号及已保存状态不变。固定选座样稿自身声明的灰度滤镜也保留。运行、返回、加票、浅色四图来自目标原生窗口，其余为 Flutter 图层。图像均为隔离测试项目。

## 文件树重开和保存结果

检查驱动的文件树操作，滚动和布局后按键重新找到当前行，确认处于当前路由、仍挂载、有布局且命中后点击，已展开的目录不再折叠。用两份新建项目连续运行，均走到重建应用、从文件树重开、比对原文和重新确认，均有完整通过标记，无失败行。

两份 `requirements/flow.md` 均为 73 字节，保留 UTF-8 BOM、CRLF、`![[../prototype/seat.html]]` 和前后正文。SHA-256 均为 `8544B1C8F4EE01D0367D0B7E61CF120BDE20554592C504AD91C7543EF1234BCC`，与首次记录一致。另在常驻正式入口重启后[从项目树重开上次的文档](joint-v2-reopen.png)，修订为 0，文档未变脏，网页等待再次核对。

联合流程也覆盖空白 Markdown 第一行代码块前后输入与撤销、仅移动光标不改文档、连续两次自动保存静默和手动保存确认、JS 源码染色与反查、同名跨目录选择与取消、确认前不执行、本地脚本交互、宽窄窗口及展开返回、菜单和查找、重复引用隔离、缺失重选、移除、撤销重做及离开释放。授权、外部请求拦截、保存失败、冲突及备份异常由主机用例覆盖，未访问真实外站。

## 联合脚本能区分完成和中断

原样执行[独立检查脚本](joint_launcher_check.ps1)，并增加三个对照。以下结果均符合预期。

| 报告和工具状态 | 启动脚本退出码 |
| --- | --- |
| 明确失败、未完成、缺失 | 各 1 |
| 完整通过，工具成功 | 0 |
| 工具失败 | 1 |
| 通过后又写入失败、通过标记被截断 | 各 1 |
| 完整通过，工具返回 2 | 2 |

最初的隔离目录遇到 Windows 调试文件写入权限问题。另一次将临时项目放在 Git 仓库中，私有备份保护拒绝保存，Flutter 命令返回 0，启动脚本正确返回 1。保留原保护，改在仓库外可写目录运行下述两轮。上述中断未计为通过。

## 复跑与未决事项

从实现检出根目录运行以下命令。设计检出需含固定选座样稿的 Git 历史。为两轮分别运行第二条命令，脚本每次创建一个独立临时项目。主机测试与原生构建顺序执行，避免占用同一个 DLL。

```powershell
pwsh -NoProfile -File <设计检出>/prototype/acceptance/joint_launcher_check.ps1 -Launcher app/tool/html_preview/run_joint_windows_debug.ps1
pwsh -NoProfile -File app/tool/html_preview/run_joint_windows_debug.ps1 -DesignRepository <设计检出>
```

- 按实现分支 `OFFLINE_HTML_JOINT_REVIEW.md` 的文件清单，在 Windows 主机用 `flutter test --no-pub --concurrency=3 --reporter expanded` 运行 32 份正式测试与 24 份核对哈希的独立脚本。581 项通过，1 项因符号链接权限跳过，0 失败。其中卡片与菜单另跑 48 项全部通过，不重复计数。布局探针 6 项通过。Dart 格式、PowerShell 语法、Git 差异检查通过，Dart 分析无错误和警告，7 条 SDK 弃用提示。
- 另在 `app/` 以 `flutter run -d windows --debug --no-pub --target lib/main.dart` 保持正式调试连接。使用 Dart 驱动窗口核对以上界面和交互。
- 两次联合运行均写出 `PASS WINDOWS JOINT EDITOR FLOW`，Flutter 命令和启动脚本均返回 0。独立 Dart 进程记录到两次测试应用关窗时均退出 `0xE0464645`。两份日志分别出现 280 和 275 条 `Failed to update ui::AXTree`。这两项在首次提验中也已复现，根因和读屏影响未定，仍需单独跟踪。本次通过仅覆盖约定的功能验收。
- Android 仅有主机主题、长按、布局与返回检查。未做 Android 构建、模拟器、真机、真实 WebView、系统转向和触控验证。Windows 未用物理键鼠、系统输入法或读屏实测。未在合并后的主线上验证。
