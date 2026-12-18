# 本地 HTML 离线运行与文件查看界面 · 复验退回

**当前仍在节点 3。** 已从 GitHub 拉取并核对两笔提交，顺序为 `da6e5fb1ddfbf7bf702409bcf3a73e31e93380db` → 功能整改 `ebc617a7a11280561d718850f3b961b3b47f058c` → 正式界面 `a2c2bef3acc110d441bb34c79ec1558cc1855709`。在最后一笔上继续修复。用户已批准设计 `498e09e7b7cc169b9e9f66adcc5d6e39ff218cef`，保留本轮已验证行为。正文原位渲染等本会话明确放行。

## 最优先修复的版本不一致

**窄屏先看到 A，单次确认后运行了 B。** Windows Debug 通过 Dart 调整主窗口至约 617 逻辑像素宽。文件树打开只含静态标题 A 的 HTML，保持[只读源码](win-run-narrow-source.png)显示。此时外部将同一路径的标题换成 B，依赖均为空。首次点「本地依赖」→「离线运行」→[仅运行这一次](win-run-narrow-confirm.png)，没有变更提示，[实际渲染标题 B](win-run-narrow-result.png)。返回后背后的源码仍是 A。独立 390 宽 Widget 用例同时核对了源码组件与实际传给运行页的 approvedBytes，结果一致复现。

检查 `app/lib/ui/workspace_resource_page.dart` 的 `_source`、`_inspect`、`_stillMatches`。窄屏第一次打开依赖时才检查磁盘，检查得到的 B 与之后的 B 相同，漏掉了用户看到的 A。确保用户核对的源码、依赖和运行入口来自一致的版本。出现差异时应让用户看到更新再确认，或按核对的版本执行。一起覆盖窄窗转宽窗、确认期间变更及未变化的对照页。不要扩大项目授权。

## 修复反查和源码阅读

- **刷新引用后依赖仍旧。** 从 common.js 找到「检查/刷新.html」，先看依赖再回列表。外部把页面中的 old.css 改为 new.css，保留脚本引用。点刷新并重新打开，Windows [详情仍显示 old.css](win-run-stale.png)，同一面板点「查看源码」却[立即显示 new.css](win-run-fresh.png)。`_lookup(fresh: true)` 更新了命中列表，`_inspections` 却沿用上次结果。同步更新详情，保留应有的滚动位置。
- **目录改名后持续误报检查不完整。** 将仅含命中页及样式的 demo 改名为 updated，连续刷新两次，结果包含新路径但 unreadableDirectories 仍含已不存在的 demo。检查 `workspace_browser.dart` 的 refreshIndex 对旧目录列表的遍历。被父目录确认移除的项目应退出索引，真正无权读取的目录仍要反馈。
- **关闭详情后再点「查找引用」仍在旧详情。** [正常结果](win-run-users.png) → 进入页面 → 右上角关闭 → 再点查找，Windows [直接显示上次依赖](win-run-detail.png)。重新查找应从结果列表开始。对照 [已批准样稿](../inline-html/references.html)，为完整结果恢复数量，为源码提供只读标识。同一脚本应标「当前脚本」，去掉点了无操作的箭头和点击语义。核对原型中「重新查找」在无命中和不完整结果中的可发现性。
- **页尾重复行号。** `x;\n` 重复 2001 次。第一页刚好容纳 2000 行，底部额外标出空白的第 2001 行，下一页又从 2001 开始。修正中间页结尾的换行计数，保留真实空行和复制原文。

## 压缩源码分页

`app/lib/ui/workspace_resource_source.dart` 的 `_split` 在构建源码视图时同步执行。每页对整个前缀 lastIndexOf 换行符。单行的压缩文件反复从当前位置扫回开头。请限制查找范围或采用单次扫描，不要改为拒绝大文件。继续保留跨页高亮状态、代理对与 CRLF 边界。

下表是本机的单轮主机测量。直接从该提交提取 _pageUnits 和 _split 原样放在临时 Dart 类中。预热 32 KiB，再分别生成每 80 字符换行和完全不换行的等长 ASCII。计时仅含分页，不含文件读取、高亮和渲染。

