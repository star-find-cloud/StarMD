# HTML 代码块交互预览 · 技术验证交接

2026-12-03，工作区 `E:\starMD`。原始交接清单保留如下。实测结果、证据位置与恢复条件见文末 W37 执行记录。

## 要回答的问题

用户从 Markdown 编辑器中选择一个显式标记为 `html` 的围栏，点「运行预览」，在应用内看到该块当前正文形成的完整网页。页面应能用 CSS Grid 排版，也能响应按钮的 JavaScript 点击事件。关闭后回到原文继续编辑。本次建议用单独的预览页验证；把网页直接嵌进 Flark 行布局可在得到实测结果后另外评估。

候选为社区插件 `flutter_inappwebview`。前期查到的稳定版为 6.1.5，作者列出 Windows WebView2 和 Android WebView 支持，可通过 `InAppWebViewInitialData` 加载内存中的 HTML。Windows 构建涉及 NuGet CLI，运行涉及 WebView2 Runtime。项目已有记录为 Flutter 3.50.1 / Dart 3.14.0。实际解析版本、原生构建兼容性和运行结果由本次实验确认。[插件版本与构建要求](https://pub.dev/packages/flutter_inappwebview/versions/6.1.5) · [Windows 初始化说明](https://inappwebview.dev/docs/webview/in-app-webview/)

## 接手基线

- 先读 [AGENTS.md](AGENTS.md)、[架构](docs/ARCHITECTURE.md)、[单一编辑界面 ADR](docs/adr/0007-single-editor-insert-menu.md)、[原件授权 ADR](docs/adr/0019-linked-markdown-documents.md)，按改动读 Flutter、编辑与保存、本地化等规则。执行 `git status --short --branch`、`git diff --cached --name-only`、`git log -6 --oneline`。
- 已有 `f2125a4` 和 `09c6160` 两项编辑器改动，分别支持右键修改围栏语言、新建代码块后聚焦语言输入。复用菜单命中的围栏、修订和语言信息，覆盖新建、粘贴、修改语言后预览。先核对现有代码再修改。[编辑器入口](app/lib/editor/live_document_editor.dart) · [菜单测试](app/test/editor_menu_test.dart)
- 交接时许可证已暂存，文件适配器和测试等另有未提交改动。只提交本项文件，保留其他工作，禁止 Push。沿用已配置工具链；SDK 升级由开发者决定。
- 仅限 Windows Debug 和主机检查。主入口在 `app/` 执行 `flutter run -d windows --debug --no-pub`，复用可用调试连接；增加原生插件后安排一次 Debug 重建，保护现有草稿，验收后保持连接。禁止模拟器、任何真机、Android 构建、Profile、Release 和其他平台构建。

## 使用 subAgent

**长任务应主动多用 subAgent。** 创建 task list 后，主 Agent 先分派下面三个可并行的工作包。每个 subAgent 回报所查入口、修改文件、复现命令、证据路径和剩余问题；独立工作完成后可复用 subAgent 复核另一项。

| 工作包 | subAgent 的职责 |
| --- | --- |
| 插件与 Windows 宿主 | 核对版本、NuGet、Runtime 和本地缓存，负责依赖及预览组件。说明依赖缺失或初始化失败时能否返回编辑器。 |
| 编辑器接入 | 核对 Flark 块范围，提取当前修订的 HTML 正文，负责菜单、焦点、本地化和相应测试。与宿主约定统一的入口参数。 |
| 独立验收 | 准备合成 Markdown、交互断言和源文件字节比对；核对页面资源边界。验收前可独立写样例和审查实现。 |

主 Agent 负责文件分工、整合、task list 和提交。共享工作区内为每个文件指定一位写入者。Windows 构建、同一桌面窗口的操作、Git 暂存和提交由主 Agent 串行协调。

## 原始交接 Task list 与验收

- [ ] **核对依赖并构建。** 记录 Flutter/Dart、插件锁定版本、NuGet 和 Runtime 探测结果。解析依赖后在 Windows Debug 运行，实际从字符串加载一个页面。缺环境时保留具体错误、恢复条件，继续不依赖 WebView 的工作。
- [ ] **验证编辑器入口。** 在同一文档放两个标识不同的 HTML 块和一个 Dart 块。分别预览两个 HTML 块，确认显示命中块。修改一处文字但先不保存，预览应读到新值。检查普通段落、其他语言和从 HTML 改成 Dart 后的菜单。
- [ ] **实测浏览器效果。** 用一份自包含 HTML 展示 CSS Grid 卡片，窄窗口和宽窗口分别留图。实际点击页面按钮，将可见计数从 0 增至 2。关闭、再次打开并切换到另一块，核对内容和焦点。记录实际窗口操作和结果。
- [ ] **验证源码与访问范围。** 分别从已保存和有草稿的状态进入预览，核对退出后的光标、选区、撤销和保存状态。用含 BOM、CRLF 的临时文件比对前后字节及 Git diff。首轮样例只使用内联样式和脚本；用合成相邻文件和受控回环资源检查预览能否越过所选内容读取资源，记录观察结果。预览页无需文档写入、Git 或凭据桥接。对工作区资源或外网的正式开放策略留待后续决定。
- [ ] **回归与结论。** 对修改文件做格式检查，执行静态分析、相关单元及 Widget 测试，并在 Windows Debug 实测主流程。记录缺 Runtime 或初始化失败的实际或受控结果，标明验证方法。交付“可采用／有条件采用／暂缓”的结论，说明依据、限制和下一步。

每个可独立验收的任务完成后即时更新[实施清单](docs/IMPLEMENTATION_TASKS.md)与[开发进度](docs/IMPLEMENTATION_STATUS.md)，仅提交该任务文件。建议将截图、操作日志、版本和字节比对存入 `app/build/windows-debug-acceptance/html-preview/`，最终报告附相对路径及本地提交号。主机、Windows Debug、真机、远端分开记账，未执行的平台保留待验。需要开发者决定的事项按[决策备忘录](docs/DECISION_MEMO.md)登记，继续独立项。实验结果用于决定是否正式接入。

## W37 执行记录（2026-12-03）

- [x] T1 已核对两份交接、规则与工作区。起点 master 8661f26，仅 LICENSE-Apache-2.0.txt 已暂存；完整基线在 app/build/windows-debug-acceptance/html-preview/baseline.log。HTML 与 OAuth 实验分别维护本地化、测试和实现文件。
- [x] T2 本机 Windows Debug WebView2 宿主成功加载内存正文
- [x] T3 编辑器当前修订与菜单命中，主机测试 6/6
- [x] T4 双 HTML 样例及字节正负对照
- [x] T5 Windows Debug 草稿、双块、宽窄 Grid、按钮、返回状态及字节验证
- [x] T6 回归与采用建议，详见下文
- [ ] T5 尾项：Windows 桌面 Ctrl+Z 未还原；同窗口无预览对照也未还原。Widget 键盘事件通过。恢复条件为在可确认修饰键投递的输入路径下核对编辑器焦点、IME 和历史并复测。

### 采用结论

**有条件采用应用内的独立预览窗口。** 实验使用拥有者为 StarMD 的 Windows WebView2 窗口，右键只传入当前围栏的内存正文。Windows Debug 中观察到未保存的 ALPHA-7、宽窗双列与窄窗单列、两次点击从 Count 0 增至 Count 2，同文档下一块只显示 BRAVO。关闭后光标回到命中处，草稿状态和原件字节保留。桌面 Ctrl+Z 结果见上方尾项。

候选 flutter_inappwebview 6.1.5 未在本机 Pub 缓存中，NuGet CLI 未在 PATH 中。当前验证使用 Visual Studio 自带的 WPF SDK，不作为发行依赖。可分发宿主和放开外部资源的范围留待决定。恢复插件验证需准备离线依赖并重跑本清单。

在仓库根执行 `./app/windows/runner/html_preview/build.ps1`，再进入 app/ 执行 `flutter run -d windows --debug --no-pub`。仅在 Windows Debug 的实际编辑面上，对显式 HTML 围栏右键选择「运行预览」。从干净的构建目录复现时，应重新编译助手。

证据位于 `app/build/windows-debug-acceptance/html-preview/`。05、07、08 号截图分别记录宽窗初始、宽窗第二次点击、窄窗第二次点击；10 号为第二块；09、11、15 号记录返回后的状态。14 号显示三个合成图片均不可见，loopback-access.log 仅含前后两次探活。workspace-before.json 和 workspace-after.json 比对实际打开的原件，均为 691 字节，Git diff 返回 0。regression-test.log 记录 25/25，host-failure-tests.log 为其中两项受控失败结果，editor-ctrl-z.log 为独立键盘回归。
