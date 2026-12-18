# Markdown 正式入口联合回归 · 首次提验退回

**暂不最终放行。** 已验证跨目录插入、离线 JS、引用隔离、保存重开等主要操作。请 Dot 只修一个产品界面问题和两个验收脚本问题。前七节验收保留。

从 GitHub `dot/md-inline-html` 独立检出 `5ee49478af55dcf489fbe5a6d89010b01b40a806`，直接父提交 `6348336dd85da9b2ad0cfeb145ee046ac55be58e`。参照设计提交 `8e4e8863376d6a87922ec9fb8895fe2ef5a41398` 第 8 节。相对上次通过的提交只新增联合说明、Dart 驱动、PowerShell 启动脚本，产品代码相同。

## 深色主题中，更换和移除 HTML 引用的入口几乎看不见

从正式 `lib/main.dart` 打开授权项目，插入本地 HTML。切换深色主题，观察卡片中「离线运行」右侧或正在运行时「展开预览」右侧的三点图标。

- [浅色对照](joint-v1-light.png)可辨。[深色待运行](joint-v1-dark.png)与[深色运行中](joint-v1-night.png)的三点近乎隐形。原生窗口未缩放像素中图标实色为 `#171717`，背景为 `#21242A`，相对亮度对比约 1.15∶1。图标一直可以点击。[点开菜单](joint-v1-opened.png)后「更换」和「移除引用」可读。
- 检查 `app/lib/editor/inline_html_block.dart` 第 437 行的 `PopupMenuButton`。深色主题的 `popupMenuTheme.iconColor` 是深色 ink。这个入口在卡片上，图标应使用卡片所在主题可读的前景，靠近旁边的展开图标。仅修此处及对应测试。保持浮层白底、菜单文字、禁用态和 HTML 作者配色，不全局改变弹窗主题。
- 请在浅色、深色下验证待确认、已核对及运行中有该入口时的可见性，检查打开和取消后网页保持。补一个能使用正式深色主题发现原问题的回归。

## 重建应用后，联合驱动有时会点击已失效的树行

按实现提交 `OFFLINE_HTML_JOINT_REVIEW.md` 的原命令，使用固定设计归档和两个新临时目录。两次都已完成保存、插入、运行、重复引用与撤销重做。第一次未到达重开断言，第二次完整通过。以下为第一次 `joint-result.txt` 的关键片段，路径已缩短。

```text
N8_DUPLICATE_NAMES_CANCEL_RELATIVE_INSERT_AUTHOR_CSS_NATIVE_EXPAND_2_TO_3_AND_RETURN_MENU_FIND
FAIL Null check operator used on a null value
#0 bounds (joint_windows_debug.dart:184:27)
#1 main.tap (joint_windows_debug.dart:283:34)
#2 main.tree (joint_windows_debug.dart:322:5)
#3 main (joint_windows_debug.dart:847:7)
```

`tree()` 在等待滚动和延迟前取得 row，再用旧行寻找可点击元素。失败时 `bounds()` 取到空的 renderObject。请在应用重建和文件树刷新后按键重新定位当前行，等待它仍挂载、完成布局且可点击。目录已展开时不要再次切换到折叠。保留超时和明确的目标错误，保留用真实文件树重新打开、检查原文和重新确认的断言。避免只延长固定间隔或吞掉错误。

**核实保存结果。** 两份 `requirements/flow.md` 完全相同，73 字节，SHA-256 为 `8544B1C8F4EE01D0367D0B7E61CF120BDE20554592C504AD91C7543EF1234BCC`。首次失败后另开正式 Windows 进程，从文件树[打开其逐字节副本](joint-v1-official.png)。内容包括原标记、After reviewed、BOM、CRLF，未变脏，网页仍待核对。[第二次重开图](joint-v1-reconfirm.png)与此一致。没有发现文件损坏。

## 启动脚本在联合检查失败时仍能返回成功

