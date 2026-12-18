# StarMD 编辑器交接给 Dot

本轮负责正式 Flutter 编辑器。Dot 负责实现、自测、提交和整改。Codex 在原会话拉取指定提交、独立验收、逐项反馈并决定是否放行。与既有 Agent 移植计划分别跟踪。

**[代码块前后输入正文](acceptance/FENCE_REVIEW_3.md)和[自动保存提示](acceptance/AUTO_SAVE_REVIEW.md)均已验收通过。[项目文件树与本地引用复验](acceptance/REFERENCES_REVIEW_2.md)仍有一处页面解析错误会阻断脚本反查。** Dot 从 `d85056e31225ca5b6572f58ac0d884056c84f8ed` 继续，只在原实现分支追加本项修复和回归测试，回报新的完整 SHA。页面运行、正文渲染和插入面板等待后续放行。以原会话最新的验收通知为准。

## Git 协作

- GitHub 仓库是 `star-find-cloud/StarMD`。先用 `git remote -v` 核对本机名称，下面的 `github` 指该仓库。不要将远端名相同视作仓库相同。
- 共同代码基线为 `7a2f71869a80c1f8ef7e86b9cfb02c9bbe4adad9`，已在 GitHub 的 `dot/md-workspace` 核对。它包含上一轮的文档工作区和查找替换。不要从旧的远程 master 起步。
- Codex 只推 `codex/md-inline-html-design`，其中的 [设计说明](INLINE_HTML.md)、[菜单对照](inline-html/menus.html)、[文档样稿](inline-html/index.html)和[平台对照](inline-html/platforms.html)供参考。可在 Git 中单独查看，无须合入实现分支。
- Dot 只推 `dot/md-inline-html`。首次在干净的独立检出中从共同基线建分支。已有分支时先核对历史再续做。两方都不推 master 或 Gitee，不改已有协作分支，不强推、不重写已交付的历史。

```sh
git fetch github refs/heads/dot/md-workspace:refs/remotes/github/dot/md-workspace refs/heads/codex/md-inline-html-design:refs/remotes/github/codex/md-inline-html-design
git show github/codex/md-inline-html-design:prototype/MD_EDITOR_HANDOFF.md
git switch -c dot/md-inline-html 7a2f71869a80c1f8ef7e86b9cfb02c9bbe4adad9
```

每次从上一次放行的实现提交继续，第一项使用共同基线。只提交当前任务相关的实现、测试与必要说明。自测后推送并核对远端。

```sh
git push github HEAD:refs/heads/dot/md-inline-html
git rev-parse HEAD
git ls-remote --heads github refs/heads/dot/md-inline-html
```

交付消息写明 **名称、上次放行的完整 SHA、本次完整 SHA、改动范围、测试命令和结果、Windows Debug 复现步骤、未验证项**。若有多笔提交，列出范围和最终提交。提交后停止该分支上的新开发，等待 Codex 明确回复。验收不通过时只在本项上追加修复提交并回报新 SHA。

## 实现与验收顺序

### 1. 修复代码块前后无法输入正文

先用正式 `LiveDocumentEditor` 写回归测试证明故障，再修复。重点核对 `app/lib/editor/insert_block.dart`、`fence_input_controller.dart`、`live_document_editor.dart`、`third_party/flark_flutter/lib/src/{surface,controller,editor}.dart`。已有样例见 `app/test/editor_menu_test.dart`、`fence_table_input_test.dart` 和 `mermaid_preview_test.dart`。

- 空文档中右键或长按插入，选择语言或关闭语言框。主机复现时有尾换行，可以向下离开，但不能在块前写标题。手打三个反引号和语言后回车补全，以及打开无尾换行的闭合代码块时，上下两端都缺落点。分别覆盖空代码体和多行代码。
- 插入后仍能直接输入代码。在首行按 ↑ 或块首按 ← 可在块前输入。末行按 ↓ 或块尾按 → 可在块后输入。点按上方、下方空白落在相应正文位置。点代码体、语言栏、选择文本仍正常。复用已有前后段落，不吞后文、不重复插空行。
- 缺正文时提供临时光标位置。仅移动、点按、离开不能修改 Markdown、改变未保存状态或消耗撤销步骤。首次输入或粘贴才生成必要的换行，支持中文输入及取消、撤销和重做，保存重开保持 BOM、CRLF 与原有正文。非空代码块连续回车保留代码空行，保留空代码块原有删除行为。
- 可参考 Mermaid 的临时尾段逻辑。普通代码块没有预览矩形，点击边界要取可见代码块的真实边缘。不要靠打开文件时补换行修复。不要把未闭合的围栏当作已闭合块。同步检查已有 Mermaid、表格、引用和查找替换回归。此项不开发新菜单或 HTML 功能。

### 补充验收 · 自动保存成功时保持安静

已通过[验收](acceptance/AUTO_SAVE_REVIEW.md)。保留停笔 1 秒自动写盘、标题栏未保存标记和写入进度。自动保存成功不弹窗，主动保存保留成功确认，失败、冲突与清理警告仍可见。候选补丁已经集成，无需再次应用。

### 2. 项目文件树和本地引用

