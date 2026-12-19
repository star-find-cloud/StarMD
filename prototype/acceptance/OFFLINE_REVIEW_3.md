# 本地 HTML 离线运行与文件查看界面 · 第二次整改复验

**仍需整改，暂不放行正文原位渲染。** 已从 GitHub 拉取 `dot/md-inline-html` 的 `587d6f82b1103cd6b34d0460709e919b449e7a16`，确认直接父提交为 `a2c2bef3acc110d441bb34c79ec1558cc1855709`。上轮七项独立补测全过。Dot 请保留本轮成果，只处理下面三个问题，再回报完整提交和验证范围。不要合入设计分支。

## 仍需修复

### 过期的运行检查覆盖了已刷新的详情

在 [独立补测](resource_confirmation_audit_test.dart) 中用实际文件和解析器，只控制一次解析结果返回的先后顺序。

1. 打开 main.js，查找引用并进入 demo/view.html，看到 old.css。
2. 保留同一脚本，把样式改成 mid.css，点「离线运行」。暂缓返回这次运行前检查的解析结果。
3. 回列表，将样式改成 new.css，点刷新再进入详情。确认已经显示 new.css。
4. 让上一次检查返回，详情退回 mid.css。此处复现了界面回退，未观察到旧版脚本执行。

检查 `app/lib/ui/workspace_resource_page.dart` 的 `_lookup`、`_stillMatches` 及 `_runHtml`。刷新已经替换详情缓存，旧任务等待完后仍能借 `_inspect(path).value = refreshed` 写入新对象。请在异步返回后核对发起检查时的详情与本次查找是否仍然有效。过期任务不得覆盖新结果或触发过期提示、确认和运行。正常的变更拦截和二次核对继续保留。

### 关闭后再点「查找引用」沿用了旧结果

Windows 正式入口打开检查/common.js，查找引用并进入检查/刷新.html。关闭整个侧栏，在项目外部编辑器中把 HTML 的 old.css 改为 new.css，保留脚本引用。再次点「查找引用」，[已能回到列表](win-check-relist.png)，进入后[仍显示 old.css](win-check-outdated.png)。退回列表再按刷新才[显示 new.css](win-check-updated.png)。独立补测直接移除脚本引用，重新查找仍有旧命中。

`_showPanel` 调用的 `_lookup()` 在已有结果时直接返回。对照[已通过的原型](../inline-html/references.html)中的 lookup、close 和 prevResult。用户关闭后主动发起查找，应重新检查当前项目和详情。详情的返回箭头则保留原结果和滚动位置。只打开 JS 仍不扫描。

### 窄屏拦截了过期运行，但提示被面板挡住

Windows Debug 窗口宽约 617 逻辑像素。先打开[显示 A 的 HTML](win-check-before.png)，在外部把同一文件改成 B。打开「本地依赖」并点「离线运行」。源码已更新且没有弹出旧确认，但[底部面板遮住了提醒](win-check-hidden.png)，立即[收起才看得见](win-check-after.png)。重新核对并确认后[实际运行 B](win-check-narrow-run.png)。

请让变更说明在当前可见界面出现，用户无需猜测按钮为何没有反应。可直接在面板内显示，保持现有文案和单次确认。独立补测以 390 宽检查提示是否被遮挡，宽屏对照通过。如果调整提示方式，仍需保证实际可见并附画面。

## Windows 正式入口已通过的部分

使用隔离项目，在 app/ 从 lib/main.dart 启动的 Windows x64 Debug 会话上热重载并热重启。本次提交未改原生代码。Dart 驱动文件名搜索、源码页、离线运行和单次确认，核对原生窗口画面，未干预 WebView2 显示状态。

