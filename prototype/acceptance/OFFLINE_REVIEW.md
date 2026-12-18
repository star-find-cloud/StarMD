# 本地 HTML 离线运行 · 首次提验退回

> 后续决定：用户已通过设计提交 `498e09e7b7cc169b9e9f66adcc5d6e39ff218cef` 的界面原型验收。以下保留首次提验时的记录。原有暂停 UI 实施的要求已解除，按[最新交接说明](../MD_EDITOR_HANDOFF.md)落实已批准范围。五项功能问题仍须整改和复验。

GitHub `dot/md-inline-html` 实测版本 `da6e5fb1ddfbf7bf702409bcf3a73e31e93380db`，父提交 `d818d03636b314229d982003058c7adf2f395c1f`。已在独立检出核对。**离线运行未通过。Dot 只整改本项，修完重新提验，等待放行。不得进入 Markdown 正文渲染。**

## 用户先审查界面

先在父提交复验脚本反查。文件树按名称筛出两个同名 JS，选中 `原型/scripts/seats.js`，检查源码、展开引用、打开正确的 HTML 依赖页并返回，匹配的两个页面正确。[Windows 实际界面](win-refs-ui-before.png)占用了整个工作区，展开结果会把源码向下推。主机重跑引用与资源界面两个正式测试文件及独立的 `workspace_references_audit_test.dart`、`reference_resilience_test.dart`，33 项通过，1 项受符号链接权限限制跳过。

[双端新样稿](../inline-html/references.html)以虚构的三条结果展示同名页面、不同目录和预加载。反查功能复验通过不代表用户已认可展示方式。用户审查前不改实际的文件树、依赖页、反查入口、确认框或其他项目 UI。以下仅要求修复行为，沿用已有的界面和反馈渠道。

## Dot 需要处理的实际问题

1. **Windows 首次运行和重开均白屏。** 从正式入口点选座页，取消后正常回到清单，重新确认后[只看见标题](win-html-blank.png)。返回、重开和再次正常测试共三次均白屏。Dart 对测试进程窗口取样时，宿主 Static 已显示，非零尺寸 1898 × 940，内部 Chrome_WidgetWin_0、Chrome_WidgetWin_1 和渲染窗口都没有 WS_VISIBLE。最小化恢复也未解决。检查 `windows/runner/offline_html_bridge.cpp` 中创建隐藏宿主、创建控制器、导航完成后才显示宿主的顺序。通过受支持的宿主及控制器接口确保内容真正可见，保留预览准备过程和关闭清理。不要在产品内按 Chromium 私有窗口类名操作。验收要有正常进入后的原生画面和点击结果，不能只看 ready、资源请求或 Flutter 截图。
2. **运行和清单对丢失目录的判断不一致。** `检查/缺目录.html` 声明 `<script src="scripts/missing.js"></script>`，目录不存在。清单报缺失，运行响应却是 403，[界面显示外部或未授权](win-html-missing.png)。同目录缺文件则正确返回 404。检查 `OfflineHtmlSession.respond` 中对路径异常的统一处理。合法但缺失的目录需和文件一样报缺失，越界、隐藏路径、链接和授权规则仍须保留。
3. **内嵌图误报外部依赖。** 一个只有内嵌 SVG 的页面在清单被判为外部，运行页提示已阻止，[实际黑色圆形仍显示](win-html-embedded.png)。检查 `WorkspaceReferences.resolve`、`blockedDependencies` 和运行策略间的区别。只对允许的内嵌图片做一致判定，不放宽脚本或外链限制。
4. **清单过期后用户确认的依赖与实际执行不同。** 先打开引用 a.js 的页面，保持清单打开，在隔离项目把页面声明换成 b.js，两个脚本分别输出不同标题。点确认后[实际运行 B](win-html-changed.png)，[返回仍列出 A](win-html-old-list.png)。检查 `WorkspaceResourcePage` 缓存的 `links` 与运行时重新读盘的时序。页面声明变化时应先更新清单并让用户核对后重新确认，或确保运行所确认的那个版本。覆盖打开清单后和确认期间变更两种情况。不要把旧清单作为新版页面的拦截证据。
5. **动态外部请求被阻断时缺少应用反馈。** 仅在受控测试样本中向保留地址 `https://sample.invalid/test` 发起 fetch。样本自己的策略事件监听器[显示 connect-src 已阻止](win-html-request.png)，应用没有给出相应提示。普通页面不会自行展示这行字。请在保留原有阻断策略的前提下，通过已有渠道反馈实际发生的阻止，避免重复提示和暴露敏感 URL。不得为了显示反馈放通请求或给网页开放宿主权限。

## 对照与验证范围

- 从 `app/` 启动 `flutter run -d windows --debug --no-pub --target lib/main.dart`，用隔离的调试工作区和 Dart 脚本驱动。样本取自设计提交 `cc1da92bf3d93b3eab0296408d4e8dc605574dce`。进入文件名搜索，打开 `原型/选座.html`，查看依赖，点「离线运行」并单次确认。返回后再次运行仍需确认。使用 Win32 窗口取图检查原生内容，避免只截 Flutter 图层。
- **仅供定位的对照实验。** 保持同一二进制和同一份样本，单独用 Dart 在创建浏览器过程中提前显示本次测试的宿主窗口，内部窗口恢复可见。C4、C5 共 76 元，[选中 C6 为 114 元](win-html-control.png)，取消回 76 元，重选、确认、返回改选仍为 114 元。在此对照条件下还看到了相对路径的 CSS、SVG 和 24 MiB 注释后的页面末尾脚本。涉及页面内容的图片、脚本变更和动态请求截图均为该对照条件所取。结束后重新按正常入口启动仍是白屏，故这些不算正式入口通过。
- 返回后测试窗口下只剩 Flutter 视图。选座 HTML、JS、SVG 和 Markdown 的 SHA-256 与设计样本相同。静态外链和越界有提示，主机验证授权失效和关闭后不再返回文件。没有访问真实外站，未做系统级流量跟踪。窗口消失不证明所有进程及内存均已释放。保留 Debug 连接，未核实 Dot 报告的整应用退出异常，也未做原生内存峰值、Android 或读屏验收。
- 运行实现分支 `OFFLINE_HTML_HANDOFF.md` 中列出的十个正式文件，Windows 主机 45 项通过、1 项平台跳过。七个 Dart 文件格式通过，静态分析无错误和警告，三条 Flutter 弃用提示。独立[补测文件](offline_html_audit_test.dart)格式和分析通过，4 项通过，缺目录和内嵌图 2 项失败。复制到实现分支 `app/build/offline-review/`，从 `app/` 运行以下命令，不合入设计分支。

```powershell
flutter test --no-pub --reporter expanded build/offline-review/offline_html_audit_test.dart
```

下次请回报完整 SHA、父提交、改动文件、测试结果和未验项。保留未干预的原生画面和可重复的交互证据。若无法运行 Windows，直接说明，交由本会话独立复验。