当前只做[解析失败时保留其他页面结果](acceptance/REFERENCES_REVIEW_2.md)。按[插入和查看文件](INLINE_HTML.md#插入和查看文件)实现文件发现、分类和本地路径解析。本项在没有页面运行环境时也能独立验收。

- 文件树和文件名搜索覆盖 `.md`、`.html` 和 `.js`。保留只有脚本的目录，搜索结果能区分同名文件。沿用已有目录懒加载、项目切换和文件访问范围。
- Markdown 照常打开、编辑、保存和显示大纲。HTML 可查看本地依赖，JS 只读查看源码和引用它的页面。浏览文件、搜索和解析不得执行脚本、访问外站或把它们交给 Markdown 自动保存。
- 从 `需求/选座流程.md` 解析 `![[../原型/选座.html]]`，再从 `原型/选座.html` 解析 `./scripts/seats.js`。两段相对路径分别以引用者所在目录为起点。示例可用[现有样稿](inline-html/需求/选座流程.md)。独立行写法是设计建议，若与项目现有语法冲突，给出实际例子并报告。普通链接保留原义。
- 测试跨目录、同名页面、只有 JS 的目录、缺失目标、越出项目、外部网址和单文件授权。项目内合法的 `..` 需要可用。保留原有路径和符号链接校验，不扩大存储、Git 或 Agent 工具授权。
- 在 `dot/md-inline-html` 提交，回报完整 SHA 及复现步骤。等本项验收后再开始页面离线运行。暂不接入正文渲染、插入弹窗和菜单改版。

### 3. 本地 HTML 与 JS 的离线运行边界

验证正式客户端能承载本地页面交互。HTML 引用的相对 JS、样式、图片以该 HTML 所在目录为起点，不能越过已授权项目边界。单文件授权不扩展成目录授权。拒绝外部网站、网络脚本与接口、远程字体、外跳和弹窗，禁止网页绕到宿主文件、凭据和工具能力。保留现有信任约束。用离线夹具验证可交互与拒绝路径，失败要可见且不丢正文。说明各平台实际验证范围。

### 4. Markdown 正文原位渲染

从正式编辑入口打开文档，区分原生 HTML 片段、html 围栏和独立引用。引用随附选座页后能直接选座、改选、计算总价，继续编辑前后正文。保留源码、选择、滚动与撤销，多个实例状态独立。页面内部操作不把 Markdown 标脏。独立预览窗、图片和静态占位不能替代正文交互。

### 5. 插入和跨目录选择

工具栏用「插入」，弹窗用「引用 HTML」，不使用「插入原型」。显示当前文档位置并从项目根目录浏览，支持目录跳转、面包屑、返回上级、全项目搜索和同名路径辨认。确认前显示相对引用。只选 HTML，自动加载其本地依赖。覆盖取消、插入、更换、移除、丢失后重选和撤销，移除引用不能删除源文件。

### 6. Windows 和 Android 展示适配

Windows 保留页面原样式和响应式行为。Android 移动端页面正常显示，PC 页面横向呈现，可展开横屏，已横置时不重复旋转。返回保留交互状态和正文位置。用不同页面、视口、横竖屏布局测试，不能按示例文件名写死。当前 Android 只能做主机验证，设备方向和真实触控单列未验。

### 7. 重做右键和长按菜单

直接对照正式项目的主题、系统字体、Material 图标、白色浮层和最新菜单样稿。Windows 用紧凑剪贴板与格式操作，按需展开「段落」「插入」。Android 用易触达的底部面板，直接提供表格、代码块、引用块、引用 HTML。覆盖选区、仅光标、表格和代码块场景，保留原有命令、语言选择、表格操作、剪贴板与键盘交互。菜单操作接入真实编辑命令。验证边缘避让、窄屏、深浅主题、禁用状态和焦点恢复。

### 8. 正式入口联合回归

沿实际操作路径验证空白文档插入代码块、在前后写正文、跨目录插入 HTML、执行本地 JS、返回正文、修改引用、撤销重做、保存并重开。补齐自动化回归、异常与离线证据，检查文件树、查找替换、现有 Markdown 与 Mermaid 行为。记录仍受平台限制的项目，不以样稿或主机窄窗代表真机验收。

## 验收约定

遵守仓库 `AGENTS.md`、`agents_codex.md` 和涉及的 `.rule/`，沿用现有工具链。只允许主机检查、单元和 Widget 测试，以及由 Dart 脚本驱动的 Windows Debug。禁止 Computer Use、模拟器、真机、Android 构建、Profile、Release 和发布。在 `app/` 用 `flutter run -d windows --debug --no-pub` 从正式入口验证，有调试连接时优先复用。无法在本机运行的检查说明原因，交由 Codex 独立核验。

Codex 每次 fetch 后校验交付 SHA、共同祖先和变更范围，独立检出该提交，执行差异审查、格式、分析、相关回归、Windows Debug 功能及必要截图核对。对照本地新增提交检查集成兼容。反馈明确写出通过或退回、验收的 SHA、证据、未验证内容及可开始的工作。复审使用新的提交，不能用其他版本的结果代替。