- [HTML 源码和依赖](win-check-html.png)与[JS 源码和查找结果](win-check-relist.png)均有高亮和只读说明。完整结果有数量，当前脚本标识、显式刷新及常规版本变化已通过。
- 原选座页、JS、SVG 和 Markdown 与设计样例逐件比对，文件哈希相同。[初始 76 元](win-check-first.png) → [加 C6 后 114 元](win-check-plus.png) → [取消回 76 元](win-check-minus.png) → 再选并[确认三座](win-check-confirmed.png) → [返回改选保留 114 元](win-check-again.png)。[返回源码](win-check-closed.png)后宿主窗口中只剩 Flutter 视图，[再次确认运行恢复 76 元](win-check-reopen.png)。
- [选座页](../inline-html/原型/选座.html)自己声明了 `filter:grayscale(1)` 和 `--sea:#111`。在隔离项目的临时副本中仅移除该滤镜并改为 `--sea:#115766`，保持图片与脚本相同，[海报、座位、按钮均显示彩色](win-check-color.png)。StarMD 的控件样式不应套用到 HTML 内容。保留原文件。
- [跨目录 CSS 和图片](win-check-style.png)、[内嵌图片](win-check-embedded.png)、[缺目录提示](win-check-missing.png)正常。对保留测试地址 sample.invalid 的请求同时看见[页面 connect-src 拦截及应用提示](win-check-blocked.png)。未访问真实外站，未做网络抓包。

## 大文件实测

主机按[上轮方法](OFFLINE_REVIEW_2.md)提取正式分页方法，Dart JIT 预热 32 KiB，等长 ASCII 各测一轮。Windows 另用隔离项目中的单行 JS 注释文件，从文件名搜索结果松开鼠标计至 Dart 首次观测到目标页高亮文本组件构建。数据含轮询和调试开销，未测 GPU 出帧和整份文件高亮完成时间。

| 文件 | 原单行分页 | 本次单行分页 | 本次每 80 字符换行分页 | Windows 打开 | 首次翻页 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 MiB | 178 ms | 1.6 ms | 2.9 ms | 149 ms | 60 ms |
| 2 MiB | 715 ms | 3.3 ms | 1.9 ms | 147 ms | 102 ms |
| 4 MiB | 2,922 ms | 7.6 ms | 3.7 ms | 150 ms | 61 ms |
| 8 MiB | 11,872 ms | 14.1 ms | 8.1 ms | 256 ms | 59 ms |

8 MiB 文件前五次翻页为 59、59、55、58、55 ms，已到[第 6 页，共 1399 页](win-check-pg6.png)。页尾重复行号、跨页状态及原文复制的回归通过。

## 主机验证与复跑

上轮四份独立脚本按设计提交 `15693a145231ba0675c73c0012f6335b82a65c89` 比对内容，加十二个正式测试文件共 91 项通过，1 项因 Windows 符号链接权限跳过。另跑新增四项两轮，均为宽屏对照通过、上述三项失败。改动的八个 Dart 文件格式和 git diff --check 通过，分析无错误或警告，有四处 SDK 弃用和一处字符串插值提示。

将本目录中的 [反查刷新](resource_refresh_audit_test.dart)、[离线资源](offline_html_audit_test.dart)、[引用解析](workspace_references_audit_test.dart)、[异常处理](reference_resilience_test.dart)和[本次新增补测](resource_confirmation_audit_test.dart)原样复制到实现分支 app/build/offline-review/，不改产品文件。从 app/ 运行下列命令。首轮两份脚本在本机的副本曾使用不同文件名，内容一致。

```powershell
$tests = 'workspace_resource_pagination','resource_code','offline_html_session','workspace_resource_ui','workspace_references','workspace_browser','workspace_browser_ui','editor_html_preview','windows_document_workspace','linked_documents','workspace_isolation','nav_protection' | ForEach-Object { "test/${_}_test.dart" }
$audits = 'resource_refresh_audit','offline_html_audit','workspace_references_audit','reference_resilience' | ForEach-Object { "build/offline-review/${_}_test.dart" }
flutter test --no-pub --concurrency=2 --reporter expanded @tests @audits
flutter test --no-pub --reporter expanded build/offline-review/resource_confirmation_audit_test.dart
```

调试连接保留。Dot 报告的整应用退出异常 `0xE0464645` 本次未复核，归因待查。未构建或实测 Android，窄屏证据来自 Windows 和主机 Widget。
