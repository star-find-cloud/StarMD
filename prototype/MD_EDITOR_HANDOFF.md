# StarMD 编辑器交接给 Dot

本轮负责正式 Flutter 编辑器。Dot 负责实现、自测、提交和整改。Codex 在原会话拉取指定提交、独立验收、逐项反馈并决定是否放行。与既有 Agent 移植计划分别跟踪。

**右键和长按菜单[首次整改复验退回](acceptance/MENU_REVIEW_2.md)，暂不放行第 8 节。** Dot 从 GitHub `dot/md-inline-html` 的 `daafa076b0aed0815bf3716635c3e5764ee717ef` 继续。修复源码模式多行粘贴后复制末字、底部面板遮挡选区、窄窗悬停切换分组、列表内标题恢复正文这四项。保留上轮通过的行为与[第 6 节已验收](acceptance/PLATFORM_REVIEW_3.md)的显示和输入隔离。快进推送同一分支，按完整 SHA 重新提验。

用户已通过[源码、反查、依赖及单次运行确认原型](inline-html/references.html)验收。文件查看沿用设计提交 `498e09e7b7cc169b9e9f66adcc5d6e39ff218cef` 的 `references.html` 和已验收的正式 UI。样稿中的审阅工具、固定样例、默认展开反查和「演示结束」均不进入产品。

StarMD 的黑白灰样式只适用于应用控件。项目内 HTML 画面始终按页面自身 CSS 和资源呈现，保留原始颜色、滤镜及交互状态。不要统一去色或强制恢复彩色。原选座示例明确声明了灰度滤镜，验收时也要用彩色对照样本核对。

## 已验收的文件查看与运行交互

1. 从项目文件树、文件搜索或现有引用入口进入真实 HTML 和 JS 文件。只读显示行号和源码，复制保留原文。沿用 Markdown 同语言代码块的 FlarkCodeMirror、codeSyntaxRole 和 FlarkThemeData.syntaxColors。语法颜色随深浅主题变化，其他控件保持项目原有黑白灰风格。大文件继续按需显示，避免把高亮器的片段限制用作文件上限，检查跨行注释和字符串。
2. 打开 JS 时不扫描。点击「查找引用」才反查，结果用相对目录区分同名 HTML。点页面在同一面板内查看依赖，标出当前脚本，提供「查看源码」和「离线运行」。返回保留原结果、源码及列表位置。覆盖加载、刷新、完整空结果、部分命中和未命中但检查不完整，保留不可读和无法解析的路径。
3. [Windows](inline-html/screens/references-html.png)保留文件树、源码和可收起的右侧栏，打开 HTML 时并排显示依赖。[手机](inline-html/screens/references-syntax-android.png)先展示源码，点「本地依赖」打开底部面板，支持逐级返回和下滑收起。脚本、样式、图片分组展示。查看、复制和反查不得执行脚本、修改文件或触发保存。
4. 依赖页的[单次确认](inline-html/screens/references-trust.png)显示当前文件路径。取消留在原处，确认后只运行本次核对的页面，返回后重新运行仍需确认。保持原有项目授权边界，严禁使用外部网站。
5. 提验附同名页面、异常结果、深浅主题、复制内容和返回位置的测试，以及从正式入口复现的步骤。按项目规则只做主机测试和 Dart 驱动的 Windows Debug，手机布局用窄屏主机测试并标明范围。Codex 拉取完整 SHA 后核对实际画面、操作和离线运行回归。

[代码块前后输入正文](acceptance/FENCE_REVIEW_3.md)和[自动保存提示](acceptance/AUTO_SAVE_REVIEW.md)的验收结论维持。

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