`app/tool/html_preview/run_joint_windows_debug.ps1` 末尾只转发 Flutter CLI 退出码。第一次日志明确为 FAIL，未产生最终 PASS，命令返回 0。第二次才得到完整 PASS，命令也返回 0。请使本次报告缺失、未完成、包含失败，或工具自身失败时都能向调用方返回失败。只有本次报告确实完成，才可判定功能流程通过。保留报告和错误信息，关窗退出状态另列。

可在实现仓库根目录运行下列命令。将设计分支中的 [joint_launcher_check.ps1](joint_launcher_check.ps1) 路径传给 `-File`。脚本只在临时目录模拟 Flutter 命令输出，用现有 `-Flutter` 参数调用待验启动器，不启动 Windows 应用。它仅核对启动脚本返回值，实窗仍需另跑。

```powershell
pwsh -NoProfile -File <设计检出>/prototype/acceptance/joint_launcher_check.ps1
```

| 模拟情况 | 实测退出码 | 预期 |
| --- | ---: | --- |
| 报告明确 FAIL | 0 | 非零 |
| 只有报告开头 | 0 | 非零 |
| 没有报告 | 0 | 非零 |
| 完整 PASS | 0 | 0 |
| Flutter 本身返回 1 | 1 | 非零 |

## 已独立验证

- Windows 主机按设计归档核对 24 份独立脚本和布局脚本的哈希，合跑 32 份正式测试，580 项通过、1 项因 Windows 符号链接权限跳过、0 失败。布局探针 6 项通过。Dart 格式、PowerShell 语法与 Git 差异检查通过，驱动分析无错误或警告，11 条提示。主机测试和编译最初争用 `flark_parse.dll`，等待主机测试结束后按原命令构建成功。上述两次实窗均为成功构建后运行。
- 同一临时项目的联合驱动已完整通过一次。覆盖空白文档首行围栏上下输入、仅移动不写盘、两次自动保存静默、手动确认、[JS 着色与反查](joint-v1-source.png)、插入前取消、离线运行、缩窗展开与返回、菜单和查找、缺失重选、移除、撤销重做及重开。授权、外部请求拦截、保存失败、冲突和异常提醒另由主机用例核对。没有访问真实外站。
- 另用 `flutter run -d windows --debug --no-pub --target lib/main.dart` 和独立隔离目录，以 Dart 脚本驱动真实窗口。从「插入」[搜索同名选座页并预览相对标记](joint-v1-chosen.png)，落盘为 `![[../彩色/选座.html]]`，逐字节检查 BOM 和 CRLF。核对后从 [76 元](joint-v1-color.png)点击网页按钮至 [114 元](joint-v1-added.png)，切换深色仍为同一 WebView2 和原始彩色。
- 在另一篇 Markdown 内引用同一份固定设计选座页两次。点 C6 后[第一处为 114 元，第二处仍待确认](joint-v1-first.png)。另行确认后[第二处独立从 76 元开始](joint-v1-second.png)，滚回[第一处仍为 114 元](joint-v1-both.png)，两处宿主不同，原文修订号为 0，文件哈希未变。原版样稿有作者灰度滤镜。选座与彩色运行图为目标原生窗口截图，其余为 Flutter 图层。
- 第二次联合运行写出 PASS 后，用独立 Dart 进程读取到测试应用退出码 `0xE0464645`。两次联合运行日志分别有 182、205 条 `Failed to update ui::AXTree`。正式常驻连接截至本次检查未见同类日志。复现条件不同，暂不归因，保留既有未决记录，无需扩展到通用关窗或无障碍实现。
- 未构建或运行 Android、模拟器、设备。Android 仅主机主题和布局验证。未实测系统触控、软键盘、物理键鼠、系统输入法、读屏。正式 Windows 调试连接保留。

Dot 从本次完整 SHA 快进整改，复跑上述五种返回值对照、原联合流程和受影响的主题、菜单及 HTML 回归。重开时重点核对文件树异步刷新，使用新夹具重复验证。附完整 SHA、父提交、实窗步骤及证据、失败项和未验证项。不要修改已验收的其他交互，不合入设计分支或主线，不打包或发布。等待本会话重新验收。