| 原文大小 | 每 80 字符换行 | 不换行 |
| --- | ---: | ---: |
| 1 MiB | 0.86 ms | 178 ms |
| 2 MiB | 2.12 ms | 715 ms |
| 4 MiB | 4.13 ms | 2,922 ms |
| 8 MiB | 7.87 ms | 11,872 ms |

下次提供同规模前后对照，并测实际文件首次打开和翻页。此数据不能代表整个应用或 Android 的耗时。

## 已核实的功能

- 从正式 `lib/main.dart` 使用隔离项目，启动 Windows x64 Debug 并保持连接。取消确认后不运行。正常创建 WebView2，未干预其显示状态。[初始 C4、C5 共 76 元](win-run-first.png)，[选 C6 为 114 元](win-run-plus.png)，取消回 76 元。重选、确认、返回改选后仍为 114 元。退出运行页后窗口树仅留 Flutter 视图，[再次确认重开为 76 元](win-run-reopen.png)。
- **灰度来自示例。** [原 HTML](../inline-html/原型/选座.html) 的 header img 指定了 `filter:grayscale(1)`，选中座位和按钮使用 `--sea:#111`。[原 SVG](../inline-html/原型/山海之间.svg) 为彩色。仅在隔离工作区创建同目录副本，去掉灰度滤镜并把 --sea 换为 #115766，保留原脚本和图片。同一正式入口[显示彩色并正确更新总价](win-run-color.png)。应用界面保持黑白灰，HTML 原型尊重自己的样式。原始 HTML、JS、SVG、Markdown 文件 SHA-256 与设计样本一致。
- 缺整个脚本目录时[报文件缺失](win-run-missing.png)，[内嵌 SVG 正常显示](win-run-embedded.png)且不再误报外部依赖。跨目录样式和背景图加载正常。向保留地址 sample.invalid 发出的动态请求在页内触发 connect-src 阻断，[应用也有提示](win-run-request.png)。宽窗在确认期间把页面声明从 a.js 换为 b.js，[未启动且刷新源码及清单](win-run-stopped.png)。该项仍有上述窄屏例外。
- 未访问真实外站，未做网络抓包、原生内存释放或整应用退出异常归因。入口字节和静态清单核对不代表锁定同路径下每个脚本的内容。未做 Android 构建、设备、模拟器或读屏测试。窄窗仅标为 Windows 验证。

## 下次提验

功能提交先跑离线会话、资源界面和[原离线补测](offline_html_audit_test.dart)，20 项通过。最终提交首轮主机 75 通过、1 项 Windows 符号链接权限跳过、4 项失败。旧脚本依赖已移除的 Markdown 标题键、旧查找入口及直接可见的窄屏依赖。更新 [引用验收脚本](workspace_references_audit_test.dart) 和[异常隔离脚本](reference_resilience_test.dart)的控件定位及进入步骤后保留原业务断言，最终完整回归 79 通过、1 项跳过。覆盖实现分支 OFFLINE_HTML_HANDOFF.md 的十个文件，加 resource_code_test.dart 和这三份独立脚本。

新增[版本、反查和分页补测](resource_refresh_audit_test.dart)单独执行。未变更页面对照通过，其余 6 项失败。复制设计分支的四个验收脚本到实现分支的 `app/build/offline-review/`，从 `app/` 运行下列命令，不合入设计分支。

```powershell
flutter test --no-pub --concurrency=2 --reporter expanded build/offline-review/resource_refresh_audit_test.dart
```

两笔提交共 14 个改动 Dart 文件静态分析无错误或警告，6 条 Material 弃用提示。git diff --check 通过。当前 Windows 工具链格式检查仅 `app/lib/l10n/strings.dart` 新增的英文 offlineHtmlDependenciesChanged 换行不符，已对比父版本，请一并格式化。修正后回报完整提交号、结果、正式入口复现及未验项，等待复验。