已[通过功能验收](acceptance/REFERENCES_REVIEW_3.md)。保留[插入和查看文件](INLINE_HTML.md#插入和查看文件)中的文件发现、分类和本地路径解析。本项不含页面运行。反查原型已通过，正式 UI 按本轮交接实施。

- 文件树和文件名搜索覆盖 `.md`、`.html` 和 `.js`。保留只有脚本的目录，搜索结果能区分同名文件。沿用已有目录懒加载、项目切换和文件访问范围。
- Markdown 照常打开、编辑、保存和显示大纲。HTML 可查看本地依赖，JS 只读查看源码和引用它的页面。浏览文件、搜索和解析不得执行脚本、访问外站或把它们交给 Markdown 自动保存。
- 从 `需求/选座流程.md` 解析 `![[../原型/选座.html]]`，再从 `原型/选座.html` 解析 `./scripts/seats.js`。两段相对路径分别以引用者所在目录为起点。示例可用[现有样稿](inline-html/需求/选座流程.md)。独立行写法是设计建议，若与项目现有语法冲突，给出实际例子并报告。普通链接保留原义。
- 测试跨目录、同名页面、只有 JS 的目录、缺失目标、越出项目、外部网址和单文件授权。项目内合法的 `..` 需要可用。保留原有路径和符号链接校验，不扩大存储、Git 或 Agent 工具授权。
- 在 `dot/md-inline-html` 提交，回报完整 SHA 及复现步骤。等本项验收后再开始页面离线运行。暂不接入正文渲染、插入弹窗和菜单改版。

### 3. 本地 HTML 与 JS 的离线运行边界

已[通过复验](acceptance/OFFLINE_REVIEW_4.md)。保留[运行检查与反查](acceptance/OFFLINE_REVIEW_3.md)、[版本及分页](acceptance/OFFLINE_REVIEW_2.md)和[首次验收](acceptance/OFFLINE_REVIEW.md)涉及的回归。后续正文复用正式客户端内的离线运行能力。

- 用设计分支的[选座页](inline-html/原型/选座.html)和[独立脚本](inline-html/原型/scripts/seats.js)做离线样例。原始选中 C4、C5，合计 76 元。再选 C6 应变为 114 元，能取消、确认并返回改选。用户只引用 HTML，页面自己加载相对 JS。另验同目录及跨目录的本地样式和图片，资源路径以声明它的文件为起点。
- 复用用户授权和信任约束，浏览文件树、检查依赖、读取源码均不执行脚本。未信任内容不能自动运行。允许项目内合法相对路径，保持目录、符号链接和单文件授权边界。打开的页面不能获取宿主文件、文档写入、凭据、Git 或 Agent 工具权限。
- 禁止外部网站、脚本、字体、接口、跳转和弹窗。静态标签和 JS 发起的请求都要在发出前阻断。仅用离线样例验证，不能访问真实外站。依赖缺失、越界或被拦时给出可理解的提示，保留正文、编辑状态和语义。
- 提验说明覆盖本地交互、阻止请求的证据、异常反馈、运行环境的释放与未验证范围。按项目规则只用主机和 Dart 脚本驱动 Windows Debug。不构建 Android，不启动设备或模拟器。提交后等本会话复验，不提前开始正文原位渲染。

### 4. Markdown 正文原位渲染

已[通过独立复验](acceptance/INLINE_REVIEW_5.md)。保留[取消组合输入后重做](acceptance/INLINE_REVIEW_4.md)、[编辑与链接](acceptance/INLINE_REVIEW_3.md)、[输入与排版](acceptance/INLINE_REVIEW_2.md)、[首次验收](acceptance/INLINE_REVIEW.md)的回归。使用[选座流程.md](inline-html/需求/选座流程.md)，对照[文档样稿](inline-html/index.html)和[阅读和操作](INLINE_HTML.md#阅读和操作)验证。

- 在需求说明和选座规则之间原位呈现独立行 `![[../原型/选座.html]]`。只引用 HTML，按它自己的相对路径加载本地 JS、样式和图片。保持页面自身颜色和布局。未信任时在原位提供核对入口，沿用单次运行确认、版本检查、项目授权和离线限制，确认后在正文内操作。外部资源保持阻断。
- 在正文内完成 C4、C5 共 76 元，加入 C6 后 114 元，取消回 76 元，再选、确认和返回改选。编辑引用前后正文、滚动离开再回来时保留页面状态。验证同一页引用两次时状态独立，检查焦点、滚动、可见区域裁切和离开文档时的资源释放。
- 同一文档末尾的原生 HTML 提示随正文排版，标为 `html` 的票价围栏可展开与切换源码。普通链接、行内代码、其他语言围栏沿用原行为。切换或操作页面不修改 Markdown、未保存状态或撤销历史。验证正文输入、选择、撤销重做以及保存重开后引用原文保持不变。
- 缺失、越界、被阻止或暂未授权时保留引用原文及周围正文，说明原因。提交时附主机回归、Windows Debug 正式入口步骤、实际原位操作证据及未验证项。独立运行页和静态截图不能替代正文内操作。

### 5. 插入和跨目录选择

已[通过验收](acceptance/INSERT_REVIEW_5.md)。保留[交互样稿](inline-html/index.html)与[插入和查看文件](INLINE_HTML.md#插入和查看文件)中已经接入的行为。

1. 工具栏用「插入」，弹窗标题用「引用 HTML」，不用「插入原型」。[从授权项目根目录开始](inline-html/screens/browse.png)，始终显示当前 Markdown 的位置。Windows 可点左侧目录树直接跳转，窄屏用[底部面板逐层进入](inline-html/screens/flow.png)。提供上一级和可点击的面包屑。不要把浏览限制在当前文档目录。
2. 在任意目录都能按文件名或路径[搜索整个项目](inline-html/screens/search.png)。同名结果显示项目内完整路径。清空搜索回到先前目录。切换目录时清除旧选择，未选文件时禁用「插入」。只能选 HTML，JS 由页面引用。浏览、搜索和选择均不执行脚本。
3. [确认前预览相对引用](inline-html/screens/picker.png)。从 `需求/选座流程.md` 选择 `原型/选座.html` 应生成独立行 `![[../原型/选座.html]]`。按样稿放在当前顶层块之后。跨层选择 `原型/订单/票根.html` 也要正确。Windows 从项目树拖入 HTML 和文件查看页的插入操作复用同一套路径和编辑逻辑。新引用沿用已通过的本地依赖核对与单次运行确认。禁止联网、越权读取或自动执行。
4. 更换从原 HTML 所在目录开始。缺失时保留原路径并提供「重新选择」。更换和移除只作用于选中的那一处，不删除源文件，不影响其他已运行的引用。取消不改原文、选区、保存状态或撤销历史。插入、更换、移除分别可一次撤销和重做，保存重开仍保留相对引用。
5. 提验附正式入口的跨目录操作、同名消歧、取消、缺失重选、撤销重做与保存重开证据。在已有网页运行时打开选择器，检查弹窗可见、可点、可输入，取消后仍能继续选座。覆盖空文档与已有正文、授权边界及窗口宽窄切换。按项目约定仅做主机测试和 Dart 驱动的 Windows Debug。右键与长按菜单的整体改版保留到第 7 节。

### 6. Windows 和 Android 展示适配

**[在当前允许范围内验收通过](acceptance/PLATFORM_REVIEW_3.md)。** 对照[平台样稿](inline-html/platforms.html)和[显示规则](INLINE_HTML.md#windows-与-android-的显示规则)。作者插入同一条 Markdown 引用即可，不要求额外指定设备。

1. Windows 按页面自己的 CSS、色彩、滤镜和响应式断点显示。缩窄窗口时，固定宽度页面保留布局，可横向滚动。展开后让网页使用可用空间。验证浅色、深色下的彩色页面和有灰度滤镜的页面。
2. Android 的移动端及自适应页面使用正文宽度正常显示。PC 页面在正文内按宽屏比例横向呈现，保持完整多栏布局。「横屏」只展开当前引用，已横置时不再旋转，其他正文保持原方向。返回时保留网页交互状态、正文阅读位置和选区。
3. 结合页面视口和实际布局判断，避免仅凭一张宽图或宽表格误判。覆盖[自适应选座页](inline-html/原型/选座.html)、[PC 售票台](inline-html/原型/售票台.html)及不同文件名、尺寸的页面。样例的 800 × 360 只属于该页面。
4. 复用正在运行的页面。样例从两张票开始，展开加一张后返回应仍为三张、114 元。验证同页多处引用互不影响，展开或返回不修改 Markdown、不触发重新运行。保留本地授权、依赖核对、单次确认和禁止外站的边界。
5. 提交时附 Windows 正式入口的窗口截图与步骤，以及 Android 布局的主机测试证据。分开说明未验证的系统方向、真实触控和 Android WebView 行为。按下方验收约定，不执行 Android 构建、模拟器或真机验证。

### 7. 重做右键和长按菜单

**本轮按[首次整改复验记录](acceptance/MENU_REVIEW_2.md)继续，保留[首轮验收记录](acceptance/MENU_REVIEW.md)中的回归用例。** 对照[双端交互样稿](inline-html/menus.html)和[菜单设计说明](INLINE_HTML.md#右键和长按菜单)。沿用 StarMD 系统字体、Material 图标、白色浮层、灰色分隔线和禁用态。样稿中的场景切换、重置工具和临时剪贴板不进入产品。

1. Windows 正文右键在光标或选区旁打开紧凑菜单。首行剪切、复制、粘贴、全选，悬停显示快捷键。有选中文字时提供加粗、斜体、删除线、行内代码和链接。「段落」「插入」可悬停或点击展开，避开窗口边缘。通过「插入 → 引用 HTML」打开已有跨目录选择器。
2. Android 正文长按打开易触达的底部面板，保留剪贴板操作和文字样式、段落切换。表格、代码块、引用块和「引用 HTML」各有独立触控位置。支持下滑收起。复用已有选择器、离线核对和单次运行确认。
3. 检查选区、[仅光标](inline-html/screens/menu-caret.png)、[表格](inline-html/screens/menu-table.png)和[代码块](inline-html/screens/menu-code.png)四种上下文。保留真实编辑命令、表格行列操作、语言选择、HTML 围栏预览、系统剪贴板及原有键盘交互。取消不改原文、选择或历史，执行命令后验证编辑位置和撤销重做。
4. 在已有网页运行时核对菜单、子菜单、选择器的绘制和输入顺序，收起后原网页继续运行。覆盖窗口边缘、窄屏、深浅主题、禁用态和焦点恢复。附正式 Windows Debug 入口步骤和截图、Android 主题主机测试、回归命令及未验证项。继续遵守下方平台限制。

### 8. 正式入口联合回归

沿实际操作路径验证空白文档插入代码块、在前后写正文、跨目录插入 HTML、执行本地 JS、返回正文、修改引用、撤销重做、保存并重开。补齐自动化回归、异常与离线证据，检查文件树、查找替换、现有 Markdown 与 Mermaid 行为。记录仍受平台限制的项目，不以样稿或主机窄窗代表真机验收。

## 验收约定

遵守仓库 `AGENTS.md`、`agents_codex.md` 和涉及的 `.rule/`，沿用现有工具链。只允许主机检查、单元和 Widget 测试，以及由 Dart 脚本驱动的 Windows Debug。禁止 Computer Use、模拟器、真机、Android 构建、Profile、Release 和发布。在 `app/` 用 `flutter run -d windows --debug --no-pub` 从正式入口验证，有调试连接时优先复用。无法在本机运行的检查说明原因，交由 Codex 独立核验。

Codex 每次 fetch 后校验交付 SHA、共同祖先和变更范围，独立检出该提交，执行差异审查、格式、分析、相关回归、Windows Debug 功能及必要截图核对。对照本地新增提交检查集成兼容。反馈明确写出通过或退回、验收的 SHA、证据、未验证内容及可开始的工作。复审使用新的提交，不能用其他版本的结果代替。
